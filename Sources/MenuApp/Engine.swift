import CoreGraphics
import Foundation
import AppCore

/// Holds what the readings need to remember between two looks.
actor Engine {
    static let shared = Engine(home: FileManager.default.homeDirectoryForCurrentUser)

    let home: URL
    let support: URL
    private let git: Git?
    /// What's too old is deleted for good, so that's never decided by the date alone.
    private let clock: SureDate
    private let quiet: TimeInterval
    private var opened: (versions: Versions, keeper: VersionKeeper)?
    private let backups: Backups?
    private let reader: ProjectReader?
    private var table: ProcessTable?
    private var scan: AgentScan?
    /// The last two, so one of them is always old enough to compare with.
    private var appLooks: [AppUsage.Look] = []
    private let records = AgentRecords()
    /// Measuring a copy means reading every file in it, so a size is kept until the copy changes.
    private var sizes: [String: Int64] = [:]
    private var inspected: [WorkCopy] = []
    /// The latest look at the projects, whether it has ended or not.
    private(set) var looking: Task<ProjectList, Never>?
    private var timeMachine: (isOn: Bool, asked: TimeInterval)?

    /// Set before anything is watched.
    nonisolated(unsafe) static var onLoss: @Sendable (Rescue) -> Void = { _ in }
    private let keys: Keys

    /// `quiet` is how long a folder has to be left alone before the next version is taken.
    init(home: URL, keys: Keys = .keychain, quiet: TimeInterval = 4) {
        let home = home.real
        OpenFiles.raiseLimit()
        self.keys = keys
        self.home = home
        let support = home.appending(path: "Library/Application Support/\(Product.name)"), git = Git()
        self.support = support
        self.git = git
        self.quiet = quiet
        clock = SureDate(support.appending(path: "Clock.json"))
        backups = git.map { Backups(git: $0, support: support) }
        reader = git.map { ProjectReader(git: $0, home: home) }
    }

    var versions: Versions? { openVersions()?.versions }
    private var keeper: VersionKeeper? { openVersions()?.keeper }

    /// If it doesn't work, it's tried again each time: the disk may only have been full for a while.
    private func openVersions() -> (versions: Versions, keeper: VersionKeeper)? {
        if opened == nil, let versions = try? Versions(root: support.appending(path: "Versions")) {
            opened = (versions, VersionKeeper(versions, quiet: quiet, tidy: { [clock] in try? $0.tidy(free: DiskSpace.current()?.free, now: clock.now()) }) { Engine.onLoss($0) })
        }
        return opened
    }

    private var copies: CopyKeeper? { git.map { CopyKeeper(git: $0, home: home, store: support.appending(path: "Put away")) } }

    func agents() async -> AgentScan {
        // How busy something is only shows between two looks.
        if table == nil {
            table = .current()
            try? await Task.sleep(for: .seconds(1))
        }
        // Two pages may ask at the same moment. A difference over a fraction of a second would only be noise.
        if let table, let scan, Uptime.now - table.taken < 1 { return scan }
        let before = table, now = ProcessTable.current(after: before)
        let result = AgentScan(home: home, table: now, before: before, records: records)
        (table, scan) = (now, result)
        return result
    }

    /// Agents have a page of their own, so they aren't counted for the app their window is in.
    func apps() async -> [AppUsage] {
        // Compared with a look from long ago, a program that has just gone wild would seem harmless.
        if appLooks.last.map({ Uptime.now - $0.taken > 20 }) ?? true { appLooks = [AppUsage.current(agents: scan?.members ?? []).look] }
        if appLooks.count == 1 {
            // Over a fraction of a second, everything seems to do nothing.
            let age = Uptime.now - appLooks[0].taken
            if age < 1 { try? await Task.sleep(for: .seconds(1 - age)) }
        }
        let last = appLooks.last { Uptime.now - $0.taken >= 1 } ?? appLooks[0]
        let (apps, look) = AppUsage.current(agents: scan?.members ?? [], since: last)
        if let newest = appLooks.last, look.taken - newest.taken >= 1 { appLooks = [newest, look] }
        return apps
    }

    // MARK: Projects

    /// Reads the projects something changed in, or with `fully` all of them. With `watching`, versions of them are kept from now on.
    func projects(fully: Bool = true, watching: Bool = true) async -> ProjectList {
        // One after the other. What changed is only said once, so of two at the same time, one would miss it.
        let before = looking
        let next = Task { _ = await before?.value; return await look(fully: fully, watching: watching) }
        looking = next
        return await next.value
    }

    private func look(fully: Bool, watching: Bool) async -> ProjectList {
        guard let reader else { return ProjectList() }
        // Projects can be anywhere. Where an agent works, or has worked before, is a good place to look.
        let hints = (scan?.sessions.map(\.folder) ?? []) + ((try? versions?.folders()) ?? [])
        let changed = await keeper?.changes()
        let found = await reader.read(hints: hints, changed: fully || !watching ? nil : changed)
        inspected = found.copies
        var list = ProjectList(projects: found.projects, unread: found.unread)
        for i in list.projects.indices { list.projects[i] = await backups?.check(list.projects[i]) ?? list.projects[i] }
        list.putAway = copies?.records() ?? []
        list.backupKey = await backups?.newestKey
        list.hasTimeMachine = await hasTimeMachine()
        guard watching else { return list }
        guard let keeper else {
            list.uncovered = Dictionary(found.targets.map { ($0.folder.path, localized("The versions can’t be read")) }, uniquingKeysWith: { a, _ in a })
            return list
        }
        keeper.watch(found.targets)
        list.uncovered = await keeper.uncovered()
        // A copy that went away took its branch with it on purpose, more often than not. It's offered on the project's own page.
        list.rescues = ((try? versions?.rescues()) ?? []).filter { !$0.isCopy && Date.now.timeIntervalSince($0.date) < Versions.promise }
        return list
    }

    func detail(_ project: ProjectState) async -> ProjectDetail {
        var detail = ProjectDetail(backups: await backups?.records(of: project.id) ?? [])
        // Asked here and not while drawing, because a disk that's asleep takes its time to answer.
        detail.away = Set(detail.backups.map(\.file).filter { !FileManager.default.fileExists(atPath: $0) })
        guard let versions else { return detail }
        let gone = ((try? versions.rescues()) ?? []).filter { $0.isCopy && $0.project.path == project.folder.path }.map(\.folder)
        for folder in project.copies.map(\.folder) + gone {
            let choices = (try? versions.choices(folder)) ?? []
            if folder.path == project.folder.path || !choices.isEmpty { detail.places.append(.init(folder: folder, name: folder.lastPathComponent, versions: choices, isGone: !FileManager.default.fileExists(atPath: folder.path))) }
        }
        return detail
    }

    func dismiss(_ rescue: Rescue) { try? versions?.dismiss(rescue) }

    /// Without administrator rights, macOS only says whether Time Machine has a disk, not when it last ran.
    private func hasTimeMachine() async -> Bool {
        if let timeMachine, Uptime.now - timeMachine.asked < 3600 { return timeMachine.isOn }
        let answer = await Shell.run("/usr/bin/tmutil", ["destinationinfo"])
        let isOn = answer.status == 0 && answer.text.contains("ID")
        timeMachine = (isOn, Uptime.now)
        return isOn
    }

    // MARK: Disk

    /// Copies nobody needs any more. One with another project in it, such as a submodule or a copy of a copy, would take that along.
    func finishedCopies(foldersInUse: [String], now: Date) -> [WorkCopy] {
        inspected.filter { copy in copy.isFinished(at: now, quietFor: CopyKeeper.quiet, foldersInUse: foldersInUse) && !inspected.contains { $0.id.hasPrefix(copy.id + "/") } }
    }

    nonisolated func simulators() async -> [AppCore.Category] { await Scanner().simulators() }

    func scan(chatAgeDays: Int, foldersInUse: [String]) async -> [AppCore.Category] {
        let now = clock.now()
        async let files = Scanner(chatAgeDays: chatAgeDays, now: now).scan()
        var made: [Item] = [], own: [Item] = []
        for copy in finishedCopies(foldersInUse: foldersInUse, now: now) {
            let key = copy.id + (copy.head ?? "")
            if sizes[key] == nil { sizes[key] = await copies?.frees(copy) }
            let item = Item(id: "copy:" + copy.id, name: copy.branch ?? copy.folder.lastPathComponent,
                            detail: listed([AgentScan.projectName(copy.project, home: home), localized("last used \(copy.lastTouched.map(formatDay) ?? localized("a while ago"))")]), bytes: sizes[key] ?? 0, action: .copy(copy), revealURL: copy.folder)
            if copy.isMadeByAgent { made.append(item) } else { own.append(item) }
        }
        let copies = [AppCore.Category(id: "copies", name: localized("Finished agent copies"), note: localized("Saved online. Undo for 30 days"), tier: .safe, items: made.sorted { $0.bytes > $1.bytes }),
                      AppCore.Category(id: "copies-own", name: localized("Other finished copies"), note: localized("Maybe your own. Undo for 30 days"), tier: .checkFirst, items: own.sorted { $0.bytes > $1.bytes })]
        return await files + copies.filter { $0.bytes >= 50_000_000 }
    }

    // MARK: Doing

    func perform(_ items: [Item], _ settings: JobSettings, started: @escaping @Sendable (Item) async -> Void,
                 finished: @escaping @Sendable (CleanResult) async -> Void) async -> [CleanResult] {
        await Cleaner(chatAgeDays: settings.chatAgeDays, now: clock.now(), copies: copies) { await self.keep($0, settings) }.clean(items, started: started, finished: finished)
    }

    private func keep(_ item: Item, _ settings: JobSettings) async -> CleanResult {
        func result(_ outcome: Outcome, _ place: URL? = nil) -> CleanResult { CleanResult(item: item, outcome: outcome, place: place) }
        do {
            switch item.action {
            case .close(let session):
                // It may have got a new job since the list was made.
                guard let now = await agents().sessions.first(where: { $0.id == session.id }) else { return result(.skipped(localized("Already closed"))) }
                return result(await AgentScan.close(now))
            case .backUp(let project):
                guard let folder = settings.backupFolder else { return result(.skipped(localized("Choose where backups go first"))) }
                guard let backups else { return result(.skipped(localized("Git isn’t installed"))) }
                // Read again, because the list may be minutes old.
                let fresh = await reread(project)
                let outcome = await backups.backUp(fresh, to: folder, key: try keys.loadOrMake(), sure: clock.now())
                return CleanResult(item: item, outcome: outcome, written: outcome == .done ? await backups.records(of: project.id).first?.bytes ?? 0 : 0)
            case .putBack(let folder, let version):
                guard let keeper else { return result(.failed(localized("The versions can’t be read"))) }
                let ignored: Set<String>? = if let git { await IgnoredFolders.of(folder, git) } else { nil }
                _ = try await keeper.pause { try $0.putBack(folder, to: version, ignored: ignored) }
                reader?.forget()
                return result(.done, folder)
            case .unpack(let file, let code, let parent):
                guard let backups else { return result(.skipped(localized("Git isn’t installed"))) }
                guard let key = try code.map({ BackupKey(code: $0) }) ?? keys.load() else { return result(.skipped(localized("The recovery code isn’t complete"))) }
                return result(.done, try await backups.restore(file, key: key, into: parent))
            case .letGo(let rescue):
                let isGone = try await keeper?.pause { try $0.letGo(rescue) } ?? false
                return result(isGone ? .done : .skipped(localized("Used since the last check")))
            case .bringBack(let record):
                let outcome = await copies?.bringBack(record) ?? .skipped(localized("Git isn’t installed"))
                reader?.forget()
                return result(outcome, outcome == .done ? URL(fileURLWithPath: record.folder) : nil)
            default: return result(.skipped(localized("Not possible here")))
            }
        } catch let problem as Backups.Problem {
            return result(.failed(problem.text))
        } catch let problem as Versions.Problem {
            return result(.failed(problem.text))
        } catch let problem as KeyStore.Problem {
            return result(.failed(problem.text))
        } catch {
            return result(.failed(error.localizedDescription))
        }
    }

    private func reread(_ project: ProjectState) async -> ProjectState {
        guard let git else { return project }
        let finder = Projects(git: git, home: home)
        let copies = await finder.inspect([project.folder]).copies
        return await finder.group(copies).first { $0.id == project.id } ?? project
    }

    /// Whether this Mac's own key opens a backup. If not, the user has to type the code it was made with.
    func opens(_ file: URL) -> Bool { (try? keys.load()).flatMap { $0 }.map { backups?.fits(file, $0) ?? false } ?? false }

    // MARK: Upkeep

    /// If the last run was ended in the middle of a backup, files are still lying there unlocked.
    func clearInterrupted() async { await backups?.clearLeftovers(now: clock.now()) }

    /// Lets go of old versions and copies. Called about once an hour.
    func tidyOwnFiles(free: Int64) async {
        let now = clock.now()
        await copies?.forgetOld(now: now)
        await backups?.clearLeftovers(now: now)
        guard let versions else { return }
        // An empty file remembers when this was done last, so it isn't done again after every start.
        let mark = support.appending(path: "Versions/tidied")
        let last = (try? FileManager.default.attributesOfItem(atPath: mark.path))?[.modificationDate] as? Date
        let isDue = last?.isWithin(12 * 3600) != true
        if isDue { try? Data().write(to: mark) }
        try? versions.tidy(free: free, always: isDue, now: now)
    }

    func versionSize() -> Int64 { versions?.size ?? 0 }

    func deleteVersions() async { _ = try? await keeper?.pause { try $0.deleteAll() } }

    /// Stops watching, before the app ends.
    func stop() { opened?.keeper.stop() }
}

/// How long ago the user last touched the keyboard or mouse.
func secondsIdle() -> TimeInterval {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
}
