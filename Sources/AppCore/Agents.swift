import Darwin
import Foundation

/// One coding agent the user has open: a chat in an editor, or a session in a terminal.
public struct AgentSession: Identifiable, Hashable, Sendable {
    public enum State: Int, Hashable, Sendable {
        /// It asked something and can't go on without an answer.
        case asking
        case working
        /// Finished its last job.
        case idle
        /// Hardly uses the processor and doesn't say why. It may be done, or waiting for its model.
        case quiet
    }

    public let id: String
    public let agent: String
    public let folder: URL
    public let name: String
    /// What the agent calls the job it's on.
    public let task: String?
    public let state: State
    /// When it got into this state.
    public let since: Date?
    public let pid: pid_t
    /// What it runs, the largest first. The agent itself is one of them.
    public let programs: [Program]
    public let memory: Int64
    /// In cores.
    public let load: Double
    /// What it asked, while it's waiting for the answer.
    public let question: String?
    public let place: AgentPlace
    /// The app its window is in.
    public var app: String? { place.app }
    /// It can be closed now and picked up again later.
    public let canClose: Bool
    /// What the programs it starts are marked with. Empty if nobody can say which are its own.
    let marks: Set<String>

    public init(id: String, agent: String, folder: URL, name: String, task: String? = nil, state: State, since: Date?, question: String? = nil, pid: pid_t, programs: [Program] = [], memory: Int64? = nil, load: Double = 0,
                place: AgentPlace = AgentPlace(), canClose: Bool = false, marks: Set<String> = []) {
        self.id = id
        self.agent = agent
        self.folder = folder
        self.name = name
        self.task = task
        self.state = state
        self.since = since
        self.pid = pid
        self.programs = programs
        self.memory = memory ?? programs.reduce(0) { $0 + $1.memory }
        self.load = load
        self.question = state == .asking ? question : nil
        self.place = place
        self.canClose = canClose
        self.marks = marks
    }
}

/// Something that's running, with everything it started: a dev server, a test runner, a database.
public struct Program: Identifiable, Hashable, Sendable {
    /// The first one started the others.
    public let processes: [Proc]
    public let name: String
    public let project: String?
    public let ports: [Int]
    /// It keeps nothing in memory worth saving, so stopping it is safe.
    public let canStop: Bool
    /// More than a server that waits for visitors, so it may be at something that takes hours, even if it looks idle. Only the user stops it, and by name.
    public let mayBeAtAJob: Bool
    /// The same, and it was clearly started to go on when everything around it is closed. That's no reason to bother anyone.
    public let isOnPurpose: Bool
    /// For how long nobody has been seen using it, in time the Mac was awake.
    public let unused: TimeInterval

    public var id: String { processes[0].id }
    public var memory: Int64 { processes.reduce(0) { $0 + $1.memory } }
    /// In cores.
    public var load: Double { processes.reduce(0) { $0 + $1.load } }
    public var isBusy: Bool { processes.contains(where: \.isBusy) }
    public var since: Date { processes[0].started }
    /// What to type to start it again.
    public var command: String { processes[0].arguments.joined(separator: " ") }

    public init(processes: [Proc], name: String, project: String?, ports: [Int], canStop: Bool = true, mayBeAtAJob: Bool = false, isOnPurpose: Bool = false, unused: TimeInterval = 0) {
        self.processes = processes
        self.name = name
        self.project = project
        self.ports = ports
        self.canStop = canStop
        self.mayBeAtAJob = mayBeAtAJob
        self.isOnPurpose = isOnPurpose
        self.unused = unused
    }
}

/// How many more agents this Mac can run before everything slows down.
public struct Room: Equatable, Sendable {
    public enum Limit: Sendable { case memory, processor }
    public let more: Int
    public let limit: Limit

    public init(more: Int, limit: Limit) {
        self.more = more
        self.limit = limit
    }

    public init(memory: MemorySnapshot, sessions: [AgentSession], load: Double, cores: Int) {
        let sizes = sessions.filter { $0.state == .working }.map(\.memory).sorted()
        // Measured from the agents at work now, but never less than a small one needs to build something.
        let each = max(sizes.isEmpty ? 0 : sizes[sizes.count / 2], 3 << 29)
        let byMemory = memory.pressure == .normal ? Self.fits(each, total: memory.total, used: memory.used) : 0
        let byProcessor = Int(max(Double(cores) * 1.25 - load, 0) / 1.5)
        more = min(byMemory, byProcessor, 6)
        limit = byMemory <= byProcessor ? .memory : .processor
    }

    /// Leaves a little free, since macOS starts to swap before memory is full. The guide on the website uses the same rule.
    static func fits(_ each: Int64, total: Int64, used: Int64) -> Int { Int(max(total / 100 * 95 - used, 0) / each) }

    public static func processorLoad() -> Double {
        var loads = [0.0, 0.0, 0.0]
        return getloadavg(&loads, 3) > 0 ? loads[0] : 0
    }
}

public struct AgentScan: Sendable {
    public let sessions: [AgentSession]
    /// Programs agents started and left running after they were gone.
    public let leftovers: [Program]
    /// Anything else that answers on a port, such as a dev server from the user's own terminal.
    public let servers: [Program]
    /// Folders some program is working in right now.
    public let foldersInUse: [String]
    /// Everything that belongs to an agent or was left by one, so it isn't counted for an app as well.
    public let members: Set<pid_t>

    public init(sessions: [AgentSession], leftovers: [Program], servers: [Program] = [], foldersInUse: [String]) {
        self.sessions = sessions
        self.leftovers = leftovers
        self.servers = servers
        self.foldersInUse = foldersInUse
        members = Set((sessions.flatMap(\.programs) + leftovers).flatMap(\.processes).map(\.pid))
    }

    /// `before` is an earlier look, needed to see how busy each agent is. `owner` names the app macOS holds responsible for a program.
    public init(home: URL, table: ProcessTable, before: ProcessTable? = nil, ports: @escaping (pid_t) -> [Port] = Port.of, owner: @escaping (pid_t) -> String? = AppUsage.owner,
                files: @escaping (pid_t) -> [String] = Proc.files, goesOn: @escaping (pid_t) -> Bool = Proc.goesOn, reachesOut: @escaping (pid_t) -> Bool = Port.reachesOut, records: AgentRecords = AgentRecords(), now: Date = .now) {
        let look = Look(home: home, table: table, before: before, ports: ports, owner: owner, files: files, goesOn: goesOn, reachesOut: reachesOut, records: records)
        let claude = look.claudeSessions(), known = Set(claude.map(\.pid))
        let sessions = (claude + look.otherSessions(besides: known)).sorted { ($0.state.rawValue, $1.since ?? now) < ($1.state.rawValue, $0.since ?? now) }
        // As long as one runs that nobody knows more about, what others of its kind left could be its own.
        let unknown = Set(sessions.filter(\.marks.isEmpty).map(\.agent)).union(look.runsClaudeFromAScript(besides: known) ? ["Claude Code"] : [])
        let leftovers = look.leftovers(live: Set(sessions.flatMap(\.marks)), unknown: unknown, agents: Set(sessions.map(\.pid)), now)
        let taken = Set((sessions.flatMap(\.programs) + leftovers).flatMap(\.processes).map(\.pid))
        self.init(sessions: sessions, leftovers: leftovers, servers: look.servers(besides: taken), foldersInUse: Array(Set(table.all.values.compactMap(\.folder))))
    }
}

/// Makes sense of one look at everything that runs.
private struct Look {
    let home: URL
    let table: ProcessTable
    let before: ProcessTable?
    let ports: (pid_t) -> [Port]
    let owner: (pid_t) -> String?
    let files: (pid_t) -> [String]
    let goesOn: (pid_t) -> Bool
    let reachesOut: (pid_t) -> Bool
    let records: AgentRecords

    // MARK: Sessions

    func claudeSessions() -> [AgentSession] {
        let place = home.appending(path: Catalog.chatSessionsPath)
        let sessions = ((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).compactMap { file -> AgentSession? in
            guard file.hasSuffix(".json"), let data = try? Data(contentsOf: place.appending(path: file)),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (record["pid"] as? NSNumber)?.int32Value, let id = record["sessionId"] as? String, Chats.isChatID(id),
                  let program = table.all[pid], (program.path + " " + program.arguments.prefix(2).joined(separator: " ")).lowercased().contains("claude")
            else { return nil }
            let end = chat(id).flatMap { records.claude.look($0)?.state }
            let folder = URL(fileURLWithPath: end?.folder ?? record["cwd"] as? String ?? home.path)
            let state: AgentSession.State, since: Date?
            switch record["status"] as? String {
            case _ where end?.question != nil: (state, since) = (.asking, end?.question?.date)
            case "waiting": (state, since) = (.asking, Self.date(record["statusUpdatedAt"]))
            case "busy": (state, since) = (.working, Self.date(record["promptedAt"]) ?? Self.date(record["statusUpdatedAt"]))
            case "idle": (state, since) = (.idle, Self.date(record["statusUpdatedAt"]) ?? end?.last)
            // Older ones don't say. Only one that says it has finished may be closed.
            default: (state, since) = (table.tree(pid).contains(where: \.isBusy) ? .working : .quiet, nil)
            }
            return session(id: id, marks: [id], agent: "Claude Code", folder: folder, task: record["name"] as? String, state: state, since: since, question: end?.question?.text ?? localized("It needs your OK to go on."), isChat: record["entrypoint"] as? String == "claude-vscode", program)
        }
        let live = Set(sessions.map(\.id))
        records.chats = records.chats.filter { live.contains($0.key) }
        records.claude.forget(besides: Set(records.chats.values))
        return sessions
    }

    /// Chats are sorted into folders by project. Where one is only has to be found once.
    private func chat(_ id: String) -> String? {
        if let known = records.chats[id], access(known, F_OK) == 0 { return known }
        let chats = home.appending(path: Catalog.chatsPath).path
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: chats)) ?? []).lazy.map { chats + "/" + $0 + "/" + id + ".jsonl" }.first { access($0, F_OK) == 0 }
        records.chats[id] = found
        return found
    }

    /// Codex keeps the names of all its chats in one list.
    private func codexName(_ chat: String) -> String? {
        let list = home.appending(path: ".codex/session_index.jsonl").path
        var info = stat()
        guard stat(list, &info) == 0, info.st_size < 5_000_000 else { return nil }
        if records.names.modified != info.st_mtimespec.tv_sec {
            var all: [String: String] = [:]
            for line in (FileManager.default.contents(atPath: list) ?? Data()).split(separator: UInt8(ascii: "\n")) {
                if let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = entry["id"] as? String { all[id] = entry["thread_name"] as? String }
            }
            records.names = (info.st_mtimespec.tv_sec, all)
        }
        return records.names.all[CodexChat.id(chat)]
    }

    private static let otherAgents = ["codex": "Codex", "gemini": "Gemini", "opencode": "OpenCode", "aider": "Aider", "cursor-agent": "Cursor", "amp": "Amp", "goose": "Goose", "agy": "Antigravity"]

    /// Codex writes down what it's doing. The others don't, so a busy processor counts as working.
    func otherSessions(besides known: Set<pid_t>) -> [AgentSession] {
        func agent(_ p: Proc) -> String? {
            // Editors keep one of these waiting in the background, whether or not it's used.
            if p.name == "agy", !p.hasTerminal { return nil }
            // One that keeps its records in another place, or is too old to have any.
            if Self.isClaude(p) { return p.hasTerminal && p.mark == nil && !known.contains(p.pid) ? "Claude Code" : nil }
            let script = p.arguments.dropFirst().first.map { ($0 as NSString).lastPathComponent } ?? ""
            return Self.otherAgents[p.name] ?? (["node", "python", "python3", "bun"].contains(p.name.lowercased()) ? Self.otherAgents[script] : nil)
        }
        return table.all.values.compactMap { p in
            guard let name = agent(p), !table.ancestors(p.pid).contains(where: { known.contains($0.pid) || agent($0) != nil }) else { return nil }
            let tree = table.tree(p.pid)
            let paths = name == "Codex" ? tree.filter { $0.name == "codex" }.flatMap { files($0.pid) }.filter(CodexChat.isOne) : []
            let chats = paths.compactMap { path in records.codex.look(path).map { (path: path, chat: $0.state, now: $0.state.state(isWhole: $0.isWhole)) } }
            for path in paths where records.starts[path] == nil { records.starts[path] = CodexChat.start(path) }
            // Editors also keep Codex waiting. It counts once a chat is open, and only the chat knows the folder.
            guard p.hasTerminal || !chats.isEmpty, let folder = ([p.folder] + chats.map { $0.chat.folder ?? records.starts[$0.path] }).compactMap({ $0 }).first(where: { $0 != "/" }) else { return nil }
            let (state, since) = CodexChat.state(of: chats.map(\.now)) ?? (tree.contains { $0.isBusy } ? .working : .quiet, nil)
            let question = chats.lazy.compactMap { $0.chat.question?.text }.first
            return session(id: p.id, marks: Set(paths.map(CodexChat.id)), agent: name, folder: URL(fileURLWithPath: folder), task: chats.lazy.compactMap { codexName($0.path) }.first, state: state, since: since, question: question, isChat: false, p)
        }
    }

    private func session(id: String, marks: Set<String>, agent: String, folder: URL, task: String?, state: AgentSession.State, since: Date?, question: String?, isChat: Bool, _ main: Proc) -> AgentSession {
        let members = Self.members(marks, main.pid, table)
        let load = before.map { ProcessTable.load(members, since: Self.members(marks, main.pid, $0), over: table.taken - $0.taken) } ?? 0
        // Something it started with its own tools, or that keeps the processor busy, may still be at a job. That would end with it.
        let isDone = state == .idle && members.allSatisfy { $0.pid == main.pid || ($0.mark == nil && !$0.isBusy) }
        // Both keep their chats on the disk. Others may not, and an editor's own agent isn't the user's to close.
        let canClose = main.hasTerminal && isDone && ["Claude Code", "Codex"].contains(agent)
        return AgentSession(id: id, agent: agent, folder: folder, name: AgentScan.projectName(folder, home: home), task: AgentScan.taskName(task), state: state, since: since, question: question, pid: main.pid,
                            programs: programs(members, agent, main), load: load, place: AgentPlace(main, in: table, isChat: isChat), canClose: canClose, marks: marks)
    }

    /// Everything an agent started, also what has cut itself loose from it since.
    private static func members(_ marks: Set<String>, _ pid: pid_t, _ table: ProcessTable) -> [Proc] {
        var members = Dictionary(table.tree(pid).map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        for p in table.all.values where p.bundle == nil && p.mark?.session.map(marks.contains) == true { members[p.pid] = p }
        return members.values.sorted { $0.started < $1.started }
    }

    /// One entry for each kind of program, so five helpers of one server are one line.
    private func programs(_ members: [Proc], _ agent: String, _ main: Proc) -> [Program] {
        Dictionary(grouping: members) { p -> String in
            if p.pid == main.pid { return agent }
            if let app = p.bundle { return URL(fileURLWithPath: app).deletingPathExtension().lastPathComponent }
            return Self.title([p])
        }.map { name, list in
            // The agent's own port is for its editor, not for people.
            Program(processes: list, name: name, project: nil, ports: name == agent ? [] : numbers(list.flatMap { ports($0.pid) }), canStop: list.allSatisfy { Self.stoppable.contains(Self.kind($0)) })
        }.sorted { ($1.memory, $0.name) < ($0.memory, $1.name) }
    }

    private func numbers(_ ports: [Port]) -> [Int] { Array(Set(ports.map(\.number))).sorted() }

    private static func date(_ value: Any?) -> Date? {
        if let ms = (value as? NSNumber)?.doubleValue { return Date(timeIntervalSince1970: ms / 1000) }
        return (value as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    }

    // MARK: Left running

    /// Only kinds of programs that developers start by the dozen and that keep nothing in memory worth saving. Databases aren't on the list.
    private static let stoppable: Set<String> = ["node", "bun", "deno", "python", "python3", "ruby", "php", "esbuild", "vite", "next-server", "webpack", "turbo", "workerd", "tsx", "nodemon", "http-server"]

    /// Some run inside Node, and then only what Node was given tells what they are.
    private static func isClaude(_ p: Proc) -> Bool {
        if p.place.title == "claude" { return true }
        guard ["node", "bun", "deno"].contains(p.name.lowercased()) else { return false }
        let script = p.arguments.dropFirst().first { !$0.hasPrefix("-") } ?? ""
        return p.arguments.first == "claude" || ["/claude", "/claude-code/cli.js", "/claude-agent-sdk/cli.js"].contains(where: script.hasSuffix)
    }

    /// Such as "claude -p", which may keep its records in another place.
    func runsClaudeFromAScript(besides known: Set<pid_t>) -> Bool {
        table.all.values.contains { p in
            // Once it has given itself its name, nobody can tell any more how it was started.
            guard !known.contains(p.pid), Self.isClaude(p), p.arguments.count < 2 || p.arguments.contains(where: ["-p", "--print", "--output-format"].contains) else { return false }
            return !table.ancestors(p.pid).contains { known.contains($0.pid) }
        }
    }

    /// These keep other programs running on purpose, and start them again when they end.
    private static func isKeeper(_ p: Proc) -> Bool {
        p.name == "supervisord" || p.arguments.prefix(3).contains { ["God Daemon", "/pm2/", "/forever/", "/supervisord"].contains(where: $0.contains) }
    }

    func leftovers(live: Set<String>, unknown: Set<String>, agents: Set<pid_t>, _ now: Date) -> [Program] {
        func isAbandoned(_ p: Proc) -> Bool {
            guard let mark = p.mark, let session = mark.session, !live.contains(session), !unknown.contains(mark.agent), !agents.contains(p.pid), p.bundle == nil else { return false }
            return !table.ancestors(p.pid).contains { agents.contains($0.pid) || $0.bundle != nil || Self.isKeeper($0) }
        }
        var left: [Proc.ID: TimeInterval] = [:]
        records.reached = records.reached.filter { table.all[$0.key]?.started == $0.value }
        // As soon as somebody uses one of them, it's gone from here, and its time starts again.
        defer { records.left = left }
        return table.all.values.compactMap { p in
            guard isAbandoned(p), !(table.all[p.parent].map(isAbandoned) ?? false), now.timeIntervalSince(p.started) > 600 else { return nil }
            let tree = table.tree(p.pid)
            // Everything it started has to be of a kind that's safe to stop, not just the first one.
            guard Self.isStoppable(tree), !tree.contains(where: Self.isKeeper) else { return nil }
            let open = tree.flatMap { ports($0.pid) }
            guard !open.contains(where: \.inUse) else { return nil }
            // Some only reach out now and then. Once is enough to know that there's more to it.
            if tree.contains(where: { reachesOut($0.pid) }) { records.reached[p.pid] = p.started }
            let mayBeAtAJob = open.isEmpty || records.reached[p.pid] != nil, since = records.left[p.id] ?? table.taken
            left[p.id] = since
            return Program(processes: tree, name: Self.title(tree), project: project(p), ports: numbers(open), mayBeAtAJob: mayBeAtAJob, isOnPurpose: mayBeAtAJob && tree.contains { goesOn($0.pid) }, unused: table.taken - since)
        }.sorted { ($1.memory, $0.id) < ($0.memory, $1.id) }
    }

    private static func isStoppable(_ tree: [Proc]) -> Bool {
        let shells: Set<String> = ["sh", "bash", "zsh", "npm", "pnpm", "yarn", "npx"]
        return tree.contains { stoppable.contains(kind($0)) } && tree.allSatisfy { stoppable.contains(kind($0)) || shells.contains($0.name) }
    }

    private func project(_ p: Proc) -> String? {
        guard let folder = p.folder, folder.hasPrefix(home.path + "/") else { return nil }
        return AgentScan.projectName(URL(fileURLWithPath: folder), home: home)
    }

    // MARK: Servers

    /// Apps that are servers for developers. Others open ports only for themselves.
    private static let serverApps: Set<String> = ["Ollama", "Docker", "Postgres", "OrbStack", "LM Studio"]

    func servers(besides taken: Set<pid_t>) -> [Program] {
        struct Found { let p: Proc, name: String, app: String?, ports: [Int] }
        let found = table.all.values.compactMap { p -> Found? in
            // An agent in the background is still no server.
            guard !taken.contains(p.pid), !["/System/", "/usr/libexec/", "/usr/sbin/"].contains(where: p.path.hasPrefix),
                  !Self.isClaude(p), Self.otherAgents[p.name] == nil else { return nil }
            let app = p.bundle, name = app.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            if let name, !Self.serverApps.contains(name) { return nil }
            // Extensions of an editor run helpers with ports of their own. What the user starts there runs in a terminal.
            if app == nil, !p.hasTerminal, table.ancestors(p.pid).contains(where: { $0.bundle != nil }) { return nil }
            let open = numbers(ports(p.pid))
            return open.isEmpty ? nil : Found(p: p, name: name ?? Self.title([p]), app: app, ports: open)
        }
        return Dictionary(grouping: found) { $0.name + " " + ($0.app ?? project($0.p) ?? "") }.values.map { list in
            // The one it all started with is the oldest.
            let first = list.min { $0.p.started < $1.p.started }!
            let members = first.app.map(everything) ?? table.tree(first.p.pid)
            return Program(processes: members.filter { !taken.contains($0.pid) }, name: first.name, project: first.app == nil ? project(first.p) : nil, ports: Array(Set(list.flatMap(\.ports))).sorted(), canStop: Self.isStoppable(members))
        }.sorted { ($0.ports[0], $0.id) < ($1.ports[0], $1.id) }
    }

    /// All of an app, also what macOS runs for it, such as the virtual machine that Docker keeps everything in.
    private func everything(in app: String) -> [Proc] {
        table.all.values.filter { $0.bundle == app || ($0.path.hasPrefix("/System/") && owner($0.pid) == app) }.sorted { $0.started < $1.started }
    }

    /// "python3.13" and "Python" → "python3" and "python"
    private static func kind(_ p: Proc) -> String {
        p.name.lowercased().replacingOccurrences(of: #"(\d)\.\d+$"#, with: "$1", options: .regularExpression)
    }

    /// "node …/node_modules/.bin/vite dev" → "vite dev"
    private static func title(_ tree: [Proc]) -> String {
        guard let p = tree.first(where: { stoppable.contains(kind($0)) }) else { return tree[0].place.title }
        var words = Array(p.arguments.dropFirst())
        if words.first == "-m" { words.removeFirst() }
        guard let first = words.first, !first.hasPrefix("-") else { return p.name }
        var name = (first as NSString).lastPathComponent
        for end in [".js", ".mjs", ".cjs", ".ts"] where name.hasSuffix(end) { name = String(name.dropLast(end.count)) }
        if ["cli", "index", "main", "bin", "server"].contains(name) {
            let parts = first.split(separator: "/").map(String.init)
            if let i = parts.lastIndex(of: "node_modules"), i + 1 < parts.count { name = parts[i + 1] }
        }
        if words.count > 1, let next = words.dropFirst().first, next.allSatisfy(\.isLetter), next.count < 10 { name += " " + next }
        return name
    }

}

extension AgentScan {
    /// "…/recipe-app/.claude/worktrees/agent-a1" → "recipe-app"
    public static func projectName(_ folder: URL, home: URL) -> String {
        if folder.path == home.path { return localized("Home folder") }
        let main = project(of: folder)
        // A project inside a copy, such as a submodule, goes by its own name.
        if main == nil, Git.store(of: folder) != nil { return folder.lastPathComponent }
        let folder = main ?? folder
        // Some keep only the history there, and work in several folders beside it.
        if folder.lastPathComponent == ".bare" { return folder.deletingLastPathComponent().lastPathComponent }
        if folder.pathExtension == "git" { return folder.deletingPathExtension().lastPathComponent }
        for marker in ["/.claude/worktrees/", "/.worktrees/", "/worktrees/"] {
            if let cut = folder.path.range(of: marker) { return URL(fileURLWithPath: String(folder.path[..<cut.lowerBound])).lastPathComponent }
        }
        return folder.lastPathComponent
    }

    /// Every copy of a project has a small file named ".git" that says where the project is, wherever an agent has put the copy.
    private static func project(of folder: URL) -> URL? {
        var step = folder
        while step.pathComponents.count > 2 {
            let git = step.appending(path: ".git")
            if let text = try? String(contentsOf: git, encoding: .utf8) {
                guard text.hasPrefix("gitdir: "), let cut = text.range(of: "/worktrees/", options: .backwards), !text[cut.upperBound...].contains("/") else { return nil }
                let place = String(text[..<cut.lowerBound].dropFirst(8)), store = URL(fileURLWithPath: place.hasPrefix("/") ? place : step.path + "/" + place).standardizedFileURL
                return store.lastPathComponent == ".git" ? store.deletingLastPathComponent() : store
            }
            if FileManager.default.fileExists(atPath: git.path) { return nil }
            step.deleteLastPathComponent()
        }
        return nil
    }

    /// "fix-login-form" → "Fix login form"
    static func taskName(_ name: String?) -> String? {
        guard var name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if !name.contains(" ") { name = name.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
        return name.isEmpty ? nil : name.prefix(1).uppercased() + name.dropFirst()
    }

    // MARK: Stopping

    /// Asks an agent to end, the way closing its window does. What it started and still runs afterwards is listed as left running.
    public static func close(_ session: AgentSession, wait: TimeInterval = 10) async -> Outcome {
        guard session.canClose, let main = session.programs.flatMap(\.processes).first(where: { $0.pid == session.pid }) else { return .skipped(localized("It isn’t finished")) }
        return await end([main], wait)
    }

    /// Asks a program to stop, the way Control-C does, and waits. Never forces it.
    public static func stop(_ program: Program, wait: TimeInterval = 6) async -> Outcome {
        guard program.canStop else { return .skipped(localized("It may hold unsaved work")) }
        return await end(program.processes, wait)
    }

    private static func end(_ processes: [Proc], _ wait: TimeInterval) async -> Outcome {
        func alive() -> [Proc] { processes.filter { ProcessTable.read($0.pid)?.id == $0.id } }
        guard !alive().isEmpty else { return .skipped(localized("Already stopped")) }
        if alive().contains(where: { Port.of($0.pid).contains(where: \.inUse) }) { return .skipped(localized("Someone is using it")) }
        for p in alive() { kill(p.pid, SIGTERM) }
        let start = Uptime.now
        while Uptime.now - start < wait {
            if alive().isEmpty { return .done }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return alive().isEmpty ? .done : .failed(localized("It didn’t stop when asked"))
    }
}

private func moment(_ entry: [String: Any]) -> Date? {
    (entry["timestamp"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
}

/// What the lines of a chat add up to.
protocol ChatState {
    init()
    mutating func read(_ entry: [String: Any])
}

/// Follows chats while they're being written. They only grow at the end, some to hundreds of megabytes, so each look reads what's new and nothing else.
final class ChatFollower<State: ChatState> {
    private struct Place { var state = State(), offset: UInt64 = 0, file: UInt64 = 0, isWhole = true }
    private var places: [String: Place] = [:]

    /// Nil if there's no such chat. `isWhole` is false when the beginning of a long one was skipped.
    func look(_ path: String, reading most: UInt64 = 400_000) -> (state: State, isWhole: Bool)? {
        var info = stat()
        guard stat(path, &info) == 0 else { places[path] = nil; return nil }
        let size = UInt64(max(info.st_size, 0))
        var place = places[path] ?? Place(file: info.st_ino)
        // Another file, one that was cut short, or one that grew a lot since: start again near the end.
        if place.file != info.st_ino || size < place.offset || size - place.offset > most {
            place = Place(offset: size > most ? size - most : 0, file: info.st_ino, isWhole: size <= most)
        }
        if size > place.offset, let file = FileHandle(forReadingAtPath: path) {
            try? file.seek(toOffset: place.offset)
            let data = (try? file.read(upToCount: Int(size - place.offset))) ?? Data()
            try? file.close()
            func entry(_ line: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: line) as? [String: Any] }
            let end = data.lastIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? data.startIndex
            // Half a line at the start of the end isn't one, and gives no entry.
            for line in data[..<end].split(separator: UInt8(ascii: "\n")) { autoreleasepool { if let entry = entry(line) { place.state.read(entry) } } }
            place.offset += UInt64(end - data.startIndex)
            // The last line may still be on its way. Then it's read next time.
            if end < data.endIndex, let last = entry(data[end...]) {
                place.state.read(last)
                place.offset += UInt64(data.endIndex - end)
            }
        }
        places[path] = place
        return (place.state, place.isWhole)
    }

    func forget(besides paths: Set<String>) { places = places.filter { paths.contains($0.key) } }
}

/// What the last looks already found out about the agents' own records.
public final class AgentRecords {
    let claude = ChatFollower<ChatEnd>()
    let codex = ChatFollower<CodexChat>()
    /// Where the chat of a session is kept.
    fileprivate var chats: [String: String] = [:]
    /// Where each Codex chat began. That's in its first line, however long it gets.
    fileprivate var starts: [String: String] = [:]
    fileprivate var names: (modified: Int, all: [String: String]) = (0, [:])
    /// When each program that was left running was first seen without anybody using it, counted in the time the Mac has been awake.
    fileprivate var left: [Proc.ID: TimeInterval] = [:]
    /// Left programs that were seen with a line to something else, and when they were started.
    fileprivate var reached: [pid_t: Date] = [:]

    public init() {}
}

/// Something an agent wants to know before it goes on.
struct Question: Equatable {
    let date: Date
    let text: String?

    /// Agents can ask several at once. The first one tells what it's about.
    static func first(in input: [String: Any]?) -> String? {
        let text = ((input?["questions"] as? [[String: Any]])?.first?["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }
}

/// The end of a Codex chat. It writes down when a task starts, when it ends, and what it asks.
struct CodexChat: ChatState {
    private(set) var folder: String?
    private var said: AgentSession.State?
    /// Something was said or done in it.
    private var hasContent = false
    private(set) var since: Date?
    private var questions: [String: Question] = [:]
    var question: Question? { questions.values.max { $0.date < $1.date } }

    static func isOne(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix("rollout-") && name.hasSuffix(".jsonl")
    }

    /// "rollout-<date>-<id>.jsonl"
    static func id(_ path: String) -> String { String((path as NSString).lastPathComponent.dropLast(6).suffix(36)) }

    /// Without a word about the end of a task in a long chat, it's still at it. If a whole one never speaks of tasks, nobody knows.
    func state(isWhole: Bool) -> (AgentSession.State, Date?) {
        let state = said ?? (!isWhole ? .working : hasContent ? .quiet : .idle)
        if state == .working, let question { return (.asking, question.date) }
        return (state, since)
    }

    mutating func read(_ entry: [String: Any]) {
        guard let part = entry["payload"] as? [String: Any], let date = moment(entry) else { return }
        if let place = part["cwd"] as? String { folder = place }
        if entry["type"] as? String == "response_item" { hasContent = true }
        switch (entry["type"] as? String, part["type"] as? String) {
        case ("event_msg", "task_started"), ("event_msg", "turn_started"): (said, since, questions) = (.working, date, [:])
        case ("event_msg", "task_complete"), ("event_msg", "turn_complete"), ("event_msg", "turn_aborted"): (said, since, questions) = (.idle, date, [:])
        case ("response_item", "function_call") where part["name"] as? String == "request_user_input":
            let asked = (part["arguments"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            (part["call_id"] as? String).map { questions[$0] = Question(date: date, text: Question.first(in: asked)) }
        case ("response_item", "function_call_output"): (part["call_id"] as? String).map { questions[$0] = nil }
        default: break
        }
    }

    /// The folder is always in the first line.
    static func start(_ path: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        let first = ((try? file.read(upToCount: 1_000_000)) ?? Data()).prefix { $0 != UInt8(ascii: "\n") }
        return ((try? JSONSerialization.jsonObject(with: first) as? [String: Any])?["payload"] as? [String: Any])?["cwd"] as? String
    }

    /// One Codex can have several open, such as those of its own helpers.
    static func state(of chats: [(AgentSession.State, Date?)]) -> (AgentSession.State, Date?)? {
        for state in [AgentSession.State.asking, .working, .quiet] {
            let some = chats.filter { $0.0 == state }
            if !some.isEmpty { return (state, some.compactMap(\.1).min()) }
        }
        return chats.isEmpty ? nil : (.idle, chats.compactMap(\.1).max())
    }
}

/// The end of a Claude Code chat: where it's working, and whether a question is still open.
struct ChatEnd: ChatState {
    private(set) var folder: String?
    private(set) var last: Date?
    private var open: [String: Question] = [:]
    var question: Question? { open.values.max { $0.date < $1.date } }

    mutating func read(_ entry: [String: Any]) {
        guard entry["isSidechain"] as? Bool != true else { return }
        if let cwd = entry["cwd"] as? String { folder = cwd }
        guard let date = moment(entry) else { return }
        last = date
        guard let parts = (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
        for part in parts {
            if let id = part["id"] as? String, let name = part["name"] as? String {
                if name == "AskUserQuestion" { open[id] = Question(date: date, text: Question.first(in: part["input"] as? [String: Any])) }
                if name == "ExitPlanMode" { open[id] = Question(date: date, text: localized("Its plan is ready. Is it OK to start?")) }
            }
            if let id = part["tool_use_id"] as? String { open[id] = nil }
        }
    }
}
