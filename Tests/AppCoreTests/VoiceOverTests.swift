import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import AppCore
@testable import MenuApp

/// What people get who listen to the panel, or use it without a pointer. SwiftUI makes it easy to break: `.accessibilityElement(children: .ignore)` takes away what a button does, and nobody who sees it notices.
@MainActor @Suite(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "Needs somebody to be logged in")) final class VoiceOverTests {
    struct Part {
        let element: AnyObject
        let role: String, name: String, value: String
        let isEnabled: Bool

        var isButton: Bool { ["AXButton", "AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXLink", "AXRadioButton"].contains(role) }
        var canBePressed: Bool {
            [#selector(NSAccessibilityProtocol.accessibilityPerformPress), #selector(NSAccessibilityProtocol.accessibilityPerformShowMenu)].contains { element.isAccessibilitySelectorAllowed?($0) == true }
        }
    }

    let home: FakeHome
    /// Never shown. SwiftUI describes a page without drawing it, and not every virtual Mac can draw all of it.
    let window = VoiceOverTests.window()

    static func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    init() throws {
        home = try FakeHome()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
    }

    func show(_ panel: AppModel, in other: NSWindow? = nil) async throws {
        let window = other ?? window
        window.contentView = NSHostingView(rootView: PanelView(model: panel).environment(\.showsEveryButton, true))
        // SwiftUI only describes itself once somebody asks from outside.
        let pid = getpid()
        _ = await Task.detached { var answer: CFTypeRef?; return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &answer) }.value
        try await eventually { parts(in: window).contains { $0.isButton } }
        // Until nothing is added any more.
        var before = -1
        while parts(in: window).count != before { before = parts(in: window).count; try await Task.sleep(for: .milliseconds(80)) }
    }

    func parts(in other: NSWindow? = nil) -> [Part] {
        var found: [Part] = []
        func look(at e: AnyObject, _ depth: Int) {
            guard depth < 60 else { return }
            let name = [e.accessibilityLabel?() ?? nil, e.accessibilityTitle?() ?? nil].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            // A text for some, a number for others.
            let value = NSSelectorFromString("accessibilityValue")
            found.append(Part(element: e, role: (e.accessibilityRole?() ?? nil)?.rawValue ?? "", name: name,
                              value: e.responds(to: value) ? e.perform(value)?.takeUnretainedValue().description ?? "" : "", isEnabled: e.isAccessibilityEnabled?() ?? true))
            for child in (e.accessibilityChildren?() ?? nil) ?? [] { look(at: child as AnyObject, depth + 1) }
        }
        if let view = (other ?? window).contentView { look(at: view, 0) }
        return found
    }

    func press(_ name: String) async throws {
        let button = try #require(parts().first { $0.isButton && $0.name.hasPrefix(name) }, "No button “\(name)”")
        let isDone = button.element.accessibilityPerformPress?() == true
        #expect(isDone, "“\(name)” does nothing")
    }

    @Test func whateverSaysItIsAButtonCanBePressed() async throws {
        var pages = 0
        await tour(settings: home.url) { page, panel in
            pages += 1
            do {
                try await show(panel)
                for button in parts() where button.isButton && button.isEnabled {
                    let (name, works) = (button.name, button.canBePressed)
                    #expect(!name.isEmpty, "\(page): a button without a name")
                    #expect(works, "\(page): “\(name)” does nothing")
                }
            } catch { Issue.record("\(page): \(error)") }
        }
        #expect(pages > 20)
    }

    @Test func theReadingsLeadToTheirPages() async throws {
        let panel = await model(of: SampleMac(), settings: home.url)
        try await show(panel)
        for (name, page) in [("Backup", AppModel.Page.backup), ("Disk", .disk), ("Processor", .processor), ("Memory", .memory), ("Agents", .agents)] {
            try await press(name)
            #expect(panel.page == page)
        }
    }

    /// Everything that's about to happen can be looked at first, one by one.
    @Test func whatIsAboutToHappenCanBeHeard() async throws {
        let panel = await model(of: SampleMac(), settings: home.url)
        panel.reviewTidyUp()
        try await show(panel)
        #expect(!parts().contains { $0.value.contains("Photo sorter") })
        try await press("Back up 4 projects")
        try await eventually { parts().contains { $0.value.contains("Photo sorter") } }
    }

    /// What was cleared leaves the page behind the card at the same moment. The card could then say “Finishing…” for ever, but not each time, so this looks at several panels.
    @Test(.timeLimit(.minutes(1))) func theCardSaysHowItWent() async throws {
        var shown: [(panel: AppModel, window: NSWindow)] = []
        for _ in 0..<8 {
            let mac = SampleMac()
            mac.parts = [Samples.parts[2]]
            let panel = await model(of: mac, settings: home.url), window = Self.window()
            panel.go(.disk)
            panel.reviewClear()
            try await show(panel, in: window)
            shown.append((panel, window))
        }
        for work in shown.map({ one in Task { await one.panel.perform() } }) { await work.value }
        func late() -> Int { shown.filter { one in !parts(in: one.window).contains { $0.isButton && $0.name == "Done" } }.count }
        let end = Uptime.now + 10
        while late() > 0, Uptime.now < end { try await Task.sleep(for: .milliseconds(100)) }
        #expect(late() == 0, "of 8 panels still say they’re at it")
    }

    /// Here it's the line about a deleted project that goes. It breaks if a second view reads which page is open, see `AppModel.go`.
    @Test(.timeLimit(.minutes(1))) func anAnsweredQuestionGoesAway() async throws {
        let mac = SampleMac()
        let first = Samples.rescue
        mac.projects.rescues = [first] + ["Garden", "Photo sorter"].map { name in
            let folder = first.folder.deletingLastPathComponent().appending(path: name)
            return Rescue(folder: folder, project: folder, files: 12, date: first.date, before: first.before, point: first.point)
        }
        let panel = await model(of: mac, settings: home.url)
        panel.go(.backup)
        try await show(panel)
        panel.review(Samples.rescue)
        try await eventually { parts().contains { $0.name == "Leave it" } }
        try await press("Leave it")
        let end = Uptime.now + 10
        while parts().contains(where: { $0.name == "Leave it" }), Uptime.now < end { try await Task.sleep(for: .milliseconds(100)) }
        #expect(panel.page == .backup && !parts().contains { $0.name == "Leave it" })
    }

    @Test func theRecoveryCodeCanBeHeard() async throws {
        let panel = await model(of: SampleMac(), settings: home.url)
        panel.go(.code)
        try await show(panel)
        try await eventually { parts().contains { $0.value == Samples.code } }
    }
}
