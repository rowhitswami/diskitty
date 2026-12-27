import Foundation

public enum Uptime {
    /// How long the Mac has been awake since it was started. Unlike the date, nobody can set this clock.
    public static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// The same, together with the time it was asleep.
    public static var withSleep: TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }
}

extension Date {
    /// Less than this long ago. A date in the future was written down while the clock was wrong, so it counts as long past.
    public func isWithin(_ seconds: TimeInterval, of now: Date = .now) -> Bool { (0..<seconds).contains(now.timeIntervalSince(self)) }
}

/// The date, as far as it can be relied on. What's too old is deleted for good, so a clock that was only set ahead for an hour mustn't be enough for that.
///
/// It keeps the dates from the last 24 hours the Mac was awake, counts on from each of them with a clock nobody can set, and takes the earliest.
/// So a jump only counts once somebody has lived with it for a day.
public final class SureDate: @unchecked Sendable {
    private struct Look: Codable {
        let date: Date
        /// How long the app had been open by then, all in all: without the time the Mac was asleep, and with it.
        let awake: TimeInterval, all: TimeInterval
    }

    static let trial: TimeInterval = 86400

    private let file: URL
    private let lock = NSLock()
    private var looks: [Look]
    private var awake: TimeInterval, all: TimeInterval
    private var last: (awake: TimeInterval, all: TimeInterval)?

    public init(_ file: URL) {
        self.file = file
        looks = (try? JSONDecoder().decode([Look].self, from: Data(contentsOf: file))) ?? []
        (awake, all) = (looks.last?.awake ?? 0, looks.last?.all ?? 0)
    }

    public func now(_ date: Date = .now, uptime: TimeInterval = Uptime.now, withSleep: TimeInterval = Uptime.withSleep) -> Date {
        lock.lock(); defer { lock.unlock() }
        // How long the app was closed is something only the date could tell, so that time doesn't count.
        awake += max(uptime - (last?.awake ?? uptime), 0)
        all += max(withSleep - (last?.all ?? withSleep), 0)
        last = (uptime, withSleep)
        // One from before the trial stays, so there's always something to compare with.
        looks.removeFirst(looks.lastIndex { awake - $0.awake >= Self.trial } ?? 0)
        let sure = looks.map { $0.date + (all - $0.all) }.min().map { min($0, date) } ?? date
        if looks.last.map({ awake - $0.awake >= 3000 }) ?? true {
            looks.append(Look(date: date, awake: awake, all: all))
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? JSONEncoder().encode(looks).write(to: file, options: .atomic)
        }
        return sure
    }
}
