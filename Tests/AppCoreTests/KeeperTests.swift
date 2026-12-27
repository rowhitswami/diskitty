import Foundation
import Testing
@testable import AppCore

@Suite struct KeeperTests {
    final class Losses: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Rescue] = []
        func add(_ r: Rescue) { lock.withLock { list.append(r) } }
        var all: [Rescue] { lock.withLock { list } }
    }

    let home: FakeHome
    let versions: Versions
    let losses = Losses()
    let keeper: VersionKeeper
    var app: URL { home.url.appending(path: "Documents/app") }

    init() async throws {
        home = try FakeHome()
        versions = try Versions(root: home.url.appending(path: "versions"))
        keeper = VersionKeeper(versions, quiet: 0.2, latest: 1, rest: 0) { [losses] in losses.add($0) }
        try await home.project("Documents/app", online: false)
        for i in 0..<20 { try home.file("Documents/app/src/f\(i).swift", text: "\(i)") }
        keeper.watch([.init(folder: app, project: app, ignored: ["dist"])])
        try await eventually { try self.versions.list(self.app).count == 1 }
    }

    /// Waits until nothing was reported for two seconds. On a busy Mac, word of a change can arrive late.
    func settle() async throws {
        var quiet = 0
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(300))
            quiet = await keeper.changes().isEmpty ? quiet + 1 : 0
            if quiet == 7 { return }
        }
        Issue.record("It never got quiet")
    }

    @Test func savesEachChangeButNotBuildFiles() async throws {
        try home.file("Documents/app/src/f1.swift", text: "changed")
        try await eventually { try versions.list(app).count == 2 }
        try home.file("Documents/app/node_modules/a/b/index.js", text: "x")
        try home.file("Documents/app/dist/out.js", text: "x")
        try await Task.sleep(for: .seconds(2))
        #expect(try versions.list(app).count == 2)
        #expect(await keeper.uncovered().isEmpty)
    }

    @Test func saysWhichProjectsChanged() async throws {
        // Watched since a moment ago, so nobody knows about before.
        #expect(await keeper.changes() == [app.path])
        try await settle()
        // New folders are a change in the project itself. What tools write into them later isn't.
        try home.file("Documents/app/node_modules/a/b/index.js", text: "x")
        try home.file("Documents/app/dist/out.js", text: "x")
        try await settle()
        try home.file("Documents/app/node_modules/a/b/index.js", text: "y")
        try home.file("Documents/app/dist/out.js", text: "y")
        try await Task.sleep(for: .seconds(1.8))
        #expect(await keeper.changes().isEmpty)
        // A commit changes no file outside of git's own folder.
        try await home.git("Documents/app", "add", "-A")
        try await home.git("Documents/app", "commit", "--quiet", "-m", "Second")
        try await eventually { await keeper.changes() == [app.path] }
    }

    /// A copy may be anywhere, even where a build writes thousands of files that don't matter.
    @Test func hearsACopyInsideABuildFolder() async throws {
        let copy = app.appending(path: "node_modules/copy")
        func build() throws { for i in 0..<40 { try home.file("Documents/app/node_modules/p\(i)/index.js", text: "\(Uptime.now)"); try home.file("Documents/app/dist/p\(i)/out.js", text: "\(Uptime.now)") } }
        try build()
        try home.file("Documents/app/node_modules/copy/a.txt", text: "1")
        keeper.watch([.init(folder: app, project: app, ignored: ["dist"]), .init(folder: copy, project: app)])
        try await settle()
        try build()
        try await Task.sleep(for: .seconds(1.8))
        #expect(await keeper.changes().isEmpty)
        try build()
        try home.file("Documents/app/node_modules/copy/a.txt", text: "2")
        try await eventually { await keeper.changes() == [copy.path] }
        try build()
        try home.file("Documents/app/src/f1.swift", text: "changed")
        try await eventually { await keeper.changes() == [app.path] }
        // From now on one of the two folders is somebody's work.
        keeper.watch([.init(folder: app, project: app), .init(folder: copy, project: app)])
        try build()
        try await eventually { await keeper.changes() == [app.path] }
    }

    @Test func leavesCopiesAloneWhenTheirProjectChanges() async throws {
        let copy = app.appending(path: "copies/one")
        try home.file("Documents/app/copies/one/a.txt", text: "1")
        keeper.watch([.init(folder: app, project: app), .init(folder: copy, project: app)])
        try await eventually { try versions.list(copy).count == 1 }
        try await settle()
        try home.file("Documents/app/README.md", text: "changed")
        try await eventually { await keeper.changes() == [app.path] }
        // A folder that moves takes along what's inside, and macOS only says so about the one it was in.
        let new = app.appending(path: "moved/one")
        try home.fm.moveItem(at: app.appending(path: "copies"), to: app.appending(path: "moved"))
        try await eventually { try !versions.list(new).isEmpty }
        #expect(losses.all.isEmpty)
    }

    @Test func missesNothingWhileItStartsWatchingMore() async throws {
        _ = await keeper.changes()
        try await home.project("Documents/other", online: false)
        for i in 0..<8 {
            // Each time the list changes, watching starts again from the outside.
            let other = home.url.appending(path: "Documents/other")
            try home.file("Documents/app/src/f1.swift", text: "change \(i)")
            keeper.watch([.init(folder: app, project: app)] + (i % 2 == 0 ? [.init(folder: other, project: other)] : []))
            var seen: Set<String> = []
            try await eventually { seen.formUnion(await keeper.changes()); return seen.contains(app.path) }
        }
    }

    /// Where an installation changes thousands of files at once, macOS loses track of everything the same stream is about.
    @Test func listensToEachProjectByItself() async throws {
        func target(_ name: String) throws -> VersionKeeper.Target {
            try home.file(name + "/a.txt", text: "1")
            return .init(folder: home.url.appending(path: name), project: home.url.appending(path: name))
        }
        let blog = try target("Documents/blog"), site = try target("Documents/site"), copy = try target("Documents/blog/copies/one"), own = VersionKeeper.Target(folder: app, project: app)
        func alone(_ targets: VersionKeeper.Target...) -> Set<Set<String>> { Set(targets.map { [$0.folder.path] }) }
        keeper.watch([own, blog, site, copy])
        #expect(keeper.listening == alone(own, blog, site))
        // A copy is heard through its project, and by itself once the project isn't on the list any more.
        keeper.watch([own, copy])
        #expect(keeper.listening == alone(own, copy))
        try await settle()
        try home.file("Documents/blog/copies/one/a.txt", text: "2")
        try await eventually { await keeper.changes() == [copy.folder.path] }
        keeper.watch([own])
        #expect(keeper.listening == alone(own))

        // There can't be any number of streams, so with very many projects some share one.
        let other = VersionKeeper(versions, quiet: 0.2, latest: 1, rest: 0, mostStreams: 4) { _ in }, many = try (0..<10).map { try target("many/p\($0)") }
        other.watch(many)
        #expect(other.listening.map(\.count).sorted() == [1, 3, 3, 3])
        try await eventually { try versions.list(many[9].folder).count == 1 }
        try home.file("many/p9/a.txt", text: "2")
        try await eventually { try versions.list(many[9].folder).count == 2 }
        other.stop()
        #expect(other.listening.isEmpty)
    }

    /// Nobody would say so again if a large file rests right after it was left out.
    @Test func looksAgainAtALargeFileThatRests() async throws {
        func write(_ text: String) throws { try home.file("Documents/app/data.sqlite", text: String(repeating: text, count: 100_000)) }
        let start = Uptime.now
        try write("ab")
        try await eventually { try versions.list(app).count == 2 }
        try write("cd")
        try await eventually { try versions.list(app).count == 3 }
        // 200 kB are kept again after four seconds, and not before that.
        #expect(Uptime.now - start >= 4)
        let last = try #require(try versions.list(app).first)
        home.delete("Documents/app/data.sqlite")
        try await keeper.pause { [app] in _ = try $0.putBack(app, to: last) }
        #expect(home.read("Documents/app/data.sqlite")?.hasPrefix("cdcd") == true)
    }

    /// The store mustn't grow past its limit until somebody happens to look.
    @Test func tidiesAfterEachVersion() async throws {
        let calls = Losses(), folder = home.url.appending(path: "Documents/other")
        try home.file("Documents/other/a.txt", text: "one")
        let other = VersionKeeper(versions, quiet: 0.1, latest: 1, rest: 0, tidy: { _ in calls.add(Rescue(folder: folder, project: folder, files: 0, date: .now, before: Version(id: 0, date: .now, changed: 0))) }, onLoss: { _ in })
        other.watch([.init(folder: folder, project: folder)])
        try await eventually { calls.all.count == 1 }
        try home.file("Documents/other/a.txt", text: "two")
        try await eventually { calls.all.count == 2 }
        #expect(try versions.list(folder).count == 2)
        other.stop()
    }

    @Test func aToolThatNeverStopsWritingIsSavedToo() async throws {
        let until = Uptime.now + 60
        var n = 0
        while Uptime.now < until, try versions.list(app).count < 2 { try home.file("Documents/app/log.txt", text: "\(n)"); n += 1; try await Task.sleep(for: .milliseconds(80)) }
        #expect(try versions.list(app).count >= 2)
    }

    @Test func aDeletedProjectComesBack() async throws {
        home.delete("Documents/app")
        try await eventually { !losses.all.isEmpty }
        let rescue = try #require(losses.all.first)
        #expect(rescue.folder.path == app.path && rescue.files == 22)
        #expect(try await keeper.pause { try $0.putBack(rescue.folder, to: rescue.before) } > 22)
        #expect(home.read("Documents/app/src/f7.swift") == "7")
        #expect(try await home.git("Documents/app", "log", "--format=%s") == "First")
        try await Task.sleep(for: .seconds(1.5))
        #expect(losses.all.count == 1)
        #expect(try versions.rescues().isEmpty)
    }

    @Test func aRenamedProjectIsNotLost() async throws {
        let new = home.url.appending(path: "Documents/app-old")
        try home.fm.moveItem(at: app, to: new)
        try await eventually { try !versions.list(new).isEmpty }
        #expect(losses.all.isEmpty)
        #expect(try versions.list(app).isEmpty)
    }

    /// The list of projects is read again after the folder has gone, before the change was noticed.
    @Test func aProjectThatIsNoLongerListedStillCounts() async throws {
        try home.fm.removeItem(at: app)
        keeper.watch([])
        try await eventually { losses.all.count == 1 }
    }
}

@Suite struct AgentTests {
    let home = try! FakeHome()
    let session = "11111111-1111-4111-8111-111111111111"

    func program(_ pid: pid_t, _ parent: pid_t, _ path: String, _ arguments: [String] = [], folder: String? = nil, session: String? = nil, age: Double = 3600, mb: Int64 = 100, terminal: Bool = false) -> Proc {
        Proc(pid: pid, parent: parent, started: .now - age, path: path, arguments: arguments, folder: folder, mark: session.map { AgentMark(agent: "Claude Code", session: $0) }, memory: mb << 20, terminal: terminal ? "/dev/ttys001" : nil)
    }

    func chat(_ lines: [String]) throws { try home.file(".claude/projects/-Users-sam-app/\(session).jsonl", text: lines.joined(separator: "\n")) }
    func record(_ status: String) throws { try home.file(".claude/sessions/500.json", text: #"{"pid":500,"sessionId":"\#(session)","cwd":"\#(home.url.path)/Documents/app","status":"\#(status)","statusUpdatedAt":1790000000000}"#) }
    func line(_ content: String, side: Bool = false) -> String { #"{"timestamp":"2026-12-27T10:00:00.000Z","cwd":"\#(home.url.path)/Documents/app","isSidechain":\#(side),"message":{"content":[\#(content)]}}"# }

    func scan(_ programs: [Proc], ports: [pid_t: [AppCore.Port]] = [:], owner: [pid_t: String] = [:], files: [pid_t: [String]] = [:], goOn: Set<pid_t> = [], reachOut: Set<pid_t> = [], records: AgentRecords = AgentRecords(), at seconds: TimeInterval = 0) -> AgentScan {
        AgentScan(home: home.url, table: ProcessTable(programs, taken: seconds), ports: { ports[$0] ?? [] }, owner: { owner[$0] }, files: { files[$0] ?? [] }, goesOn: goOn.contains, reachesOut: reachOut.contains, records: records)
    }
    var claude: Proc { program(500, 400, "/usr/local/bin/claude", ["claude"], folder: home.url.path + "/Documents/app") }
    var editor: Proc { program(400, 1, "/Applications/Visual Studio Code.app/Contents/MacOS/Code") }

    /// The way Codex 0.180 writes it.
    func codexChat(_ name: String, _ events: [String], folder: String) throws -> String {
        func line(_ type: String, _ payload: String) -> String { #"{"timestamp":"2026-12-27T07:32:39.227Z","ordinal":1,"type":"\#(type)","payload":\#(payload)}"# }
        let lines = [line("session_meta", #"{"id":"x","cwd":"\#(folder)","originator":"codex_exec"}"#)] + events.map { $0.hasPrefix("{") ? line("response_item", $0) : line("event_msg", #"{"type":"\#($0)"}"#) }
        try home.file(".codex/sessions/2026/12/27/rollout-\(name).jsonl", text: lines.joined(separator: "\n"))
        return home.url.path + "/.codex/sessions/2026/12/27/rollout-\(name).jsonl"
    }

    @Test func readsWhatCodexIsDoing() throws {
        let app = home.url.path + "/Documents/app"
        // Installed with npm, a small launcher starts the real one.
        let launcher = program(600, 1, "/opt/homebrew/bin/node", ["node", "/opt/homebrew/bin/codex"], folder: app, terminal: true)
        let codex = program(601, 600, "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex", ["codex"], folder: app, terminal: true)
        func look(_ events: [String]) throws -> AgentSession? {
            let path = try codexChat("1", events, folder: app)
            let found = scan([launcher, codex], files: [601: ["/dev/null", path]]).sessions
            #expect(found.count == 1 && found.first?.agent == "Codex" && found.first?.name == "app")
            return found.first
        }
        // Waiting for its model, it hardly uses the processor. That's still work.
        let working = try look(["task_started", "item_completed"])
        #expect(working?.state == .working && working?.since != nil && working?.canClose == false)
        let question = #"{"type":"function_call","name":"request_user_input","call_id":"c1","arguments":"{\"questions\":[{\"question\":\"Which one?\"}]}"}"#
        let asking = try look(["task_started", question])
        #expect(asking?.state == .asking && asking?.question == "Which one?" && asking?.place.terminal == "/dev/ttys001")
        #expect(try look(["task_started", question, #"{"type":"function_call_output","call_id":"c1","output":"yes"}"#])?.state == .working)
        for end in ["task_complete", "turn_aborted"] {
            let done = try look(["task_started", question, end, "token_count"])
            #expect(done?.state == .idle && done?.canClose == true)
        }
        #expect(try look(["task_complete", "task_started"])?.state == .working)
        // Nothing to read, so nothing is claimed, and it can't be closed from here.
        let unknown = scan([launcher, codex]).sessions.first
        #expect(unknown?.state == .quiet && unknown?.canClose == false)
    }

    /// What it asks, and where to answer it.
    @Test func leadsToTheQuestion() throws {
        try record("busy")
        try chat([line(#"{"type":"tool_use","id":"t1","name":"AskUserQuestion","input":{"questions":[{"question":" Which colour? ","options":[]},{"question":"And why?"}]}}"#)])
        func look(_ programs: [Proc]) -> AgentSession? { scan(programs).sessions.first }
        let inEditor = look([editor, claude])
        #expect(inEditor?.question == "Which colour?" && inEditor?.place == AgentPlace(app: "/Applications/Visual Studio Code.app", folder: home.url.appending(path: "Documents/app")))
        try chat([line(#"{"type":"tool_use","id":"t1","name":"ExitPlanMode","input":{}}"#)])
        #expect(look([editor, claude])?.question?.contains("plan") == true)
        try chat([line(#"{"type":"text","text":"Done"}"#)])
        #expect(look([editor, claude])?.question == nil)
        try record("waiting")
        #expect(look([editor, claude])?.state == .asking && look([editor, claude])?.question?.contains("OK") == true)

        // tmux runs on its own, and the window belongs to whoever looks at it.
        let server = program(300, 1, "/opt/homebrew/bin/tmux", ["tmux", "-L", "work", "new"])
        let viewer = program(310, 320, "/opt/homebrew/bin/tmux", ["tmux", "attach"], terminal: true)
        let terminal = program(320, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
        let inside = Proc(pid: 500, parent: 300, started: .now - 60, path: "/usr/local/bin/claude", arguments: ["claude"], folder: home.url.path, terminal: "/dev/ttys009")
        let place = look([server, viewer, terminal, inside])?.place
        #expect(place?.app == "/System/Applications/Utilities/Terminal.app" && place?.terminal == "/dev/ttys009" && place?.tmux == ["/opt/homebrew/bin/tmux", "-L", "work"])
        #expect(look([server, inside])?.app == nil)
        // iTerm's terminals outlive it.
        let helper = program(330, 1, "/Users/sam/Library/Application Support/iTerm2/iTermServer-3.6.9"), iTerm = program(340, 1, "/Applications/iTerm.app/Contents/MacOS/iTerm2")
        let left = Proc(pid: 500, parent: 330, started: .now - 60, path: "/usr/local/bin/claude", arguments: ["claude"], terminal: "/dev/ttys009")
        #expect(look([helper, iTerm, left])?.app == "/Applications/iTerm.app" && look([helper, left])?.app == nil)
    }

    @Test func looksPastLogin() {
        let window = program(677, 1, "/Applications/iTerm.app/Contents/MacOS/iTerm2"), shell = program(756, 748, "/bin/zsh", terminal: true)
        let agent = program(500, 756, "/usr/local/bin/claude", ["claude"], terminal: true)
        // 748 is "login". It belongs to macOS, so the list doesn't have it.
        let table = ProcessTable(ProcessTable.connect([window, shell, agent]) { [748: 746, 746: 677][$0] ?? 0 })
        #expect(table.ancestors(500).map(\.pid) == [756, 677] && table.app(showing: 500) == "/Applications/iTerm.app")
        #expect(ProcessTable.connect([shell]) { _ in 0 }[0].parent == 0)
    }

    @Test func opensTheWindowThatIsAlreadyThere() throws {
        func window(_ path: String) -> String { Editor.window(for: URL(fileURLWithPath: path), bundleID: "com.microsoft.VSCode", home: home.url).path }
        #expect(window("/Users/sam/app/web") == "/Users/sam/app/web")
        try home.file("Library/Application Support/Code/User/globalStorage/storage.json", text: #"{"windowsState":{"lastActiveWindow":{"folder":"file:///Users/sam/app"},"openedWindows":[{"folder":"file:///Users/sam/My%20blog"},{"folder":"file:///Users/sam"},{"backupPath":"x"},{"folder":"vscode-remote://ssh/x"}]}}"#)
        #expect(window("/Users/sam/app/web/src") == "/Users/sam/app" && window("/Users/sam/My blog") == "/Users/sam/My blog" && window("/Users/sam/application") == "/Users/sam" && window("/tmp/x") == "/tmp/x")
        #expect(Editor.isOne("com.microsoft.VSCode") && !Editor.isOne("com.apple.Terminal"))
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/opt/homebrew/bin/tmux"))) func findsAPaneInTmux() async throws {
        let command = ["/opt/homebrew/bin/tmux", "-L", "test-\(UUID().uuidString)"]
        func ask(_ words: String...) async -> [String] { await Shell.run(command[0], command.dropFirst() + words).text.split(separator: "\n").map(String.init) }
        _ = await ask("new-session", "-d", "sleep 600")
        _ = await ask("new-window", "sleep 600")
        _ = await ask("split-window", "sleep 600")
        let panes = await ask("list-panes", "-a", "-F", "#{pane_tty}")
        #expect(panes.count == 3)
        for pane in panes {
            // Nobody looks at it here, so there's no terminal to go to. It's still brought to the front inside.
            #expect(await Tmux(command: command).show(pane) == nil)
            #expect(await ask("list-panes", "-a", "-F", "#{window_active}#{pane_active} #{pane_tty}").contains("11 " + pane))
        }
        #expect(await Tmux(command: command).show("/dev/nothing") == nil)
        _ = await ask("kill-server")
    }

    @Test func readsOnlyTheEndOfLongChats() throws {
        let path = try codexChat("long", ["task_started"] + Array(repeating: "item_completed", count: 9000), folder: "/Volumes/Work/site")
        let end = try #require(ChatFollower<CodexChat>().look(path) as (state: CodexChat, isWhole: Bool)?)
        #expect(!end.isWhole && end.state.state(isWhole: false) == (.working, nil) && CodexChat.start(path) == "/Volumes/Work/site")
    }

    @Test func readsWhatsNewInAChatAndNothingTwice() throws {
        /// Counts the lines it was given.
        struct Lines: ChatState { var all: [Int] = []; mutating func read(_ entry: [String: Any]) { all.append(entry["n"] as? Int ?? -1) } }
        let path = home.url.appending(path: "chat.jsonl").path, follower = ChatFollower<Lines>()
        func write(_ text: String) throws {
            guard let file = FileHandle(forWritingAtPath: path) else { Issue.record("The chat can’t be written"); return }
            _ = try file.seekToEnd()
            try file.write(contentsOf: Data(text.utf8))
            try file.close()
        }
        #expect(follower.look(path) == nil)
        try home.file("chat.jsonl", text: "{\"n\":1}\n{\"n\":2}\n{\"n\"")
        // The third line is still being written.
        #expect(follower.look(path)?.state.all == [1, 2])
        #expect(follower.look(path)?.state.all == [1, 2])
        try write(":3}\nno json\n{\"n\":4}\n")
        #expect(follower.look(path)?.state.all == [1, 2, 3, 4])
        // Cut short, it's read from the start.
        try "{\"n\":9}\n".write(toFile: path, atomically: false, encoding: .utf8)
        #expect(follower.look(path)?.state.all == [9])
        // Replaced by another file with the same name and size.
        try "{\"n\":8}\n".write(toFile: path, atomically: true, encoding: .utf8)
        #expect(follower.look(path)?.state.all == [8])
        // After a big jump only the end counts, and half a line isn't one.
        try write((10..<200).map { "{\"n\":\($0)}\n" }.joined())
        let end = try #require(follower.look(path, reading: 25))
        #expect(!end.isWhole && end.state.all == [198, 199])
        try write("{\"n\":200}\n")
        #expect(follower.look(path, reading: 25)?.state.all == [198, 199, 200])
        home.delete("chat.jsonl")
        #expect(follower.look(path) == nil)
    }

    @Test func remembersBetweenLooks() throws {
        let records = AgentRecords(), chat = ".claude/projects/-Users-sam-app/\(session).jsonl"
        func look() -> AgentSession? { AgentScan(home: home.url, table: ProcessTable([editor, claude]), ports: { _ in [] }, owner: { _ in nil }, files: { _ in [] }, records: records).sessions.first }
        try record("busy")
        try self.chat([line(#"{"type":"text","text":"Working on it"}"#) + "\n"])
        #expect(look()?.state == .working)
        func add(_ content: String) throws {
            let file = try #require(FileHandle(forWritingAtPath: home.url.path + "/" + chat))
            try file.seekToEnd()
            try file.write(contentsOf: Data((line(content) + "\n").utf8))
            try file.close()
        }
        try add(#"{"type":"tool_use","id":"q1","name":"AskUserQuestion"}"#)
        #expect(look()?.state == .asking)
        #expect(look()?.state == .asking)
        try add(#"{"type":"tool_result","tool_use_id":"q1"}"#)
        #expect(look()?.state == .working)
        // The chat goes away with its session, and what was known about it too.
        home.delete(".claude/sessions/500.json")
        #expect(look() == nil)
    }

    @Test func namesWhatEachAgentWorksOn() throws {
        try home.file(".claude/sessions/500.json", text: #"{"pid":500,"sessionId":"\#(session)","cwd":"\#(home.url.path)/Documents/app","name":"fix-login_form","status":"busy"}"#)
        #expect(scan([editor, claude]).sessions.first?.task == "Fix login form")
        #expect(AgentScan.taskName("Tidy up the README") == "Tidy up the README")
        #expect(AgentScan.taskName("  ") == nil && AgentScan.taskName("--") == nil && AgentScan.taskName(nil) == nil)
        // Codex has one list for all its chats.
        let id = "019b5f3c-1111-7222-8333-944455556666", app = home.url.path + "/Documents/app"
        let path = try codexChat("2026-12-27T07-32-39-" + id, ["task_started"], folder: app)
        try home.file(".codex/session_index.jsonl", text: #"{"id":"other","thread_name":"Something else"}"# + "\n" + #"{"id":"\#(id)","thread_name":"Faster search"}"#)
        let codex = program(601, 1, "/opt/homebrew/bin/codex", ["codex"], folder: app, terminal: true)
        #expect(scan([codex], files: [601: [path]]).sessions.first?.task == "Faster search")
    }

    @Test func findsCodexInsideAnEditor() throws {
        let app = home.url.path + "/Documents/app"
        let helper = program(601, 400, "/Users/sam/.vscode/extensions/openai.chatgpt/bin/codex", ["codex", "app-server"], folder: "/")
        // It's always there. Only an open chat makes it an agent.
        #expect(scan([editor, helper]).sessions.isEmpty)
        let main = try codexChat("main", ["task_complete"], folder: app), side = try codexChat("side", ["task_started"], folder: app)
        let found = scan([editor, helper], files: [601: [main, side]]).sessions
        #expect(found.map(\.name) == ["app"] && found.first?.state == .working && found.first?.app == "/Applications/Visual Studio Code.app")
        #expect(scan([editor, helper], files: [601: [main]]).sessions.first?.canClose == false)
    }

    @Test func countsEveryAgentOnce() throws {
        let app = home.url.path + "/Documents/app"
        try record("busy")
        // One that Claude Code runs belongs to it.
        let inside = program(601, 500, "/opt/homebrew/bin/codex", ["codex", "exec"], folder: app, terminal: true)
        #expect(scan([editor, claude, inside]).sessions.map(\.agent) == ["Claude Code"])
        // One whose records are somewhere else is still an agent, but nothing more is known.
        let other = program(602, 1, "/Users/sam/.local/share/claude/versions/2.1.3", ["claude"], folder: app, terminal: true)
        let found = scan([editor, claude, other]).sessions
        #expect(found.map(\.pid) == [500, 602] && found.last?.state == .quiet && found.last?.canClose == false)
        // On another disk is fine too.
        let far = program(603, 1, "/opt/homebrew/bin/gemini", ["gemini"], folder: "/Volumes/Work/site", terminal: true)
        #expect(scan([far]).sessions.map(\.name) == ["site"])
    }

    @Test func seesWhichFilesAreOpen() throws {
        try home.file("open.txt", text: "x")
        let path = home.url.appending(path: "open.txt").real.path, file = try #require(FileHandle(forReadingAtPath: path))
        #expect(Proc.files(getpid()).contains(path))
        try file.close()
        #expect(!Proc.files(getpid()).contains(path))
    }

    @Test func readsWhatAnAgentIsDoing() throws {
        try chat([line(#"{"type":"text","text":"hello"}"#)])
        try record("busy")
        let busy = try #require(scan([editor, claude]).sessions.first)
        #expect(busy.state == .working && busy.name == "app" && busy.app == "/Applications/Visual Studio Code.app")
        try record("idle")
        #expect(scan([editor, claude]).sessions.first?.state == .idle)
        // An open question wins over what the status says.
        try chat([line(#"{"type":"tool_use","id":"q1","name":"AskUserQuestion"}"#)])
        try record("busy")
        #expect(scan([editor, claude]).sessions.first?.state == .asking)
        try chat([line(#"{"type":"tool_use","id":"q1","name":"AskUserQuestion"}"#), line(#"{"type":"tool_result","tool_use_id":"q1"}"#)])
        #expect(scan([editor, claude]).sessions.first?.state == .working)
        // A helper's own question isn't the user's.
        try chat([line(#"{"type":"tool_use","id":"q2","name":"AskUserQuestion"}"#, side: true)])
        #expect(scan([editor, claude]).sessions.first?.state == .working)
        // The program is gone, or its number belongs to something else now.
        #expect(scan([editor]).sessions.isEmpty)
        #expect(scan([program(500, 1, "/usr/bin/vim", ["vim"])]).sessions.isEmpty)
    }

    @Test func findsOnlyProgramsNobodyNeeds() throws {
        try record("idle")
        let app = home.url.path + "/Documents/app", gone = "99999999-9999-4999-8999-999999999999"
        let vite = program(700, 1, "/opt/homebrew/bin/node", ["node", app + "/node_modules/.bin/vite", "dev"], folder: app, session: gone)
        let helper = program(701, 700, app + "/node_modules/esbuild/bin/esbuild", ["esbuild"], folder: app, session: gone)
        let found = scan([editor, claude, vite, helper], ports: [700: [AppCore.Port(number: 5173, inUse: false)]]).leftovers
        #expect(found.count == 1)
        #expect(found.first?.name == "vite dev" && found.first?.ports == [5173] && found.first?.processes.count == 2 && found.first?.project == "app")
        // Each of these is a reason to leave it alone.
        #expect(scan([claude, vite], ports: [700: [AppCore.Port(number: 5173, inUse: true)]]).leftovers.isEmpty)
        // One that never rests is worth knowing about most of all, but only the user can tell whether it's useful.
        var busy = vite
        busy.isBusy = true
        #expect(scan([editor, claude, busy]).leftovers.first?.isBusy == true)
        // A server that only waits for visitors has nothing to finish, however it was started.
        let free = [pid_t(700): [AppCore.Port(number: 5173, inUse: false)]]
        #expect(found.first?.mayBeAtAJob == false && found.first?.isOnPurpose == false)
        #expect(scan([claude, vite], ports: free, goOn: [700]).leftovers.first.map { $0.mayBeAtAJob || $0.isOnPurpose } == false)
        // Without a port, or with a line to something else, it may be a bot or a job. Node doesn't let on whether it was meant to go on.
        for one in [scan([claude, vite]), scan([claude, vite], ports: free, reachOut: [700]), scan([claude, vite, helper], ports: free, reachOut: [701])] {
            #expect(one.leftovers.first?.mayBeAtAJob == true && one.leftovers.first?.isOnPurpose == false)
        }
        for one in [scan([claude, vite], goOn: [700]), scan([claude, vite], ports: free, goOn: [700], reachOut: [700])] {
            #expect(one.leftovers.first?.mayBeAtAJob == true && one.leftovers.first?.isOnPurpose == true)
        }
        // These tools keep programs running on purpose, and start them again at once.
        for keeper in [["PM2 v5.3.0: God Daemon (/Users/sam/.pm2)"], ["node", "/opt/homebrew/lib/node_modules/pm2/lib/Daemon.js"], ["node", "/opt/homebrew/lib/node_modules/forever/bin/monitor", "server.js"]] {
            let daemon = program(800, 1, "/opt/homebrew/bin/node", keeper, folder: app, session: gone)
            #expect(scan([claude, daemon, program(700, 800, "/opt/homebrew/bin/node", ["node", "server.js"], folder: app, session: gone)], ports: free).leftovers.isEmpty, "\(keeper)")
        }
        let others = [
            program(700, 1, "/opt/homebrew/bin/node", ["node", "x"], folder: app, session: session),
            program(700, 1, "/opt/homebrew/bin/node", ["node", "x"], folder: app, session: gone, age: 60),
            program(700, 1, "/opt/homebrew/bin/node", ["node", "x"], folder: app),
            program(700, 1, "/opt/homebrew/bin/postgres", ["postgres"], folder: app, session: gone),
            program(700, 400, "/opt/homebrew/bin/node", ["node", "x"], folder: app, session: gone),
            program(700, 1, "/Applications/Docker.app/Contents/MacOS/node", ["node"], folder: app, session: gone),
        ]
        for one in others { #expect(scan([editor, claude, one]).leftovers.isEmpty, "\(one)") }
        // One that started a database is left alone as a whole.
        #expect(scan([claude, vite, program(702, 700, "/opt/homebrew/bin/postgres", ["postgres"], session: gone)]).leftovers.isEmpty)
    }

    /// How long a program has been running says nothing about how long nobody has needed it.
    @Test func countsTheTimeNobodyUsesAProgram() throws {
        try record("idle")
        let records = AgentRecords(), gone = "99999999-9999-4999-8999-999999999999", app = home.url.path + "/Documents/app"
        let vite = program(700, 1, "/opt/homebrew/bin/node", ["node", app + "/node_modules/.bin/vite"], folder: app, session: gone, age: 9 * 3600)
        func look(_ seconds: TimeInterval, inUse: Bool = false, reachOut: Set<pid_t> = [], also: [Proc] = []) -> Program? {
            scan([claude, vite] + also, ports: [700: [AppCore.Port(number: 5173, inUse: inUse)]], reachOut: reachOut, records: records, at: seconds).leftovers.first
        }
        #expect(look(1000)?.unused == 0)
        #expect(look(5000)?.unused == 4000)
        // Somebody had a look at its page, so it starts again.
        #expect(look(6000, inUse: true) == nil)
        #expect(look(7000)?.unused == 0)
        #expect(look(20_000)?.unused == 13_000 && look(20_000)?.mayBeAtAJob == false)
        // The same when its agent comes back for a while.
        try home.file(".claude/sessions/501.json", text: #"{"pid":501,"sessionId":"\#(gone)","cwd":"\#(app)","status":"busy"}"#)
        #expect(look(21_000, also: [program(501, 1, "/usr/local/bin/claude", ["claude"], folder: app)]) == nil)
        #expect(look(22_000)?.unused == 0)
        // Some bots only connect now and then. Once is enough to know.
        #expect(look(23_000, reachOut: [700])?.mayBeAtAJob == true)
        #expect(look(24_000)?.mayBeAtAJob == true)
        // Another program with the same number is judged anew.
        let other = program(700, 1, "/opt/homebrew/bin/node", ["node", app + "/node_modules/.bin/vite"], folder: app, session: gone, age: 1000)
        let found = scan([claude, other], ports: [700: [AppCore.Port(number: 5173, inUse: false)]], records: records, at: 25_000).leftovers.first
        #expect(found?.unused == 0 && found?.mayBeAtAJob == false)
    }

    /// Older ones run inside Node, and some keep their records where nobody looks.
    @Test func knowsClaudeUnderOtherNames() throws {
        let app = home.url.path + "/Documents/app", gone = "99999999-9999-4999-8999-999999999999", node = "/opt/homebrew/bin/node"
        let left = program(700, 1, node, ["node", app + "/node_modules/.bin/vite"], folder: app, session: gone)
        let port = [pid_t(700): [AppCore.Port(number: 5173, inUse: false)], 601: [AppCore.Port(number: 50123, inUse: false)]]
        for arguments in [["claude"], ["node", "/opt/homebrew/bin/claude"], ["node", "--no-warnings", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js", "--resume"]] {
            let found = scan([program(601, 1, node, arguments, folder: app, terminal: true), left], ports: port)
            #expect(found.sessions.map(\.agent) == ["Claude Code"] && found.sessions.first?.canClose == false, "\(arguments)")
            // What others left could be its own, and it's no server.
            #expect(found.leftovers.isEmpty && !found.servers.contains { $0.processes.contains { $0.pid == 601 } }, "\(arguments)")
        }
        // Started by a script. Once it has named itself, nobody can see how.
        for arguments in [["claude"], ["node", "/opt/homebrew/bin/claude", "-p", "Fix it"], ["node", app + "/node_modules/@anthropic-ai/claude-agent-sdk/cli.js", "--output-format", "stream-json"]] {
            #expect(scan([program(601, 1, node, arguments, folder: app), left], ports: port).leftovers.isEmpty, "\(arguments)")
        }
        #expect(scan([program(601, 1, node, ["node", app + "/claude/server.js"], folder: app), left], ports: port).leftovers.count == 1)
    }

    /// A program that gives itself another name writes it over its arguments. What it was given around it is still there.
    @Test func readsTheMarkBehindAnotherName() {
        func bytes(_ count: Int32, _ parts: [String]) -> [UInt8] { withUnsafeBytes(of: count) { Array($0) } + Array(parts.joined(separator: "\0").utf8) + [0] }
        let marks = ["HOME=/Users/sam", "CLAUDECODE=1", "CLAUDE_CODE_SESSION_ID=abc"]
        for (count, parts, arguments) in [(Int32(3), ["node", "/app/server.js", "--port=3000"], ["node", "/app/server.js", "--port=3000"]), (3, ["next-server", "", "", "", "", "", ""], ["next-server"]), (1, ["claude"], ["claude"])] {
            let read = ProcessTable.launchDetails(in: bytes(count, ["/opt/homebrew/bin/node", "", "", ""] + parts + marks))
            #expect(read.arguments == arguments && ProcessTable.mark(read.environment) == AgentMark(agent: "Claude Code", session: "abc"), "\(parts)")
        }
        #expect(ProcessTable.launchDetails(in: bytes(2, ["/bin/sleep", "", "sleep", "60"])).arguments == ["sleep", "60"])
        #expect(ProcessTable.launchDetails(in: [1, 0]).arguments.isEmpty)
    }

    /// Programs carry the mark of the chat they were started from. As long as that chat may be open, they aren't left over.
    @Test func knowsWhoseProgramsAreWhose() throws {
        let app = home.url.path + "/Documents/app", id = "019b5f3c-1111-7222-8333-944455556666", gone = "99999999-9999-4999-8999-999999999999"
        func server(_ pid: pid_t, _ agent: String, _ session: String) -> Proc {
            Proc(pid: pid, parent: 1, started: .now - 3600, path: "/opt/homebrew/bin/node", arguments: ["node", app + "/node_modules/.bin/vite"], folder: app, mark: AgentMark(agent: agent, session: session), memory: 1 << 20)
        }
        let own = server(700, "Codex", id), left = server(701, "Codex", gone), claudes = server(702, "Claude Code", gone)
        let codex = program(601, 1, "/opt/homebrew/bin/codex", ["codex"], folder: app, terminal: true)
        let chat = try codexChat("2026-12-27T07-32-39-" + id, ["task_complete"], folder: app)
        let found = scan([codex, own, left, claudes], files: [601: [chat]])
        #expect(found.sessions.first?.programs.flatMap(\.processes).map(\.pid).sorted() == [601, 700])
        #expect(found.leftovers.flatMap(\.processes).map(\.pid).sorted() == [701, 702])
        // Nobody can see which chat this one has open, so it may be any.
        #expect(scan([codex, own, left, claudes]).leftovers.map(\.id) == found.leftovers.filter { $0.processes.contains { $0.pid == 702 } }.map(\.id))
        // The same for Claude Code without a record, in a terminal or started by a script.
        try record("idle")
        let others = [program(502, 1, "/Users/sam/.local/share/claude/versions/2.1.3", ["claude"], folder: app, terminal: true), program(502, 1, "/usr/local/bin/claude", ["claude", "-p", "Fix it"], folder: app)]
        for other in others { #expect(scan([editor, claude, other, left, claudes]).leftovers.flatMap(\.processes).map(\.pid) == [701], "\(other)") }
        // Chrome keeps a helper open that never starts anything.
        let helper = program(502, 1, "/usr/local/bin/claude", ["claude", "--chrome-native-host"], folder: "/")
        #expect(scan([editor, claude, helper, left, claudes]).leftovers.count == 2)
    }

    @Test func closesOnlyWhatSaysItHasFinished() throws {
        let app = home.url.path + "/Documents/app"
        let inTerminal = program(500, 1, "/usr/local/bin/claude", ["claude"], folder: app, terminal: true)
        var busy = inTerminal
        busy.isBusy = true
        try record("idle")
        #expect(scan([inTerminal]).sessions.first?.canClose == true)
        // Older versions don't say what they're doing, and newer ones may have other words for it.
        for text in [#""x":1"#, #""status":"thinking""#] {
            try home.file(".claude/sessions/500.json", text: #"{"pid":500,"sessionId":"\#(session)","cwd":"\#(app)",\#(text)}"#)
            for (one, state) in [(inTerminal, AgentSession.State.quiet), (busy, .working)] {
                let found = scan([one]).sessions.first
                #expect(found?.state == state && found?.canClose == false)
            }
        }
        // Codex has had two names for the same thing.
        let codex = program(601, 1, "/opt/homebrew/bin/codex", ["codex"], folder: app, terminal: true)
        func look(_ events: [String]) throws -> AgentSession? { scan([codex], files: [601: [try codexChat("1", events, folder: app)]]).sessions.first }
        #expect(try look(["turn_started"])?.state == .working && look(["turn_started", "turn_complete"])?.canClose == true)
        // One that never says when it starts and ends hasn't said that it's done.
        let words = try look([#"{"type":"message","role":"assistant"}"#])
        #expect(words?.state == .quiet && words?.canClose == false)
        #expect(try look([])?.canClose == true)
    }

    @Test func namesTheProjectOfEveryCopy() throws {
        try home.file(".codex/worktrees/1f2e/shop/.git", text: "gitdir: \(home.url.path)/Documents/web shop/.git/worktrees/shop\n")
        try home.file(".codex/worktrees/1f2e/shop/src/a.ts", text: "")
        try home.file("Documents/web shop/library/.git", text: "gitdir: ../.git/modules/library\n")
        try home.file("Documents/app/.claude/worktrees/x/.git", text: "gitdir: ../../../.git/worktrees/x\n")
        for (path, name) in [(".codex/worktrees/1f2e/shop/src", "web shop"), ("Documents/web shop/library", "library"), ("Documents/app/.claude/worktrees/x", "app"), ("Documents/app/.claude/worktrees/gone", "app"), ("Documents/app/src", "src"), ("", "Home folder")] {
            #expect(AgentScan.projectName(path.isEmpty ? home.url : home.url.appending(path: path), home: home.url) == name, "\(path)")
        }
    }

    @Test func showsWhatEachAgentUses() throws {
        try record("idle")
        let app = home.url.path + "/Documents/app"
        func one(_ pid: pid_t, _ parent: pid_t, _ path: String, _ arguments: [String], mb: Int64, cpu: Double, child: Double = 0, terminal: Bool = false) -> Proc {
            Proc(pid: pid, parent: parent, started: start, path: path, arguments: arguments, folder: app, memory: mb << 20, cpu: cpu, childCPU: child, terminal: terminal ? "/dev/ttys001" : nil)
        }
        let start = Date.now - 3600
        func look(_ agent: Double, _ child: Double, _ server: Double, at seconds: Double) -> ProcessTable {
            ProcessTable([editor, one(500, 400, "/usr/local/bin/claude", ["claude"], mb: 400, cpu: agent, child: child, terminal: true),
                          one(600, 500, "/opt/homebrew/bin/node", ["node", app + "/node_modules/.bin/next", "dev"], mb: 700, cpu: server),
                          one(601, 600, "/opt/homebrew/bin/node", ["node", app + "/node_modules/.bin/next", "dev"], mb: 300, cpu: 0),
                          one(602, 500, "/bin/zsh", ["zsh"], mb: 2, cpu: 0)], taken: seconds)
        }
        // In ten seconds the agent used 1, its server 5, and builds that have ended since used 4.
        let scan = AgentScan(home: home.url, table: look(11, 24, 15, at: 110), before: look(10, 20, 10, at: 100), ports: { $0 == 600 ? [AppCore.Port(number: 3000, inUse: true)] : [] })
        let agent = try #require(scan.sessions.first)
        #expect(abs(agent.load - 1) < 0.001)
        #expect(agent.memory == 1402 << 20)
        #expect(agent.programs.map(\.name) == ["next dev", "Claude Code", "zsh"])
        #expect(agent.programs[0].ports == [3000] && agent.programs[0].processes.count == 2)
        #expect(agent.programs[0].canStop && !agent.programs[1].canStop)
        #expect(scan.members == [500, 600, 601, 602])
        // Finished and in a terminal, so it can be closed. One in an editor, or at work, can't.
        #expect(agent.canClose)
        // What it runs may still be at a job: something that keeps the processor busy, or that it started with its own tools, however quiet. Closing the agent would end that.
        let all = Array(look(0, 0, 0, at: 0).all.values)
        #expect(self.scan(all.map { p in var p = p; p.isBusy = p.pid == 600; return p }).sessions.first?.canClose == false)
        let job = Proc(pid: 603, parent: 500, started: start, path: "/bin/sleep", arguments: ["sleep", "600"], folder: app, mark: AgentMark(agent: "Claude Code", session: session))
        #expect(self.scan(all + [job]).sessions.first?.canClose == false)
        try record("busy")
        #expect(self.scan(Array(look(0, 0, 0, at: 0).all.values)).sessions.first?.canClose == false)
    }

    @Test func countsHelpersOnceWhenTheyEnd() {
        func p(_ pid: pid_t, _ cpu: Double, _ child: Double = 0) -> Proc { Proc(pid: pid, parent: 1, started: Date(timeIntervalSince1970: 0), path: "/x", cpu: cpu, childCPU: child) }
        // A helper had used 6 of its 8 seconds before the first look, so only 2 are new.
        #expect(ProcessTable.load([p(1, 1, 8)], since: [p(1, 1), p(2, 6)], over: 10) == 0.2)
        // One that ended without its starter noticing doesn't take away from the rest.
        #expect(ProcessTable.load([p(1, 3)], since: [p(1, 1), p(2, 50)], over: 10) == 0.2)
        #expect(ProcessTable.load([p(1, 3)], since: [p(1, 1)], over: 0) == 0)
    }

    @Test func listsTheOtherServers() throws {
        try record("idle")
        let app = home.url.path + "/Documents/app"
        let mine = program(700, 1, "/opt/homebrew/bin/node", ["node", app + "/node_modules/.bin/vite"], folder: app)
        let base = program(701, 1, "/opt/homebrew/opt/postgresql@17/bin/postgres", ["postgres", "-D", "x"], folder: "/opt/homebrew/var")
        let worker = program(702, 701, "/opt/homebrew/opt/postgresql@17/bin/postgres", ["postgres: writer"], folder: "/opt/homebrew/var")
        let models = program(703, 1, "/Applications/Ollama.app/Contents/Resources/ollama", ["ollama", "serve"])
        let chat = program(704, 1, "/Applications/Slack.app/Contents/MacOS/Slack")
        let system = program(705, 1, "/usr/libexec/rapportd")
        let own = program(706, 500, "/opt/homebrew/bin/node", ["node", "x.js"], folder: app)
        // Docker keeps everything in a virtual machine that macOS runs for it.
        let docker = program(707, 1, "/Applications/Docker.app/Contents/MacOS/com.docker.backend", folder: home.url.path + "/Library/Containers/docker/Data")
        let machine = program(708, 1, "/System/Library/Frameworks/Virtualization.framework/VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine")
        // An extension's helper, and a server from the editor's terminal.
        let helper = program(709, 400, "/opt/homebrew/bin/node", ["node", "language-server.js"], folder: app)
        let typed = program(710, 400, "/opt/homebrew/bin/node", ["node", app + "/node_modules/.bin/astro", "dev"], folder: app, terminal: true)
        // Python comes packed as an app, but it isn't one.
        let python = program(711, 1, "/opt/homebrew/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python", ["python3", "-m", "http.server", "8000"], folder: app)
        let stranger = program(712, 1, "/Users/sam/.local/share/claude/versions/2.1.3", ["claude"], folder: app, terminal: true)
        func open(_ n: Int) -> [AppCore.Port] { [AppCore.Port(number: n, inUse: false)] }
        let found = scan([editor, claude, mine, base, worker, models, chat, system, own, docker, machine, helper, typed, python, stranger],
                         ports: [700: open(5173), 701: open(5432), 703: open(11434), 704: open(50000), 705: open(50001), 706: open(4000), 707: open(54322), 709: open(49207), 710: open(4321), 711: open(8000), 712: open(49342)],
                         owner: [708: "/Applications/Docker.app"]).servers
        #expect(found.map(\.name) == ["astro dev", "vite", "postgres", "http.server", "Ollama", "Docker"])
        #expect(found.map(\.ports) == [[4321], [5173], [5432], [8000], [11434], [54322]])
        // Databases may have work in memory, so those are only shown.
        #expect(found.map(\.canStop) == [true, true, false, true, false, false])
        #expect(found.map(\.processes.count) == [1, 1, 2, 1, 1, 2])
        #expect(found.map(\.project) == ["app", "app", nil, "app", nil, nil])
    }

    @Test func measuresRealPrograms() async throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Starts one short helper after another, like a build. Each is gone before it could be seen.
        shell.arguments = ["-c", "while true; do /usr/bin/awk 'BEGIN { for (i = 0; i < 900000; i++) x += i }'; done"]
        try shell.run()
        defer { shell.terminate() }
        var load = 0.0
        // On a busy Mac, it may hardly get a turn. Then it's measured again.
        for _ in 0..<10 where load <= 0.15 {
            try await Task.sleep(for: .milliseconds(300))
            let first = ProcessTable.current()
            try await Task.sleep(for: .seconds(1.2))
            let second = ProcessTable.current(after: first)
            load = ProcessTable.load(second.tree(shell.processIdentifier), since: first.tree(shell.processIdentifier), over: second.taken - first.taken)
            #expect(second.all[getpid()] != nil)
        }
        #expect(load > 0.15 && load < 1.5, "\(load)")
    }

    @Test func closesOnlyFinishedAgents() async throws {
        let (sleep, one) = try start("/bin/sleep", ["600"])
        func session(_ canClose: Bool) -> AgentSession {
            AgentSession(id: "x", agent: "Claude Code", folder: home.url, name: "x", state: .idle, since: nil, pid: sleep.processIdentifier, programs: [one], canClose: canClose)
        }
        #expect(await AgentScan.close(session(false), wait: 1) == .skipped("It isn’t finished"))
        #expect(sleep.isRunning)
        #expect(await AgentScan.close(session(true), wait: 60) == .done)
        #expect(await AgentScan.stop(Program(processes: one.processes, name: "db", project: nil, ports: [], canStop: false), wait: 1) == .skipped("It may hold unsaved work"))
    }

    /// With `says`, it waits until the program has written something, by which it says that it's ready.
    func start(_ tool: String, _ arguments: [String], says: Bool = false) throws -> (Process, Program) {
        let p = Process(), words = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardInput = Pipe()
        p.standardOutput = says ? words : FileHandle.nullDevice
        try p.run()
        if says { _ = words.fileHandleForReading.availableData } else { usleep(300_000) }
        let read = try #require(ProcessTable.read(p.processIdentifier))
        return (p, Program(processes: [read], name: "test", project: nil, ports: []))
    }

    @Test func stopsPolitelyAndNeverForces() async throws {
        let (sleep, one) = try start("/bin/sleep", ["600"])
        #expect(await AgentScan.stop(one, wait: 60) == .done)
        try await eventually { !sleep.isRunning }
        #expect(sleep.terminationReason == .uncaughtSignal && sleep.terminationStatus == SIGTERM)
        #expect(await AgentScan.stop(one, wait: 1) == .skipped("Already stopped"))
        let (stubborn, two) = try start("/bin/sh", ["-c", "trap '' TERM; echo ready; while true; do sleep 0.2; done"], says: true)
        #expect(await AgentScan.stop(two, wait: 1) == .failed("It didn’t stop when asked"))
        #expect(stubborn.isRunning)
        kill(stubborn.processIdentifier, SIGKILL)
        // The same number, but another program by now.
        let (other, three) = try start("/bin/sleep", ["600"])
        let p = three.processes[0]
        let old = Program(processes: [Proc(pid: p.pid, parent: 1, started: p.started - 100, path: p.path)], name: "old", project: nil, ports: [])
        #expect(await AgentScan.stop(old, wait: 1) == .skipped("Already stopped"))
        #expect(other.isRunning)
        other.terminate()
    }

    @Test func knowsWhatIsMeantToGoOn() async throws {
        let (job, _) = try start("/usr/bin/nohup", ["/bin/sleep", "600"]), (sleep, _) = try start("/bin/sleep", ["600"])
        try await eventually { Proc.goesOn(job.processIdentifier) }
        #expect(!Proc.goesOn(sleep.processIdentifier))
        job.terminate()
        sleep.terminate()
        try await eventually { !sleep.isRunning }
        #expect(!Proc.goesOn(sleep.processIdentifier))
    }

    @Test func leavesAServerAloneWhileSomeoneIsConnected() async throws {
        let port = "\(Int.random(in: 42000...48000))"
        let (server, found) = try start("/usr/bin/nc", ["-l", "127.0.0.1", port])
        try await eventually { AppCore.Port.of(server.processIdentifier).map(\.number) == [Int(port)!] }
        let (visitor, _) = try start("/usr/bin/nc", ["127.0.0.1", port])
        try await eventually { AppCore.Port.reachesOut(visitor.processIdentifier) }
        #expect(await AgentScan.stop(found, wait: 1) == .skipped("Someone is using it"))
        #expect(server.isRunning)
        #expect(!AppCore.Port.reachesOut(server.processIdentifier))
        visitor.terminate()
        server.terminate()
    }

    @Test func roomForMore() {
        func room(_ used: Double, _ load: Double, _ pressure: Pressure = .normal) -> Room {
            Room(memory: MemorySnapshot(total: 16 << 30, used: Int64(used * 1073741824), swap: 0, pressure: pressure), sessions: [], load: load, cores: 8)
        }
        #expect(room(8, 1).more == 4 && room(15.5, 1).more == 0 && room(4, 9.5).more == 0 && room(4, 9.5).limit == .processor)
        #expect(room(8, 1, .critical).more == 0)
    }
}

@Suite struct SizeTests {
    @Test func countsSharedFilesOnce() throws {
        let home = try FakeHome()
        try home.file("a/one.bin", kb: 4096)
        #expect(clonefile(home.url.path + "/a/one.bin", home.url.path + "/a/two.bin", 0) == 0)
        try home.file("outside.bin", kb: 4096)
        #expect(clonefile(home.url.path + "/outside.bin", home.url.path + "/a/three.bin", 0) == 0)
        try home.file("b/four.bin", kb: 2048)
        #expect(link(home.url.path + "/b/four.bin", home.url.path + "/a/four.bin") == 0)
        try home.fm.createSymbolicLink(atPath: home.url.path + "/a/link", withDestinationPath: home.url.path + "/b")
        let size = try #require(TrueSize.of(home.url.appending(path: "a")))
        #expect((4_194_304...4_300_000).contains(size))
        #expect(TrueSize.of(home.url.appending(path: "none")) == nil)
        #expect(TrueSize.of(home.url.appending(path: "a"), within: -1) == nil)
    }
}

@Suite struct PlaceTests {
    @Test func knowsWhatALostMacWouldTake() throws {
        let home = URL(fileURLWithPath: "/Users/sam")
        #expect(BackupPlace(home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Work"), home: home) == .cloud("iCloud Drive"))
        #expect(BackupPlace(home.appending(path: "Library/CloudStorage/GoogleDrive-sam@example.com/My Drive"), home: home) == .cloud("Google Drive"))
        #expect(BackupPlace(home.appending(path: "Library/CloudStorage/Dropbox"), home: home) == .cloud("Dropbox"))
        #expect(BackupPlace(URL(fileURLWithPath: "/Volumes/Sam’s disk/Backups"), home: home) == .otherDisk("Sam’s disk"))
        #expect(BackupPlace(home.appending(path: "Documents/Backups"), home: home) == .sameDisk("Backups"))
        #expect(!BackupPlace(home.appending(path: "Documents/Backups"), home: home).isSafe)
    }
}
