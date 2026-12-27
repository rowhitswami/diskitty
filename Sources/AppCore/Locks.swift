import Darwin
import Foundation

/// Files locked in the Finder, and folders closed to changes. Neither can be deleted the way it is.
enum Locks {
    static let flags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)

    /// The first one in a folder, or nil. The folder itself counts too.
    static func first(in folder: URL) -> String? {
        var found: String?
        walk(folder) { path, info, isFolder in
            if info.st_flags & flags != 0 || (isFolder && access(path, R_OK | W_OK | X_OK) != 0) { found = path }
            return found == nil
        }
        return found.map { $0 == folder.path ? folder.lastPathComponent : String($0.dropFirst(folder.path.count + 1)) }
    }

    /// Deletes something the app has made itself. A copy of a locked file is locked as well, and would stay behind without a word.
    static func discard(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, (try? FileManager.default.removeItem(at: url)) == nil else { return }
        // What's inside a closed folder only shows once it's open.
        for _ in 0..<3 {
            walk(url) { path, info, isFolder in
                if info.st_flags & flags != 0 { lchflags(path, 0) }
                if isFolder, info.st_mode & S_IRWXU != S_IRWXU { chmod(path, info.st_mode & 0o777 | S_IRWXU) }
                return true
            }
            if (try? FileManager.default.removeItem(at: url)) != nil { return }
        }
    }

    /// Never goes through a link. Ends when `look` says so.
    private static func walk(_ top: URL, _ look: (_ path: String, _ info: stat, _ isFolder: Bool) -> Bool) {
        var paths = [strdup(top.path), nil]
        defer { free(paths[0]) }
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(tree) }
        while let entry = fts_read(tree) {
            let kind = Int32(entry.pointee.fts_info)
            guard kind != FTS_DP, kind != FTS_NS, kind != FTS_ERR, let info = entry.pointee.fts_statp else { continue }
            guard look(String(cString: entry.pointee.fts_path), info.pointee, kind == FTS_D || kind == FTS_DNR) else { return }
        }
    }
}
