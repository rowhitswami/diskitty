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
    /// Beside the screen, so nobody sees it.
    let window = NSWindow(contentRect: NSRect(x: -6000, y: 100, width: 420, height: 480), styleMask: .borderless, backing: .buffered, defer: false)

    init() throws {
        home = try FakeHome()
        window.isReleasedWhenClosed = false
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
    }

    func show(_ panel: AppModel) async throws {
        window.contentView = NSHostingView(rootView: PanelView(model: panel).environment(\.showsEveryButton, true))
        window.orderFrontRegardless()
        // SwiftUI only describes itself once somebody asks from outside.
        let pid = getpid()
        _ = await Task.detached { var answer: CFTypeRef?; return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &answer) }.value
        try await eventually { parts().contains { $0.isButton } }
        // Until nothing is added any more.
        var before = -1
        while parts().count != before { before = parts().count; try await Task.sleep(for: .milliseconds(80)) }
    }

    func parts() -> [Part] {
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
        if let view = window.contentView { look(at: view, 0) }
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
        window.orderOut(nil)
        #expect(pages > 20)
    }

    @Test func theReadingsLeadToTheirPages() async throws {
        let panel = await model(of: SampleMac(), settings: home.url)
        try await show(panel)
        for (name, page) in [("Backup", AppModel.Page.backup), ("Disk", .disk), ("Processor", .processor), ("Memory", .memory), ("Agents", .agents)] {
            try await press(name)
            #expect(panel.page == page)
        }
        window.orderOut(nil)
    }

    /// Everything that's about to happen can be looked at first, one by one.
    @Test func whatIsAboutToHappenCanBeHeard() async throws {
        let panel = await model(of: SampleMac(), settings: home.url)
        panel.reviewTidyUp()
        try await show(panel)
        #expect(!parts().contains { $0.value.contains("Photo sorter") })
        try await press("Back up 4 projects")
        try await eventually { parts().contains { $0.value.contains("Photo sorter") } }
        window.orderOut(nil)
    }

    @Test func theRecoveryCodeCanBeHeard() async throws {
        let panel = await model(of: SampleMac(), settings: home.url)
        panel.go(.code)
        try await show(panel)
        try await eventually { parts().contains { $0.value == Samples.code } }
        window.orderOut(nil)
    }
}
