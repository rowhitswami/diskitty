import AppKit
import AppCore

/// Takes readings in the background and says so when something is getting worse.
@MainActor
final class Watcher {
    typealias Notify = (Message) async -> Void

    private let model: AppModel
    private let store: UserDefaults
    private let send: Notify
    /// Takes a message back.
    private let withdraw: (String) -> Void
    private var watch: GrowthWatch { didSet { store.set(try? JSONEncoder().encode(watch), forKey: "watch") } }
    private var memoryWatch = MemoryWatch()
    private var agentWatch = AgentWatch()
    private var isBackingUp = false
    private var lastHeat: Date?
    /// What the user is looking at.
    var appInFront: () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleURL?.path }
    var home = FileManager.default.homeDirectoryForCurrentUser.real
    /// The last try to back a project up, how often it failed in a row, and how much it wrote.
    private var tries: [String: (date: Date, failures: Int, bytes: Int64)] = [:]
    private var timers: [Timer] = []
    private var isChecking = false

    init(model: AppModel, store: UserDefaults = .standard, send: @escaping Notify, withdraw: @escaping (String) -> Void = { _ in }) {
        self.model = model
        self.store = store
        self.send = send
        self.withdraw = withdraw
        watch = store.data(forKey: "watch").flatMap { try? JSONDecoder().decode(GrowthWatch.self, from: $0) } ?? GrowthWatch()
        model.onCleaned = { [weak self] space in self?.watch.setBaseline(space, at: .now) }
    }

    func start() {
        // Both readings are instant. The user's setting decides when disk growth counts as a check.
        every(600) { [weak self] in await self?.checkDisk() }
        every(10) { [weak self] in await self?.checkMemory() }
        every(20) { [weak self] in await self?.checkAgents() }
        every(900) { [weak self] in await self?.checkProjects() }
        every(60) { [weak self] in await self?.tidyAlone() }
        every(3600) { [weak self] in await self?.model.upkeep() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.checkDisk() }
        }
    }

    private func every(_ seconds: TimeInterval, _ work: @escaping @MainActor () async -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: true) { _ in Task { @MainActor in await work() } }
        timer.tolerance = seconds / 5
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
    }

    private func notify(_ notice: Notice, _ title: String, _ body: String, agent: AgentSession? = nil) async {
        await send(Message(notice: notice, title: title, body: body, agent: agent?.id))
    }

    // MARK: Disk

    func checkDisk(at now: Date = .now) async {
        guard !isChecking, !model.isWorking else { return }
        isChecking = true
        defer { isChecking = false }
        model.refreshSpace(at: now)
        guard let space = model.space else { return }
        updateGrowth(space)

        let limits = model.limits
        let settings = WatchSettings(checkEvery: Double(model.preferences.checkHours) * 3600, growth: limits.growth, lowSpace: limits.lowSpace)
        guard watch.isDue(at: now, settings), let alert = watch.check(space, at: now, settings) else { return }

        while model.isScanning { try? await Task.sleep(for: .milliseconds(300)) }
        await model.scan()
        let all = model.categories.map { c -> (name: String, bytes: Int64) in (c.name, c.items.filter { $0.blocked == nil }.reduce(0) { $0 + $1.bytes }) }
        let clearable = all.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
        let total = clearable.reduce(0) { $0 + $1.bytes }

        let title: String
        switch alert {
        case .grew(let by, let since):
            // Nothing useful to offer yet, so keep counting and try again at the next check.
            guard total >= 500_000_000 else { return }
            title = localized("Disk use is up \(formatBytes(by)) since \(formatDay(since))")
        case .low(let free):
            title = localized("Only \(formatBytes(free)) of disk space left")
        }
        let top = clearable.prefix(3).map { "\($0.name) \(formatBytes($0.bytes))" }
        let body = total == 0 ? localized("\(Product.name) found nothing it can clear.") : clearable.count > 3 ? localized("You can clear up to \(formatBytes(total)): \(listed(top)) and more.") : localized("You can clear up to \(formatBytes(total)): \(listed(top)).")
        await notify(.disk, title, body)
        model.needsAttention = true
        watch.didNotify(alert, space, at: now)
    }

    private func updateGrowth(_ space: DiskSpace) {
        guard let used = watch.baselineUsed, let since = watch.baselineDate else { return }
        if space.used - used >= 1_000_000_000 {
            model.growth = Growth(by: space.used - used, since: since)
        } else if space.used < used {
            model.growth = nil
        }
    }

    // MARK: Memory

    func checkMemory(at now: Date = .now) async {
        model.sample(at: now)
        await checkHeat(at: now)
        guard let memory = model.memory, let alert = memoryWatch.check(memory, swapLimit: model.limits.swap, at: now),
              model.preferences.memoryAlerts else { return }
        await model.refreshApps()
        let title = switch alert {
        case .tight: localized("Memory is running low")
        case .swapHigh: localized("Swap has reached \(formatMemory(memory.swap))")
        }
        let top = model.bigApps.filter(\.canQuit).prefix(2).map { "\($0.name) (\(formatMemory($0.bytes)))" }
        let body = top.isEmpty ? localized("Quit something you’re not using.") : localized("Using the most: \(together(top)). Quit what you’re not using.")
        await notify(.memory, title, body)
        model.needsAttention = true
    }

    // MARK: Heat

    /// Only the hottest level is worth a message: macOS is about to slow everything down a lot.
    private func checkHeat(at now: Date) async {
        guard model.processor?.heat == .tooHot, model.preferences.memoryAlerts, lastHeat?.isWithin(3 * 3600, of: now) != true else { return }
        lastHeat = now
        await model.refreshAgents()
        let top = (model.agents ?? []).max { $0.load < $1.load }.flatMap { $0.load / model.cores >= 0.1 ? $0.name : nil }
        await notify(.heat, localized("This Mac is too hot"), top.map { localized("It slows down until it has cooled off. \($0)’s agent works it hardest.") } ?? localized("It slows down until it has cooled off."))
        model.needsAttention = true
    }

    // MARK: Agents

    func checkAgents() async {
        guard model.preferences.hasStarted else { return }
        await model.refreshAgents()
        await model.findNewProjects(home: home)
        for event in agentWatch.check(model.agents ?? []) {
            switch event {
            case .asks(let agent):
                guard model.preferences.questionAlerts, !model.isOpen else { continue }
                await notify(.question, localized("\(agent.name) needs an answer"), agent.question ?? localized("\(agent.agent) can’t go on without it."), agent: agent)
            case .answered(let id): withdraw(Message.id(.question, id))
            case .finished(let agent):
                // Whoever has its app in front of them sees that for themselves.
                if model.preferences.finishedAlerts, !model.isOpen, agent.app == nil || agent.app != appInFront() {
                    await notify(.finished, localized("\(agent.name) is done"), agent.task ?? localized("\(agent.agent) has finished working on it."), agent: agent)
                }
                // It may write a last file or two.
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(60))
                    await self?.checkProjects()
                }
            }
        }
    }

    // MARK: Projects

    /// A project was deleted, or lost most of its files. Everything in it is still saved.
    func lost(_ rescue: Rescue) async {
        // Copies come and go with the agents that make them. They can be put back on the project's page.
        guard !rescue.isCopy else { return }
        await model.refreshProjects()
        guard model.rescues.contains(where: { $0.id == rescue.id }) else { return }
        model.needsAttention = true
        let name = rescue.folder.lastPathComponent
        let isGone = !FileManager.default.fileExists(atPath: rescue.folder.path)
        await notify(.rescue, isGone ? localized("\(name) was deleted") : localized("\(name) lost \(rescue.files) files"), localized("Everything in it is saved, so you can put it back."))
    }

    func checkProjects() async {
        guard model.preferences.hasStarted, !model.isScanning, !isBackingUp else { return }
        isBackingUp = true
        defer { isBackingUp = false }
        await model.refreshProjects()
        let preferences = model.preferences
        guard preferences.backsUpAlone, let place = preferences.backupFolder, await Self.isThere(place) else { return }
        let due = model.unprotected.filter { Alone.shouldBackUp($0, last: tries[$0.id]?.date ?? $0.lastBackup, size: tries[$0.id]?.bytes ?? 0) }
        guard !due.isEmpty else { return }
        for result in await model.backUpAlone(due) {
            guard case .backUp(let project) = result.item.action else { continue }
            let before = tries[project.id]?.failures ?? 0
            switch result.outcome {
            case .done: tries[project.id] = (.now, 0, result.written)
            case .skipped(let why), .failed(let why):
                tries[project.id] = (.now, before + 1, 0)
                // Once is often a busy file or a slow drive. Three times in a row, the user should know.
                if before == 2 { await notify(.backup, localized("\(project.name) couldn’t be backed up"), why) }
            }
        }
    }

    /// Asked in the background, because a disk that's asleep takes its time to answer.
    private nonisolated static func isThere(_ folder: URL) async -> Bool { FileManager.default.fileExists(atPath: folder.path) }

    // MARK: By itself

    func tidyAlone(at now: Date = .now) async {
        let preferences = model.preferences
        guard preferences.tidiesAlone, preferences.hasStarted, !model.isWorking, !model.isScanning, !model.isOpen,
              Alone.isTimeToTidy(last: preferences.lastTidy, idleFor: secondsIdle(), now: now) else { return }
        preferences.lastTidy = now
        await model.refreshAgents()
        await model.scan()
        switch Alone.tidyUp(model.safeParts, leftovers: model.leftovers) {
        case .nothing: break
        case .ask(let bytes): await notify(.disk, localized("\(formatBytes(bytes)) can be cleared"), localized("That’s more than usual, so please have a look first."))
        case .go(let items):
            let (results, freed) = await model.performAlone(items, in: model.safeParts)
            let stopped = results.filter { if case .stop = $0.item.action { $0.outcome == .done } else { false } }.count
            var parts: [String] = []
            if freed > 0 { parts.append(localized("cleared \(formatBytes(freed))")) }
            if stopped > 0 { parts.append(localized("stopped \(stopped) forgotten programs")) }
            if !parts.isEmpty { await notify(.done, localized("Tidied up while you were away"), listed(parts).capitalizedFirst) }
        }
    }
}
