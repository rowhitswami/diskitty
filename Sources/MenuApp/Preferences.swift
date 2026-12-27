import Foundation
import Observation
import AppCore

@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let store: UserDefaults

    var checkHours: Int { didSet { store.set(checkHours, forKey: "checkHours") } }
    var growthGB: Int { didSet { store.set(growthGB, forKey: "growthGB") } }
    var lowSpaceGB: Int { didSet { store.set(lowSpaceGB, forKey: "lowSpaceGB") } }
    var chatAgeDays: Int { didSet { store.set(chatAgeDays, forKey: "chatAgeDays") } }
    var swapLimitGB: Int { didSet { store.set(swapLimitGB, forKey: "swapLimitGB") } }
    var memoryAlerts: Bool { didSet { store.set(memoryAlerts, forKey: "memoryAlerts") } }
    private(set) var menuBarIcon: MenuBarLook.Icon { didSet { store.set(menuBarIcon.rawValue, forKey: "menuBarIcon") } }
    /// The numbers beside the icon.
    private(set) var menuBarNumbers: Set<MenuBarLook.Number> { didSet { store.set(menuBarNumbers.map(\.rawValue).sorted(), forKey: "menuBarNumbers") } }
    var menuBarStacked: Bool { didSet { store.set(menuBarStacked, forKey: "menuBarStacked") } }
    /// Opens the panel from anywhere.
    var shortcut: Shortcut? { didSet { store.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut") } }
    var questionAlerts: Bool { didSet { store.set(questionAlerts, forKey: "questionAlerts") } }
    var finishedAlerts: Bool { didSet { store.set(finishedAlerts, forKey: "finishedAlerts") } }
    /// Back up a project when an agent has finished working on it.
    var backsUpAlone: Bool { didSet { store.set(backsUpAlone, forKey: "backsUpAlone") } }
    /// Clear what's safe while nobody uses the Mac. Off until the user switches it on, because it deletes things.
    var tidiesAlone: Bool { didSet { store.set(tidiesAlone, forKey: "tidiesAlone") } }
    /// Set once the user has seen the first page. Nothing on the Mac is read before that.
    var hasStarted: Bool { didSet { store.set(hasStarted, forKey: "hasStarted") } }
    /// Names the key whose recovery code the user says they have written down.
    var savedKey: String? { didSet { store.set(savedKey, forKey: "savedKey") } }
    /// When it last tidied up by itself.
    var lastTidy: Date? { didSet { store.set(lastTidy, forKey: "lastTidy") } }
    /// Where backups go. Nil until the user picks a place.
    var backupFolder: URL? { didSet { store.set(backupFolder?.path, forKey: "backupFolder") } }
    /// Safe items the user has unticked. Remembered so they stay unticked.
    var unticked: Set<String> { didSet { store.set(Array(unticked), forKey: "unticked") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        func number(_ key: String, _ fallback: Int) -> Int { store.object(forKey: key) as? Int ?? fallback }
        checkHours = number("checkHours", 24)
        growthGB = number("growthGB", 10)
        lowSpaceGB = number("lowSpaceGB", 20)
        chatAgeDays = number("chatAgeDays", 7)
        swapLimitGB = number("swapLimitGB", 8)
        memoryAlerts = store.object(forKey: "memoryAlerts") as? Bool ?? true
        shortcut = store.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
        questionAlerts = store.object(forKey: "questionAlerts") as? Bool ?? true
        finishedAlerts = store.object(forKey: "finishedAlerts") as? Bool ?? true
        backsUpAlone = store.object(forKey: "backsUpAlone") as? Bool ?? true
        tidiesAlone = store.bool(forKey: "tidiesAlone")
        hasStarted = store.bool(forKey: "hasStarted")
        savedKey = store.string(forKey: "savedKey")
        lastTidy = store.object(forKey: "lastTidy") as? Date
        menuBarIcon = store.string(forKey: "menuBarIcon").flatMap(MenuBarLook.Icon.init) ?? .memory
        // Before there was a choice of several, it was one, under another name.
        let numbers = store.stringArray(forKey: "menuBarNumbers") ?? [store.string(forKey: "menuBar") ?? "memory"]
        menuBarNumbers = Set(numbers.compactMap(MenuBarLook.Number.init))
        menuBarStacked = store.bool(forKey: "menuBarStacked")
        backupFolder = store.string(forKey: "backupFolder").map { URL(fileURLWithPath: $0) }
        unticked = Set(store.stringArray(forKey: "unticked") ?? [])
    }

    // MARK: Menu bar

    /// Without an icon and without a number there would be nothing left to click.
    func canUse(_ icon: MenuBarLook.Icon) -> Bool { icon != .none || !menuBarNumbers.isEmpty }

    func use(_ icon: MenuBarLook.Icon) { if canUse(icon) { menuBarIcon = icon } }

    func toggle(_ number: MenuBarLook.Number) {
        menuBarNumbers.formSymmetricDifference([number])
        if !canUse(menuBarIcon) { menuBarIcon = .memory }
    }
}
