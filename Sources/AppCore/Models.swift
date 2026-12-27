import Foundation

/// How careful the user needs to be with a category.
public enum Tier: String, Sendable {
    /// Rebuilt or downloaded again by the tool that made it. Ticked by default.
    case safe
    /// Can hold something that can't be recreated. Never ticked by default.
    case checkFirst
}

public struct Chat: Hashable, Sendable {
    public let id: String
    public let urls: [URL]
    public let lastUsed: Date
    public let bytes: Int64
}

/// What happens to an item once the user has said yes.
public enum Action: Hashable, Sendable {
    case folder(URL)
    case chats([Chat])
    case simulator(udid: String)
    case simulatorSystem(id: String)
    /// A finished copy of a project is put away with git, and can be brought back.
    case copy(WorkCopy)
    case stop(Program)
    /// Ends an agent that has finished. Its chat can be picked up again.
    case close(AgentSession)
    case backUp(ProjectState)
    /// A folder is made to look the way it did. The present is saved first.
    case putBack(URL, Version)
    /// A locked backup is unpacked into a new folder inside `into`. Without a code, this Mac's own key is used.
    case unpack(URL, code: String?, into: URL)
    case bringBack(CopyKeeper.Record)
    /// What a deleted project still takes is freed, so it can't be put back any more.
    case letGo(Rescue)
}

public struct Item: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let detail: String?
    public let bytes: Int64
    public let action: Action
    /// Why it can't be deleted right now, e.g. "Chrome is open".
    public let blocked: String?
    public let revealURL: URL?

    public init(id: String, name: String, detail: String? = nil, bytes: Int64, action: Action,
                blocked: String? = nil, revealURL: URL? = nil) {
        self.id = id
        self.name = name
        self.detail = detail
        self.bytes = bytes
        self.action = action
        self.blocked = blocked
        self.revealURL = revealURL
    }
}

public struct Category: Identifiable, Hashable, Sendable {
    /// What the sizes of its items mean. Only disk space counts towards what was cleared.
    public enum Measure: Sendable { case disk, memory, none }

    public let id: String
    public let name: String
    /// What happens after deleting it.
    public let note: String
    public let tier: Tier
    public let items: [Item]
    public let measure: Measure

    public init(id: String, name: String, note: String, tier: Tier, measure: Measure = .disk, items: [Item]) {
        self.id = id
        self.name = name
        self.note = note
        self.tier = tier
        self.measure = measure
        self.items = items
    }

    public var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
    /// Copies are only put away, and can be brought back.
    public var isKept: Bool { items.allSatisfy { if case .copy = $0.action { true } else { false } } }
}

public enum Outcome: Hashable, Sendable {
    case done
    case skipped(String)
    case failed(String)
}

public struct CleanResult: Hashable, Sendable {
    public let item: Item
    public let outcome: Outcome
    /// Where to find what was made.
    public let place: URL?
    /// The size of what was made.
    public let written: Int64

    public init(item: Item, outcome: Outcome, place: URL? = nil, written: Int64 = 0) {
        self.item = item
        self.outcome = outcome
        self.place = place
        self.written = written
    }
}

/// Counted in 1000s, as in Finder. One decimal below 10 GB, none above.
public func formatBytes(_ bytes: Int64) -> String {
    if bytes > 0, bytes < 999_500 { return localized("\(max(1, Int((Double(bytes) / 1000).rounded())).formatted()) KB") }
    let gb = Double(max(bytes, 0)) / 1_000_000_000
    if gb < 0.9995 { return localized("\(Int((gb * 1000).rounded()).formatted()) MB") }
    if gb >= 1000 { return localized("\((gb / 1000).formatted(.number.precision(.fractionLength(0...1)))) TB") }
    return localized("\(gb.formatted(.number.precision(.fractionLength(gb >= 9.95 ? 0...0 : 0...1)))) GB")
}

public func formatDay(_ date: Date) -> String {
    date.formatted(.dateTime.day().month(.abbreviated))
}
