import Foundation

public struct Scanner: Sendable {
    public var env: AppEnvironment
    public var chatAgeDays: Int
    /// Smaller categories aren't worth the user's attention.
    public var minimumBytes: Int64
    /// What the age of a chat is counted from.
    public var now: Date

    public init(env: AppEnvironment = .live, chatAgeDays: Int = 7, minimumBytes: Int64 = 50_000_000, now: Date = .now) {
        self.env = env
        self.chatAgeDays = chatAgeDays
        self.minimumBytes = minimumBytes
        self.now = now
    }

    /// Read-only. Everything but the simulators.
    public func scan() async -> [Category] {
        let processes = await env.processes()
        async let folders = mapLimited(Catalog.folders, limit: 4) { await scanFolder($0, processes) }
        async let archives = scanArchives()
        async let chats = scanChats(processes)
        return worthwhile(await folders + [archives, chats])
    }

    /// Read-only. On its own, because only Apple's simulator service knows, and it can take a minute to answer or hang.
    public func simulators() async -> [Category] { worthwhile(await scanSimulators()) }

    private func worthwhile(_ all: [Category]) -> [Category] { all.filter { !$0.items.isEmpty && $0.bytes >= minimumBytes } }

    private func size(_ url: URL) async -> Int64 {
        let text = await env.run("/usr/bin/du", ["-skx", url.path]).text
        return (text.split(whereSeparator: \.isWhitespace).first.flatMap { Int64($0) } ?? 0) * 1024
    }

    private func scanFolder(_ rule: FolderRule, _ processes: [String]) async -> Category {
        var items: [Item] = []
        for entry in rule.entries {
            let url = env.home.appending(path: entry.path)
            guard FileManager.default.fileExists(atPath: url.path), PathGuard.refusal(for: url, home: env.home) == nil else { continue }
            let bytes = await size(url)
            guard bytes >= 1_000_000 || minimumBytes == 0 else { continue }
            items.append(Item(id: entry.path, name: entry.name, bytes: bytes, action: .folder(url),
                              blocked: Catalog.busyReason(checks: entry.busy, path: url.path, processes: processes),
                              revealURL: url))
        }
        return Category(id: rule.id, name: rule.name, note: rule.note, tier: rule.tier, items: items.sorted { $0.bytes > $1.bytes })
    }

    private func scanArchives() async -> Category {
        let fm = FileManager.default
        let root = env.home.appending(path: Catalog.archivesPath)
        let days = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        let urls = days.flatMap { day in
            ((try? fm.contentsOfDirectory(atPath: root.appending(path: day).path)) ?? [])
                .filter { $0.hasSuffix(".xcarchive") }
                .map { root.appending(path: day).appending(path: $0) }
        }.filter { PathGuard.refusal(for: $0, home: env.home) == nil }

        let items = await mapLimited(urls, limit: 4) { url -> Item in
            let info = NSDictionary(contentsOf: url.appending(path: "Info.plist"))
            let app = info?["ApplicationProperties"] as? [String: Any]
            var name = info?["Name"] as? String ?? url.deletingPathExtension().lastPathComponent
            if let version = app?["CFBundleShortVersionString"] as? String { name += " " + version }
            if let build = app?["CFBundleVersion"] as? String { name += " (\(build))" }
            let made = (info?["CreationDate"] as? Date).map { localized("Made \(formatDay($0))") }
            let id = "archive:" + url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
            return Item(id: id, name: name, detail: made, bytes: await size(url), action: .folder(url), revealURL: url)
        }
        return Category(id: "archives", name: localized("Xcode archives"), note: localized("Needed to read crash reports"),
                        tier: .checkFirst, items: items.sorted { $0.id > $1.id })
    }

    private func scanSimulators() async -> [Category] {
        async let deviceList = Simulators.devices(env)
        async let runtimeList = Simulators.runtimes(env)
        let devices = await deviceList ?? []
        let deviceItems = devices.map { runtime, d in
            let detail = listed([Simulators.systemName(runtime), d.isAvailable == false ? localized("not installed") : nil, Simulators.lastUsed(d.lastUsedAt)])
            return Item(id: "sim:" + d.udid, name: d.name, detail: detail, bytes: (d.dataPathSize ?? 0) + (d.logPathSize ?? 0),
                        action: .simulator(udid: d.udid), blocked: d.state == "Shutdown" ? nil : localized("Shut it down first"))
        }
        let running = Set(devices.filter { $0.device.state != "Shutdown" }.map(\.runtime))
        let runtimeItems = (await runtimeList ?? []).filter { $0.deletable == true }.map { r in
            let inUse = r.runtimeIdentifier.map(running.contains) ?? false
            return Item(id: "runtime:" + r.identifier, name: Simulators.systemName(r.runtimeIdentifier ?? localized("Simulator system")),
                        detail: listed([r.build.map { localized("Build \($0)") }, Simulators.lastUsed(r.lastUsedAt) ?? localized("no record of use")]),
                        bytes: r.sizeBytes ?? 0, action: .simulatorSystem(id: r.identifier),
                        blocked: inUse ? localized("A simulator is using it") : nil)
        }
        return [
            Category(id: "simulators", name: localized("Simulators"), note: localized("Deletes their apps and test data"), tier: .checkFirst,
                     items: deviceItems.sorted { $0.bytes > $1.bytes }),
            Category(id: "runtimes", name: localized("Simulator systems"), note: localized("Download again in Xcode"), tier: .checkFirst,
                     items: runtimeItems.sorted { ($0.name, $0.id) < ($1.name, $1.id) }),
        ]
    }

    private func scanChats(_ processes: [String]) async -> Category {
        let root = env.home.appending(path: Catalog.chatsPath)
        let cutoff = now - Double(chatAgeDays) * 86400
        let live = Chats.liveText(home: env.home, processes: processes)
        let items = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).compactMap { folder -> Item? in
            let project = root.appending(path: folder)
            let chats = Chats.old(inProject: project, cutoff: cutoff, live: live)
            guard let last = chats.last else { return nil }
            return Item(id: "chats:" + folder, name: Chats.displayName(folder, home: env.home),
                        detail: listed([localized("\(chats.count) chats"), localized("last used \(formatDay(last.lastUsed))")]),
                        bytes: chats.reduce(0) { $0 + $1.bytes }, action: .chats(chats), revealURL: project)
        }
        return Category(id: "chats", name: localized("Old Claude Code chats"), note: localized("Unused \(chatAgeDays)+ days, notes are kept"),
                        tier: .checkFirst, items: items.sorted { $0.bytes > $1.bytes })
    }
}
