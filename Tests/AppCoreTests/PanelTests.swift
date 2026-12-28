import AppKit
import Foundation
import Testing
@testable import AppCore
@testable import MenuApp

/// What the user picks for the menu bar, and which page the panel opens on.
@MainActor @Suite final class PanelTests {
    /// Sample readings that a test can change while the model runs.
    final class Mac: @unchecked Sendable {
        var free: Int64 = 118_000_000_000
        var memory = MemorySnapshot(total: 16 << 30, used: 13_200_000_000, swap: 2 << 30, pressure: .normal)
        var processor = ProcessorSnapshot(share: 0.71, cores: 10)
        var agents: [AgentSession] = []
        var leftovers: [Program] = []
        var list = ProjectList()
        var apps: [AppUsage] = []
        /// How often the projects were looked at.
        var looks = 0
        /// What can be cleared.
        var parts: [AppCore.Category] = [], simulators: [AppCore.Category] = []
        /// The next look for it sees what's there, but only says so once this is open.
        var holdsUpTheNextLook: Gate?, holdsUpSimulators: Gate?
        var whileClearing: (@Sendable () async -> Void)?
    }

    /// Lets nobody through until it's opened.
    actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = [], isOpen = false
        func pass() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// With a whole path as its name, macOS keeps the settings there and not in the Preferences folder of whoever runs the tests.
    let home: FakeHome
    let store: UserDefaults
    let mac = Mac()

    init() throws {
        home = try FakeHome()
        store = UserDefaults(suiteName: home.url.path + "/settings")!
    }

    func model(hasStarted: Bool = true) -> AppModel {
        store.set(hasStarted, forKey: "hasStarted")
        let mac = mac
        return AppModel(preferences: Preferences(store: store), services: Services(
            space: { DiskSpace(total: 494_000_000_000, free: mac.free) }, memory: { mac.memory }, processor: { mac.processor }, load: { 1 },
            apps: { mac.apps }, quit: { _ in true }, agents: { AgentScan(sessions: mac.agents, leftovers: mac.leftovers, foldersInUse: []) }, show: { _ in },
            projects: { _ in mac.looks += 1; return mac.list }, detail: { _ in ProjectDetail() }, dismiss: { _ in }, code: { nil }, opens: { _ in true },
            scan: { _, _ in
                let seen = mac.parts
                if let gate = mac.holdsUpTheNextLook { mac.holdsUpTheNextLook = nil; await gate.pass() }
                return seen
            }, simulators: {
                await mac.holdsUpSimulators?.pass()
                return mac.simulators
            }, upkeep: { _ in }, versionSize: { 0 }, deleteVersions: {}, perform: { items, _, _, _ in
                await mac.whileClearing?()
                mac.parts = []
                return items.map { CleanResult(item: $0, outcome: .done) }
            }), store: store)
    }

    func part(_ id: String, gigabytes: Int64, _ tier: Tier = .safe) -> AppCore.Category {
        AppCore.Category(id: id, name: id, note: "", tier: tier, items: [Item(id: id, name: id, bytes: gigabytes * 1_000_000_000, action: .simulator(udid: id))])
    }

    func agent(_ state: AgentSession.State, _ name: String = "blog") -> AgentSession {
        AgentSession(id: name, agent: "Claude Code", folder: URL(fileURLWithPath: "/Users/sam/Documents/" + name), name: name, state: state, since: .now, pid: 1)
    }

    // MARK: Choices

    @Test func startsWithMemoryAndRemembersEveryChoice() {
        let first = Preferences(store: store)
        #expect(first.menuBarIcon == .memory && first.menuBarNumbers == [.memory] && !first.menuBarStacked)
        first.use(.pulse)
        first.toggle(.memory)
        first.toggle(.agents)
        first.toggle(.disk)
        first.menuBarStacked = true
        let next = Preferences(store: store)
        #expect(next.menuBarIcon == .pulse && next.menuBarNumbers == [.agents, .disk] && next.menuBarStacked)
    }

    @Test(arguments: [("swap", [MenuBarLook.Number.swap]), ("memory", [.memory]), ("icon", [])])
    func keepsWhatWasChosenBeforeThereWasMoreToChoose(old: String, numbers: [MenuBarLook.Number]) {
        store.set(old, forKey: "menuBar")
        #expect(Preferences(store: store).menuBarNumbers == Set(numbers))
        #expect(Preferences(store: store).menuBarIcon == .memory)
    }

    @Test func takesOnlyKeysThatDontGetInTheWayOfTyping() {
        #expect(Shortcut(key: 3, characters: "f", flags: []) == nil && Shortcut(key: 3, characters: "F", flags: .shift) == nil)
        let keys = Shortcut(key: 49, characters: " ", flags: [.option, .control, .capsLock])
        #expect(keys?.title == "⌃⌥Space")
        #expect(Shortcut(key: 3, characters: "f", flags: [.command, .shift])?.title == "⇧⌘F")
        let first = Preferences(store: store)
        #expect(first.shortcut == nil)
        first.shortcut = keys
        #expect(Preferences(store: store).shortcut == keys)
        first.shortcut = nil
        #expect(Preferences(store: store).shortcut == nil)
    }

    @Test func aMessageLeadsToItsAgent() async {
        let model = model()
        var asking = agent(.asking)
        #expect(await model.show(agent: "blog") == false)
        mac.agents = [asking]
        // Nothing to bring to the front, so the list is shown instead.
        #expect(await model.show(agent: "blog") == false)
        asking = AgentSession(id: "blog", agent: "Codex", folder: asking.folder, name: "blog", state: .asking, since: .now, pid: 1, place: AgentPlace(app: "/Applications/iTerm.app"))
        mac.agents = [asking]
        #expect(await model.show(agent: "blog"))
        #expect(await model.show(agent: "other") == false)
    }

    @Test func tellsAboutAgentsAndTakesItBack() async {
        final class Log { var sent: [Message] = [], withdrawn: [String] = [] }
        let model = model(), log = Log()
        let watcher = Watcher(model: model, store: store) { log.sent.append($0) } withdraw: { log.withdrawn.append($0) }
        func be(_ state: AgentSession.State, _ ago: Double, asks: String? = nil) async {
            mac.agents = [AgentSession(id: "1", agent: "Codex", folder: URL(fileURLWithPath: "/x"), name: "Blog", task: "Dark theme", state: state, since: .now - ago, question: asks, pid: 1, place: AgentPlace(app: "/Applications/iTerm.app"))]
            await watcher.checkAgents()
        }
        watcher.appInFront = { "/Applications/Safari.app" }
        await be(.working, 90)
        await be(.asking, 20, asks: "Which blue?")
        #expect(log.sent == [Message(notice: .question, title: "Blog needs an answer", body: "Which blue?", agent: "1")] && log.withdrawn.isEmpty)
        await be(.working, 90)
        #expect(log.withdrawn == [log.sent[0].id])
        await be(.idle, 1)
        #expect(log.sent.last == Message(notice: .finished, title: "Blog is done", body: "Dark theme", agent: "1"))
        // In front of the user's eyes, nobody has to say it.
        watcher.appInFront = { "/Applications/iTerm.app" }
        await be(.working, 90)
        await be(.idle, 1)
        #expect(log.sent.count == 2)
    }

    /// A new project has no other copy yet. Its first minutes can't wait for the next regular look.
    @Test func looksAtOnceWhereAnAgentIsNew() async throws {
        let model = model(), watcher = Watcher(model: model, store: store) { _ in }
        watcher.home = home.url.real
        await model.refreshProjects()
        func work(in path: String) async {
            mac.agents = [AgentSession(id: "1", agent: "Codex", folder: home.url.appending(path: path), name: "x", state: .working, since: .now, pid: 1)]
            await watcher.checkAgents()
        }
        // Not a project, so there's nothing to find.
        try home.file("Documents/notes/a.md")
        await work(in: "Documents/notes")
        #expect(mac.looks == 1)

        try await home.project("Documents/blog")
        await work(in: "Documents/blog/src")
        #expect(mac.looks == 2)
        // It couldn't be read. Asking again and again wouldn't change that.
        await work(in: "Documents/blog/src")
        #expect(mac.looks == 2)

        let blog = home.url.appending(path: "Documents/blog").real
        mac.list = ProjectList(unread: [blog])
        await model.refreshProjects()
        await work(in: "Documents/blog")
        #expect(mac.looks == 3)
        // Deleted, forgotten and made again.
        mac.list = ProjectList()
        await model.refreshProjects()
        await work(in: "Documents/blog")
        #expect(mac.looks == 5)
    }

    @Test func leavesThePageOfADeletedProject() async throws {
        try home.file("Documents/blog/a.md")
        let model = model(), project = ProjectState(folder: home.url.appending(path: "Documents/blog"), name: "blog", copies: [], commitsOnlyHere: 1)
        mac.list = ProjectList(projects: [project])
        await model.refreshProjects()
        await model.open(project)
        await model.refreshProjects()
        #expect(model.page == .project)
        // Git may not have answered for once. The folder is there.
        mac.list = ProjectList()
        await model.refreshProjects()
        #expect(model.page == .project)
        home.delete("Documents/blog")
        await model.refreshProjects()
        #expect(model.page == .backup)
    }

    @Test func somethingToClickAlwaysStays() {
        let preferences = Preferences(store: store)
        preferences.use(.none)
        #expect(preferences.menuBarIcon == .none)
        // The last number goes, so the icon comes back.
        preferences.toggle(.memory)
        #expect(preferences.menuBarIcon == .memory && preferences.menuBarNumbers.isEmpty)
        #expect(!preferences.canUse(.none))
        preferences.use(.none)
        #expect(preferences.menuBarIcon == .memory)

        // Not even when the settings on the disk say something else.
        store.set("none", forKey: "menuBarIcon")
        store.set(["nonsense"], forKey: "menuBarNumbers")
        let look = MenuBarLook(model())
        #expect(look.icon == .memory && look.entries.isEmpty && look.image().size.width >= 16)
    }

    // MARK: Which apps it lists

    /// Found on a Mac that had just started: nothing was big, and the page stayed empty.
    @Test func listsTheBiggestAppsEvenIfNoneIsBig() async {
        func app(_ name: String, _ megabytes: Int64) -> AppUsage { AppUsage(id: name, name: name, bundlePath: "/Applications/\(name).app", pid: 1, bytes: megabytes << 20, load: 0, processes: 1, guests: []) }
        mac.memory = MemorySnapshot(total: 16 << 30, used: 15_800_000_000, swap: 2 << 30, pressure: .critical)
        let model = model()
        model.sample()
        mac.apps = [app("Notes", 60), app("Mail", 150), app("Music", 90), app("Clock", 20)]
        await model.refreshApps()
        #expect(model.apps.map(\.name) == ["Mail", "Music", "Notes"])
        #expect(model.needs.contains { $0.kind == .memory } && !model.needs.contains { $0.detail.contains("Mail") }, "quitting it wouldn't help")
        mac.apps.append(app("Browser", 900))
        await model.refreshApps()
        #expect(model.apps.map(\.name) == ["Browser"])
        #expect(model.needs.contains { $0.kind == .memory && $0.detail.contains("Browser") })
    }

    // MARK: Where it opens

    let screen = NSRect(x: 0, y: 0, width: 1470, height: 956), free = NSRect(x: 0, y: 70, width: 1470, height: 853)

    @Test func opensUnderTheIcon() {
        let icon = NSRect(x: 949, y: 927.5, width: 81, height: 24)
        #expect(PanelPlace.screen(of: icon, among: [screen]) == 0)
        #expect(PanelPlace.corner(under: icon, in: free) == NSPoint(x: 949 + 40.5 - Theme.width / 2, y: 921.5))
        // Next to the edge, all of it is still on the screen.
        #expect(PanelPlace.corner(under: NSRect(x: 1400, y: 927.5, width: 60, height: 24), in: free).x == 1470 - 8 - Theme.width)
        // On the screen to the left, whose menu bar is higher up.
        let left = NSRect(x: -1920, y: 200, width: 1920, height: 1080), there = NSRect(x: -400, y: 1256, width: 81, height: 24)
        #expect(PanelPlace.screen(of: there, among: [screen, left]) == 1)
    }

    /// A double click on a backup can be what starts the app. Then there's no icon yet, and once the panel opened where nobody could see it.
    @Test func opensWhereItCanBeSeenWithoutAnIcon() {
        for nowhere in [NSRect.zero, NSRect(x: 0, y: -24, width: 81, height: 24), NSRect(x: 0, y: 0, width: 81, height: 24), NSRect(x: -3000, y: 930, width: 81, height: 24)] {
            #expect(PanelPlace.screen(of: nowhere, among: [screen]) == nil)
        }
        #expect(PanelPlace.corner(under: nil, in: free) == NSPoint(x: 1470 - 8 - Theme.width, y: free.maxY - 6))
        // While the menu bar hides, the icon is above the screen.
        for height in [957.0, 970, 1000] { #expect(PanelPlace.corner(under: NSRect(x: 949, y: height, width: 81, height: 24), in: screen).y <= screen.maxY) }
    }

    // MARK: The picture

    @Test func showsTheChosenNumbersInAFixedOrder() {
        mac.agents = [agent(.working)]
        let model = model()
        for number in [MenuBarLook.Number.disk, .processor, .swap] { model.preferences.toggle(number) }
        let look = MenuBarLook(model)
        #expect(look.entries.map(\.number) == [.memory, .swap, .processor, .disk])
        #expect(look.entries.map(\.text) == [formatMemory(13_200_000_000), "2 GB", "71%", "118 GB"])
        #expect(look.words == "\(Product.name), Memory \(formatMemory(13_200_000_000)), Swap 2 GB, Processor 71%, Disk 118 GB")
    }

    @Test func everyIconDrawsAndLooksDifferent() {
        let model = model()
        var seen: Set<Data> = []
        for icon in MenuBarLook.Icon.allCases where icon != .none {
            let image = MenuBarLook.sample(icon, model).image()
            #expect(image.isTemplate && image.size.height == 22 && (14...26).contains(image.size.width), "\(icon) is \(image.size)")
            seen.insert(image.tiffRepresentation ?? Data())
        }
        #expect(seen.count == MenuBarLook.Icon.allCases.count - 1)
    }

    @Test func twoLinesTakeLessRoomAndADotIsAdded() {
        let model = model()
        for number in MenuBarLook.Number.allCases where number != .memory { model.preferences.toggle(number) }
        var look = MenuBarLook(model)
        let long = look.image().size.width
        look.isStacked = true
        #expect(look.image().size.width < long * 0.7)
        for icon in MenuBarLook.Icon.allCases {
            var calm = look, asking = look
            calm.icon = icon
            asking.icon = icon
            asking.alert = true
            #expect(calm.image().tiffRepresentation != asking.image().tiffRepresentation, "\(icon) shows no dot")
        }
    }

    @Test func theMenuOffersTheSameChoices() {
        let model = model(), target = NSObject()
        let menu = MenuBar.menu(model, target: target, #selector(NSObject.isEqual(_:)), #selector(NSObject.isEqual(_:)), #selector(NSObject.isEqual(_:)))
        #expect(menu.items.filter { $0.state == .on }.map(\.title) == ["Memory", "Memory"])
        let icons = MenuBarLook.Icon.allCases.map(\.name), numbers = MenuBarLook.Number.allCases.map(\.name)
        let titles: [[String]] = [["Icon"], icons, ["Numbers"], numbers, ["In Two Lines"]]
        #expect(menu.items.map(\.title) == titles.flatMap { $0 })
        // With one number there's nothing to put in two lines.
        #expect(menu.items.last?.action == nil)
    }

    // MARK: Pages

    @Test func opensWhereSomethingIsUrgentAndElseWhereItWas() async {
        let model = model()
        await model.opened()
        #expect(model.page == .agents && model.needs.isEmpty && !MenuBarLook(model).alert)
        model.go(.disk)
        await model.opened()
        #expect(model.page == .disk)

        mac.agents = [agent(.asking)]
        await model.refreshAgents()
        #expect(MenuBarLook(model).alert)
        await model.opened()
        #expect(model.page == .agents && model.level(of: .agents) == .watch && model.level(of: .disk) == .ok)

        // A full disk comes after a question, but is still said.
        mac.free = 5_000_000_000
        mac.agents = []
        await model.refreshAgents()
        await model.opened()
        #expect(model.needs.map(\.kind) == [.disk] && model.level(of: .disk) == .act)
        await model.opened()
        #expect(model.page == .disk)
    }

    @Test func aQuestionLeadsBackToWhereItWasAsked() async {
        mac.agents = [agent(.idle)]
        let model = model()
        await model.opened()
        model.go(.processor)
        model.reviewClose(mac.agents)
        #expect(model.page == .plan && model.shownPage == .processor)
        model.leavePlan()
        #expect(model.page == .processor && model.topic == .processor)
    }

    /// Apple's service for them hangs on some Macs. The rest of the list is there without it, and can be cleared.
    @Test func theListDoesntWaitForSimulators() async {
        mac.parts = [part("npm", gigabytes: 5)]
        mac.simulators = [part("simulators", gigabytes: 8, .checkFirst)]
        let gate = Gate()
        mac.holdsUpSimulators = gate
        let model = model()
        await model.scan()
        #expect(model.categories.map(\.id) == ["npm"] && model.hasList && model.canTidyUp)
        #expect(model.isScanning && model.lastScan == nil)
        model.reviewClear()
        await model.perform()
        #expect(model.categories.isEmpty && model.isScanning)
        await gate.open()
        await model.scanned()
        #expect(model.categories.map(\.id) == ["simulators"] && model.lastScan != nil)
        // A simulator that was deleted is gone at once, whenever the service answers.
        mac.holdsUpSimulators = Gate()
        model.setSelected(true, model.categories[0].items, in: model.categories[0])
        model.reviewClear()
        await model.perform()
        #expect(model.categories.isEmpty)
    }

    /// The panel looks again when it opens, and somebody quick has cleared before that ends.
    @Test func whatWasClearedDoesntComeBack() async {
        mac.parts = [part("npm", gigabytes: 5)]
        let model = model(), gate = Gate()
        await model.scan()
        #expect(model.categories.map(\.id) == ["npm"])
        mac.holdsUpTheNextLook = gate
        let slow = Task { await model.scan() }
        while mac.holdsUpTheNextLook != nil { await Task.yield() }
        model.reviewClear()
        await model.perform()
        #expect(model.stage == .finished(freed: 0) && model.categories.isEmpty)
        await gate.open()
        await slow.value
        #expect(model.categories.isEmpty && !model.isScanning)
    }

    /// Somebody quick clears while the simulators are still asked for, and their answer comes in the middle of it.
    @Test(.timeLimit(.minutes(1))) func anAnswerMayComeWhileClearing() async {
        mac.parts = [part("npm", gigabytes: 5)]
        mac.simulators = [part("simulators", gigabytes: 8, .checkFirst)]
        let gate = Gate(), model = model()
        mac.holdsUpSimulators = gate
        await model.scan()
        mac.whileClearing = {
            await gate.open()
            await model.scanned()
        }
        model.reviewClear()
        await model.perform()
        #expect(model.stage == .finished(freed: 0))
        await model.scanned()
        #expect(model.categories.map(\.id) == ["simulators"])
    }

    @Test func aLongJobIsOnlyStoppedByHand() async {
        func program(_ pid: pid_t, _ name: String, isOnPurpose: Bool = false, mayBeAtAJob: Bool = true) -> Program {
            var p = Proc(pid: pid, parent: 1, started: .now - 9 * 3600, path: "/node")
            p.load = 2
            return Program(processes: [p], name: name, project: "blog", ports: [], mayBeAtAJob: mayBeAtAJob, isOnPurpose: isOnPurpose)
        }
        let model = model()
        mac.leftovers = [program(8, "train.py", isOnPurpose: true)]
        await model.refreshAgents()
        #expect(model.needs.allSatisfy { $0.kind != .leftovers })
        model.reviewTidyUp()
        #expect(model.plan?.parts.isEmpty ?? true)
        // Nobody knows whether this one was meant to go on, and it takes a lot. So the user is told, and hears what it may be.
        mac.leftovers.append(program(9, "worker"))
        await model.refreshAgents()
        let need = model.needs.first { $0.kind == .leftovers }
        #expect(need?.title == "worker was left running")
        await model.act(on: try! #require(need))
        #expect(model.plan?.note == "No agent uses it any more, but it may still be at a job.")
        model.leavePlan()
        mac.leftovers.append(program(10, "vite", mayBeAtAJob: false))
        await model.refreshAgents()
        model.reviewTidyUp()
        #expect(model.plan?.parts.flatMap(\.items).map(\.name) == ["vite"])
        model.leavePlan()
        model.reviewStop([mac.leftovers[2]])
        #expect(model.plan?.note == "No agent uses it any more, and nothing is connected.")
    }

    @Test func nothingIsReadBeforeTheFirstPage() async {
        mac.agents = [agent(.asking)]
        let model = model(hasStarted: false)
        for page in AppModel.Page.topics + [.settings, .history] {
            model.go(page)
            #expect(model.page == .welcome)
        }
        await model.opened()
        #expect(model.page == .welcome && model.projects == nil && model.needs.isEmpty)
    }
}
