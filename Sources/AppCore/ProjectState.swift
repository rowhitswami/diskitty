import CryptoKit
import Foundation

/// A project with all its branches and agent copies, and whether the work in it would survive losing this Mac.
public struct ProjectState: Identifiable, Hashable, Sendable {
    public let folder: URL
    public let name: String
    /// Its own folder first, then the copies agents made of it.
    public let copies: [WorkCopy]
    /// Commits on any branch that no online copy has.
    public let commitsOnlyHere: Int
    public let stashes: Int
    /// Changes whenever something in the project that a backup holds changes.
    public let fingerprint: String
    public let lastBackup: Date?
    /// The last backup holds everything as it is now.
    public let isCovered: Bool
    /// Projects inside this one, such as submodules. Each is a project of its own, with its own versions and backups.
    let inside: [URL]

    public var id: String { folder.path }
    public var changedFiles: Int { copies.reduce(0) { $0 + $1.changedFiles } }
    public var hasOnline: Bool { copies.contains(where: \.hasOnline) }
    public var isOnlyHere: Bool { changedFiles > 0 || commitsOnlyHere > 0 || stashes > 0 }
    public var needsBackup: Bool { isOnlyHere && !isCovered }

    public init(folder: URL, name: String, copies: [WorkCopy], commitsOnlyHere: Int, stashes: Int = 0, fingerprint: String = "", lastBackup: Date? = nil, isCovered: Bool = false, inside: [URL] = []) {
        self.folder = folder
        self.name = name
        self.copies = copies
        self.commitsOnlyHere = commitsOnlyHere
        self.stashes = stashes
        self.fingerprint = fingerprint
        self.lastBackup = lastBackup
        self.isCovered = isCovered
        self.inside = inside
    }

    public func backedUp(_ date: Date?, isCovered: Bool) -> ProjectState {
        ProjectState(folder: folder, name: name, copies: copies, commitsOnlyHere: commitsOnlyHere, stashes: stashes, fingerprint: fingerprint, lastBackup: date, isCovered: isCovered, inside: inside)
    }
}

extension Projects {
    /// Puts every branch and copy of a project together.
    public func group(_ copies: [WorkCopy]) async -> [ProjectState] {
        let groups = Dictionary(grouping: copies, by: \.project).sorted { $0.key.path < $1.key.path }
        return await mapLimited(groups, limit: 4) { folder, members in await state(folder, members.sorted { !$0.isCopy && $1.isCopy }) }.compactMap { $0 }
    }

    /// Nil if git couldn't give a complete answer. "Nothing is only here" would be a guess then.
    func state(_ folder: URL, _ copies: [WorkCopy]) async -> ProjectState? {
        let place = FileManager.default.fileExists(atPath: folder.path) ? folder : copies.first?.folder ?? folder
        let commits = await git.run(in: place, ["rev-list", "--count", "--branches", "--not"] + Git.online(besides: copies.first?.near ?? []))
        let stashes = await git.run(in: place, ["stash", "list", "--format=%H"])
        let refs = await git.run(in: place, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/tags", "refs/stash"])
        guard commits.ok, let count = Int(commits.line), stashes.ok, refs.ok else { return nil }
        var hash = SHA256(), inside: [URL] = []
        hash.update(data: refs.data)
        // A branch deleted online leaves its commits only here, and a backup from before may have counted on it.
        hash.update(data: Data("\(count)\n".utf8))
        for copy in copies {
            guard let changes = await Changes(of: copy.folder, git) else { return nil }
            hash.update(data: Data("\(copy.folder.path) \(copy.head ?? "")\n".utf8))
            for file in changes.files { hash.update(data: Data("\(file.path) \(file.size) \(file.modified)\n".utf8)) }
            inside += changes.projects.map { copy.folder.appending(path: $0).real }
        }
        // A copy without a branch has commits that counting branches would miss.
        let loose = copies.filter { $0.branch == nil }.map(\.commitsOnlyHere).max() ?? 0
        return ProjectState(folder: folder, name: AgentScan.projectName(folder, home: home), copies: copies, commitsOnlyHere: count + loose,
                            stashes: stashes.text.split(separator: "\n").count, fingerprint: hash.finalize().map { String(format: "%02x", $0) }.joined(), inside: inside)
    }
}

/// The files in a working folder that git alone couldn't bring back.
struct Changes: Sendable {
    struct File: Sendable { let path: String, size: Int64, modified: Int }

    /// Changed, new, and private ones such as .env that git ignores.
    private(set) var files: [File] = []
    private(set) var deleted: [String] = []
    /// Too large, or too many. Named, so nobody thinks they're safe.
    private(set) var leftOut: [String] = []
    /// Folders in it that are projects of their own. They're looked at by themselves.
    private(set) var projects: Set<String> = []

    static let largestChanged: Int64 = 500_000_000
    static let largestPrivate: Int64 = 20_000_000

    /// Projects inside the project are asked by themselves. Looking into them from here would follow their settings.
    static let question = ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--no-renames", "--ignore-submodules=dirty"]
    /// Files and whole folders that git was told to ignore.
    static let ignored = ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z"]

    /// What's unusual in git's own list. `overlooked` are files it was told not to look at, with "skip-worktree" or "assume-unchanged": changes in them show up nowhere else.
    /// `projects` are folders it takes for projects of their own.
    static func unusual(in folder: URL, _ git: Git) async -> (overlooked: [String], projects: [String])? {
        let list = await git.run(in: folder, ["ls-files", "-v", "--stage", "-z"])
        guard list.ok else { return nil }
        var overlooked: [String] = [], projects: [String] = []
        list.data.withUnsafeBytes { all in
            guard let start = all.baseAddress else { return }
            var i = 0
            while i < all.count, let end = memchr(start + i, 0, all.count - i) {
                let next = start.distance(to: end) + 1
                defer { i = next }
                // "H 100644 <number> 0\t<name>" is an ordinary file, and nearly all of them are. "M" is one with a conflict, which git does speak of. A mode of 160000 is a project. Only of what's unusual a text is made.
                let isOrdinary = all[i] == UInt8(ascii: "H") || all[i] == UInt8(ascii: "M")
                guard next - i > 9, !isOrdinary || all[i + 3] == UInt8(ascii: "6"), let tab = memchr(start + i, Int32(UInt8(ascii: "\t")), next - i) else { continue }
                let name = String(decoding: all[(start.distance(to: tab) + 1)..<next - 1], as: UTF8.self)
                if all[i + 3] == UInt8(ascii: "6") { projects.append(name) } else { overlooked.append(name) }
            }
        }
        // Of a project that was only fetched in part, very many aren't there at all.
        return (overlooked.prefix(20_000).filter { (Self.info(folder, $0) ?? nil) != nil }, projects)
    }

    /// Nil if git couldn't list them.
    init?(of folder: URL, _ git: Git) async {
        let status = await git.run(in: folder, Self.question), ignored = await git.run(in: folder, Self.ignored)
        guard status.ok, ignored.ok, let unusual = await Self.unusual(in: folder, git) else { return nil }
        func isProject(_ path: String) -> Bool { Git.store(of: folder.appending(path: path)) != nil }
        projects = Set(unusual.projects.filter(isProject))
        for path in status.parts.filter({ $0.count > 3 }).map({ String($0.dropFirst(3)) }) + unusual.overlooked {
            guard let info = Self.info(folder, path) else { deleted.append(path); continue }
            // A folder here is a project of its own.
            guard let info = info else {
                let path = path.hasSuffix("/") ? String(path.dropLast()) : path
                if isProject(path) { projects.insert(path) }
                continue
            }
            if info.size > Self.largestChanged { leftOut.append(path) } else { files.append(File(path: path, size: info.size, modified: info.modified)) }
        }
        for entry in ignored.parts {
            let path = entry.hasSuffix("/") ? String(entry.dropLast()) : entry
            let names = Set(path.split(separator: "/").map(String.init))
            guard names.isDisjoint(with: Rebuildable.always), names.isDisjoint(with: Rebuildable.ifIgnored), !Rebuildable.contains(path) else { continue }
            if let info = Self.info(folder, path), let info {
                if info.size > Self.largestPrivate { leftOut.append(path) } else { files.append(File(path: path, size: info.size, modified: info.modified)) }
            } else if isProject(path) {
                projects.insert(path)
            } else if entry.hasSuffix("/") {
                addFolder(folder, path)
            }
        }
    }

    private mutating func addFolder(_ root: URL, _ path: String) {
        var found: [File] = [], total: Int64 = 0, others: [String] = []
        /// False once there's too much in it.
        func walk(_ path: String) -> Bool {
            guard let handle = opendir(root.path + "/" + path) else { return true }
            defer { closedir(handle) }
            while let entry = readdir(handle) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
                // Whole folders are passed over by name, so what's in them is never read.
                if name == "." || name == ".." || name == ".git" || Rebuildable.contains(name: name) { continue }
                let next = path + "/" + name
                if entry.pointee.d_type == DT_DIR {
                    if Git.store(of: root.appending(path: next)) != nil { others.append(next) } else if !walk(next) { return false }
                } else if let info = Self.info(root, next), let info {
                    found.append(File(path: next, size: info.size, modified: info.modified))
                    total += info.size
                    if found.count > 2000 || total > 200_000_000 { return false }
                }
            }
            return true
        }
        if walk(path) { files += found.sorted { $0.path < $1.path } } else { leftOut.append(path) }
        projects.formUnion(others)
    }

    /// Nil if it isn't there. An inner nil means it's a folder, or nothing a backup can hold.
    private static func info(_ folder: URL, _ path: String) -> (size: Int64, modified: Int)?? {
        var info = stat()
        guard lstat(folder.path + "/" + path, &info) == 0 else { return nil }
        guard [S_IFREG, S_IFLNK].contains(info.st_mode & S_IFMT) else { return .some(nil) }
        return (Int64(info.st_size), info.st_mtimespec.tv_sec * 1_000_000 + info.st_mtimespec.tv_nsec / 1000)
    }
}
