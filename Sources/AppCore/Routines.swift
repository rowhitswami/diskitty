import Foundation

/// Works out when an agent has something to tell the user.
public struct AgentWatch: Sendable {
    public enum Event: Hashable, Sendable {
        case asks(AgentSession)
        case finished(AgentSession)
        /// It got its answer, so nobody needs to be told any more.
        case answered(AgentSession.ID)
    }

    private var reported: [String: Date] = [:]
    private var working: [String: Date] = [:]
    /// Agents whose question the user was told about and hasn't answered yet.
    private var told: Set<String> = []
    private var hasLooked = false

    /// A question gets this long to be answered before anyone is bothered with it.
    public static let patience: TimeInterval = 15
    /// Shorter jobs aren't worth a message.
    public static let shortest: TimeInterval = 60

    public init() {}

    public mutating func check(_ sessions: [AgentSession], now: Date = .now) -> [Event] {
        defer { hasLooked = true }
        var events: [Event] = []
        let open = Set(sessions.map(\.id))
        reported = reported.filter { open.contains($0.key) }
        working = working.filter { open.contains($0.key) }
        let asking = Set(sessions.filter { $0.state == .asking }.map(\.id))
        events += told.subtracting(asking).sorted().map(Event.answered)
        told.formIntersection(asking)
        for session in sessions {
            if session.state == .asking, let since = session.since, reported[session.id] != since, now.timeIntervalSince(since) >= Self.patience {
                reported[session.id] = since
                // Questions from before the app was opened are on the dashboard already.
                if hasLooked { events.append(.asks(session)); told.insert(session.id) }
            }
            if session.state == .working { working[session.id] = working[session.id] ?? min(session.since ?? now, now) }
            else if let began = working.removeValue(forKey: session.id), session.state == .idle, now.timeIntervalSince(began) >= Self.shortest { events.append(.finished(session)) }
        }
        return events
    }
}

/// What the app may do by itself, and when. Everything unusual is left to the user.
public enum Alone {
    /// Nobody has touched the Mac for this long. Longer than this, and most Macs are asleep.
    public static let away: TimeInterval = 5 * 60
    /// More than this at once isn't cleared without asking. Something may be wrong, or the user may still need it.
    public static let most: Int64 = 60_000_000_000
    /// Whoever left a program running may come back to it, so it gets some time in which nobody uses it.
    public static let forgotten: TimeInterval = 3 * 3600
    /// The least time between two backups of the same project.
    public static let backupPause: TimeInterval = 15 * 60
    /// Backups often go to a cloud drive, so a large project gets longer pauses: at most this much in an hour.
    public static let bytesPerHour = 100_000_000.0

    public enum Answer: Equatable, Sendable {
        case go([Item])
        case ask(Int64)
        case nothing
    }

    /// Once a day at most, while nobody is using the Mac.
    public static func isTimeToTidy(last: Date?, idleFor: TimeInterval, now: Date = .now) -> Bool {
        idleFor >= away && last?.isWithin(20 * 3600, of: now) != true
    }

    public static func tidyUp(_ parts: [Category], leftovers: [Program]) -> Answer {
        // Copies are work an agent did for the user, so those wait for the user's own click.
        let items = parts.filter { $0.tier == .safe && $0.measure == .disk && !$0.isKept }.flatMap(\.items).filter { $0.blocked == nil }
        let bytes = items.reduce(0) { $0 + $1.bytes }
        if bytes > most { return .ask(bytes) }
        let stops = leftovers.filter { !$0.isBusy && !$0.mayBeAtAJob && $0.unused >= forgotten }
            .map { Item(id: "stop:" + $0.id, name: $0.name, bytes: $0.memory, action: .stop($0)) }
        // Less than this isn't worth touching anything for.
        let all = (bytes >= 500_000_000 ? items : []) + stops
        return all.isEmpty ? .nothing : .go(all)
    }

    /// `last` is the last try, whether it worked or not, and `size` is what it wrote.
    public static func shouldBackUp(_ project: ProjectState, last: Date?, size: Int64 = 0, now: Date = .now) -> Bool {
        let pause = max(backupPause, Double(size) / bytesPerHour * 3600)
        return project.needsBackup && last?.isWithin(pause, of: now) != true
    }
}
