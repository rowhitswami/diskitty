import Foundation

/// A measurement over time.
public struct Trend: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public let date: Date
        public let value: Int64
    }

    public struct Change: Equatable, Sendable {
        public let by: Int64
        public let over: TimeInterval

        public init(by: Int64, over: TimeInterval) {
            self.by = by
            self.over = over
        }
    }

    public private(set) var points: [Point] = []
    public let keep: TimeInterval
    /// Points closer together than this replace each other.
    public let spacing: TimeInterval

    public init(keep: TimeInterval, spacing: TimeInterval = 0) {
        self.keep = keep
        self.spacing = spacing
    }

    public mutating func add(_ value: Int64, at now: Date) {
        // Anything in the future means the clock was set back.
        points.removeAll { now.timeIntervalSince($0.date) > keep || $0.date > now }
        if points.count >= 2, points[points.count - 1].date.timeIntervalSince(points[points.count - 2].date) < spacing { points.removeLast() }
        points.append(Point(date: now, value: value))
    }

    public var change: Change? {
        guard let first = points.first, let last = points.last, last.date > first.date else { return nil }
        return Change(by: last.value - first.value, over: last.date.timeIntervalSince(first.date))
    }
}

/// How busy something was in the last minutes, in equal steps.
public struct Pulse: Equatable, Sendable {
    public static let step: TimeInterval = 20, count = 12
    private struct Reading: Equatable { var step: Int, sum: Double, times: Double }
    private var readings: [Reading] = []

    public init() {}

    public mutating func add(_ value: Double, at now: Date) {
        let step = Self.step(now)
        // Anything in the future means the clock was set back.
        readings.removeAll { $0.step <= step - Self.count || $0.step > step }
        if let last = readings.indices.last, readings[last].step == step {
            readings[last].sum += value
            readings[last].times += 1
        } else {
            readings.append(Reading(step: step, sum: value, times: 1))
        }
    }

    /// Oldest first. A step without a reading is like the one before it.
    public func levels(at now: Date) -> [Double] {
        let step = Self.step(now)
        return (step - Self.count + 1...step).map { s in readings.last { $0.step <= s }.map { $0.sum / $0.times } ?? 0 }
    }

    private static func step(_ date: Date) -> Int { Int((date.timeIntervalSinceReferenceDate / step).rounded(.down)) }
}

/// A length of time in its largest unit, never less than a minute.
public enum Span: Equatable {
    case minutes(Int), hours(Int), days(Int)

    public init(_ seconds: TimeInterval) {
        let minutes = max(1, Int((seconds / 60).rounded())), hours = Int((seconds / 3600).rounded())
        self = minutes < 55 ? .minutes(minutes) : hours < 24 ? .hours(max(1, hours)) : .days(Int((seconds / 86400).rounded()))
    }
}

/// "12 min", "1 hr", "3 days"
public func formatSpan(_ seconds: TimeInterval) -> String {
    switch Span(seconds) {
    case .minutes(let n): localized("\(n) min")
    case .hours(let n): localized("\(n) hr")
    case .days(let n): localized("\(n) days")
    }
}

public enum Level: Int, Comparable, Sendable {
    case ok, watch, act
    public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
}

public struct Growth: Equatable, Sendable {
    public let by: Int64
    public let since: Date

    public init(by: Int64, since: Date) {
        self.by = by
        self.since = since
    }
}

public struct Limits: Equatable, Sendable {
    public var lowSpace: Int64
    public var growth: Int64
    public var swap: Int64

    public init(lowSpace: Int64, growth: Int64, swap: Int64) {
        self.lowSpace = lowSpace
        self.growth = growth
        self.swap = swap
    }
}

/// Is anything getting worse?
public struct Health: Equatable, Sendable {
    public let disk: Level
    public let memory: Level
    public let swap: Level
    /// A busy processor is doing its job. A hot one is slowing everything down.
    public let processor: Level
    public var worst: Level { max(disk, memory, swap, processor) }

    public init(space: DiskSpace?, growth: Growth?, memory snapshot: MemorySnapshot?, swapChange: Trend.Change?, heat: Heat = .normal, limits: Limits) {
        let grown = growth.map { $0.by >= limits.growth } ?? false
        disk = space.map { $0.free < limits.lowSpace ? .act : grown ? .watch : .ok } ?? .ok
        memory = switch snapshot?.pressure { case .critical: .act; case .warning: .watch; default: .ok }
        let used = snapshot?.swap ?? 0
        // Some swap is normal. A lot of it, or a quick rise, is what slows a Mac down.
        let rising = swapChange.map { $0.by >= 1 << 30 } ?? false
        swap = used >= limits.swap ? .act : rising && used >= 2 << 30 ? .watch : .ok
        processor = switch heat { case .tooHot: .act; case .hot: .watch; default: .ok }
    }
}

public enum MemoryAlert: Equatable, Sendable { case tight, swapHigh }

/// Decides when memory is worth a notification. Short spikes aren't.
public struct MemoryWatch: Equatable, Sendable {
    private var tightSince: Date?
    private var lastTightAlert: Date?
    private var toldAboutSwap = false

    public init() {}

    public mutating func check(_ memory: MemorySnapshot, swapLimit: Int64, at now: Date) -> MemoryAlert? {
        if memory.swap >= swapLimit {
            if !toldAboutSwap { toldAboutSwap = true; return .swapHigh }
        } else if memory.swap < swapLimit / 5 * 4 {
            // Only after it has clearly dropped, so hovering at the limit doesn't repeat the message.
            toldAboutSwap = false
        }
        guard memory.pressure != .normal else { tightSince = nil; return nil }
        let since = min(tightSince ?? now, now)
        tightSince = since
        guard now.timeIntervalSince(since) >= 120 else { return nil }
        if lastTightAlert?.isWithin(3600, of: now) == true { return nil }
        lastTightAlert = now
        return .tight
    }
}
