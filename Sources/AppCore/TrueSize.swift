import Darwin
import Foundation

/// What deleting a folder would really give back.
/// Copied files share their contents on a Mac, so the size Finder shows can be many times too high.
public enum TrueSize {
    /// Nil if the folder couldn't be read, or it took longer than `limit`.
    public static func of(_ folder: URL, within limit: TimeInterval = .infinity) -> Int64? {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var count = Count(limit: limit)
        guard count.walk(fd) else { return nil }
        return count.total
    }

    private struct Count {
        struct Shared { var members: UInt32 = 0, seen: UInt32 = 0, bytes: Int64 = 0 }

        let limit: TimeInterval, start = Uptime.now
        var own: Int64 = 0
        var shared: [UInt64: Shared] = [:]

        /// Shared contents only come free when every copy of them is inside the folder.
        var total: Int64 { own + shared.values.reduce(0) { $0 + ($1.members > 0 && $1.seen >= $1.members ? $1.bytes : 0) } }

        mutating func walk(_ fd: Int32) -> Bool {
            var wanted = attrlist()
            wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            wanted.commonattr = attrgroup_t(bitPattern: ATTR_CMN_NAME | ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
            wanted.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_CLONE_REFCNT)
            let size = 1 << 16
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
            defer { buffer.deallocate() }
            while true {
                guard Uptime.now - start < limit else { return false }
                let count = getattrlistbulk(fd, &wanted, buffer, size, UInt64(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
                if count == 0 { return true }
                guard count > 0 else { return false }
                var entry = UnsafeRawPointer(buffer)
                for _ in 0..<count {
                    var p = entry + 4
                    func next<T>(_ type: T.Type) -> T { defer { p += MemoryLayout<T>.size }; return p.loadUnaligned(as: type) }
                    let got = next(attribute_set_t.self)
                    var name = ""
                    if got.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
                        let start = p
                        let reference = next(attrreference_t.self)
                        name = String(cString: (start + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                    }
                    let type = got.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 ? next(fsobj_type_t.self) : 0
                    let links = got.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 ? next(UInt32.self) : 1
                    let allocated = got.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 ? next(Int64.self) : 0
                    let own = got.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 ? next(Int64.self) : allocated
                    let group = got.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 ? next(UInt64.self) : 0
                    let members = got.forkattr & attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT) != 0 ? next(UInt32.self) : 0
                    if type == VDIR.rawValue {
                        let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        if child >= 0 {
                            defer { close(child) }
                            if !walk(child) { return false }
                        }
                    } else if type == VREG.rawValue, links <= 1 {
                        // A file with several names stays until the last one goes, so it isn't counted.
                        self.own += own
                        if allocated > own, group != 0 {
                            shared[group, default: Shared()].members = members
                            shared[group]!.seen += 1
                            shared[group]!.bytes = allocated - own
                        }
                    }
                    entry += Int(entry.loadUnaligned(as: UInt32.self))
                }
            }
        }
    }
}
