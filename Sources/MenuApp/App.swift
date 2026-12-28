import AppKit
import AppCore

extension Services {
    static let live = Services(
        space: { DiskSpace.current() },
        memory: { MemorySnapshot.current() },
        processor: { [reader = ProcessorReader()] in reader.look() },
        load: { Room.processorLoad() },
        apps: { await Engine.shared.apps().filter { $0.bundlePath != Bundle.main.bundlePath } },
        quit: { await AppQuitter.quit($0) },
        agents: { await Engine.shared.agents() },
        show: { await AgentWindow.show($0) },
        projects: { await Engine.shared.projects(fully: $0) },
        detail: { await Engine.shared.detail($0) },
        dismiss: { await Engine.shared.dismiss($0) },
        code: { try? KeyStore.loadOrMake().code },
        opens: { await Engine.shared.opens($0) },
        scan: { await Engine.shared.scan(chatAgeDays: $0, foldersInUse: $1) },
        simulators: { await Engine.shared.simulators() },
        upkeep: { await Engine.shared.tidyOwnFiles(free: $0) },
        versionSize: { await Engine.shared.versionSize() },
        deleteVersions: { await Engine.shared.deleteVersions() },
        perform: { await Engine.shared.perform($0, $1, started: $2, finished: $3) }
    )
}

@MainActor
enum AppQuitter {
    /// Asks politely, so the app can offer to save. Never forces it.
    static func quit(_ usage: AppUsage) async -> Bool {
        guard usage.canQuit, let bundle = usage.bundlePath else { return false }
        let matches = NSWorkspace.shared.runningApplications.filter { $0.bundleURL.map { AppUsage.bundle($0.path + "/") == bundle } ?? false }
        guard let app = matches.first(where: { $0.bundleURL?.path == bundle }) ?? matches.first(where: { $0.activationPolicy == .regular }) else { return false }
        app.terminate()
        for _ in 0..<40 {
            if app.isTerminated { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel(preferences: Preferences(), services: .live)
    private var menuBar: MenuBar?
    private var watcher: Watcher?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menuBar = MenuBar(model: model)
        self.menuBar = menuBar
        Notifier.shared.onOpen = { [model] notice, agent in
            Task {
                // A message from an agent leads to it. If it's gone, the list shows what's there now.
                if let agent, await model.show(agent: agent) { return }
                // A click on an older message can also be what starts the app.
                await menuBar.isReady()
                menuBar.open(at: notice.page)
            }
        }
        ShortcutListener.shared.onPress = { menuBar.toggle() }
        ShortcutListener.shared.listen(for: model.preferences.shortcut)
        let watcher = Watcher(model: model) { await Notifier.shared.send($0) } withdraw: { Notifier.shared.withdraw($0) }
        self.watcher = watcher
        Engine.onLoss = { rescue in Task { @MainActor in await watcher.lost(rescue) } }
        Notifier.shared.start()
        Task {
            await Engine.shared.clearInterrupted()
            watcher.start()
            if model.preferences.hasStarted {
                await model.refreshAgents()
                // Right after the Mac has started, everything wants the processor at once.
                if ProcessInfo.processInfo.systemUptime < 300 { try? await Task.sleep(for: .seconds(60)) }
                // From here on versions are kept. The disk is only looked through when the panel is opened.
                await model.refreshProjects()
                await model.upkeep()
            } else {
                // The first time, the panel opens by itself. Otherwise nobody would know where the app is.
                await menuBar.isReady()
                if !model.isOpen { menuBar.open() }
            }
            await watcher.checkDisk()
        }
    }

    /// A double click on a backup. That can also be what starts the app, and then this comes before everything else.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let file = urls.first(where: { $0.pathExtension == Product.fileType }) else { return }
        Task {
            while menuBar == nil { try? await Task.sleep(for: .milliseconds(50)) }
            await menuBar?.isReady()
            await model.choose(file)
            menuBar?.open(at: .unpack)
        }
    }

    /// Opening the app again from Finder shows the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menuBar?.open()
        return false
    }
}

/// How long something took, and how much processor time it cost.
private func timed<T>(_ name: String, _ work: () async -> T) async -> T {
    func spent() -> Double {
        [RUSAGE_SELF, RUSAGE_CHILDREN].reduce(0) { sum, who in
            var u = rusage()
            getrusage(who, &u)
            return sum + Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000
        }
    }
    let start = Date.now, before = spent()
    let result = await work()
    print("⏱ \(name): \(Date.now.timeIntervalSince(start).formatted(.number.precision(.fractionLength(2)))) s, \((spent() - before).formatted(.number.precision(.fractionLength(2)))) s of processor time")
    return result
}

/// `--scan` prints what the panel would show. It changes nothing.
func printScan() async {
    if let s = DiskSpace.current() { print("Disk \(formatBytes(s.free)) free of \(formatBytes(s.total))") }
    _ = await timed("agents, first look") { await Engine.shared.agents() }
    try? await Task.sleep(for: .seconds(1.1))
    let agents = await timed("agents") { await Engine.shared.agents() }
    if let m = MemorySnapshot.current() {
        let room = Room(memory: m, sessions: agents.sessions, load: Room.processorLoad(), cores: ProcessInfo.processInfo.activeProcessorCount)
        print("Memory \(formatMemory(m.used)) of \(formatMemory(m.total)), swap \(formatMemory(m.swap)), pressure \(m.pressure). Room for \(room.more) more (\(room.limit))")
    }
    let reader = ProcessorReader(), cores = ProcessInfo.processInfo.activeProcessorCount
    try? await Task.sleep(for: .seconds(1.1))
    if let p = reader.look() { print("Processor \(formatShare(p.share)) of \(p.cores) cores, \(p.heat), graphics \(p.graphics.map(formatShare) ?? "?"), battery \(p.battery.map { "\(formatShare($0.share)), \($0.left.map(formatSpan) ?? "plugged in or unknown")" } ?? "none")") }
    for a in agents.sessions {
        print("  agent: \(a.name) [\(a.agent)] \(a.state) \(formatMemory(a.memory)), \(formatShare(a.load / Double(cores))), since \(formatAgo(a.since)), in \(a.app ?? "no app")\(a.canClose ? ", can be closed" : "")")
        for g in a.programs.prefix(4) { print("      \(g.name) ×\(g.processes.count): \(formatMemory(g.memory)), \(formatShare(g.load / Double(cores)))\(g.ports.isEmpty ? "" : ", ports \(g.ports)")") }
    }
    for l in agents.leftovers { print("  left running: \(l.name), \(leftoverText(l)), \(formatMemory(l.memory))") }
    for s in agents.servers { print("  server: \(s.name) \(s.ports) \(s.project ?? "") \(formatMemory(s.memory))\(s.canStop ? "" : ", shown only")") }
    _ = await timed("apps, first look") { await Engine.shared.apps() }
    for a in await timed("apps", { await Engine.shared.apps() }).sorted(by: { $0.bytes > $1.bytes }).prefix(6) { print("  app: \(a.name) \(formatMemory(a.bytes)), \(formatShare(a.load / Double(cores)))") }
    let list = await timed("projects") { await Engine.shared.projects(watching: false) }, projects = list.projects
    if !list.unread.isEmpty { print("Couldn't read: \(list.unread.map(\.path))") }
    print("Time Machine: \(list.hasTimeMachine)")
    print("Projects \(projects.count), not backed up \(projects.filter(\.needsBackup).count)")
    for p in projects where p.needsBackup { print("  \(p.name): \(workText(p))") }
    let files = await timed("disk") { await Engine.shared.scan(chatAgeDays: 7, foldersInUse: agents.foldersInUse) }
    let simulators = await timed("simulators") { await Engine.shared.simulators() }
    for category in (files + simulators).sorted(by: { $0.bytes > $1.bytes }) {
        print("[\(category.tier == .safe ? "safe" : "check first")] \(category.name): \(formatBytes(category.bytes))")
        for item in category.items { print("    \(item.name): \(formatBytes(item.bytes))", item.detail ?? "", item.blocked.map { "(\($0))" } ?? "") }
    }
}
