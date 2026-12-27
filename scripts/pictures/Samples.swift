import Foundation
import AppCore
#if canImport(MenuApp)
@testable import MenuApp
#endif

// A made-up Mac: five agents, seven projects, and a few things to clear. The pictures on the website are taken of it, and the tests go through every page of it.

/// The sample names in the language of the picture. What isn't there stays in English.
nonisolated(unsafe) var sampleNames: [String: String] = [:]
private func t(_ name: String) -> String { sampleNames[name] ?? name }

private let documents = URL(fileURLWithPath: "/Users/sam/Documents")
private func folder(_ name: String) -> URL { documents.appending(path: t(name)) }
func gigabytes(_ n: Double) -> Int64 { Int64(n * 1_073_741_824) }

/// Everything the panel asks about, for a test to change.
final class SampleMac: @unchecked Sendable {
    var free: Int64 = 118_000_000_000
    var memory = MemorySnapshot(total: 16 << 30, used: gigabytes(12.9), swap: gigabytes(4.2), pressure: .normal)
    var processor = ProcessorSnapshot(share: 0.71, cores: 10, heat: .warm, graphics: 0.17, battery: Battery(share: 0.64, isPluggedIn: false, left: 7800))
    var load = 3.0
    var agents = Samples.agents
    var leftovers = Samples.leftovers
    var servers = Samples.servers
    var parts = Samples.parts
    var projects = ProjectList(projects: Samples.projects, putAway: Samples.putAway)
    var opensBackups = true
}

enum Samples {
    // MARK: Agents

    private static func program(_ name: String, _ megabytes: Double, load: Double = 0, count: Int = 1, ports: [Int] = [], hours: Double = 1, canStop: Bool = true, in project: String? = nil) -> Program {
        let first = Int32(name.unicodeScalars.reduce(7) { ($0 * 31 + Int($1.value)) % 30_000 }) + 1000
        let processes = (0..<count).map { i in
            var p = Proc(pid: first + Int32(i), parent: 1, started: .now - hours * 3600, path: "/opt/homebrew/bin/node", arguments: ["node", name], memory: Int64(megabytes * 1_048_576) / Int64(count))
            p.load = load / Double(count)
            return p
        }
        return Program(processes: processes, name: name, project: project.map(t), ports: ports, canStop: canStop)
    }

    private static func agent(_ project: String, _ state: AgentSession.State, minutes: Double, _ agent: String = "Claude Code", task: String, question: String? = nil, canClose: Bool = false, _ programs: [Program]) -> AgentSession {
        AgentSession(id: project, agent: agent, folder: folder(project), name: t(project), task: t(task), state: state, since: .now - minutes * 60, question: question.map(t), pid: 1, programs: programs,
                     load: programs.reduce(0) { $0 + $1.load }, place: AgentPlace(app: "/Applications/Visual Studio Code.app"), canClose: canClose)
    }

    static var agents: [AgentSession] {
        [
            agent("Recipe app", .asking, minutes: 12, task: "Offline mode", question: "Should saved recipes stay on the phone after signing out?", [
                program("Claude Code", 520, load: 0.02, canStop: false), program("vite dev", 410, load: 0.1, count: 2, ports: [5173]), program("playwright-mcp", 190),
            ]),
            agent("Budget sheet", .working, minutes: 26, task: "Import bank files", [
                program("Claude Code", 690, load: 0.5, canStop: false), program("vitest", 1050, load: 0.9, count: 5),
            ]),
            agent("Photo sorter", .working, minutes: 9, "Codex", task: "Find duplicates", [
                program("Codex", 240, load: 0.3, canStop: false), program("python3", 680, load: 0.6, count: 2),
            ]),
            agent("Landing page", .working, minutes: 4, task: "New pricing section", [
                program("Claude Code", 610, load: 0.6, canStop: false), program("next dev", 1240, load: 2.8, count: 3, ports: [3000]), program("Google Chrome for Testing", 420, load: 0.7, count: 7, canStop: false),
                program("tsserver", 84, load: 0.02), program("zsh", 3), program("caffeinate", 2),
            ]),
            agent("Blog", .idle, minutes: 130, task: "Dark theme", canClose: true, [
                program("Claude Code", 470, canStop: false), program("github-mcp-server", 140),
            ]),
        ]
    }

    static var leftovers: [Program] { [program("vite dev", 410, count: 2, ports: [5174], hours: 5, in: "Recipe app"), program("next dev", 204, ports: [3001], hours: 27, in: "Landing page")] }
    static var servers: [Program] { [program("postgres", 96, load: 0.01, count: 7, ports: [5432], hours: 71, canStop: false), program("Ollama", 1320, count: 2, ports: [11434], hours: 20, canStop: false)] }

    static var apps: [AppUsage] {
        func app(_ name: String, _ path: String, _ size: Double, load: Double, processes: Int) -> AppUsage { AppUsage(id: path, name: name, bundlePath: path, pid: 1, bytes: gigabytes(size), load: load, processes: processes, guests: []) }
        return [
            app("Google Chrome", "/Applications/Google Chrome.app", 3.0, load: 0.7, processes: 30),
            app("Visual Studio Code", "/Applications/Visual Studio Code.app", 2.1, load: 0.4, processes: 31),
            app("Docker", "/Applications/Docker.app", 1.9, load: 0.2, processes: 11),
            app("iTerm", "/Applications/iTerm.app", 0.41, load: 0.05, processes: 11),
            app("Finder", "/System/Library/CoreServices/Finder.app", 0.21, load: 0.01, processes: 1),
        ]
    }

    // MARK: What can go

    private static func item(_ name: String, _ size: Double, _ detail: String? = nil, blocked: String? = nil) -> Item {
        Item(id: name, name: name, detail: detail, bytes: Int64(size * 1e9), action: .simulator(udid: name), blocked: blocked, revealURL: URL(fileURLWithPath: "/tmp"))
    }
    private static func used(_ days: Double) -> String { localized("last used \(formatDay(.now - days * 86400))") }

    static var parts: [AppCore.Category] {
        [
            .init(id: "copies", name: localized("Finished agent copies"), note: localized("Saved online. Undo for 30 days"), tier: .safe, items: [
                item("fix-login", 2.4, listed([t("Recipe app"), used(5)])), item("new-header", 1.8, listed([t("Landing page"), used(7)])),
            ]),
            .init(id: "npm", name: localized("npm cache"), note: localized("Packages download again"), tier: .safe, items: [
                item(localized("Packages"), 9.2), item(localized("npx tools"), 1.9, blocked: localized("A program is using it")), item(localized("Logs"), 0.06),
            ]),
            .init(id: "derived-data", name: localized("Xcode build files"), note: localized("Next build of each app is slower"), tier: .safe, items: [item("DerivedData", 8.6)]),
            .init(id: "chrome", name: localized("Chrome cache"), note: localized("Keeps bookmarks, passwords and logins"), tier: .safe, items: [item("Chrome", 8.1, blocked: localized("Chrome is open"))]),
            .init(id: "runtimes", name: localized("Simulator systems"), note: localized("Download again in Xcode"), tier: .checkFirst, items: [
                item("iOS 27.0", 8.0, listed([localized("Build \("24A5423a")"), localized("no record of use")])), item("iOS 26.5", 8.5, listed([localized("Build \("23F77")"), used(1)])),
            ]),
            .init(id: "chats", name: localized("Old Claude Code chats"), note: localized("Unused \(7)+ days, notes are kept"), tier: .checkFirst, items: [item(t("Photo sorter"), 2.8, listed([localized("\(11) chats"), used(8)]))]),
        ]
    }

    // MARK: Projects

    private static func project(_ name: String, files: Int = 0, commits: Int = 0, branch: String = "main", backedUp hours: Double? = nil) -> ProjectState {
        let copy = WorkCopy(folder: folder(name), project: folder(name), branch: branch, head: "a", isLocked: false, changedFiles: files, commitsOnlyHere: commits, hasOnline: true, lastTouched: .now)
        return ProjectState(folder: folder(name), name: t(name), copies: [copy], commitsOnlyHere: commits, lastBackup: hours.map { .now - $0 * 3600 }, isCovered: hours != nil)
    }

    static var projects: [ProjectState] {
        [project("Landing page", files: 28), project("Blog", files: 3, commits: 5, branch: "new-theme"), project("Budget sheet", files: 12), project("Photo sorter", commits: 9),
         project("Recipe app", files: 4, commits: 1, backedUp: 2), project("Portfolio"), project("Weather widget")]
    }

    static var putAway: [CopyKeeper.Record] {
        let record = """
        {"id":"6B29FC40-CA47-1067-B31D-00DD010662DA","project":"\(folder("Recipe app").path)","folder":"/Users/sam/copies/fix-search","branch":"fix-search","head":"a","kept":[],"bytes":1800000000,"date":\(Date.now.timeIntervalSinceReferenceDate - 90000),"isDone":true}
        """
        return [try! JSONDecoder().decode(CopyKeeper.Record.self, from: Data(record.utf8))]
    }

    private static func version(_ id: Int64, hours: Double, changed: Int) -> Version { Version(id: id, date: .now - hours * 3600, changed: changed) }

    static var detail: ProjectDetail {
        let blog = folder("Blog")
        return ProjectDetail(places: [
            .init(folder: blog, name: t("Blog"), versions: [(9, 0.2, 2), (8, 0.9, 5), (7, 2.4, 11), (6, 3.1, 14), (5, 20, 19), (4, 22, 21), (3, 23, 28)].map { version($0.0, hours: $0.1, changed: $0.2) }),
            .init(folder: blog.appending(path: ".claude/worktrees/new-theme"), name: "new-theme", versions: [version(2, hours: 1.4, changed: 6)]),
        ], backups: [
            .init(project: blog.path, date: .now - 7200, fingerprint: "", file: "/System/Library/CoreServices/SystemVersion.plist", bytes: 4_600_000, leftOut: ["intro.mov"]),
            .init(project: blog.path, date: .now - 90000, fingerprint: "", file: "/Volumes/Backup/blog", bytes: 4_400_000, leftOut: []),
        ], away: ["/Volumes/Backup/blog"])
    }

    static var rescue: Rescue { Rescue(folder: folder("Blog"), project: folder("Blog"), files: 34, date: .now - 240, before: version(9, hours: 0.1, changed: 34), point: 10) }
    static let code = "7KQ4-M2XD-V9TA-R3HF-C8WN-5JYE-PB6G"
}
