import CoreServices
import Darwin
import Foundation

/// Takes a version of a project a few seconds after something in it changes.
public final class VersionKeeper: @unchecked Sendable {
    public struct Target: Hashable, Sendable {
        public let folder: URL
        public let project: URL
        /// Folders inside it that tools make again.
        public let ignored: Set<String>

        public init(folder: URL, project: URL, ignored: Set<String> = []) {
            self.folder = folder
            self.project = project
            self.ignored = ignored
        }
    }

    private final class State {
        var target: Target
        /// Stays with the folder when it's renamed, which is how a rename is told apart from a deletion.
        let handle: Int32
        /// When the oldest change that isn't saved yet was made. All times here are counted in seconds the Mac was awake: with dates, nothing more would be saved after the clock is set back.
        var waitingSince: TimeInterval?
        var next: DispatchWorkItem?
        /// Not before then, so that large projects don't keep the disk busy.
        var ready: TimeInterval = 0
        var taken: TimeInterval?

        init(_ target: Target) {
            self.target = target
            handle = open(target.folder.path, O_EVTONLY | O_CLOEXEC)
        }

        deinit { if handle >= 0 { close(handle) } }
    }

    private let versions: Versions
    private let quiet: TimeInterval
    private let latest: TimeInterval
    private let rest: Double
    private let turn: TimeInterval
    private let queue = DispatchQueue(label: "app.versions", qos: .utility, autoreleaseFrequency: .workItem)
    private var states: [String: State] = [:] { didSet { dull = [] } }
    /// Folders something was reported from that doesn't matter, as macOS writes them.
    private var dull: [[CChar]] = []
    private var watched: Set<String> = []
    /// Each folder has a stream of its own. When an installation changes thousands of files at once, macOS loses track of everything the same stream is about, and all of that has to be looked through.
    private var streams: [Set<String>: FSEventStreamRef] = [:]
    private let mostStreams: Int
    /// Whatever macOS reported after this may not have been heard, because a stream was closed.
    private var last: FSEventStreamEventId?
    private var problems: [String: String] = [:]
    /// Folders something happened in since somebody last asked.
    private var touched: Set<String> = []
    /// Called after each new version, so the store doesn't grow past its limit until somebody looks.
    private let tidy: @Sendable (Versions) -> Void
    /// Called when a project was deleted or lost most of its files.
    private let onLoss: @Sendable (Rescue) -> Void

    /// `rest` is how many times longer than the last version took it waits before the next, so it never uses more than a twentieth of the time.
    /// After `turn`, a folder is looked at even though nothing was reported.
    /// macOS lets an app have about 500 streams. With more folders than `mostStreams`, some share one.
    public init(_ versions: Versions, quiet: TimeInterval = 4, latest: TimeInterval = 30, rest: Double = 20, turn: TimeInterval = 900, mostStreams: Int = 200, tidy: @escaping @Sendable (Versions) -> Void = { _ in }, onLoss: @escaping @Sendable (Rescue) -> Void) {
        self.versions = versions
        self.quiet = quiet
        self.latest = latest
        self.rest = rest
        self.turn = turn
        self.mostStreams = mostStreams
        self.tidy = tidy
        self.onLoss = onLoss
    }

    deinit { streams.keys.forEach(closeStream) }

    /// The folders that are listened to, each with those it shares a stream with.
    var listening: Set<Set<String>> { queue.sync { Set(streams.keys) } }

    /// Folders that no version could be taken of, and why.
    public func uncovered() async -> [String: String] {
        await withCheckedContinuation { c in
            queue.async { [self] in
                let isBlind = watched.isEmpty && !states.isEmpty
                c.resume(returning: isBlind ? states.mapValues { _ in localized("macOS doesn’t say when something changes") } : problems)
            }
        }
    }

    /// The folders something happened in since this was last asked. One that's only watched from now on counts too, because nobody knows about before.
    public func changes() async -> Set<String> {
        await withCheckedContinuation { c in
            queue.async {
                c.resume(returning: self.touched)
                self.touched = []
            }
        }
    }

    public func watch(_ targets: [Target]) {
        queue.async { [self] in
            let wanted = Dictionary(targets.map { ($0.folder.path, $0) }, uniquingKeysWith: { a, _ in a })
            dull = []
            for (path, state) in states where wanted[path] == nil {
                // A folder that's gone isn't found any more. Its last version still has to say so.
                if FileManager.default.fileExists(atPath: path) { state.next?.cancel(); states[path] = nil } else if state.waitingSince == nil { change(path, after: 0) }
            }
            for (path, target) in wanted {
                if let state = states[path] {
                    state.target = target
                } else {
                    states[path] = State(target)
                    touched.insert(path)
                    change(path, after: quiet)
                }
            }
            if watched != Set(states.keys) { openStreams() }
            // macOS says when it has skipped a change. In case it ever forgets to, or can't say anything, the folder that was looked at longest ago gets its turn, and only that one.
            let idle = states.filter { $0.value.next == nil }.min { $0.value.taken ?? .infinity < $1.value.taken ?? .infinity }
            if let idle, let taken = idle.value.taken, watched.isEmpty || Uptime.now - taken > turn { change(idle.key, after: quiet) }
        }
    }

    public func stop() {
        queue.sync {
            streams.keys.forEach(closeStream)
            states.values.forEach { $0.next?.cancel() }
            states = [:]
            watched = []
        }
    }

    /// Nothing is taken while this runs, so putting files back isn't mistaken for more work.
    public func pause<T: Sendable>(_ work: @escaping @Sendable (Versions) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result { try work(self.versions) }) } }
    }

    // MARK: Changes

    private func change(_ path: String, after delay: TimeInterval) {
        guard let state = states[path] else { return }
        let now = Uptime.now
        let first = state.waitingSince ?? now
        state.waitingSince = first
        // Waits for a quiet moment, but not forever: some tools never stop writing.
        let slow = ProcessInfo.processInfo.isLowPowerModeEnabled ? 4.0 : 1
        look(at: path, state, after: max(min(now + delay * slow, first + latest * slow), state.ready) - now)
    }

    private func look(at path: String, _ state: State, after delay: TimeInterval) {
        state.next?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.take(path) }
        state.next = work
        queue.asyncAfter(deadline: .now() + max(delay, 0), execute: work)
    }

    private func take(_ path: String) {
        guard let state = states[path] else { return }
        state.waitingSince = nil
        state.next = nil
        if !FileManager.default.fileExists(atPath: path), let new = whereabouts(state) {
            try? versions.moved(state.target.folder, to: new)
            states[path] = nil
            return
        }
        let began = Uptime.now
        var later: TimeInterval?
        do {
            let version = try versions.take(state.target.folder, project: state.target.project, ignored: state.target.ignored)
            problems[path] = nil
            later = versions.postponed
            if let version {
                try? versions.protectIndex()
                tidy(versions)
                if let rescue = try versions.rescues(in: state.target.folder).first(where: { $0.point == version.id }) { onLoss(rescue) }
            }
        } catch let problem as Versions.Problem {
            problems[path] = problem.text
        } catch {
            problems[path] = localized("Couldn’t be saved")
        }
        // The first one copies everything, so it says nothing about how long the next will take.
        let now = Uptime.now
        state.ready = state.taken == nil ? began : now + min((now - began) * rest, 60)
        state.taken = now
        // A large file that's written all the time was left out. If it rests from now on, nobody would say so again.
        if let later { look(at: path, state, after: max(later, state.ready - now)) }
    }

    /// Where a folder that isn't in its place went, or nil if it was deleted.
    private func whereabouts(_ state: State) -> URL? {
        guard state.handle >= 0 else { return nil }
        var info = stat(), there = stat()
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fstat(state.handle, &info) == 0, info.st_nlink > 0, fcntl(state.handle, F_GETPATH, &buffer) == 0 else { return nil }
        let path = String(cString: buffer)
        guard path != state.target.folder.path, !path.contains("/.Trash"), stat(path, &there) == 0, there.st_ino == info.st_ino, there.st_dev == info.st_dev else { return nil }
        return URL(fileURLWithPath: path)
    }

    // MARK: Watching

    private func closeStream(_ folders: Set<String>) {
        guard let stream = streams.removeValue(forKey: folders) else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class Link {
        weak var keeper: VersionKeeper?
        init(_ keeper: VersionKeeper) { self.keeper = keeper }
    }

    /// Opens the streams that are missing, and closes those nobody needs any more.
    private func openStreams() {
        watched = Set(states.keys)
        // Whatever is inside another one is watched along with it. Each folder costs an open file for every step of its path.
        let outer = watched.filter { path in !watched.contains { path.hasPrefix($0 + "/") } }.sorted()
        let size = max(1, (outer.count + mostStreams - 1) / mostStreams)
        let wanted = Set(stride(from: 0, to: outer.count, by: size).map { Set(outer[$0..<min($0 + size, outer.count)]) })
        for (folders, stream) in streams where !wanted.contains(folders) {
            if !folders.isDisjoint(with: watched) { last = min(last ?? .max, FSEventStreamGetLatestEventId(stream)) }
            closeStream(folders)
        }
        let start = last ?? FSEventsGetCurrentEventId()
        for folders in wanted where streams[folders] == nil {
            guard let stream = openStream(folders, since: start) else {
                // The next list of projects is the next try.
                (last, watched) = (start, [])
                return
            }
            streams[folders] = stream
        }
        last = nil
    }

    private func openStream(_ folders: Set<String>, since start: FSEventStreamEventId) -> FSEventStreamRef? {
        // The stream keeps the link, not the keeper, so a late message after the end reaches nobody instead of freed memory.
        let link = Link(self)
        defer { withExtendedLifetime(link) {} }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(link).toOpaque(),
                                           retain: { UnsafeRawPointer(Unmanaged<Link>.fromOpaque($0!).retain().toOpaque()) },
                                           release: { Unmanaged<Link>.fromOpaque($0!).release() }, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)
        let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info, let keeper = Unmanaged<Link>.fromOpaque(info).takeUnretainedValue().keeper else { return }
            let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            keeper.changed((0..<count).lazy.map { (paths[$0], Int(flags[$0])) })
        }, &context, Array(folders) as CFArray, start, 1, flags)
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        if FSEventStreamStart(stream) { return stream }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        return nil
    }

    /// The deepest watched folder that holds this one, written the same way: copies can be inside their project.
    private func owner(of path: String) -> String? {
        var step = path
        while states[step] == nil {
            guard let end = step.utf8.lastIndex(of: UInt8(ascii: "/")) else { return nil }
            step = String(step[..<end])
        }
        return step
    }

    /// The folders in which something changed. A build reports thousands, so most of them have to cost next to nothing.
    private func changed(_ reports: some Sequence<(path: UnsafePointer<CChar>, flags: Int)>) {
        // What one report from a folder led to holds for the others from there.
        var known = dull, found: Set<String> = []
        for (raw, flags) in reports where !known.contains(where: { strncmp(raw, $0, $0.count) == 0 }) {
            // Only says that everything from before has been told.
            if flags & kFSEventStreamEventFlagHistoryDone != 0 { continue }
            var path = String(cString: raw)
            if path.hasSuffix("/") { path.removeLast() }
            // When too much happens at once, macOS only says that something changed somewhere below. And a folder that's moved takes along what's inside.
            let isVague = flags & kFSEventStreamEventFlagMustScanSubDirs != 0
            let start = path + "/"
            for below in states.keys where below.hasPrefix(start) && (isVague || !FileManager.default.fileExists(atPath: below)) { found.insert(below) }
            guard let owner = owner(of: path), let state = states[owner] else { continue }
            let inside = Substring(path.utf8.dropFirst(owner.utf8.count + 1))
            let parts = inside.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }
            let madeAgain = parts.firstIndex(where: Rebuildable.always.contains).map { parts[...$0].joined(separator: "/") }
                ?? state.target.ignored.first { inside == $0 || inside.hasPrefix($0 + "/") }
            if madeAgain == nil { found.insert(owner) }
            let folder = owner + "/" + (madeAgain.map { $0 + "/" } ?? "")
            // Another watched folder inside has to be told apart.
            if states.keys.contains(where: { $0.hasPrefix(folder) }) { continue }
            known.append(folder.utf8CString.dropLast())
            if madeAgain != nil { dull = (dull + [folder.utf8CString.dropLast()]).suffix(16) }
        }
        for path in found {
            touched.insert(path)
            change(path, after: quiet)
        }
    }
}
