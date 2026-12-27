import Foundation

/// Runs git without letting it write anything on its own, ask for a password, or hang.
public struct Git: Sendable {
    public struct Output: Sendable {
        public let ok: Bool
        public let data: Data
        public let error: String
        public var text: String { String(decoding: data, as: UTF8.self) }
        public var line: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        /// For lists asked for with -z.
        public var parts: [String] { data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } }
    }

    public let program: URL

    /// Nil when git isn't installed. The one in /usr/bin only opens an installer in that case, so it's never used blindly.
    public init?() {
        var places = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
        if let chosen = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") { places.append(chosen + "/usr/bin/git") }
        let found = places.filter { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        // One that somebody installed years ago may still lie around. It doesn't know some of the questions, and every project would seem unreadable.
        guard let best = found.count > 1 ? found.first(where: { Self.version(of: $0).map { $0 >= 2.36 } ?? false }) ?? found.last : found.first else { return nil }
        program = best
    }

    init(program: URL) { self.program = program }

    /// "git version 2.39.5 (Apple Git-154)" → 2.39
    static func version(of program: URL) -> Double? {
        let process = Process(), pipe = Pipe()
        process.executableURL = program
        process.arguments = ["--version"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard let answer = try? process.run(within: 5, reading: [pipe])[0] else { return nil }
        let words = String(decoding: answer, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard words.count > 2 else { return nil }
        let parts = words[2].split(separator: ".")
        // 2.9 is older than 2.36.
        guard parts.count > 1, let major = Double(parts[0]), let minor = Double(parts[1]) else { return nil }
        return major + minor / 100
    }

    /// Settings inside a project can name programs for git to run. A folder that was only downloaded
    /// mustn't get to do that just because it was looked at, so those are switched off. Git LFS is the exception.
    private final class Overrides: @unchecked Sendable {
        private var known: [String: (list: [Setting], until: TimeInterval)] = [:]
        private let lock = NSLock()
        func get(_ folder: String, _ make: () -> [Setting]?) -> [Setting]? {
            lock.lock()
            if let hit = known[folder], hit.until > Uptime.now { lock.unlock(); return hit.list }
            lock.unlock()
            guard let list = make() else { return nil }
            lock.lock(); defer { lock.unlock() }
            known[folder] = (list, Uptime.now + 120)
            return list
        }
    }

    private typealias Setting = (key: String, value: String)
    private let overrides = Overrides()

    /// Nil if git doesn't say what the project's settings are. Then it isn't asked anything else either.
    private func overrides(for folder: URL) -> [Setting]? {
        overrides.get(folder.path) {
            let answer = launch(in: folder, ["config", "--list", "--show-scope", "-z"], timeout: 10), list = answer.parts
            guard answer.ok else { return nil }
            var own: [[String]] = []
            for i in stride(from: 0, to: list.count - 1, by: 2) where list[i] == "local" || list[i] == "worktree" {
                let entry = list[i + 1].split(separator: "\n", maxSplits: 1).map(String.init)
                if !entry.isEmpty { own.append(entry) }
            }
            // Git LFS can be told to run programs of its own. Then it's no better than any other filter.
            let programs = ["lfs.extension.", "lfs.customtransfer.", "lfs.standalonetransferagent"]
            let isPlainLFS = !own.contains { entry in programs.contains { entry[0].hasPrefix($0) } }
            return own.flatMap { entry -> [Setting] in
                let key = entry[0]
                guard key.hasPrefix("filter."), let kind = key.split(separator: ".").last, ["clean", "smudge", "process"].contains(kind),
                      !(isPlainLFS && entry.count > 1 && entry[1].hasPrefix("git-lfs ") && !entry[1].contains(where: { ";|&$`<>\n".contains($0) })) else { return [] }
                return [(key, ""), (key.dropLast(kind.count) + "required", "false")]
            }
        }
    }

    /// What git said a moment ago, for whoever asks the same again. Each answer is given once more and then forgotten.
    private final class Answers: @unchecked Sendable {
        private let questions: Set<[String]>
        private var known: [[String]: Output] = [:]
        private let lock = NSLock()

        init(_ questions: Set<[String]>) { self.questions = questions }

        func take(_ folder: URL, _ question: [String]) -> Output? { lock.withLock { known.removeValue(forKey: [folder.path] + question) } }

        func keep(_ answer: Output, _ folder: URL, _ question: [String]) {
            guard answer.ok, questions.contains(question) else { return }
            lock.withLock { known[[folder.path] + question] = answer }
        }
    }

    private var answers: Answers?

    /// Only for a single look at the projects, in which these questions come twice.
    func asking(once questions: [[String]]) -> Git {
        var git = self
        git.answers = Answers(Set(questions))
        return git
    }

    /// With `output`, what git says goes into that file instead of into memory.
    public func run(in folder: URL, _ arguments: [String], timeout: TimeInterval = 20, input: Data? = nil, output: URL? = nil) async -> Output {
        await run(in: folder, arguments, timeout, input.map(Feed.data), output)
    }

    public func run(in folder: URL, _ arguments: [String], timeout: TimeInterval = 20, input file: URL) async -> Output {
        await run(in: folder, arguments, timeout, .file(file), nil)
    }

    private func run(in folder: URL, _ arguments: [String], _ timeout: TimeInterval, _ input: Feed?, _ output: URL?) async -> Output {
        if let answer = answers?.take(folder, arguments) { return answer }
        let answer = await withCheckedContinuation { c in
            Self.queue.async {
                let settings = overrides(for: folder)
                c.resume(returning: settings.map { launch(in: folder, arguments, settings: $0, timeout: timeout, input: input, output: output) } ?? Output(ok: false, data: Data(), error: "Couldn't read the settings"))
            }
        }
        answers?.keep(answer, folder, arguments)
        return answer
    }

    private enum Feed { case data(Data), file(URL) }

    private static let queue = DispatchQueue(label: "app.git", qos: .utility, attributes: .concurrent, autoreleaseFrequency: .workItem)

    private func launch(in folder: URL, _ arguments: [String], settings: [Setting] = [], timeout: TimeInterval, input: Feed? = nil, output: URL? = nil) -> Output {
        let process = Process()
        process.executableURL = program
        process.qualityOfService = .utility
        // A repository can name programs for git to run. None of these questions need them.
        process.arguments = ["-C", folder.path, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false", "-c", "protocol.ext.allow=never", "-c", "gc.auto=0"] + arguments
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        // The name of a setting can hold a "=", which "-c" would trip over.
        environment["GIT_CONFIG_COUNT"] = String(settings.count)
        for (i, setting) in settings.enumerated() { (environment["GIT_CONFIG_KEY_\(i)"], environment["GIT_CONFIG_VALUE_\(i)"]) = (setting.key, setting.value) }
        // A project without all of its history would go online for the rest, by whatever way its settings say. Before 2.45, git only listens to the second of these.
        environment["GIT_NO_LAZY_FETCH"] = "1"
        if arguments.first != "fetch" { environment["GIT_ALLOW_PROTOCOL"] = "" }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        // An app isn't given the same search path as a terminal, and git needs it to find git-lfs.
        environment["PATH"] = (["/opt/homebrew/bin", "/usr/local/bin"] + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        process.environment = environment
        let err = Pipe(), out = output == nil ? Pipe() : nil
        if let output {
            guard let file = try? FileHandle(forWritingTo: output) else { return Output(ok: false, data: Data(), error: "Couldn't write to \(output.lastPathComponent)") }
            process.standardOutput = file
        } else {
            process.standardOutput = out
        }
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        var text: Data?
        switch input {
        case nil: break
        case .data(let data): text = data
        case .file(let url):
            guard let file = try? FileHandle(forReadingFrom: url) else { return Output(ok: false, data: Data(), error: "Couldn't read \(url.lastPathComponent)") }
            process.standardInput = file
        }
        let answers: [Data]
        do { answers = try process.run(within: timeout, reading: [err] + (out.map { [$0] } ?? []), input: text) } catch { return Output(ok: false, data: Data(), error: error.localizedDescription) }
        let data = answers.dropFirst().first ?? Data(), problem = answers[0]
        return Output(ok: process.terminationReason == .exit && process.terminationStatus == 0, data: data, error: String(decoding: problem, as: UTF8.self))
    }
}

extension Git {
    /// Where a project keeps its history: in ".git", or where a small file of that name says. Nil if the folder isn't a project.
    static func store(of folder: URL) -> URL? {
        var store = folder.appending(path: ".git"), info = stat()
        guard lstat(store.path, &info) == 0 else { return nil }
        if info.st_mode & S_IFMT == S_IFREG {
            guard info.st_size < 10_000, let text = try? String(contentsOf: store, encoding: .utf8), text.hasPrefix("gitdir: ") else { return nil }
            let place = text.dropFirst(8).trimmingCharacters(in: .newlines)
            store = place.hasPrefix("/") ? URL(fileURLWithPath: place) : folder.appending(path: place)
        }
        return lstat(store.appending(path: "HEAD").path, &info) == 0 ? store.real : nil
    }

    /// The names of all remotes, and of those that are on this Mac's own disk. What was only pushed there is lost together with everything else.
    static func remotes(_ list: String, of folder: URL, home: URL) -> (all: Set<String>, near: Set<String>) {
        var all: Set<String> = [], far: Set<String> = []
        for line in list.split(separator: "\n") {
            // "origin\thttps://example.com/blog.git (fetch)"
            let words = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard words.count == 2 else { continue }
            all.insert(words[0])
            if !isNear(words[1].range(of: " (", options: .backwards).map { String(words[1][..<$0.lowerBound]) } ?? words[1], from: folder, home: home) { far.insert(words[0]) }
        }
        return (all, all.subtracting(far))
    }

    private static func isNear(_ address: String, from folder: URL, home: URL) -> Bool {
        let own: Set<String?> = ["localhost", "127.0.0.1", "[::1]", "::1"]
        var path = address
        if address.contains("://") {
            let parts = URLComponents(string: address)
            guard address.hasPrefix("file://") else { return own.contains(parts?.host ?? "") }
            path = parts?.path ?? String(address.dropFirst(7))
        } else if let colon = address.firstIndex(of: ":"), !address[..<colon].contains("/") {
            // "git@example.com:sam/blog.git"
            return own.contains(address[..<colon].split(separator: "@").last.map(String.init) ?? "")
        }
        return !BackupPlace((path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appending(path: path)).real, home: home).isSafe
    }

    /// Every commit that got away from this Mac.
    static func online(besides near: Set<String>) -> [String] { near.sorted().map { "--exclude=\($0)/*" } + ["--remotes"] }
}

/// One folder with a branch checked out: the project itself, or a copy an agent made of it.
public struct WorkCopy: Identifiable, Hashable, Sendable {
    public let folder: URL
    /// The project's own folder. The same as `folder` unless this is a copy.
    public let project: URL
    public let branch: String?
    public let head: String?
    public let isLocked: Bool
    /// Files that were changed, added or removed since the last commit.
    public let changedFiles: Int
    /// Commits that no online copy has.
    public let commitsOnlyHere: Int
    public let hasOnline: Bool
    public let lastTouched: Date?
    /// Remotes on this Mac's own disk. They don't count as online.
    let near: Set<String>

    public var id: String { folder.path }
    public var isCopy: Bool { folder.path != project.path }
    public var name: String { project.lastPathComponent }
    public var isOnlyHere: Bool { changedFiles > 0 || commitsOnlyHere > 0 }

    public init(folder: URL, project: URL, branch: String?, head: String?, isLocked: Bool, changedFiles: Int, commitsOnlyHere: Int, hasOnline: Bool, lastTouched: Date?, near: Set<String> = []) {
        self.folder = folder
        self.project = project
        self.branch = branch
        self.head = head
        self.isLocked = isLocked
        self.changedFiles = changedFiles
        self.commitsOnlyHere = commitsOnlyHere
        self.hasOnline = hasOnline
        self.lastTouched = lastTouched
        self.near = near
    }

    /// These agents keep their copies in a folder of their own. A copy anywhere else may well be where the user works.
    public var isMadeByAgent: Bool { ["claude", "codex", "cursor"].contains { folder.path.contains("/.\($0)/worktrees/") } }

    /// Safe to put away: everything in it is saved online, and nobody has touched it for a while.
    public func isFinished(at now: Date, quietFor quiet: TimeInterval, foldersInUse: [String]) -> Bool {
        guard isCopy, !isLocked, hasOnline, !isOnlyHere, head != nil, let lastTouched, now.timeIntervalSince(lastTouched) >= quiet else { return false }
        return !foldersInUse.contains { $0 == folder.path || $0.hasPrefix(folder.path + "/") || isAround($0) }
    }

    /// The same folder can be spelled in more than one way, so what it is counts, and not only its name.
    private func isAround(_ path: String) -> Bool {
        var own = stat(), other = stat(), step = path as NSString
        guard stat(folder.path, &own) == 0 else { return false }
        while step.length > 1 {
            if stat(step as String, &other) == 0, other.st_ino == own.st_ino, other.st_dev == own.st_dev { return true }
            step = step.deletingLastPathComponent as NSString
        }
        return false
    }
}

public struct Projects: Sendable {
    let git: Git
    let home: URL

    public init(git: Git, home: URL) {
        self.git = git
        self.home = home
    }

    static let roots = ["Documents", "Developer", "Desktop", "Projects", "projects", "Code", "code", "src", "dev", "repos", "workspace", "work", "git", "GitHub", "Sites"]

    /// The project or the copy of one that a folder belongs to. Only in the home folder: a clone doesn't work on another disk.
    public static func project(around folder: URL, home: URL) -> URL? {
        var folder = folder.real
        while folder.path.hasPrefix(home.path + "/") {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) { return folder }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    /// Finds projects in the usual places, plus `hints`: folders agents have worked in. Without `everywhere`, only those.
    public func find(hints: [URL] = [], everywhere: Bool = true, within limit: TimeInterval = 8) -> [URL] {
        let deadline = Uptime.now + limit
        var found: [String: URL] = [:]
        func walk(_ folder: URL, depth: Int) {
            guard depth >= 0, Uptime.now < deadline, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
            if names.contains(".git") { found[folder.path] = folder }
            for name in names where !name.hasPrefix(".") && !Rebuildable.always.contains(name) && !Rebuildable.ifIgnored.contains(name) {
                let next = folder.appending(path: name)
                if isRealFolder(next.path) { walk(next, depth: depth - 1) }
            }
        }
        for folder in hints.compactMap({ Self.project(around: $0, home: home) }) { found[folder.path] = folder }
        // "Projects" and "projects" are the same folder on most Macs.
        if everywhere { for root in Set(Self.roots.map { home.appending(path: $0) }.filter { isRealFolder($0.path) }.map(\.real)).sorted(by: { $0.path < $1.path }) { walk(root, depth: 4) } }
        return found.values.sorted { $0.path < $1.path }
    }

    private func isRealFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Looks at every project and at every copy git knows of. Each folder appears once.
    public func inspect(_ folders: [URL]) async -> (copies: [WorkCopy], unread: [URL]) {
        let lists = await mapLimited(folders, limit: 4) { folder -> (URL, [Listed]) in
            var list = Self.parse(await git.run(in: folder, ["worktree", "list", "--porcelain", "-z"]).data)
            // For a project inside another one, git names the hidden place of its history instead of its folder.
            if let store = Git.store(of: folder)?.path, list.first?.folder.path == store {
                list = list.map { l in var l = l; if l.folder.path == store { l.folder = folder }; if l.project.path == store { l.project = folder }; return l }
            }
            return (folder, list)
        }
        var once: [String: Listed] = [:]
        for listed in lists.flatMap(\.1) where !listed.isBare { once[listed.folder.path] = listed }
        let looked = await mapLimited(once.values.sorted { $0.folder.path < $1.folder.path }, limit: 4) { ($0.folder, await inspect($0)) }
        // A folder that's there but gave no answer has to be mentioned. One that's gone is not a mystery: if it was a loss, a rescue says so.
        let failed = lists.filter(\.1.isEmpty).map(\.0) + looked.filter { $0.1 == nil }.map(\.0)
        return (looked.compactMap(\.1), failed.filter { FileManager.default.fileExists(atPath: $0.path) })
    }

    struct Listed: Sendable {
        var folder: URL, project: URL
        /// The way git writes the folder.
        var spelling = ""
        var head: String? = nil, branch: String? = nil, isLocked = false, isBare = false
    }

    static func parse(_ data: Data) -> [Listed] {
        var result: [Listed] = []
        for part in String(decoding: data, as: UTF8.self).components(separatedBy: "\0") {
            let words = part.split(separator: " ", maxSplits: 1).map(String.init)
            guard let key = words.first else { continue }
            let value = words.count > 1 ? words[1] : ""
            if key == "worktree" {
                let folder = URL(fileURLWithPath: value).real
                result.append(Listed(folder: folder, project: result.first?.project ?? folder, spelling: value))
            } else if !result.isEmpty {
                let i = result.count - 1
                switch key {
                case "HEAD": result[i].head = value.allSatisfy { $0 == "0" } ? nil : value
                case "branch": result[i].branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst(11)) : value
                case "locked": result[i].isLocked = true
                case "bare": result[i].isBare = true
                default: break
                }
            }
        }
        return result
    }

    /// Nil if the folder is gone, or git couldn't give a complete answer. A guess here could lose work.
    func inspect(_ listed: Listed) async -> WorkCopy? {
        guard FileManager.default.fileExists(atPath: listed.folder.path) else { return nil }
        let status = await git.run(in: listed.folder, Changes.question)
        guard status.ok else { return nil }
        let changed = status.parts.filter { $0.count > 3 }.map { String($0.dropFirst(3)) }
        let list = await git.run(in: listed.folder, ["remote", "-v"])
        guard list.ok else { return nil }
        let remotes = Git.remotes(list.text, of: listed.folder, home: home)
        var commits = 0
        if listed.head != nil {
            let count = await git.run(in: listed.folder, ["rev-list", "--count", "HEAD", "--not"] + Git.online(besides: remotes.near))
            guard count.ok, let n = Int(count.line) else { return nil }
            commits = n
        }
        return WorkCopy(folder: listed.folder, project: listed.project, branch: listed.branch, head: listed.head, isLocked: listed.isLocked,
                        changedFiles: changed.count, commitsOnlyHere: commits, hasOnline: remotes.all != remotes.near,
                        lastTouched: await lastTouched(listed.folder, changed), near: remotes.near)
    }

    /// The newest of: the last time git did something here, and the changed files.
    private func lastTouched(_ folder: URL, _ changed: [String]) async -> Date? {
        let gitFolder = if let store = Git.store(of: folder) { store.path } else { await git.run(in: folder, ["rev-parse", "--absolute-git-dir"]).line }
        let paths = ["HEAD", "logs/HEAD", "index", "reftable/tables.list"].map { gitFolder + "/" + $0 } + changed.prefix(2000).map { folder.appending(path: $0).path }
        return paths.compactMap { path -> Date? in
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        }.max()
    }
}

/// Folders that tools make again by themselves.
public enum Rebuildable {
    public static let always: Set<String> = ["node_modules", ".next", ".nuxt", ".turbo", ".svelte-kit", ".parcel-cache", ".angular", ".expo", ".gradle", ".venv", "venv",
                                             "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".build", "DerivedData", "Pods", ".dart_tool", ".swiftpm", ".vite"]
    /// Only when git ignores them: some projects keep real work in folders with these names.
    public static let ifIgnored: Set<String> = ["build", "dist", "out", "target", "coverage", ".cache", "tmp", ".wrangler"]

    /// Only git knows whether a folder with such a name is ignored.
    static func mayBeIgnored(_ path: String) -> Bool { path.split(separator: "/").dropLast().contains { ifIgnored.contains(String($0)) } }
}
