import Foundation

/// Does only what it's given, and checks each item again right before touching it.
public struct Cleaner: Sendable {
    public var env: AppEnvironment
    public var chatAgeDays: Int
    /// What the age of a chat is counted from, and how long nobody has touched a copy.
    public var now: Date
    public var copies: CopyKeeper?
    /// Does what isn't cleaning: backing up and putting back.
    public var keep: (@Sendable (Item) async -> CleanResult)?

    public init(env: AppEnvironment = .live, chatAgeDays: Int = 7, now: Date = .now, copies: CopyKeeper? = nil, keep: (@Sendable (Item) async -> CleanResult)? = nil) {
        self.env = env
        self.chatAgeDays = chatAgeDays
        self.now = now
        self.copies = copies
        self.keep = keep
    }

    public func clean(_ items: [Item], started: @Sendable (Item) async -> Void = { _ in },
                      finished: @Sendable (CleanResult) async -> Void = { _ in }) async -> [CleanResult] {
        var results: [CleanResult] = []
        for item in items {
            await started(item)
            let result = await perform(item)
            await finished(result)
            results.append(result)
        }
        return results
    }

    private func perform(_ item: Item) async -> CleanResult {
        let outcome: Outcome
        switch item.action {
        case .folder(let url): outcome = await removeFolder(url)
        case .chats(let chats): outcome = await removeChats(chats)
        case .simulator(let udid): outcome = await removeSimulator(udid)
        case .simulatorSystem(let id): outcome = await removeRuntime(id)
        case .copy(let copy): outcome = await copies?.putAway(copy, bytes: item.bytes, now: now) ?? .skipped(localized("Git isn’t installed"))
        case .stop(let program): outcome = await AgentScan.stop(program)
        case .close, .backUp, .putBack, .unpack, .bringBack, .letGo: return await keep?(item) ?? CleanResult(item: item, outcome: .skipped(localized("Not possible here")))
        }
        return CleanResult(item: item, outcome: outcome)
    }

    private func removeFolder(_ url: URL) async -> Outcome {
        if let refusal = PathGuard.refusal(for: url, home: env.home) { return .skipped(refusal) }
        guard FileManager.default.fileExists(atPath: url.path) else { return .skipped(localized("Already gone")) }
        let checks = Catalog.entry(for: url, home: env.home)?.busy ?? []
        if let busy = Catalog.busyReason(checks: checks, path: url.path, processes: await env.processes()) { return .skipped(busy) }
        return await offMain {
            do { try FileManager.default.removeItem(at: url) } catch { return .failed(error.localizedDescription) }
            if url.pathExtension == "xcarchive" {
                // rmdir only succeeds on an empty folder, so other archives from that day are safe.
                rmdir(url.deletingLastPathComponent().path)
            }
            return .done
        }
    }

    private func removeChats(_ chats: [Chat]) async -> Outcome {
        let live = Chats.liveText(home: env.home, processes: await env.processes())
        let cutoff = now - Double(chatAgeDays) * 86400
        let root = env.home.appending(path: Catalog.chatsPath).path
        return await offMain {
            var kept = 0
            for chat in chats {
                let expected = chat.urls.allSatisfy {
                    $0.deletingLastPathComponent().deletingLastPathComponent().path == root
                        && Chats.isChatID($0.deletingPathExtension().lastPathComponent)
                }
                guard expected, !live.contains(chat.id.lowercased()),
                      let (last, _) = Chats.measure(chat.urls), last < cutoff else { kept += 1; continue }
                do { for url in chat.urls { try FileManager.default.removeItem(at: url) } }
                catch { return .failed(error.localizedDescription) }
            }
            return kept == 0 ? .done : .skipped(localized("Kept \(kept) used since the last check"))
        }
    }

    private func removeSimulator(_ udid: String) async -> Outcome {
        guard let match = await Simulators.devices(env)?.first(where: { $0.device.udid == udid }) else { return .skipped(localized("Already gone")) }
        guard match.device.state == "Shutdown" else { return .skipped(localized("Shut it down first")) }
        return await Simulators.delete(env, ["delete", udid]) ? .done : .failed(localized("Xcode couldn’t delete it"))
    }

    private func removeRuntime(_ id: String) async -> Outcome {
        guard let runtime = await Simulators.runtimes(env)?.first(where: { $0.identifier == id }) else { return .skipped(localized("Already gone")) }
        guard let devices = await Simulators.devices(env) else { return .skipped(localized("Couldn’t check if it’s in use")) }
        if devices.contains(where: { $0.runtime == runtime.runtimeIdentifier && $0.device.state != "Shutdown" }) {
            return .skipped(localized("A simulator is using it"))
        }
        guard await Simulators.delete(env, ["runtime", "delete", id]) else { return .failed(localized("Xcode couldn’t delete it")) }
        // simctl returns before the files are gone.
        for _ in 0..<30 {
            if let left = await Simulators.runtimes(env), !left.contains(where: { $0.identifier == id }) { return .done }
            try? await Task.sleep(for: .seconds(2))
        }
        return .failed(localized("Xcode is still deleting it"))
    }

    private func offMain(_ work: @escaping @Sendable () -> Outcome) async -> Outcome {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) } }
    }
}
