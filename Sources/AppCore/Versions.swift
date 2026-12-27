import CryptoKit
import Darwin
import Foundation

/// How a project looked at one moment.
public struct Version: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let date: Date
    /// Files that were different from the version before.
    public let changed: Int

    public init(id: Int64, date: Date, changed: Int) {
        self.id = id
        self.date = date
        self.changed = changed
    }
}

/// A folder that was deleted, or lost most of its files, and can be put back.
public struct Rescue: Identifiable, Hashable, Sendable {
    public let folder: URL
    /// The project it belongs to. The same as `folder` unless it's a copy an agent made.
    public let project: URL
    public let files: Int
    /// The disk space that's still taken, because everything is saved.
    public let bytes: Int64
    public let date: Date
    /// The version from just before, and the one that showed the loss.
    public let before: Version
    public let point: Int64

    public var id: String { folder.path }
    public var isCopy: Bool { folder.path != project.path }

    public init(folder: URL, project: URL, files: Int, bytes: Int64 = 0, date: Date, before: Version, point: Int64 = 0) {
        self.folder = folder
        self.project = project
        self.files = files
        self.bytes = bytes
        self.date = date
        self.before = before
        self.point = point
    }
}

/// Remembers how project folders looked, so any earlier moment can be put back. It also covers files an agent deleted with a command.
///
/// A version costs almost nothing: files are cloned, which shares their contents with the original until one of the two changes,
/// and only files that changed since the last version are cloned at all. The clones are locked, so a stray "rm -rf" can't remove them.
public final class Versions: @unchecked Sendable {
    public struct Problem: Error { public let text: String }

    private struct Seen: Hashable {
        var size: Int64
        var modified: Int64
        var mode: Int64
        /// Where a symbolic link points. Nil for a file.
        var link: String?
    }

    private struct Known { let id: Int64, seen: Seen }

    private let root: URL
    private let files: URL
    private var db: Database
    private var lastIndexCopy = Date.distantPast
    /// The locked copies of the index, oldest first. Nil until the store was searched for them.
    private var indexCopies: [URL]?
    /// How large the files are that were changed or deleted since `shrink` last measured. Up to then, a file shares its contents with the one in the store, so the store can't have grown by more.
    private var added: Int64 = 0
    /// What the store took up when it was last measured, and what it may take up.
    private var measured: Int64?, limit: Int64
    /// Large files that are written all the time are kept less often. This is when the next one is due, in seconds. Nil if the last look left none out.
    public private(set) var postponed: TimeInterval?
    private let lock = NSRecursiveLock()

    /// A file is kept again once this much time has passed for each byte of it: 1 MB after 20 seconds, 60 MB after 20 minutes.
    /// Otherwise one database or model that never rests would push the versions of everything else out of the store.
    static let bytesPerSecond = 50_000.0

    /// More files than this and a folder is left alone, because looking through it would slow the Mac down.
    private let mostFiles: Int
    /// What the store may take up when there's plenty of room, and what it may take up on a full disk.
    private let most: Int64, least: Int64

    private static let migrations = ["""
        CREATE TABLE folders(id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, project TEXT NOT NULL);
        CREATE TABLE points(id INTEGER PRIMARY KEY AUTOINCREMENT, folder INTEGER NOT NULL, at REAL NOT NULL, changed INTEGER NOT NULL, gone INTEGER NOT NULL, total INTEGER NOT NULL);
        CREATE INDEX points_by_folder ON points(folder, id);
        CREATE TABLE files(id INTEGER PRIMARY KEY AUTOINCREMENT, folder INTEGER NOT NULL, path TEXT NOT NULL, first INTEGER NOT NULL, last INTEGER,
                           size INTEGER NOT NULL, modified INTEGER NOT NULL, mode INTEGER NOT NULL, link TEXT);
        CREATE INDEX files_by_folder ON files(folder, last);
        """,
        // What was there when the user went back to an earlier version.
        "ALTER TABLE points ADD COLUMN undo INTEGER NOT NULL DEFAULT 0"]

    /// How long a deleted project can be put back for certain, and going back can be undone.
    public static let promise: TimeInterval = 7 * 86400

    public init(root: URL, mostFiles: Int = 150_000, most: Int64 = 5_000_000_000, least: Int64 = 200_000_000) throws {
        self.root = root
        self.mostFiles = mostFiles
        (self.most, self.least, limit) = (most, least, most)
        files = root.appending(path: "files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Time Machine would copy every version in full, because it doesn't know they share their contents.
        var place = root, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        let index = root.appending(path: "index.db")
        // The index has to be writable, so it can be deleted by accident. Its locked copy can't.
        if !FileManager.default.fileExists(atPath: index.path), let copy = Self.indexCopies(root).last {
            try Self.clone(copy, to: index)
            chflags(index.path, 0)
        }
        do { db = try Database(index, migrations: Self.migrations) } catch {
            guard let copy = Self.indexCopies(root).last else { throw error }
            for end in ["", "-wal", "-shm"] { try? FileManager.default.moveItem(atPath: index.path + end, toPath: index.path + ".broken" + end) }
            try Self.clone(copy, to: index)
            chflags(index.path, 0)
            db = try Database(index, migrations: Self.migrations)
        }
    }

    // MARK: Looking

    /// Every folder it has versions of, also those that are gone.
    public func folders() throws -> [URL] {
        try db.rows("SELECT path FROM folders").compactMap { $0.text(0).map { URL(fileURLWithPath: $0) } }
    }

    public func list(_ folder: URL) throws -> [Version] {
        try db.rows("SELECT p.id, p.at, p.changed FROM points p JOIN folders f ON f.id = p.folder WHERE f.path = ? ORDER BY p.id DESC", [.text(folder.path)])
            .map { Version(id: $0.int(0), date: $0.date(1), changed: Int($0.int(2))) }
    }

    /// The versions worth going back to, newest first. Here `changed` says how many files have changed since.
    /// A version that looks the same as the one after it is left out.
    public func choices(_ folder: URL, limit: Int = 60) throws -> [Version] {
        let all = try list(folder)
        guard let place = try db.rows("SELECT id FROM folders WHERE path = ?", [.text(folder.path)]).first?.int(0) else { return [] }
        return try zip(all.dropFirst(), all).prefix(limit).compactMap { version, next in
            let differs = try db.rows("SELECT 1 FROM files WHERE folder = ?1 AND path NOT LIKE '.git/%' AND ((first > ?2 AND first <= ?3) OR (last >= ?2 AND last < ?3)) LIMIT 1",
                                      [.int(place), .int(version.id), .int(next.id)])
            guard !differs.isEmpty else { return nil }
            let count = try db.rows("SELECT COUNT(DISTINCT path) FROM files WHERE folder = ?1 AND path NOT LIKE '.git/%' AND ((first <= ?2 AND last >= ?2) OR (first > ?2 AND last IS NULL))",
                                    [.int(place), .int(version.id)]).first?.int(0) ?? 0
            return count == 0 ? nil : Version(id: version.id, date: version.date, changed: Int(count))
        }
    }

    /// Files that are different now from how they were then.
    public func changes(in folder: URL, since version: Version) throws -> [String] {
        try db.rows("""
            SELECT DISTINCT path FROM files WHERE folder = (SELECT id FROM folders WHERE path = ?1) AND path NOT LIKE '.git/%'
            AND ((first <= ?2 AND last >= ?2) OR (first > ?2 AND last IS NULL)) ORDER BY path
            """, [.text(folder.path), .int(version.id)]).compactMap { $0.text(0) }
    }

    /// Folders that are gone, or lost most of their files at once without git having a hand in it.
    public func rescues(in folder: URL? = nil) throws -> [Rescue] {
        try db.rows("SELECT id, path, project FROM folders WHERE ?1 IS NULL OR path = ?1", [.optional(folder?.path)]).compactMap { row in
            let points = try db.rows("SELECT id, at, changed, gone, total FROM points WHERE folder = ? ORDER BY id DESC LIMIT 30", [.int(row.int(0))])
            guard points.count > 1, points[0].int(3) > 0, let path = row.text(1), let project = row.text(2) else { return nil }
            // Deleting a large project takes a while, so versions may show it half gone. The one to go back to is from before all of that.
            var i = 0, files = points[0].int(3)
            while i + 2 < points.count, points[i + 1].int(3) > 0, points[i + 1].int(3) == points[i + 1].int(2), abs(points[i].date(1).timeIntervalSince(points[i + 1].date(1))) < 120 {
                i += 1
                files += points[i].int(3)
            }
            let before = points[i + 1]
            guard points[0].int(4) == 0 || (files >= 10 && files * 2 > before.int(4)) else { return nil }
            let bytes = try db.rows("SELECT COALESCE(SUM(size), 0) FROM files WHERE folder = ? AND first <= ?2 AND last >= ?2", [.int(row.int(0)), .int(before.int(0))])[0].int(0)
            return Rescue(folder: URL(fileURLWithPath: path), project: URL(fileURLWithPath: project), files: Int(files), bytes: bytes, date: points[0].date(1),
                          before: Version(id: before.int(0), date: before.date(1), changed: Int(before.int(2))), point: points[0].int(0))
        }.sorted { $0.date > $1.date }
    }

    /// The user decided it was meant to go. From now on its versions count like all others.
    public func dismiss(_ rescue: Rescue) throws {
        lock.lock(); defer { lock.unlock() }
        try db.run("UPDATE points SET gone = 0 WHERE folder = (SELECT id FROM folders WHERE path = ?) AND id > ?", [.text(rescue.folder.path), .int(rescue.before.id)])
        added += rescue.bytes
    }

    /// The user wants the space instead. What was deleted is deleted here, too. False if something has happened in the folder since.
    public func letGo(_ rescue: Rescue) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard try rescues(in: rescue.folder).first?.point == rescue.point else { return false }
        try dismiss(rescue)
        try db.run("DELETE FROM points WHERE folder = (SELECT id FROM folders WHERE path = ?) AND id < ?", [.text(rescue.folder.path), .int(rescue.point)])
        try forgetUnused()
        return true
    }

    /// Keeps the versions with a folder that was renamed or moved.
    public func moved(_ old: URL, to new: URL) throws {
        try db.transaction {
            guard try db.rows("SELECT 1 FROM folders WHERE path = ?", [.text(new.path)]).isEmpty else { return }
            try db.run("UPDATE folders SET project = ?2 WHERE project = ?1", [.text(old.path), .text(new.path)])
            try db.run("UPDATE folders SET path = ?2 WHERE path = ?1", [.text(old.path), .text(new.path)])
        }
    }

    // MARK: Taking a version

    /// Nil if nothing changed. A folder that's gone counts as a change: everything in it was deleted.
    @discardableResult
    public func take(_ folder: URL, project: URL? = nil, ignored: Set<String> = [], now: Date = .now) throws -> Version? {
        lock.lock(); defer { lock.unlock() }
        var look = try look(folder, ignored)
        return try record(&look, of: folder, project, now, all: false)
    }

    /// Crosses off in `present` what's as it was, so only new and changed files are left in it. With `all`, large files don't have to wait for their turn.
    private func record(_ present: inout Look, of folder: URL, _ project: URL?, _ now: Date, all: Bool) throws -> Version? {
        postponed = nil
        // Files can only be cloned within one disk.
        var here = stat(), there = stat()
        if stat(files.path, &here) == 0, stat(folder.path, &there) == 0, here.st_dev != there.st_dev { throw Problem(text: localized("It’s on another disk")) }
        return try db.transaction {
            var place = try db.rows("SELECT id FROM folders WHERE path = ?", [.text(folder.path)]).first?.int(0)
            if place == nil {
                if present.files.isEmpty { return nil }
                place = try db.insert("INSERT INTO folders(path, project) VALUES(?,?)", [.text(folder.path), .text((project ?? folder).path)])
            }
            guard let place else { return nil }
            func counts(_ path: String) -> Bool { !path.hasPrefix(".git/") }
            let total = present.files.keys.lazy.filter(counts).count, hasGit = present.files[".git/HEAD"] != nil
            // This runs all day, and a second list of all files would take most of the time.
            var old: [String: Known] = [:], gone: [String: Known] = [:]
            try db.each("SELECT path, id, size, modified, mode, link FROM files WHERE folder = ? AND last IS NULL", [.int(place)]) { row in
                guard let path = row.text(0) else { return }
                let known = Known(id: row.int(1), seen: Seen(size: row.int(2), modified: row.int(3), mode: row.int(4), link: row.text(5)))
                if let now = present.files[path] {
                    if now == known.seen { present.files[path] = nil } else { old[path] = known }
                } else if !present.hides(path) {
                    gone[path] = known
                }
            }
            if !all { postpone(&present, &old, &gone, now) }
            let changed = present.files, freed = old.values.reduce(0) { $0 + $1.seen.size } + gone.values.reduce(0) { $0 + $1.seen.size }
            guard !changed.isEmpty || !gone.isEmpty else { return nil }

            let previous = try db.rows("SELECT MAX(id) FROM points WHERE folder = ?", [.int(place)]).first?.optionalInt(0) ?? 0
            // One that turned up somewhere else in the project was moved, not deleted.
            var new = gone.isEmpty ? [:] : changed.lazy.filter { old[$0.key] == nil }.reduce(into: [Seen: Int]()) { $0[$1.value, default: 0] += 1 }
            func isMoved(_ file: Known) -> Bool {
                guard let left = new[file.seen], left > 0 else { return false }
                new[file.seen] = left - 1
                return true
            }
            let removed = gone.filter { counts($0.key) && !present.leaves($0.key) && !isMoved($0.value) }.count, count = changed.keys.filter(counts).count + removed
            // Switching to another branch also makes files disappear, but git still has those.
            let lost = changed[".git/index"] != nil && hasGit ? 0 : removed
            let point = try db.insert("INSERT INTO points(folder, at, changed, gone, total) VALUES(?,?,?,?,?)", [.int(place), .date(now), .int(Int64(count)), .int(Int64(lost)), .int(Int64(total))])
            for file in gone.values { try db.run("UPDATE files SET last = ? WHERE id = ?", [.int(previous), .int(file.id)]) }
            // Git's own objects go last, so every branch that's saved points at history that's saved too.
            for (path, seen) in changed.sorted(by: { ($0.key.hasPrefix(".git/objects") ? 1 : 0, $0.key) < ($1.key.hasPrefix(".git/objects") ? 1 : 0, $1.key) }) {
                let id = try db.insert("INSERT INTO files(folder, path, first, size, modified, mode, link) VALUES(?,?,?,?,?,?,?)",
                                       [.int(place), .text(path), .int(point), .int(seen.size), .int(seen.modified), .int(seen.mode), .optional(seen.link)])
                if seen.link == nil {
                    guard let kept = try keep(folder.path + "/" + path, as: id) else {
                        // Deleted in the last moment. The next version will say so.
                        try db.run("DELETE FROM files WHERE id = ?", [.int(id)])
                        continue
                    }
                    if kept != seen { try db.run("UPDATE files SET size = ?, modified = ?, mode = ? WHERE id = ?", [.int(kept.size), .int(kept.modified), .int(kept.mode), .int(id)]) }
                }
                if let known = old[path] { try db.run("UPDATE files SET last = ? WHERE id = ?", [.int(previous), .int(known.id)]) }
            }
            added += freed
            return Version(id: point, date: now, changed: count)
        }
    }

    /// Leaves out large files that were kept only a while ago.
    private func postpone(_ present: inout Look, _ old: inout [String: Known], _ gone: inout [String: Known], _ now: Date) {
        // SQLite spreads a database over several files. One of them from another moment would spoil it, so they wait together.
        func family(_ path: String) -> String { ["-wal", "-shm", "-journal"].first(where: path.hasSuffix).map { String(path.dropLast($0.count)) } ?? path }
        var waits: [String: TimeInterval] = [:]
        for (path, known) in old where !path.hasPrefix(".git/") {
            // It was kept a few seconds after it was written.
            let pause = Double(present.files[path]?.size ?? 0) / Self.bytesPerSecond, age = now.timeIntervalSince1970 - Double(known.seen.modified) / 1_000_000_000
            if (0..<pause).contains(age) { waits[family(path)] = max(waits[family(path)] ?? 0, pause - age) }
        }
        guard !waits.isEmpty else { return }
        present.files = present.files.filter { waits[family($0.key)] == nil }
        old = old.filter { waits[family($0.key)] == nil }
        gone = gone.filter { waits[family($0.key)] == nil }
        postponed = waits.values.min()
    }

    private func current(_ place: Int64) throws -> [String: Known] {
        try read(db.rows("SELECT path, id, size, modified, mode, link FROM files WHERE folder = ? AND last IS NULL", [.int(place)]))
    }

    private func state(_ place: Int64, at point: Int64) throws -> [String: Known] {
        try read(db.rows("SELECT path, id, size, modified, mode, link FROM files WHERE folder = ?1 AND first <= ?2 AND (last IS NULL OR last >= ?2)", [.int(place), .int(point)]))
    }

    private func read(_ rows: [Database.Row]) -> [String: Known] {
        Dictionary(rows.map { ($0.text(0) ?? "", Known(id: $0.int(1), seen: Seen(size: $0.int(2), modified: $0.int(3), mode: $0.int(4), link: $0.text(5)))) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Putting one back

    /// Makes the folder look the way it did. The present is saved first, so this can be undone the same way.
    /// Git's own files are only touched if they're gone altogether, and projects inside this one not at all.
    /// `ignored` is nil if git can't tell. Then nothing is taken away from folders that it may have ignored.
    @discardableResult
    public func putBack(_ folder: URL, to version: Version, ignored: Set<String>? = [], now: Date = .now) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        guard !Self.hasLink(on: folder) else { throw Problem(text: localized("The folder is a link to another place")) }
        let keepsGit = FileManager.default.fileExists(atPath: folder.path + "/.git")
        var changed = 0
        // Somebody may be writing in it at this very moment. Then what they wrote is saved first, too.
        for _ in 0..<5 {
            let look = try look(folder, ignored ?? [])
            var rest = look
            _ = try record(&rest, of: folder, nil, now, all: true)
            guard let place = try db.rows("SELECT id FROM folders WHERE path = ?", [.text(folder.path)]).first?.int(0) else { throw Problem(text: localized("No versions of this folder")) }
            func counts(_ path: String) -> Bool { !(keepsGit && (path == ".git" || path.hasPrefix(".git/"))) && !look.hides(path) && !look.leaves(path) }
            let wanted = try state(place, at: version.id).filter { counts($0.key) }
            guard !wanted.isEmpty else { throw Problem(text: localized("That version is empty")) }
            let present = try current(place).filter { counts($0.key) && (ignored != nil || wanted[$0.key] != nil || !Rebuildable.mayBeIgnored($0.key)) }
            if let first = Self.obstacle(to: wanted.filter { present[$0.key]?.seen != $0.value.seen }.map(\.key), without: Set(present.keys.filter { wanted[$0] == nil }), in: folder) {
                throw Problem(text: localized("\(first) is locked, so nothing was changed"))
            }
            try db.run("UPDATE points SET undo = 1 WHERE id = (SELECT MAX(id) FROM points WHERE folder = ?)", [.int(place)])
            let (done, missed) = try replace(present, with: wanted, in: folder)
            changed += done
            guard missed > 0 else {
                try take(folder, ignored: ignored ?? [], now: now)
                return changed
            }
        }
        throw Problem(text: localized("Something keeps changing its files. Stop it first, then try again"))
    }

    /// The first of these files that can't be put in its place or taken away, because it's locked or its folder is closed.
    /// It's looked for before anything is touched, so a folder never ends up half old and half new.
    private static func obstacle(to new: [String], without gone: Set<String>, in folder: URL) -> String? {
        var open: Set<String> = []
        for path in new + gone {
            var info = stat()
            if lstat(folder.path + "/" + path, &info) == 0, info.st_flags & Locks.flags != 0 { return path }
            var steps = path.split(separator: "/").dropLast()
            while true {
                let step = steps.joined(separator: "/"), place = steps.isEmpty ? folder.path : folder.path + "/" + step
                if open.contains(step) { break }
                // A folder that isn't there yet is made, so the one around it has to let that happen. A file in its place goes first.
                if lstat(place, &info) == 0, !gone.contains(step) {
                    guard info.st_mode & S_IFMT == S_IFDIR, access(place, W_OK | X_OK) == 0 else { return path }
                    open.insert(step)
                    break
                }
                if steps.isEmpty { break }
                steps.removeLast()
            }
        }
        return nil
    }

    /// Only what was saved a moment ago, and hasn't changed since, is replaced or taken away. Says how many files that was, and how many had changed.
    private func replace(_ present: [String: Known], with wanted: [String: Known], in folder: URL) throws -> (done: Int, missed: Int) {
        var changed = 0, missed = 0
        func nextTo(_ target: URL) -> String { target.deletingLastPathComponent().path + "/." + UUID().uuidString + ".new" }
        for (path, known) in present where wanted[path] == nil {
            let target = folder.appending(path: path), aside = nextTo(target)
            guard rename(target.path, aside) == 0 else { continue }
            guard Self.see(aside) == known.seen else {
                // Should something new have taken its place already, it stays beside it.
                renamex_np(aside, target.path, UInt32(RENAME_EXCL))
                missed += 1
                continue
            }
            unlink(aside)
            changed += 1
            Self.removeEmptyFolders(above: path, in: folder)
        }
        for (path, known) in wanted where present[path]?.seen != known.seen {
            let target = folder.appending(path: path)
            guard Self.makeWay(for: path, in: folder) else { throw Problem(text: localized("\(path) couldn’t be put back")) }
            let new = nextTo(target), old = present[path]?.seen
            if let link = known.seen.link {
                guard symlink(link, new) == 0 else { throw Problem(text: localized("\(path) couldn’t be put back")) }
            } else {
                guard clonefile(blob(known.id).path, new, 0) == 0 else { throw Problem(text: localized("\(path) couldn’t be put back")) }
                chflags(new, 0)
                chmod(new, mode_t(known.seen.mode))
                // Build tools only notice files that look newer than before.
                utimes(new, nil)
            }
            // Both files change places in one step. Only then it's certain what was there, and that nothing written in between gets lost.
            guard renamex_np(new, target.path, UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)) == 0 else {
                let reason = errno
                unlink(new)
                guard (reason == EEXIST && Self.see(target.path) != nil) || reason == ENOENT else { throw Problem(text: localized("\(path) couldn’t be put back")) }
                missed += 1
                continue
            }
            if old != nil, Self.see(new) != old {
                // Back again. Should that fail, what was there stays beside it.
                if renamex_np(new, target.path, UInt32(RENAME_SWAP)) == 0 { unlink(new) }
                missed += 1
                continue
            }
            if old != nil { unlink(new) }
            changed += 1
        }
        return (changed, missed)
    }

    /// Makes the folders on the way to a file. Refuses to go through a link, which could lead out of the project.
    private static func makeWay(for path: String, in folder: URL) -> Bool {
        var step = folder.path
        if mkdir(step, 0o755) != 0, errno == ENOENT { try? FileManager.default.createDirectory(atPath: step, withIntermediateDirectories: true) }
        for part in path.split(separator: "/").dropLast() {
            if part == ".." { return false }
            step += "/" + part
            var info = stat()
            if lstat(step, &info) != 0 { guard mkdir(step, 0o755) == 0 else { return false } }
            else if info.st_mode & S_IFMT != S_IFDIR { return false }
        }
        return true
    }

    private static func removeEmptyFolders(above path: String, in folder: URL) {
        var parts = path.split(separator: "/").dropLast()
        // rmdir refuses unless the folder is empty.
        while !parts.isEmpty, rmdir(folder.path + "/" + parts.joined(separator: "/")) == 0 { parts.removeLast() }
    }

    private static func hasLink(on folder: URL) -> Bool { CopyKeeper.isLink(folder) }

    // MARK: Forgetting

    /// Everything for two hours, then one every ten minutes for a day, one an hour for a week, one a day after that.
    /// What counts is not when a version was taken but when it was replaced: up to then, that's how the project was.
    public func thinOut(keepDays: Int, now: Date = .now) throws {
        lock.lock(); defer { lock.unlock() }
        let promised = try promised(now, withCopies: true)
        try db.transaction {
            for place in try db.rows("SELECT id FROM folders").map({ $0.int(0) }) {
                var taken: Set<String> = [], drop: [Int64] = []
                // The newest one always stays: it's what the next is compared with.
                let points = try db.rows("SELECT id, at FROM points WHERE folder = ? ORDER BY id DESC", [.int(place)])
                for (next, point) in zip(points, points.dropFirst()) {
                    let id = point.int(0), end = next.date(1), age = now.timeIntervalSince(end), seconds = Int(end.timeIntervalSince1970)
                    let slot = age < 7200 ? "\(id)" : age < 86400 ? "m\(seconds / 600)" : age < 7 * 86400 ? "h\(seconds / 3600)" : "d\(seconds / 86400)"
                    if age > Double(keepDays) * 86400 || !taken.insert(slot).inserted, !promised.contains(id) { drop.append(id) }
                }
                for id in drop { try db.run("DELETE FROM points WHERE id = ?", [.int(id)]) }
            }
        }
        try forgetUnused()
    }

    /// Thins out and shrinks, if that's worth it: both go through the whole store. `free` is what's left on the disk.
    /// `always` is for once or twice a day, `now` a date that can be relied on.
    public func tidy(free: @autoclosure () -> Int64?, always: Bool = false, now: @autoclosure () -> Date) throws {
        lock.lock(); defer { lock.unlock() }
        guard always || hasGrown || (measured.map { $0 + added > limit } ?? false) else { return }
        // Much less when the disk is nearly full.
        limit = free().map { min(most, max($0 / 10, least)) } ?? limit
        let now = now()
        try thinOut(keepDays: 30, now: now)
        // A little less than that, or a full store would be gone through again after every version.
        try shrink(to: limit / 10 * 9, now: now)
    }

    /// Lets go of the versions that were replaced longest ago, until the store takes up no more than this. Returns what it takes up now.
    @discardableResult
    public func shrink(to limit: Int64, now: Date = .now) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        added = 0
        let size = try shrunk(to: limit, now)
        measured = size
        return size
    }

    private func shrunk(to limit: Int64, _ now: Date) throws -> Int64 {
        // Agents delete dozens of copies a day. Keeping each of them for a week, however large, would fill the disk.
        let promised = try promised(now, withCopies: false)
        for _ in 0..<40 {
            let size = TrueSize.of(files) ?? 0
            guard size > limit else { return size }
            let old = try db.rows("SELECT id, (SELECT at FROM points WHERE folder = p.folder AND id > p.id ORDER BY id LIMIT 1) AS replaced FROM points p WHERE replaced IS NOT NULL ORDER BY replaced, id")
                .map { $0.int(0) }.filter { !promised.contains($0) }
            guard !old.isEmpty else { return size }
            try db.transaction { for id in old.prefix(max(5, old.count / 8)) { try db.run("DELETE FROM points WHERE id = ?", [.int(id)]) } }
            try forgetUnused()
        }
        return TrueSize.of(files) ?? 0
    }

    /// Versions that stay for a week whatever happens: those from right before and after most files were lost, and what was there before the user went back.
    private func promised(_ now: Date, withCopies: Bool) throws -> Set<Int64> {
        let since = now - Self.promise
        var ids = try db.rows("""
            SELECT p.id, IIF(n.gone > 0, n.id, p.id) FROM points p JOIN folders f ON f.id = p.folder JOIN points n ON n.id = (SELECT id FROM points WHERE folder = p.folder AND id > p.id ORDER BY id LIMIT 1)
            WHERE n.at > ?1 AND (p.undo = 1 OR ((?2 OR f.path = f.project) AND n.gone > 0 AND (n.total = 0 OR (n.gone >= 10 AND n.gone * 2 > p.total))))
            """, [.date(since), .int(withCopies ? 1 : 0)]).flatMap { [$0.int(0), $0.int(1)] }
        // One that was deleted bit by bit has several steps on the way.
        for rescue in try rescues() where rescue.date > since && (withCopies || !rescue.isCopy) {
            ids += try db.rows("SELECT id FROM points WHERE folder = (SELECT id FROM folders WHERE path = ?) AND id >= ?", [.text(rescue.folder.path), .int(rescue.before.id)]).map { $0.int(0) }
        }
        return Set(ids)
    }

    private func forgetUnused() throws {
        let unused = try db.rows("SELECT id, link FROM files WHERE last IS NOT NULL AND NOT EXISTS (SELECT 1 FROM points WHERE folder = files.folder AND id BETWEEN files.first AND files.last)")
        // Forgotten first, then deleted: a crash in between only leaves a file nobody lists.
        try db.transaction { for row in unused { try db.run("DELETE FROM files WHERE id = ?", [.int(row.int(0))]) } }
        for row in unused where row.text(1) == nil {
            let path = blob(row.int(0)).path
            chflags(path, 0)
            unlink(path)
        }
    }

    /// So much may have been added since the last time that it can't wait.
    public var hasGrown: Bool { lock.withLock { added > 300_000_000 } }

    /// How much disk space all versions take up together.
    public var size: Int64 { TrueSize.of(files) ?? 0 }

    /// Unlocks and deletes every version of everything.
    public func deleteAll() throws {
        lock.lock(); defer { lock.unlock() }
        try db.transaction { for table in ["points", "files", "folders"] { try db.run("DELETE FROM \(table)") } }
        if let all = FileManager.default.enumerator(atPath: files.path) { for case let path as String in all { lchflags(files.path + "/" + path, 0) } }
        try FileManager.default.removeItem(at: files)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lastIndexCopy = .distantPast
        indexCopies = []
        (added, measured) = (0, nil)
    }

    /// Keeps a locked copy of the index beside the files, at most once a minute.
    public func protectIndex(now: Date = .now) throws {
        lock.lock(); defer { lock.unlock() }
        guard !lastIndexCopy.isWithin(60, of: now) else { return }
        try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        let known = indexCopies ?? Self.indexCopies(root)
        // The highest number is the newest, also after the clock was set back.
        let number = max(Int(now.timeIntervalSince1970 * 1000), (known.last.flatMap(Self.number) ?? 0) + 1), copy = files.appending(path: "index-\(number).copy")
        try Self.clone(db.url, to: copy)
        chflags(copy.path, UInt32(UF_IMMUTABLE))
        lastIndexCopy = now
        var all = known + [copy]
        while all.count > 2 { let old = all.removeFirst(); chflags(old.path, 0); unlink(old.path) }
        indexCopies = all
    }

    private static func indexCopies(_ root: URL) -> [URL] {
        let place = root.appending(path: "files")
        return ((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).filter { $0.hasPrefix("index-") && $0.hasSuffix(".copy") }.map { place.appending(path: $0) }.sorted { number($0) ?? 0 < number($1) ?? 0 }
    }

    /// "index-1790000000000.copy" → 1790000000000
    private static func number(_ copy: URL) -> Int? { Int(copy.deletingPathExtension().lastPathComponent.dropFirst(6)) }

    // MARK: Files

    private func blob(_ id: Int64) -> URL { files.appending(path: String(format: "%03x", id % 4096)).appending(path: String(id)) }

    /// Clones a file into the store and locks it. Nil if it's gone.
    private func keep(_ path: String, as id: Int64) throws -> Seen? {
        let target = blob(id)
        mkdir(target.deletingLastPathComponent().path, 0o700)
        if clonefile(path, target.path, UInt32(CLONE_NOFOLLOW)) != 0 {
            switch errno {
            case ENOENT: return nil
            case EEXIST:
                // Left over from a version that was never finished.
                chflags(target.path, 0)
                unlink(target.path)
                guard clonefile(path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 else { return nil }
            case EACCES, EPERM: return nil
            default: throw Problem(text: localized("A file couldn’t be kept: \(String(cString: strerror(errno)))"))
            }
        }
        guard let seen = Self.see(target.path), seen.link == nil else { return nil }
        chflags(target.path, UInt32(UF_IMMUTABLE))
        return seen
    }

    private static func clone(_ from: URL, to: URL) throws {
        guard clonefile(from.path, to.path, 0) == 0 else { throw Problem(text: String(cString: strerror(errno))) }
    }

    private static func see(_ path: String) -> Seen? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let modified = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        switch info.st_mode & S_IFMT {
        case S_IFREG: return Seen(size: info.st_size, modified: modified, mode: Int64(info.st_mode & 0o777), link: nil)
        case S_IFLNK:
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            guard readlink(path, &buffer, Int(PATH_MAX)) > 0 else { return nil }
            return Seen(size: 0, modified: 0, mode: 0, link: String(cString: buffer))
        default: return nil
        }
    }

    /// What is in a folder at one moment.
    private struct Look {
        var files: [String: Seen] = [:]
        /// Folders inside it that are there but can't be read. Nobody knows what has become of the files in them, so they don't count as gone.
        var closed: [String] = []
        /// Folders inside it that are looked after elsewhere: projects of their own, and what tools make again. Files in them aren't lost, and aren't touched from here.
        var others: [String] = []

        func hides(_ path: String) -> Bool { closed.contains { path.hasPrefix($0 + "/") } }
        func leaves(_ path: String) -> Bool { others.contains { path.hasPrefix($0 + "/") } }
    }

    /// Every file that matters. Folders that tools make again are left out.
    /// It asks for the contents of a whole folder at a time: asking about each file by itself takes several times as long.
    private func look(_ folder: URL, _ ignored: Set<String>) throws -> Look {
        var found = Look(), wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCESSMASK)
        wanted.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        let size = 1 << 16, buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buffer.deallocate() }

        func walk(_ fd: Int32, _ path: String) throws {
            let start = path.isEmpty ? "" : path + "/"
            // Looked into afterwards, so one buffer is enough for all of them.
            var inside: [String] = []
            while true {
                let count = getattrlistbulk(fd, &wanted, buffer, size, 0)
                if count == 0 { break }
                guard count > 0 else {
                    if errno == EINTR { continue }
                    if path.isEmpty { throw Problem(text: localized("macOS doesn’t allow access")) }
                    found.closed.append(path)
                    return
                }
                var entry = UnsafeRawPointer(buffer)
                for _ in 0..<count {
                    defer { entry += Int(entry.loadUnaligned(as: UInt32.self)) }
                    var p = entry + 4
                    func next<T>(_ type: T.Type) -> T { defer { p += MemoryLayout<T>.size }; return p.loadUnaligned(as: type) }
                    let got = next(attribute_set_t.self)
                    guard got.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 else { continue }
                    let here = p
                    let name = String(cString: (here + Int(next(attrreference_t.self).attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                    if name == ".DS_Store" || Rebuildable.always.contains(name) { continue }
                    let below = start + name
                    if ignored.contains(below) || (path == ".git" && (name.hasSuffix(".lock") || name.hasPrefix("fsmonitor") || name == "FETCH_HEAD")) { continue }
                    let type = got.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 ? next(fsobj_type_t.self) : 0
                    if type == VDIR.rawValue { inside.append(name); continue }
                    if type == VREG.rawValue, got.commonattr == wanted.commonattr, got.fileattr == wanted.fileattr {
                        let modified = next(timespec.self), mode = next(UInt32.self), length = next(Int64.self)
                        found.files[below] = Seen(size: length, modified: Int64(modified.tv_sec) * 1_000_000_000 + Int64(modified.tv_nsec), mode: Int64(mode & 0o777))
                    } else if let seen = Self.see(folder.path + "/" + below) {
                        found.files[below] = seen
                    }
                }
                if found.files.count > mostFiles { throw Problem(text: localized("Too many files")) }
            }
            for name in inside {
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    if errno != ENOENT { found.closed.append(start + name) }
                    continue
                }
                defer { close(child) }
                // A project inside a project has versions of its own. A folder that only looks like one hasn't.
                if !path.isEmpty || name != ".git", faccessat(child, ".git", F_OK, 0) == 0, Git.store(of: folder.appending(path: start + name)) != nil { found.others.append(start + name); continue }
                try walk(child, start + name)
            }
        }

        let top = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard top >= 0 else {
            // Gone is something else than closed: macOS can take back the permission for a folder at any time.
            if errno == ENOENT || errno == ENOTDIR { return found }
            throw Problem(text: [EACCES, EPERM].contains(errno) ? localized("macOS doesn’t allow access") : localized("Couldn’t be saved"))
        }
        defer { close(top) }
        found.others = Array(ignored)
        try walk(top, "")
        return found
    }
}

/// Folders inside a project that git ignores and tools make again, such as "dist".
public enum IgnoredFolders {
    /// Nil if git can't tell.
    public static func of(_ folder: URL, _ git: Git) async -> Set<String>? {
        let list = await git.run(in: folder, ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"])
        return !list.ok ? nil : Set(list.parts.filter { $0.hasSuffix("/") }.map { String($0.dropLast()) }.filter { Rebuildable.ifIgnored.contains(($0 as NSString).lastPathComponent) })
    }
}
