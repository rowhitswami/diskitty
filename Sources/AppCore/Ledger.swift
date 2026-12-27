import Foundation

/// What the app has achieved so far.
public struct Ledger: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public let category: String
        public let name: String
        public let bytes: Int64
    }

    public struct CleanUp: Codable, Equatable, Sendable, Identifiable {
        public let date: Date
        public let freed: Int64
        public let parts: [Part]
        public var id: Date { date }
    }

    public struct Quit: Codable, Equatable, Sendable {
        public let date: Date
        public let app: String
        public let bytes: Int64
    }

    public struct Week: Equatable, Sendable, Identifiable {
        public let start: Date
        public let bytes: Int64
        public var id: Date { start }
    }

    public private(set) var cleanUps: [CleanUp] = []
    public private(set) var quits: [Quit] = []
    /// One date for every project backed up, and one entry for every forgotten program stopped.
    public private(set) var backups: [Date] = []
    public private(set) var stops: [Quit] = []

    public init() {}

    /// Older versions of the app saved less.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cleanUps = try c.decodeIfPresent([CleanUp].self, forKey: .cleanUps) ?? []
        quits = try c.decodeIfPresent([Quit].self, forKey: .quits) ?? []
        backups = try c.decodeIfPresent([Date].self, forKey: .backups) ?? []
        stops = try c.decodeIfPresent([Quit].self, forKey: .stops) ?? []
    }

    /// Counts the space that really became free, never more than the size of what was deleted.
    /// - Returns: the amount recorded.
    @discardableResult
    public mutating func record(_ results: [CleanResult], in categories: [Category], measured: Int64, at now: Date) -> Int64 {
        let done = results.filter { $0.outcome == .done }.map(\.item)
        for item in done {
            if case .backUp = item.action { backups.append(now) }
            if case .stop = item.action { stops.append(Quit(date: now, app: item.name, bytes: item.bytes)) }
        }
        let onDisk = Set(categories.filter { $0.measure == .disk }.flatMap(\.items).map(\.id))
        let removed = done.filter { onDisk.contains($0.id) }
        guard !removed.isEmpty else { return 0 }
        let size = removed.reduce(0) { $0 + $1.bytes }
        let freed = max(0, min(measured, size))
        let ids = Set(removed.map(\.id))
        // Copied files share space, so sizes can add up to more than was freed. Share it out in proportion.
        let parts = categories.compactMap { c -> Part? in
            let bytes: Int64 = c.items.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.bytes }
            return bytes == 0 ? nil : Part(category: c.id, name: c.name, bytes: Int64(Double(bytes) / Double(max(size, 1)) * Double(freed)))
        }
        cleanUps.append(CleanUp(date: now, freed: freed, parts: parts))
        return freed
    }

    public mutating func recordQuit(_ app: AppUsage, at now: Date) {
        quits.append(Quit(date: now, app: app.name, bytes: app.bytes))
    }

    public var isEmpty: Bool { cleanUps.isEmpty && quits.isEmpty && backups.isEmpty && stops.isEmpty }
    public var freed: Int64 { cleanUps.reduce(0) { $0 + $1.freed } }
    public var memoryFreed: Int64 { (quits + stops).reduce(0) { $0 + $1.bytes } }
    public var since: Date? { (cleanUps.map(\.date) + quits.map(\.date) + backups + stops.map(\.date)).min() }

    /// Totals per category, biggest first.
    public var byCategory: [Part] {
        Dictionary(grouping: cleanUps.flatMap(\.parts), by: \.category)
            .map { Part(category: $0, name: $1.last?.name ?? $0, bytes: $1.reduce(0) { $0 + $1.bytes }) }
            .sorted { ($1.bytes, $0.name) < ($0.bytes, $1.name) }
    }

    /// The last `count` weeks including empty ones, oldest first.
    public func weeks(_ count: Int, endingAt now: Date, calendar: Calendar = .current) -> [Week] {
        guard let current = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap { back in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -back, to: current),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { return nil }
            return Week(start: start, bytes: cleanUps.filter { $0.date >= start && $0.date < end }.reduce(0) { $0 + $1.freed })
        }
    }
}
