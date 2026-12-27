import Foundation

public struct WatchSettings: Equatable, Sendable {
    public var checkEvery: TimeInterval
    public var growth: Int64
    public var lowSpace: Int64

    public init(checkEvery: TimeInterval, growth: Int64, lowSpace: Int64) {
        self.checkEvery = checkEvery
        self.growth = growth
        self.lowSpace = lowSpace
    }
}

public enum DiskAlert: Equatable, Sendable {
    case grew(by: Int64, since: Date)
    case low(free: Int64)
}

/// Decides when disk use has grown enough to mention.
public struct GrowthWatch: Codable, Equatable, Sendable {
    public private(set) var baselineUsed: Int64?
    public private(set) var baselineDate: Date?
    public private(set) var lastCheck: Date?
    public private(set) var lastLowAlert: Date?

    public init() {}

    public func isDue(at now: Date, _ settings: WatchSettings) -> Bool {
        lastCheck?.isWithin(settings.checkEvery, of: now) != true
    }

    public mutating func check(_ space: DiskSpace, at now: Date, _ settings: WatchSettings) -> DiskAlert? {
        lastCheck = now
        guard let used = baselineUsed, let since = baselineDate, space.used >= used else {
            // First run, or space was freed: measure growth from here.
            setBaseline(space, at: now)
            return lowAlert(space, now, settings)
        }
        if space.used - used >= settings.growth { return .grew(by: space.used - used, since: since) }
        return lowAlert(space, now, settings)
    }

    /// Call once the user has been told, so the same growth isn't reported twice.
    public mutating func didNotify(_ alert: DiskAlert, _ space: DiskSpace, at now: Date) {
        switch alert {
        case .grew: setBaseline(space, at: now)
        case .low: lastLowAlert = now
        }
    }

    public mutating func setBaseline(_ space: DiskSpace, at now: Date) {
        baselineUsed = space.used
        baselineDate = now
    }

    private func lowAlert(_ space: DiskSpace, _ now: Date, _ settings: WatchSettings) -> DiskAlert? {
        guard space.free < settings.lowSpace else { return nil }
        if lastLowAlert?.isWithin(86400, of: now) == true { return nil }
        return .low(free: space.free)
    }
}
