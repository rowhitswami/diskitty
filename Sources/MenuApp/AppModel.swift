import Foundation
import Observation
import SwiftUI
import AppCore

typealias Category = AppCore.Category

/// The model asks for these instead of doing the work itself, so the interface can run on sample data.
struct Services: Sendable {
    var space: @Sendable () -> DiskSpace?
    var memory: @Sendable () -> MemorySnapshot?
    var processor: @Sendable () -> ProcessorSnapshot?
    var load: @Sendable () -> Double
    var apps: @Sendable () async -> [AppUsage]
    /// Asks the app to quit, as if from its own menu. False if it's still open.
    var quit: @Sendable (AppUsage) async -> Bool
    var agents: @Sendable () async -> AgentScan
    /// Brings the window an agent runs in to the front.
    var show: @Sendable (AgentSession) async -> Void
    /// With true, every project is read again, and not only the ones that changed.
    var projects: @Sendable (_ fully: Bool) async -> ProjectList
    var detail: @Sendable (ProjectState) async -> ProjectDetail
    var dismiss: @Sendable (Rescue) async -> Void
    /// The code that opens the backups, made on first use.
    var code: @Sendable () async -> String?
    /// Whether this Mac's own key opens a backup.
    var opens: @Sendable (URL) async -> Bool
    var scan: @Sendable (_ chatAgeDays: Int, _ foldersInUse: [String]) async -> [Category]
    /// Can take a minute.
    var simulators: @Sendable () async -> [Category]
    var upkeep: @Sendable (_ free: Int64) async -> Void
    var versionSize: @Sendable () async -> Int64
    var deleteVersions: @Sendable () async -> Void
    var perform: @Sendable (_ items: [Item], _ settings: JobSettings, _ started: @escaping @Sendable (Item) async -> Void,
                            _ finished: @escaping @Sendable (CleanResult) async -> Void) async -> [CleanResult]
}

/// Something the user should know about. Everything that turns a reading orange or red is explained by one of these.
struct Need: Identifiable, Equatable {
    enum Kind: String { case rescue, question, disk, memory, heat, leftovers, code, backup }
    let kind: Kind
    let title: String
    let detail: String
    /// Nil when what to do about it is right below.
    var button: String?
    let level: Level
    var id: String { kind.rawValue }

    /// Where it's shown.
    var topic: AppModel.Page {
        switch kind {
        case .question, .leftovers: .agents
        case .memory: .memory
        case .heat: .processor
        case .disk: .disk
        case .rescue, .code, .backup: .backup
        }
    }

    /// Worth opening the panel with, and a dot in the menu bar.
    var isUrgent: Bool { kind == .rescue || kind == .question || level == .act }
}

/// What the user is asked to agree to. Fixed once shown, so a later scan can't change it.
struct Plan: Equatable {
    let title: String
    let note: String
    let button: String
    var isPermanent = false
    let parts: [Category]
    let origin: AppModel.Page
    /// Says no to the question for good, instead of only closing it.
    var refusal: String?
    var rescue: Rescue?
    /// Shown above the result.
    var result: String?
    var working = localized("Tidying up")
}

@MainActor @Observable
final class AppModel {
    enum Page: Hashable {
        case agents, memory, processor, disk, backup
        case welcome, project, code, unpack, plan, history, settings

        /// The readings on top of the first view, in their order.
        static let topics: [Page] = [.agents, .memory, .processor, .disk, .backup]
    }
    enum Stage: Equatable { case asking, working, finished(freed: Int64) }
    enum ItemState: Equatable { case waiting, working, done, kept(String) }
    enum QuitState: Equatable { case asking, working, stillOpen }

    let preferences: Preferences
    @ObservationIgnored private let services: Services
    @ObservationIgnored private let store: UserDefaults
    /// Called after a clean-up, so growth is measured from the new level.
    @ObservationIgnored var onCleaned: (DiskSpace) -> Void = { _ in }
    /// Where agents work, but no project was found the last time.
    @ObservationIgnored private var lookedFor: Set<String> = []

    // What's on screen
    var isOpen = false
    private(set) var page: Page = .agents
    /// The reading that was open last.
    private(set) var topic: Page = .agents
    /// Whatever a question was asked from stays visible behind it.
    var shownPage: Page { page == .plan ? allowed(plan?.origin ?? topic) : page }
    var expanded: Set<String> = []
    /// macOS hides what doesn't fit beside the notch, and tells nobody.
    var isHiddenByNotch = false
    /// Set when a notification was sent, until the panel is opened.
    var needsAttention = false

    // Readings
    private(set) var space: DiskSpace?
    private(set) var memory: MemorySnapshot?
    private(set) var processor: ProcessorSnapshot?
    /// Every app that runs, whatever it uses.
    private(set) var allApps: [AppUsage] = []
    private(set) var agents: [AgentSession]?
    private(set) var leftovers: [Program] = []
    private(set) var servers: [Program] = []
    /// The agents whose programs are shown on the agents page.
    var openAgents: Set<String> = []
    private(set) var foldersInUse: [String] = []
    /// How busy each agent was lately, in cores.
    private(set) var pulses: [AgentSession.ID: Pulse] = [:]
    private(set) var room: Room?
    private(set) var list: ProjectList?
    var projects: [ProjectState]? { list?.projects }
    /// The project whose page is open.
    private(set) var project: ProjectState?
    private(set) var detail: ProjectDetail?
    /// The backup file the user wants to open, and whether they have to type its code.
    private(set) var file: (url: URL, needsCode: Bool)?
    private(set) var diskTrend: Trend { didSet { save(diskTrend, "diskTrend") } }
    private(set) var memoryTrend = Trend(keep: 3600, spacing: 10)
    private(set) var swapTrend = Trend(keep: 3600, spacing: 10)
    /// In thousandths.
    private(set) var processorTrend = Trend(keep: 3600, spacing: 10)
    var growth: Growth?

    // Clean-up
    private var found: [Category] = []
    private var simulators: [Category] = []
    /// Goes up with every look, so that what an older one finds can be told apart.
    private var looks = 0
    private(set) var isScanning = false
    /// The list is there. The simulators may still be missing.
    private(set) var hasList = false
    private(set) var lastScan: Date?
    private(set) var plan: Plan?
    /// Changed plainly, and the card moves by itself. Inside `withAnimation`, one of the views that read this could stay as it was for good: SwiftUI redraws it too early if a row has just gone from a list.
    private(set) var stage: Stage = .asking
    private(set) var itemStates: [String: ItemState] = [:]
    /// Where to find what was made, by item.
    private(set) var places: [String: URL] = [:]
    private var ticked: Set<String> = []

    private(set) var quitStates: [String: QuitState] = [:]
    private(set) var ledger: Ledger { didSet { save(ledger, "ledger") } }

    init(preferences: Preferences, services: Services, store: UserDefaults = .standard) {
        self.preferences = preferences
        self.services = services
        self.store = store
        func load<T: Decodable>(_ key: String) -> T? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        ledger = load("ledger") ?? Ledger()
        diskTrend = load("diskTrend") ?? Trend(keep: 7 * 86400, spacing: 3600)
        refreshSpace()
        sample()
    }

    private func save(_ value: some Encodable, _ key: String) { store.set(try? JSONEncoder().encode(value), forKey: key) }

    // MARK: Readings

    var limits: Limits {
        Limits(lowSpace: Int64(preferences.lowSpaceGB) * 1_000_000_000, growth: Int64(preferences.growthGB) * 1_000_000_000,
               swap: Int64(preferences.swapLimitGB) << 30)
    }

    var clearable: Int64 { safeParts.reduce(0) { $0 + $1.bytes } }

    var health: Health {
        Health(space: space, growth: growth, memory: memory, swapChange: swapTrend.change, heat: processor?.heat ?? .normal, limits: limits)
    }

    func refreshSpace(at now: Date = .now) {
        space = services.space()
        if let space { diskTrend.add(space.used, at: now) }
    }

    func sample(at now: Date = .now) {
        if let p = services.processor() {
            if p != processor { processor = p }
            processorTrend.add(Int64(p.share * 1000), at: now)
        }
        guard let m = services.memory() else { return }
        if m != memory { memory = m }
        memoryTrend.add(m.used, at: now)
        swapTrend.add(m.swap, at: now)
    }

    func refreshAgents(at now: Date = .now) async {
        let found = await services.agents()
        if found.sessions != agents { agents = found.sessions }
        var beat = pulses.filter { p in found.sessions.contains { $0.id == p.key } }
        for s in found.sessions { beat[s.id, default: Pulse()].add(s.load, at: now) }
        pulses = beat
        if found.leftovers != leftovers { leftovers = found.leftovers }
        if found.servers != servers { servers = found.servers }
        foldersInUse = found.foldersInUse
        if let memory {
            let now = Room(memory: memory, sessions: found.sessions, load: services.load(), cores: ProcessInfo.processInfo.activeProcessorCount)
            if now != room { room = now }
        }
    }

    func refreshProjects(fully: Bool = false) async {
        guard preferences.hasStarted else { return }
        let found = await services.projects(fully)
        if found != list { list = found }
        guard let project else { return }
        if let fresh = found.projects.first(where: { $0.id == project.id }) {
            self.project = fresh
        } else if page == .project, !FileManager.default.fileExists(atPath: project.folder.path) {
            // Deleted while somebody was looking at it. The page before says so, and puts it back.
            go(.backup)
        }
    }

    /// Looks around at once when an agent works in a project that isn't on the list yet. Without this, the first minutes of a new project would have no versions.
    func findNewProjects(home: URL) async {
        guard let list else { return }
        let known = Set(list.projects.flatMap(\.copies).map(\.folder.path) + list.unread.map(\.path))
        let new = Set((agents ?? []).compactMap { Projects.project(around: $0.folder, home: home)?.path }).subtracting(known)
        // Some never get on the list. They're only looked for once, for as long as the agent is there.
        let isWorthIt = !new.isSubset(of: lookedFor)
        lookedFor = new
        if isWorthIt { await refreshProjects() }
    }

    /// The first page comes first. On a new Mac, only opening a backup can come before it.
    private func allowed(_ page: Page) -> Page {
        preferences.hasStarted || page == .unpack || (page == .plan && plan?.origin == .unpack) ? page : .welcome
    }

    /// Nothing gets lost here (see `stage`), because `PanelView` is the only view that reads the page.
    func go(_ wanted: Page) {
        let page = allowed(wanted)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(still ? nil : Theme.motion) { show(page) }
    }

    private func show(_ page: Page) {
        self.page = page
        if Page.topics.contains(page) { topic = page }
    }

    /// Called each time the panel opens.
    func opened(at requested: Page? = nil) async {
        needsAttention = false
        openAgents = []
        guard preferences.hasStarted else {
            if stage != .working || page != .plan { show(allowed(requested ?? .welcome)) }
            return
        }
        // A result or question from a previous visit is gone, but work in progress is worth coming back to.
        if stage != .working || page != .plan { show(allowed(requested ?? needs.first(where: \.isUrgent)?.topic ?? topic)) }
        sample()
        refreshSpace()
        quitStates = quitStates.filter { $0.value == .working }
        await refreshAgents()
        if lastScan?.isWithin(300) != true { await scan() }
    }

    /// The first page has been read. From here on the Mac is looked at.
    func start() async {
        preferences.hasStarted = true
        go(.agents)
        await refreshAgents()
        await scan()
    }

    func checkAgain() async {
        refreshSpace()
        await refreshAgents()
        await scan(fully: true)
    }

    /// Looks for what can go, and returns when the list is there. The simulators may join it up to a minute later, and only then `isScanning` ends.
    /// - Parameter again: something was cleared or changed, so what a look from before still finds is out of date.
    func scan(fully: Bool = false, again: Bool = false) async {
        guard again || !isScanning, !isWorking, preferences.hasStarted else { return }
        isScanning = true
        looks += 1
        let look = looks
        let asked = Task { [services] in await services.simulators() }
        // Finished copies are part of what can be cleared, so the projects are read first.
        await refreshProjects(fully: fully)
        let files = await services.scan(preferences.chatAgeDays, foldersInUse)
        guard look == looks else { return }
        found = files
        hasList = true
        Task {
            let answer = await asked.value
            guard look == looks else { return }
            simulators = answer
            ticked.formIntersection(categories.flatMap(\.items).map(\.id))
            lastScan = .now
            isScanning = false
        }
    }

    /// Until the look that's going on is over, simulators included.
    func scanned() async {
        while isScanning { try? await Task.sleep(for: .milliseconds(300)) }
    }

    /// What's gone leaves the list at once. The next look may take a while.
    private func drop(_ results: [CleanResult]) {
        let gone = Set(results.filter { $0.outcome == .done }.map(\.item.id))
        found = found.compactMap { only($0) { !gone.contains($0.id) } }
        simulators = simulators.compactMap { only($0) { !gone.contains($0.id) } }
    }

    // MARK: What needs the user

    var cores: Double { Double(processor?.cores ?? 1) }
    var agentMemory: Int64 { (agents ?? []).reduce(0) { $0 + $1.memory } }
    /// From 0 to 1, like the whole processor.
    var agentLoad: Double { min((agents ?? []).reduce(0) { $0 + $1.load } / cores, 1) }
    private var byMemory: [AppUsage] { allApps.sorted { ($1.bytes, $0.id) < ($0.bytes, $1.id) } }
    /// The biggest users of memory, as far as it's worth quitting them.
    var bigApps: [AppUsage] { Array(byMemory.filter { $0.bytes >= 200 << 20 }.prefix(8)) }
    /// What the page lists. Right after the Mac has started nothing is big yet, and an empty page would look broken.
    var apps: [AppUsage] { bigApps.isEmpty ? Array(byMemory.prefix(3)) : bigApps }
    /// The biggest users of the processor.
    var busiest: [AppUsage] { Array(allApps.filter { $0.load / cores >= 0.005 }.sorted { ($1.load, $0.id) < ($0.load, $1.id) }.prefix(8)) }

    var working: [AgentSession] { (agents ?? []).filter { $0.state == .working } }
    var asking: [AgentSession] { (agents ?? []).filter { $0.state == .asking } }
    /// Done for a while, and holding on to memory for nothing.
    var closable: [AgentSession] { (agents ?? []).filter { $0.canClose && ($0.since.map { Date.now.timeIntervalSince($0) > 1800 } ?? false) } }
    var unprotected: [ProjectState] { (projects ?? []).filter(\.needsBackup) }

    var rescues: [Rescue] { list?.rescues ?? [] }
    /// Backups exist that only this Mac can open. A code written down for an earlier key doesn't open them either.
    var shouldSaveCode: Bool { list?.backupKey.map { $0 != preferences.savedKey } ?? false }

    /// Most important first.
    var needs: [Need] {
        guard preferences.hasStarted else { return [] }
        var needs: [Need] = []
        let health = health
        if let first = rescues.first {
            let name = first.folder.lastPathComponent
            needs.append(Need(kind: .rescue, title: FileManager.default.fileExists(atPath: first.folder.path) ? localized("\(name) lost \(first.files) files") : localized("\(name) was deleted"),
                              detail: localized("\(formatAgo(first.date)), and everything is saved").capitalizedFirst, button: localized("Put back"), level: .act))
        }
        if let first = asking.first {
            needs.append(Need(kind: .question, title: asking.count == 1 ? localized("\(first.name) has a question for you") : localized("\(asking.count) agents have a question for you"),
                              detail: asking.count == 1 ? localized("Asked \(formatAgo(first.since))") : names(asking.map(\.name)), button: asking.count == 1 && first.app != nil ? localized("Open") : nil, level: .watch))
        }
        if health.disk > .ok, let space {
            let grown = growth.map { localized("Disk use is up \(formatBytes($0.by))") }
            needs.append(Need(kind: .disk, title: health.disk == .act ? localized("Only \(formatBytes(space.free)) left on this Mac") : grown ?? "", detail: health.disk == .act ? clearable > 0 ? localized("\(formatBytes(clearable)) can be cleared") : localized("Look for large files to move") : growth.map { localized("Since \(formatDay($0.since))") } ?? "", level: health.disk))
        }
        if max(health.memory, health.swap) > .ok {
            let top = bigApps.first { $0.canQuit }
            let title = health.memory == .act ? localized("Memory has run out") : health.swap == .act ? localized("Swap is high") : health.memory == .watch ? localized("Memory is getting tight") : localized("Swap is growing")
            needs.append(Need(kind: .memory, title: title, detail: top.map { localized("\($0.name) uses \(formatMemory($0.bytes))") } ?? localized("Quit something you’re not using"), level: max(health.memory, health.swap)))
        }
        if health.processor > .ok {
            let top = (agents ?? []).max { $0.load < $1.load }.flatMap { $0.load / cores >= 0.1 ? $0.name : nil }
            needs.append(Need(kind: .heat, title: health.processor == .act ? localized("This Mac is too hot") : localized("This Mac is running hot"),
                              detail: top.map { localized("\($0) works it hardest") } ?? localized("It slows down to cool off"), level: health.processor))
        }
        // One that still works takes more than memory.
        let busy = wasteful
        if let first = busy.first {
            let share = formatShare(busy.reduce(0) { $0 + $1.load } / cores)
            needs.append(Need(kind: .leftovers, title: busy.count == 1 ? localized("\(first.name) was left running") : localized("\(busy.count) programs were left running"),
                              detail: busy.count == 1 ? localized("It takes \(share) of the processor") : localized("They take \(share) of the processor"), button: localized("Stop"), level: .watch))
        }
        if shouldSaveCode {
            needs.append(Need(kind: .code, title: localized("Save your recovery code"), detail: localized("It opens your backups on another Mac"), button: localized("Show"), level: .watch))
        }
        if !unprotected.isEmpty, list?.hasTimeMachine != true {
            needs.append(Need(kind: .backup, title: unprotected.count == 1 ? localized("\(unprotected[0].name) isn’t backed up") : localized("\(unprotected.count) projects aren’t backed up"), detail: names(unprotected.map(\.name)), level: .watch))
        }
        return needs
    }

    func level(of topic: Page) -> Level { needs.filter { $0.topic == topic }.map(\.level).max() ?? .ok }

    func act(on need: Need) async {
        switch need.kind {
        case .rescue: if let first = rescues.first { review(first) }
        case .question: if let first = asking.first { await services.show(first) }
        case .leftovers: reviewStop(wasteful)
        case .code: go(.code)
        case .disk, .memory, .heat, .backup: go(need.topic)
        }
    }

    func show(_ agent: AgentSession) async { await services.show(agent) }

    /// False if that agent has gone, or has no window.
    func show(agent id: AgentSession.ID) async -> Bool {
        await refreshAgents()
        guard let agent = agents?.first(where: { $0.id == id }), agent.app != nil else { return false }
        await show(agent)
        return true
    }

    // MARK: Choosing

    func isSelected(_ item: Item, in category: Category) -> Bool {
        guard item.blocked == nil else { return false }
        return category.tier == .safe ? !preferences.unticked.contains(item.id) : ticked.contains(item.id)
    }

    func setSelected(_ on: Bool, _ items: [Item], in category: Category) {
        let ids = items.filter { $0.blocked == nil }.map(\.id)
        if category.tier == .safe {
            if on { preferences.unticked.subtract(ids) } else { preferences.unticked.formUnion(ids) }
        } else {
            if on { ticked.formUnion(ids) } else { ticked.subtract(ids) }
        }
    }

    /// What can be cleared, the largest first. That includes the space deleted projects still take, for as long as they can be put back.
    var categories: [Category] {
        let deleted = Category(id: "deleted", name: localized("Deleted projects"), note: localized("Kept for 7 days, so you can put them back"), tier: .checkFirst,
                               items: rescues.map { Item(id: "deleted:" + $0.id, name: $0.folder.lastPathComponent, detail: localized("\($0.files) files"), bytes: $0.bytes, action: .letGo($0)) })
        return (found + simulators + (deleted.bytes >= 50_000_000 ? [deleted] : [])).sorted { $0.bytes > $1.bytes }
    }

    /// The selected categories, holding only their selected items.
    var selection: [Category] { categories.compactMap(selected) }
    /// What can go without a second thought, minus anything the user unticked.
    var safeParts: [Category] { categories.filter { $0.tier == .safe }.compactMap(selected) }

    private func selected(_ c: Category) -> Category? { only(c) { isSelected($0, in: c) } }

    private func only(_ c: Category, _ isIn: (Item) -> Bool) -> Category? {
        let items = c.items.filter(isIn)
        return items.isEmpty ? nil : Category(id: c.id, name: c.name, note: c.note, tier: c.tier, measure: c.measure, items: items)
    }

    // MARK: Asking first

    var isWorking: Bool { stage == .working }

    func reviewClear() {
        let parts = selection
        let bytes = formatBytes(parts.reduce(0) { $0 + $1.bytes })
        // Copies are only put away.
        let copies = parts.contains(where: \.isKept), isPermanent = !parts.allSatisfy(\.isKept)
        ask(Plan(title: localized("Clear up to \(bytes)?"),
                 note: !copies ? localized("This is permanent. Nothing goes to the Trash.") : isPermanent ? localized("You can bring copies back for 30 days. The rest is permanent.") : localized("You can bring them back for 30 days."),
                 button: localized("Clear \(bytes)"), isPermanent: isPermanent, parts: parts, origin: .disk))
    }

    func reviewStop(_ programs: [Program]) {
        let isOne = programs.count == 1
        let note = programs.contains(where: \.mayBeAtAJob) ? isOne ? localized("No agent uses it any more, but it may still be at a job.") : localized("No agent uses them any more, but they may still be at a job.")
            : isOne ? localized("No agent uses it any more, and nothing is connected.") : localized("No agent uses them any more, and nothing is connected.")
        ask(Plan(title: isOne ? localized("Stop \(programs[0].name)?") : localized("Stop \(programs.count) programs?"), note: note,
                 button: localized("Stop"), parts: [stopPart(programs)], origin: page, working: localized("Stopping")))
    }

    /// A server that may still be in use, by an open agent or by the user.
    func reviewStop(server: Program, of agent: AgentSession?) {
        ask(Plan(title: localized("Stop \(server.name)?"), note: agent.map { localized("The agent in \($0.name) started it and may still need it.") } ?? localized("Start it again whenever you need it."),
                 button: localized("Stop"), parts: [stopPart([server])], origin: page, working: localized("Stopping")))
    }

    func reviewClose(_ agents: [AgentSession]) {
        let one = agents.count == 1 ? agents[0] : nil
        // Spaces that don't break, so a command stays in one piece.
        let claude = "claude\u{A0}\u{2011}\u{2011}continue", codex = "codex\u{A0}resume"
        let hint = agents.allSatisfy { $0.agent == "Claude Code" } ? claude : agents.allSatisfy { $0.agent == "Codex" } ? codex : localized("\(claude) or \(codex)")
        ask(Plan(title: one.map { localized("Close \($0.name)’s agent?") } ?? localized("Close \(agents.count) agents?"), note: localized("The chat is kept. Pick it up again with \(hint)."), button: localized("Close"),
                 parts: [Category(id: "agents", name: one?.agent ?? localized("Close \(agents.count) agents"), note: localized("Finished"), tier: .safe, measure: .memory,
                                  items: agents.map { Item(id: "close:" + $0.id, name: $0.name, detail: $0.since.map { localized("done for \(formatSpan(Date.now.timeIntervalSince($0)))") } ?? localized("done"), bytes: $0.memory, action: .close($0)) })],
                 origin: page, working: localized("Closing")))
    }

    /// Everything that's safe to do, in one go. A program that's still busy may be doing something useful, so that one is left out.
    func reviewTidyUp() {
        let leftovers = forgotten
        var parts: [Category] = []
        if !unprotected.isEmpty, preferences.backupFolder != nil { parts.append(backupPart(unprotected)) }
        if !leftovers.isEmpty { parts.append(stopPart(leftovers)) }
        parts += safeParts
        ask(Plan(title: localized("Tidy up?"), note: "", button: localized("Tidy up"), parts: parts, origin: topic))
    }

    /// Left running and at rest.
    private var forgotten: [Program] { leftovers.filter { !$0.isBusy && !$0.mayBeAtAJob } }
    /// Left running, and still busy, though nobody seems to have meant it to go on.
    private var wasteful: [Program] { leftovers.filter { !$0.isOnPurpose && $0.load / cores >= 0.05 } }

    var canTidyUp: Bool { hasList && (!forgotten.isEmpty || clearable > 0 || (!unprotected.isEmpty && preferences.backupFolder != nil)) }

    /// Nothing is removed by a backup, so it starts right away.
    func backUp(_ list: [ProjectState], from origin: Page = .backup) async {
        ask(Plan(title: localized("Backing up"), note: "", button: "", parts: [backupPart(list)], origin: origin, working: localized("Backing up")))
        await perform()
    }

    // MARK: Going back

    func open(_ project: ProjectState) async {
        if self.project?.id != project.id { detail = nil }
        self.project = project
        go(.project)
        await refreshDetail()
    }

    func refreshDetail() async {
        guard let project else { return }
        let found = await services.detail(project)
        if self.project?.id == project.id { detail = found }
    }

    /// A question of one step, such as putting a folder back.
    private func single(_ title: String, _ note: String, _ button: String, _ name: String, _ detail: String?, _ action: Action, id: String, origin: Page, result: String) -> Plan {
        Plan(title: title, note: note, button: button,
             parts: [Category(id: id, name: name, note: detail ?? "", tier: .safe, measure: .none, items: [Item(id: id, name: name, detail: detail, bytes: 0, action: action)])],
             origin: origin, result: result, working: id == "unpack" ? localized("Opening your backup") : localized("Putting it back"))
    }

    func review(_ rescue: Rescue) {
        let name = rescue.folder.lastPathComponent
        var plan = single(localized("Put \(name) back?"), localized("It will be as it was at \(formatMoment(rescue.before.date))."), localized("Put back"), name, localized("\(rescue.files) files"), .putBack(rescue.folder, rescue.before), id: "putback", origin: .backup, result: localized("\(name) is back"))
        plan.refusal = localized("Leave it")
        plan.rescue = rescue
        ask(plan)
    }

    func review(_ version: Version, of place: ProjectDetail.Place) {
        ask(single(localized("Go back to \(formatMoment(version.date))?"), localized("What’s there now is saved first, so you can undo this."), localized("Go back"), place.name, localized("\(version.changed) files change"),
                   .putBack(place.folder, version), id: "putback", origin: .project, result: localized("\(place.name) is as it was")))
    }

    func review(_ record: Backups.Record) {
        guard let project else { return }
        let parent = project.folder.deletingLastPathComponent()
        ask(single(localized("Open this backup?"), localized("It goes into a new folder next to \(project.name). Nothing is replaced."), localized("Open"), project.name, localized("Backup from \(formatMoment(record.date))"),
                   .unpack(URL(fileURLWithPath: record.file), code: nil, into: parent), id: "unpack", origin: .project, result: localized("Your backup is open")))
    }

    func bringBack(_ record: CopyKeeper.Record) async {
        let name = record.branch ?? URL(fileURLWithPath: record.folder).lastPathComponent
        ask(single(localized("Bringing it back"), "", "", name, URL(fileURLWithPath: record.project).lastPathComponent, .bringBack(record), id: "putback", origin: .disk, result: localized("\(name) is back")))
        await perform()
    }

    /// For backups from another Mac, or from before this one was set up again.
    func choose(_ url: URL) async {
        guard !isWorking else { return }
        file = (url, await !services.opens(url))
        go(.unpack)
    }

    func unpack(code: String?, into parent: URL) async {
        guard let file else { return }
        ask(single(localized("Opening your backup"), "", "", file.url.deletingPathExtension().lastPathComponent, nil, .unpack(file.url, code: code, into: parent), id: "unpack", origin: .unpack, result: localized("Your backup is open")))
        await perform()
    }

    /// Only the page that shows it keeps it, so it's gone from memory as soon as that page is.
    func recoveryCode() async -> String? { await services.code() }

    func didSave(code: String) {
        preferences.savedKey = BackupKey(code: code)?.name
        go(.backup)
    }

    private func ask(_ plan: Plan) {
        guard !isWorking, !plan.parts.isEmpty else { return }
        self.plan = plan
        itemStates = [:]
        places = [:]
        stage = .asking
        go(.plan)
    }

    private func backupPart(_ list: [ProjectState]) -> Category {
        Category(id: "backup", name: list.count == 1 ? localized("Back up \(list[0].name)") : localized("Back up \(list.count) projects"), note: localized("Locked, so only you can open it"), tier: .safe, measure: .none,
                 items: list.map { Item(id: "backup:" + $0.id, name: $0.name, detail: workText($0), bytes: 0, action: .backUp($0)) })
    }

    private func stopPart(_ list: [Program]) -> Category {
        Category(id: "programs", name: list.count == 1 ? localized("Stop \(list[0].name)") : localized("Stop \(list.count) programs"), note: localized("Left running"), tier: .safe, measure: .memory,
                 items: list.map { Item(id: "stop:" + $0.id, name: $0.name, detail: leftoverText($0), bytes: $0.memory, action: .stop($0)) })
    }

    func leavePlan() {
        guard !isWorking else { return }
        // Once a backup is open, there's nothing left to do on its page.
        let isDone = if case .finished = stage { true } else { false }
        go(isDone && plan?.origin == .unpack ? topic : plan?.origin ?? topic)
    }

    /// The user doesn't want a deleted folder back.
    func refuse() async {
        guard !isWorking, let rescue = plan?.rescue else { return leavePlan() }
        list?.rescues.removeAll { $0.id == rescue.id }
        go(.backup)
        await services.dismiss(rescue)
    }

    // MARK: Doing

    func perform() async {
        guard let plan, stage == .asking else { return }
        stage = .working
        let items = plan.parts.flatMap(\.items)
        itemStates = Dictionary(items.map { ($0.id, .waiting) }, uniquingKeysWith: { a, _ in a })
        let before = services.space()?.free ?? 0
        let results = await services.perform(items, JobSettings(chatAgeDays: preferences.chatAgeDays, backupFolder: preferences.backupFolder), { [weak self] item in
            await self?.setState(.working, item)
        }, { [weak self] result in
            switch result.outcome {
            case .done: await self?.setState(.done, result.item, result.place)
            case .skipped(let why), .failed(let why): await self?.setState(.kept(why), result.item)
            }
        })
        let clears = plan.parts.contains { $0.measure == .disk }
        // macOS takes a moment to count the space as free.
        if clears { try? await Task.sleep(for: .seconds(1.5)) }
        refreshSpace()
        let freed = ledger.record(results, in: plan.parts, measured: (space?.free ?? 0) - before, at: .now)
        ticked.removeAll()
        if clears {
            growth = nil
            if let space { onCleaned(space) }
        }
        drop(results)
        stage = .finished(freed: freed)
        await refreshAgents()
        await scan(again: true)
        await refreshDetail()
    }

    private func setState(_ state: ItemState, _ item: Item, _ place: URL? = nil) {
        itemStates[item.id] = state
        if let place { places[item.id] = place }
    }

    // MARK: By itself

    func backUpAlone(_ list: [ProjectState]) async -> [CleanResult] {
        let part = backupPart(list)
        return await performAlone(part.items, in: [part]).results
    }

    /// Backs up or tidies up without a question on screen, within the limits in `Alone`.
    func performAlone(_ items: [Item], in parts: [Category]) async -> (results: [CleanResult], freed: Int64) {
        guard !isWorking, !items.isEmpty else { return ([], 0) }
        let before = services.space()?.free ?? 0
        let results = await services.perform(items, JobSettings(chatAgeDays: preferences.chatAgeDays, backupFolder: preferences.backupFolder), { _ in }, { _ in })
        let clears = parts.contains { $0.measure == .disk }
        if clears { try? await Task.sleep(for: .seconds(1.5)) }
        refreshSpace()
        let freed = ledger.record(results, in: parts, measured: (space?.free ?? 0) - before, at: .now)
        if clears, let space { growth = nil; onCleaned(space) }
        drop(results)
        await refreshAgents()
        if clears { await scan(again: true) } else { await refreshProjects() }
        return (results, freed)
    }

    /// Lets go of versions and copies that are older than promised.
    func upkeep() async { await services.upkeep(space?.free ?? 0) }

    private(set) var versionSize: Int64?
    func refreshVersionSize() async { versionSize = await services.versionSize() }

    func deleteVersions() async {
        await services.deleteVersions()
        await refreshVersionSize()
        await refreshProjects()
    }

    // MARK: Quitting apps

    func refreshApps() async {
        let found = await services.apps()
        allApps = found
        let present = Set(found.map(\.id))
        quitStates = quitStates.filter { present.contains($0.key) }
    }

    func askToQuit(_ app: AppUsage) {
        quitStates = quitStates.filter { $0.value == .working }
        quitStates[app.id] = .asking
    }

    func cancelQuit(_ app: AppUsage) { quitStates[app.id] = nil }

    func quit(_ app: AppUsage) async {
        guard quitStates[app.id] == .asking else { return }
        quitStates[app.id] = .working
        if await services.quit(app) {
            ledger.recordQuit(app, at: .now)
            quitStates[app.id] = nil
        } else {
            quitStates[app.id] = .stillOpen
        }
        sample()
        await refreshApps()
    }
}

// MARK: Words

/// "Blog", "Blog and Recipe app", "Blog and 3 more". Short enough for one line.
func names(_ list: [String]) -> String {
    let unique = list.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    return unique.count <= 2 ? together(unique) : localized("\(unique[0]) and \(unique.count - 1) more")
}

/// "14:32" today, "yesterday, 14:32", "Mon 21 Dec, 14:32"
func formatMoment(_ date: Date) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(date) { return time }
    if Calendar.current.isDateInYesterday(date) { return localized("yesterday, \(time)") }
    return localized("\(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))), \(time)")
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// "38%", "<1%"
func formatShare(_ share: Double) -> String {
    (share > 0 && share < 0.01 ? "<" : "") + max(share, share > 0 ? 0.01 : 0).formatted(.percent.precision(.fractionLength(0)))
}

func formatAgo(_ date: Date?) -> String {
    guard let date else { return localized("a while ago") }
    let seconds = Date.now.timeIntervalSince(date)
    if seconds < 60 { return localized("just now") }
    // Whole sentences, because "3 days" and "3 days ago" don't share their words in every language.
    return switch Span(seconds) {
    case .minutes(let n): localized("\(n) min ago")
    case .hours(let n): localized("\(n) hr ago")
    case .days(let n): localized("\(n) days ago")
    }
}

/// "12 changed files and 3 commits"
func workText(_ project: ProjectState) -> String {
    var parts: [String] = []
    if project.changedFiles > 0 { parts.append(localized("\(project.changedFiles) changed files")) }
    if project.commitsOnlyHere > 0 { parts.append(localized("\(project.commitsOnlyHere) commits")) }
    if project.stashes > 0 { parts.append(localized("\(project.stashes) stashes")) }
    return parts.isEmpty ? localized("Everything is online") : together(parts)
}

func leftoverText(_ l: Program) -> String {
    listed([l.project, l.ports.first.map { localized("port \(String($0))") }, localized("running for \(formatSpan(Date.now.timeIntervalSince(l.since)))")])
}
