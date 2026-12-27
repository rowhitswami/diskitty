import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: Data

    public init(status: Int32, output: Data) {
        self.status = status
        self.output = output
    }

    public var text: String { String(decoding: output, as: UTF8.self) }
}

/// Everything the core needs from the outside world, so tests can use a fake home folder.
public struct AppEnvironment: Sendable {
    public var home: URL
    public var run: @Sendable (_ tool: String, _ arguments: [String]) async -> CommandResult
    public var processes: @Sendable () async -> [String]

    public init(home: URL,
                run: @escaping @Sendable (String, [String]) async -> CommandResult,
                processes: @escaping @Sendable () async -> [String]) {
        self.home = home
        self.run = run
        self.processes = processes
    }

    public static let live = AppEnvironment(
        home: FileManager.default.homeDirectoryForCurrentUser,
        // A list takes seconds, or for ever when Apple's simulator service hangs. Measuring a large folder or deleting something can really take minutes.
        run: { await Shell.run($0, $1, limit: $1.contains("list") ? 60 : 900) },
        processes: {
            await Shell.run("/bin/ps", ["-axww", "-o", "args="]).text
                .split(separator: "\n").map(String.init)
        }
    )
}

public enum Shell {
    private static let queue = DispatchQueue(label: "app.shell", qos: .utility, attributes: .concurrent, autoreleaseFrequency: .workItem)

    /// What takes longer than `limit` is ended. Whoever asked would otherwise wait for ever, and everything after that too.
    public static func run(_ tool: String, _ arguments: [String], limit: TimeInterval = 120) async -> CommandResult {
        await withCheckedContinuation { continuation in
            queue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: tool)
                process.arguments = arguments
                // A program doesn't take over the priority of what starts it. This one mustn't slow down the user's own work.
                process.qualityOfService = .utility
                process.standardInput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                let pipe = Pipe()
                process.standardOutput = pipe
                let output = try? process.run(within: limit, reading: [pipe])
                continuation.resume(returning: CommandResult(status: output == nil ? -1 : process.terminationStatus, output: output?[0] ?? Data()))
            }
        }
    }
}

extension Process {
    /// Starts a tool the app needs itself, reads what it writes into `pipes`, and waits until it has ended. What takes longer than `limit` is ended, by force if it doesn't listen.
    ///
    /// Something it has started may go on without it and keep the pipes open, such as a connection that ssh holds for the next time.
    /// So once the tool itself has ended, this waits for one quiet second, and not until that has ended as well.
    func run(within limit: TimeInterval, reading pipes: [Pipe], input: Data? = nil) throws -> [Data] {
        // `waitUntilExit` can miss the end of a program that another thread has started, and then waits for ever.
        let end = DispatchGroup()
        func hasEnded(by time: DispatchTime = .now()) -> Bool { end.wait(timeout: time) == .success }
        end.enter()
        terminationHandler = { _ in end.leave() }
        let feed = input.map { _ in Pipe() }
        if let feed {
            // If it ends before it has read everything, writing the rest must only fail. By default, it would end the app.
            _ = fcntl(feed.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            standardInput = feed
        }
        do { try run() } catch {
            end.leave()
            throw error
        }
        if let feed, let input {
            DispatchQueue.global(qos: .utility).async {
                try? feed.fileHandleForWriting.write(contentsOf: input)
                try? feed.fileHandleForWriting.close()
            }
        }
        let start = Uptime.now
        func endIfLate() {
            let late = Uptime.now - start - limit
            guard late > 0, !hasEnded() else { return }
            if late > 5 { kill(processIdentifier, SIGKILL) } else { terminate() }
        }
        var data = pipes.map { _ in Data() }, buffer = [UInt8](repeating: 0, count: 1 << 16), ended: TimeInterval?, rounds = 0
        // All of them are read at once, or a full one would stop the tool.
        var wanted = pipes.map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        while wanted.contains(where: { $0.fd >= 0 }) {
            // In this order, or its last words could be lost: it may write them and end right after a second in which it was quiet.
            if ended == nil, hasEnded() { ended = Uptime.now }
            let ready = poll(&wanted, nfds_t(wanted.count), 1000)
            if let ended {
                // Whatever it wrote itself fits into the pipes, so it's read in the first of these rounds. More can only come from others.
                rounds += 1
                if ready == 0 || (rounds > 4 && Uptime.now - ended > 5) { break }
            }
            for i in wanted.indices where ready > 0 && wanted[i].revents != 0 {
                let count = read(wanted[i].fd, &buffer, buffer.count)
                if count > 0 { data[i].append(contentsOf: buffer[..<count]) }
                // Below zero, `poll` leaves it out.
                else if count == 0 || errno != EINTR { wanted[i].fd = -1 }
            }
            endIfLate()
        }
        while !hasEnded(by: .now() + 1) { endIfLate() }
        return data
    }
}

public struct DiskSpace: Equatable, Sendable {
    public let total: Int64
    public let free: Int64
    public var used: Int64 { total - free }

    public init(total: Int64, free: Int64) {
        self.total = total
        self.free = free
    }

    /// Matches the figure in Finder and System Settings, which counts space macOS can reclaim itself.
    public static func current() -> DiskSpace? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        // A new URL each time: resource values are cached per URL.
        let url = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity,
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return DiskSpace(total: Int64(total), free: free)
    }
}

/// macOS lets an app have 256 files open at a time. Watching many projects takes more than that.
public enum OpenFiles {
    public static func raiseLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        limit.rlim_cur = max(limit.rlim_cur, min(limit.rlim_max, rlim_t(OPEN_MAX)))
        setrlimit(RLIMIT_NOFILE, &limit)
    }
}

extension URL {
    /// The same place without any links on the way, which is how git names it too.
    public var real: URL {
        guard let found = realpath(path, nil) else { return self }
        defer { free(found) }
        return URL(fileURLWithPath: String(cString: found))
    }
}

func mapLimited<T: Sendable, R: Sendable>(_ input: [T], limit: Int, _ body: @escaping @Sendable (T) async -> R) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: input.count)
        var next = 0
        while next < min(limit, input.count) {
            let i = next
            group.addTask { (i, await body(input[i])) }
            next += 1
        }
        while let (i, r) = await group.next() {
            results[i] = r
            if next < input.count {
                let j = next
                group.addTask { (j, await body(input[j])) }
                next += 1
            }
        }
        return results.compactMap { $0 }
    }
}
