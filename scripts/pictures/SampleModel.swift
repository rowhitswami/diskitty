import Foundation
import AppCore
#if canImport(MenuApp)
@testable import MenuApp
#endif

/// A panel that shows the sample Mac, as if it had been watching for a while. Its settings go into a throwaway folder.
@MainActor func model(of mac: SampleMac, settings: URL, diskBefore: [Double] = [350, 352, 351, 361, 364, 370, 376], hasHistory: Bool = true) async -> AppModel {
    let store = UserDefaults(suiteName: settings.appending(path: UUID().uuidString).path)!
    var disk = Trend(keep: 7 * 86400, spacing: 3600)
    for (i, size) in diskBefore.enumerated() { disk.add(Int64(size * 1e9), at: .now - Double(diskBefore.count - i) * 86400) }
    store.set(try? JSONEncoder().encode(disk), forKey: "diskTrend")
    store.set(true, forKey: "hasStarted")
    store.set(FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Mobile Documents/com~apple~CloudDocs", forKey: "backupFolder")
    if hasHistory {
        var ledger = Ledger()
        for (days, size, part) in [(44.0, 14.0, 2), (36, 9, 1), (28, 22, 2), (15, 31, 1), (9, 6, 2), (1, 18, 1)] {
            let kind = Samples.parts[part], item = Item(id: "all", name: kind.name, bytes: Int64(size * 1e9), action: .simulator(udid: "all"))
            ledger.record([CleanResult(item: item, outcome: .done)], in: [AppCore.Category(id: kind.id, name: kind.name, note: "", tier: .safe, items: [item])], measured: item.bytes, at: .now - days * 86400)
        }
        let backups = Samples.projects.map { Item(id: $0.id, name: $0.name, bytes: 0, action: .backUp($0)) }, stops = Samples.leftovers.map { Item(id: $0.id, name: $0.name, bytes: $0.memory, action: .stop($0)) }
        ledger.record((backups + stops).map { CleanResult(item: $0, outcome: .done) }, in: [], measured: 0, at: .now)
        store.set(try? JSONEncoder().encode(ledger), forKey: "ledger")
    }
    let model = AppModel(preferences: Preferences(store: store), services: Services(
        space: { DiskSpace(total: 494_000_000_000, free: mac.free) }, memory: { mac.memory }, processor: { mac.processor }, load: { mac.load },
        apps: { Samples.apps }, quit: { _ in true }, agents: { AgentScan(sessions: mac.agents, leftovers: mac.leftovers, servers: mac.servers, foldersInUse: []) }, show: { _ in },
        projects: { _ in mac.projects }, detail: { _ in Samples.detail }, dismiss: { _ in }, code: { Samples.code }, opens: { _ in mac.opensBackups },
        scan: { _, _ in mac.parts }, simulators: { [] }, upkeep: { _ in }, versionSize: { 1_240_000_000 }, deleteVersions: {},
        perform: { items, _, started, finished in
            var results: [CleanResult] = []
            for item in items {
                await started(item)
                results.append(CleanResult(item: item, outcome: .done))
                await finished(results.last!)
            }
            // In the sample, only what takes space on the disk is a simulator.
            mac.free += items.reduce(0) { if case .simulator = $1.action { $0 + $1.bytes } else { $0 } }
            return results
        }), store: store)
    // The last hour of the Mac, and the last minutes of each agent.
    let (memory, processor, agents) = (mac.memory, mac.processor, mac.agents)
    for i in 0..<60 {
        let wave = sin(Double(i) / 9) * 0.5 + Double(i) / 45 - 1.4
        mac.memory = MemorySnapshot(total: memory.total, used: memory.used + Int64(wave * 1_073_741_824), swap: memory.swap - Int64((0.5 - Double(i) / 120) * 1_073_741_824), pressure: memory.pressure)
        mac.processor = ProcessorSnapshot(share: 0.45 + sin(Double(i) / 5) * 0.2 + Double(i % 7) / 60, cores: processor.cores)
        model.sample(at: .now - Double(60 - i) * 50)
    }
    (mac.memory, mac.processor) = (memory, processor)
    model.sample()
    model.isOpen = true
    for i in (1..<12).reversed() {
        mac.agents = agents.enumerated().map { n, agent in
            let wave = agent.state == .working ? 0.35 + 0.65 * abs(sin(Double(i * (n + 2)) * 0.9 + Double(n))) : agent.state == .asking && i > 4 ? 14 : 1
            return AgentSession(id: agent.id, agent: agent.agent, folder: agent.folder, name: agent.name, task: agent.task, state: agent.state, since: agent.since, question: agent.question, pid: agent.pid, programs: agent.programs, load: agent.load * wave * 1.3, place: agent.place, canClose: agent.canClose)
        }
        await model.refreshAgents(at: .now - Double(i) * 20)
    }
    mac.agents = agents
    await model.refreshAgents()
    await model.scan()
    await model.refreshApps()
    return model
}

/// Leads through every page and state worth looking at.
@MainActor func tour(settings: URL, everything: Bool = true, _ look: (_ name: String, _ panel: AppModel) async -> Void) async {
    let panel = await model(of: SampleMac(), settings: settings)
    for (name, page) in [("agents", AppModel.Page.agents), ("memory", .memory), ("disk", .disk), ("backup", .backup)] + (everything ? [("processor", .processor), ("history", .history), ("settings", .settings), ("code", .code)] : []) {
        panel.go(page)
        await look(name, panel)
    }
    panel.openAgents = ["Landing page"]
    panel.go(.agents)
    await look("open", panel)
    panel.openAgents = []
    await panel.open(Samples.projects[1])
    await look("project", panel)
    panel.go(.disk)
    panel.reviewClear()
    await look("clear", panel)
    await panel.perform()
    await look("cleared", panel)
    guard everything else { return }

    panel.leavePlan()
    panel.go(.agents)
    panel.reviewTidyUp()
    await look("ask", panel)
    await panel.perform()
    await look("done", panel)
    panel.leavePlan()
    panel.go(.disk)
    panel.expanded = ["npm", "runtimes"]
    await look("disk-open", panel)

    // One agent and nothing to do.
    let calm = SampleMac()
    (calm.agents, calm.leftovers, calm.servers, calm.parts) = ([calm.agents[3]], [], [], [])
    calm.projects = ProjectList(projects: [Samples.projects[4], Samples.projects[5]])
    let quiet = await model(of: calm, settings: settings, hasHistory: false)
    for (name, page) in [("calm-agents", AppModel.Page.agents), ("calm-disk", .disk), ("calm-backup", .backup), ("calm-history", .history)] {
        quiet.go(page)
        await look(name, quiet)
    }

    // Everything is short, and the Mac is hot.
    let full = SampleMac()
    (full.free, full.load) = (12_000_000_000, 30)
    full.memory = MemorySnapshot(total: 16 << 30, used: gigabytes(15.3), swap: gigabytes(9.1), pressure: .critical)
    full.processor = ProcessorSnapshot(share: 0.98, cores: 10, heat: .hot, graphics: 0.4, battery: Battery(share: 0.14, isPluggedIn: false, left: 1500))
    let tight = await model(of: full, settings: settings, diskBefore: [440, 444, 452, 460, 471, 480, 482])
    for (name, page) in [("tight-memory", AppModel.Page.memory), ("tight-processor", .processor), ("tight-disk", .disk)] {
        tight.go(page)
        await look(name, tight)
    }

    // An agent deleted a project's files. Then a backup from another Mac is opened, and the app starts for the first time.
    let lost = SampleMac()
    lost.projects.rescues = [Samples.rescue]
    lost.opensBackups = false
    let last = await model(of: lost, settings: settings)
    last.go(.backup)
    await look("lost", last)
    last.review(Samples.rescue)
    await look("put-back", last)
    last.leavePlan()
    await last.choose(URL(fileURLWithPath: "/Volumes/Backup/Blog.\(Product.fileType)"))
    await look("unpack", last)
    last.preferences.hasStarted = false
    last.go(.welcome)
    await look("welcome", last)
}
