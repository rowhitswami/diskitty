import Foundation

/// What would happen to the backups in a folder if this Mac broke or got lost.
public enum BackupPlace: Equatable, Sendable {
    case cloud(String)
    case otherDisk(String)
    /// Helps against mistakes, but not against losing the Mac.
    case sameDisk(String)

    public var name: String {
        switch self { case .cloud(let n), .otherDisk(let n), .sameDisk(let n): n }
    }

    public var isSafe: Bool { if case .sameDisk = self { false } else { true } }

    public init(_ folder: URL, home: URL) {
        let path = folder.path, library = home.path + "/Library/"
        if path.hasPrefix(library + "Mobile Documents/com~apple~CloudDocs") { self = .cloud(localized("iCloud Drive")); return }
        if path.hasPrefix(library + "CloudStorage/") {
            // "GoogleDrive-sam@example.com" → "Google Drive"
            let service = String(path.dropFirst(library.count + 13).prefix { $0 != "/" && $0 != "-" })
            self = .cloud(["GoogleDrive": "Google Drive"][service] ?? service)
            return
        }
        let disk = path.hasPrefix("/Volumes/") ? path.split(separator: "/").dropFirst().first.map(String.init) : nil
        let isElsewhere = Self.mount(path) != Self.mount(home.path)
        // Under /Volumes there's also a link to this Mac's own disk. If there's nothing with that name, the disk isn't plugged in.
        self = isElsewhere || disk.map({ access("/Volumes/" + $0, F_OK) != 0 }) == true ? .otherDisk(disk ?? folderName(folder)) : .sameDisk(folderName(folder))
    }

    /// The disk a path is on, from the list macOS keeps. Asking the disk itself would wake it, or wait for a server that's away.
    private static func mount(_ path: String) -> String {
        let room = Int(getfsstat(nil, 0, MNT_NOWAIT)) + 8
        let places = withUnsafeTemporaryAllocation(of: statfs.self, capacity: room) { list -> [String] in
            let count = Int(getfsstat(list.baseAddress, Int32(room * MemoryLayout<statfs>.stride), MNT_NOWAIT))
            return (0..<max(count, 0)).map { i in withUnsafeBytes(of: &list[i].f_mntonname) { name in String(decoding: name.prefix { $0 != 0 }, as: UTF8.self) } }
        }
        return places.filter { path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count } ?? "/"
    }
}
