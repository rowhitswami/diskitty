import Darwin
import Foundation

/// Puts finished copies of projects away, and brings them back if they turn out to be needed.
///
/// Git removes the folder itself and refuses if anything in it isn't saved. The branch stays in the project.
/// Files git ignores, such as .env, would be lost that way, so those are kept here first. Only what tools are certain to make again goes for good.
public struct CopyKeeper: Sendable {
    public struct Record: Codable, Identifiable, Hashable, Sendable {
        public let id: UUID
        public let project: String
        public let folder: String
        public let branch: String?
        public let head: String
        public let kept: [String]
        public let bytes: Int64
        public let date: Date
        public var isDone: Bool
    }

    let git: Git
    let home: URL
    let store: URL
    /// How long a copy has to be left alone before it counts as finished.
    public static let quiet: TimeInterval = 86400
    public static let keepFor: TimeInterval = 30 * 86400

    public init(git: Git, home: URL, store: URL) {
        self.git = git
        self.home = home
        self.store = store
    }

    public func putAway(_ copy: WorkCopy, bytes: Int64, foldersInUse: [String]? = nil, now: Date = .now) async -> Outcome {
        let inUse = foldersInUse ?? ProcessTable.current().all.values.compactMap(\.folder)
        // Everything is checked again, because an agent may have gone back to work in it since the list was made.
        let listed = Projects.parse(await git.run(in: copy.project, ["worktree", "list", "--porcelain", "-z"]).data).first { $0.folder == copy.folder }
        guard let listed, let fresh = await Projects(git: git, home: home).inspect(listed) else { return .skipped(localized("Git doesn’t know this copy any more")) }
        guard copy.folder.path.hasPrefix(home.path + "/"), !Self.isLink(copy.folder) else { return .skipped(localized("It’s outside your home folder")) }
        guard fresh.isFinished(at: now, quietFor: Self.quiet, foldersInUse: inUse), let head = fresh.head else { return .skipped(localized("Used since the last check")) }

        guard let kept = await kept(of: copy), let unusual = await Changes.unusual(in: copy.folder, git) else { return .skipped(localized("Git couldn’t list its files")) }
        if let first = unusual.overlooked.first { return .skipped(localized("Git was told not to look at \(first)")) }
        // Git would stop there, with half of the copy gone.
        if let first = Locks.first(in: copy.folder) { return .skipped(localized("\(first) is locked")) }
        var record = Record(id: UUID(), project: copy.project.path, folder: copy.folder.path, branch: fresh.branch, head: head, kept: kept, bytes: bytes, date: now, isDone: false)
        let place = store.appending(path: record.id.uuidString)
        do {
            for path in kept { try Self.clone(copy.folder.appending(path: path), to: place.appending(path: "files").appending(path: path)) }
            // Without a branch, only this hidden mark stops git from cleaning the commit up one day.
            if fresh.branch == nil {
                guard await git.run(in: copy.project, ["update-ref", "refs/put-away/\(record.id.uuidString)", head]).ok else { throw CocoaError(.fileWriteUnknown) }
            }
            try save(record)
        } catch {
            Locks.discard(place)
            return .skipped(localized("Couldn’t keep a copy of its settings files"))
        }
        let removal = await git.run(in: copy.project, ["worktree", "remove", listed.spelling], timeout: 600)
        guard removal.ok || !FileManager.default.fileExists(atPath: copy.folder.path) else {
            // Git may have stopped halfway. Only if the copy is still there as a whole, nothing has to be kept of it.
            let isWhole = Projects.parse(await git.run(in: copy.project, ["worktree", "list", "--porcelain", "-z"]).data).contains { $0.folder == copy.folder }
            if isWhole, kept.allSatisfy({ FileManager.default.fileExists(atPath: copy.folder.appending(path: $0).path) }) { await forget(record) }
            return .failed(localized("Git kept it: \(removal.error.split(separator: "\n").first.map(String.init) ?? localized("no reason given"))"))
        }
        record.isDone = true
        try? save(record)
        return .done
    }

    /// Files git ignores, except what tools are certain to make again. Nil if git can't tell.
    private func kept(of copy: WorkCopy) async -> [String]? {
        let ignored = await git.run(in: copy.folder, ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"])
        return !ignored.ok ? nil : ignored.parts.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.filter { !Rebuildable.isCertain($0, in: copy.folder) }
    }

    /// The disk space that putting a copy away gives back. What's kept of it still needs its own.
    public func frees(_ copy: WorkCopy) async -> Int64 {
        guard let kept = await kept(of: copy) else { return 0 }
        return await withCheckedContinuation { c in
            DispatchQueue.global(qos: .utility).async {
                let all = TrueSize.of(copy.folder, within: 60) ?? 0
                c.resume(returning: max(all - kept.reduce(0) { $0 + (Self.size(copy.folder.appending(path: $1)) ?? 0) }, 0))
            }
        }
    }

    /// Everything put away in the last 30 days, newest first.
    public func records() -> [Record] {
        ((try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { try? JSONDecoder().decode(Record.self, from: Data(contentsOf: $0.appending(path: "record.json"))) }
            .sorted { $0.date > $1.date }
    }

    public func bringBack(_ record: Record) async -> Outcome {
        let folder = URL(fileURLWithPath: record.folder), project = URL(fileURLWithPath: record.project)
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !names.isEmpty { return .skipped(localized("There’s something in its place")) }
        var added = false
        if let branch = record.branch { added = await git.run(in: project, ["worktree", "add", folder.path, branch], timeout: 600).ok }
        // The branch may be open somewhere else by now. The files are the same without it.
        if !added { added = await git.run(in: project, ["worktree", "add", "--detach", folder.path, record.head], timeout: 600).ok }
        guard added else { return .failed(localized("Git couldn’t bring it back")) }
        for path in record.kept {
            do { try Self.merge(store.appending(path: record.id.uuidString).appending(path: "files").appending(path: path), into: folder.appending(path: path)) }
            catch { return .failed(localized("\(path) couldn’t be brought back")) }
        }
        await forget(record)
        return .done
    }

    public func forgetOld(now: Date = .now) async {
        for record in records() where now.timeIntervalSince(record.date) > Self.keepFor { await forget(record) }
    }

    private func forget(_ record: Record) async {
        if record.branch == nil { _ = await git.run(in: URL(fileURLWithPath: record.project), ["update-ref", "-d", "refs/put-away/\(record.id.uuidString)"]) }
        Locks.discard(store.appending(path: record.id.uuidString))
    }

    private func save(_ record: Record) throws {
        let place = store.appending(path: record.id.uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: place.appending(path: "record.json"), options: .atomic)
    }

    static func isLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    private static func size(_ url: URL) -> Int64? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT == S_IFDIR ? TrueSize.of(url, within: 60) : Int64(info.st_blocks) * 512
    }

    /// Adds what was kept to what's there by now. Where both have a file and they differ, the kept one goes beside it.
    private static func merge(_ kept: URL, into place: URL) throws {
        func kind(_ url: URL) -> mode_t? {
            var info = stat()
            return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : nil
        }
        guard let there = kind(place) else { return try clone(kept, to: place) }
        if there == S_IFDIR, kind(kept) == S_IFDIR {
            for name in try FileManager.default.contentsOfDirectory(atPath: kept.path) { try merge(kept.appending(path: name), into: place.appending(path: name)) }
        } else if !FileManager.default.contentsEqual(atPath: kept.path, andPath: place.path) {
            var beside = URL(fileURLWithPath: place.path + ".kept"), n = 2
            while kind(beside) != nil { beside = URL(fileURLWithPath: place.path + ".kept\(n)"); n += 1 }
            try clone(kept, to: beside)
        }
    }

    /// An instant copy that takes no extra space until one of the two changes.
    static func clone(_ from: URL, to: URL) throws {
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        if clonefile(from.path, to.path, UInt32(CLONE_NOFOLLOW)) != 0 { try FileManager.default.copyItem(at: from, to: to) }
    }
}

extension Rebuildable {
    /// For paths git already ignores. "tmp" and ".cache" are left out, because people put their own things there.
    static func contains(_ path: String) -> Bool { path.split(separator: "/").contains { contains(name: String($0)) } }

    static func contains(name: String) -> Bool { inside.contains(name) || name.hasSuffix(".tsbuildinfo") || name.hasSuffix(".log") }

    private static let inside = always.union(["build", "dist", "out", "target", "coverage", ".DS_Store"])

    /// Whether a tool is certain to make this again: nobody keeps anything of their own in a folder with this name, or there's proof beside or inside it.
    /// A name like "out" alone proves nothing. Somebody's film may be in there.
    static func isCertain(_ path: String, in folder: URL) -> Bool {
        let steps = path.split(separator: "/").map(String.init)
        return steps.indices.contains { i in
            if always.contains(steps[i]) || steps[i] == ".DS_Store" { return true }
            let place = folder.path + "/" + steps[...i].joined(separator: "/"), above = (place as NSString).deletingLastPathComponent
            func isThere(_ names: [String], _ folder: String) -> Bool { names.contains { access(folder + "/" + $0, F_OK) == 0 } }
            // Cargo and others leave this mark on purpose: https://bford.info/cachedir/
            return isThere(["CACHEDIR.TAG", "CMakeCache.txt", "ModuleCache.noindex"], place) || (makers[steps[i]].map { isThere($0, above) } ?? false)
        }
    }

    /// Project files of tools that put everything they make into one folder beside them.
    private static let makers = ["target": ["Cargo.toml", "pom.xml", "build.sbt"], "build": ["build.gradle", "build.gradle.kts", "pubspec.yaml"]]
}
