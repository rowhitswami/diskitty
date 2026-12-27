import AppKit
import SwiftUI
import AppCore

// Photographs the panel with made-up data, in windows beside the visible screen: pictures <folder for them> <project> <website|all>
// Nothing here reads, deletes or stops anything real. scripts/pictures.sh builds and starts it.

/// The way macOS offers since then asks for permission to record the screen, even for a program's own windows.
private typealias TakePicture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
private let takePicture = dlsym(dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW), "CGWindowListCreateImageFromArray").map { unsafeBitCast($0, to: TakePicture.self) }

private let output = URL(fileURLWithPath: CommandLine.arguments[1]), project = URL(fileURLWithPath: CommandLine.arguments[2])
/// The settings of the sample models go here, not into the Preferences folder.
private let scratch = FileManager.default.temporaryDirectory.appending(path: "panel-pictures-\(getpid())")

@MainActor private struct Studio {
    /// The website shows the panel on its own background picture. Glass takes on its colours.
    let walls = ["art", "art-dark"].map { NSImage(contentsOf: project.appending(path: "website/public/img/\($0).svg"))! }

    /// Only the panel, with nothing around its corners.
    func take(_ name: String, of model: AppModel, wait: Double = 0.75) async {
        for isDark in [false, true] {
            let size = NSSize(width: Theme.width + 2 * Theme.shadowRoom, height: Theme.height + Theme.shadowRoom + 16), place = NSRect(origin: NSPoint(x: -6000, y: 100), size: size)
            let back = NSWindow(contentRect: place, styleMask: .borderless, backing: .buffered, defer: false)
            let wall = NSImageView(frame: NSRect(origin: .zero, size: size))
            wall.image = walls[isDark ? 1 : 0]
            wall.imageScaling = .scaleAxesIndependently
            back.contentView = wall
            let front = NSPanel(contentRect: place, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            front.isOpaque = false
            front.backgroundColor = .clear
            front.hasShadow = false
            front.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            front.contentView = NSHostingView(rootView: PanelView(model: model).padding(.top, 16).environment(\.controlActiveState, .key))
            back.orderFrontRegardless()
            front.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(wait))
            var windows = [front, back].map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
            if let picture = takePicture?(.null, CFArrayCreate(nil, &windows, windows.count, nil)!, 1)?.takeRetainedValue(), let panel = cutOut(picture) {
                try? NSBitmapImageRep(cgImage: panel).representation(using: .png, properties: [:])?.write(to: output.appending(path: name + (isDark ? "-dark" : "") + ".png"))
            }
            front.orderOut(nil)
            back.orderOut(nil)
        }
    }

    private func cutOut(_ picture: CGImage) -> CGImage? {
        let k = 2.0, box = CGRect(x: Theme.shadowRoom * k, y: 16 * k, width: Theme.width * k, height: Theme.height * k), all = CGRect(origin: .zero, size: box.size)
        guard let panel = picture.cropping(to: box), let context = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.addPath(Path(roundedRect: all.insetBy(dx: 1, dy: 1), cornerRadius: Theme.corner * k - 1, style: .continuous).cgPath)
        context.clip()
        context.draw(panel, in: all)
        return context.makeImage()
    }
}

/// A panel that shows the sample Mac, as if it had been watching for a while.
@MainActor private func model(of mac: SampleMac, diskBefore: [Double] = [350, 352, 351, 361, 364, 370, 376], hasHistory: Bool = true) async -> AppModel {
    let store = UserDefaults(suiteName: scratch.appending(path: UUID().uuidString).path)!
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
        scan: { _, _ in mac.parts }, upkeep: { _ in }, versionSize: { 1_240_000_000 }, deleteVersions: {},
        perform: { items, _, started, finished in
            var results: [CleanResult] = []
            for item in items {
                await started(item)
                results.append(CleanResult(item: item, outcome: .done))
                await finished(results.last!)
            }
            mac.free += 17_300_000_000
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

@MainActor private func takeAll(_ studio: Studio, everything: Bool) async {
    let panel = await model(of: SampleMac())
    for (name, page) in [("agents", AppModel.Page.agents), ("memory", .memory), ("processor", .processor), ("disk", .disk), ("backup", .backup)] + (everything ? [("history", .history), ("settings", .settings), ("code", .code)] : []) {
        panel.go(page)
        await studio.take(name, of: panel)
    }
    panel.openAgents = ["Landing page"]
    panel.go(.agents)
    await studio.take("open", of: panel)
    panel.openAgents = []
    await panel.open(Samples.projects[1])
    await studio.take("project", of: panel)
    panel.go(.agents)
    panel.reviewTidyUp()
    await studio.take("ask", of: panel)
    guard everything else { return }

    await panel.perform()
    await studio.take("done", of: panel)
    panel.leavePlan()
    panel.go(.disk)
    panel.expanded = ["npm", "runtimes"]
    await studio.take("disk-open", of: panel)

    // One agent and nothing to do.
    let calm = SampleMac()
    (calm.agents, calm.leftovers, calm.servers, calm.parts) = ([calm.agents[3]], [], [], [])
    calm.projects = ProjectList(projects: [Samples.projects[4], Samples.projects[5]])
    let quiet = await model(of: calm, hasHistory: false)
    for (name, page) in [("calm-agents", AppModel.Page.agents), ("calm-disk", .disk), ("calm-backup", .backup), ("calm-history", .history)] {
        quiet.go(page)
        await studio.take(name, of: quiet)
    }

    // Everything is short, and the Mac is hot.
    let full = SampleMac()
    (full.free, full.load) = (12_000_000_000, 30)
    full.memory = MemorySnapshot(total: 16 << 30, used: gigabytes(15.3), swap: gigabytes(9.1), pressure: .critical)
    full.processor = ProcessorSnapshot(share: 0.98, cores: 10, heat: .hot, graphics: 0.4, battery: Battery(share: 0.14, isPluggedIn: false, left: 1500))
    let tight = await model(of: full, diskBefore: [440, 444, 452, 460, 471, 480, 482])
    for (name, page) in [("tight-memory", AppModel.Page.memory), ("tight-processor", .processor), ("tight-disk", .disk)] {
        tight.go(page)
        await studio.take(name, of: tight)
    }

    // An agent deleted a project's files. Then a backup from another Mac is opened, and the app starts for the first time.
    let lost = SampleMac()
    lost.projects.rescues = [Samples.rescue]
    lost.opensBackups = false
    let last = await model(of: lost)
    last.go(.backup)
    await studio.take("lost", of: last)
    last.review(Samples.rescue)
    await studio.take("put-back", of: last)
    last.leavePlan()
    await last.choose(URL(fileURLWithPath: "/Volumes/Backup/Blog.\(Product.fileType)"))
    await studio.take("unpack", of: last)
    last.preferences.hasStarted = false
    last.go(.welcome)
    await studio.take("welcome", of: last, wait: 1.8)
}

@main struct Photographer {
    @MainActor static func main() {
        sampleNames = (try? JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: project.appending(path: "scripts/pictures/names.json"))))?[Bundle.main.preferredLocalizations.first ?? "en"] ?? [:]
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            await takeAll(Studio(), everything: CommandLine.arguments[3] == "all")
            try? FileManager.default.removeItem(at: scratch)
            exit(0)
        }
        app.run()
    }
}
