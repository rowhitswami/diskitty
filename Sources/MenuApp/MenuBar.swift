import AppKit
import Observation
import SwiftUI
import AppCore

/// The menu bar icon and the sheet of glass under it.
@MainActor
final class MenuBar: NSObject {
    private let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let window: SheetWindow
    private let started = Uptime.now
    private var clicksOutside: Any?
    private var look: MenuBarLook?

    init(model: AppModel) {
        self.model = model
        window = SheetWindow(model: model)
        super.init()
        window.onDismiss = { [weak self] in self?.close() }
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: .leftMouseDown)
        // The button must never hear of a click that opens the menu. It would wait for the end of that click, which the menu keeps for itself, and from then on no key and no click would reach the app.
        _ = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let bar = item.button?.window, event.window === bar, event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return event }
            showMenu()
            return nil
        }
        refresh()
    }

    @objc func toggle() { model.isOpen ? close() : open() }

    /// Right after the start, macOS needs a moment to find a place for the icon. If there's no room for one, five seconds are enough.
    func isReady() async {
        var before: NSRect?
        while Uptime.now < started + 5 {
            let now = place?.icon
            if now != nil, now == before { return }
            before = now
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private var place: (icon: NSRect, screen: NSScreen)? {
        guard let button = item.button, let bar = button.window else { return nil }
        let icon = bar.convertToScreen(button.convert(button.bounds, to: nil)), screens = NSScreen.screens
        return PanelPlace.screen(of: icon, among: screens.map(\.frame)).map { (icon, screens[$0]) }
    }

    func open(at page: AppModel.Page? = nil) {
        if !model.isOpen {
            let found = place
            window.show(under: found?.icon, on: found?.screen ?? .main)
            item.button?.highlight(true)
            clicksOutside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                // Clicks in the system's file window belong to another program, but they aren't outside.
                Task { @MainActor in if NSApp.modalWindow == nil { self?.close() } }
            }
        }
        Task { await model.opened(at: page) }
    }

    func close() {
        guard model.isOpen else { return }
        clicksOutside.map(NSEvent.removeMonitor)
        clicksOutside = nil
        item.button?.highlight(false)
        window.hide()
    }

    /// Redraws the icon now, and again whenever anything it shows changes.
    private func refresh() {
        withObservationTracking {
            let now = MenuBarLook(model)
            if now != look {
                look = now
                item.button?.image = now.image()
                item.button?.setAccessibilityLabel(now.words)
                checkRoom()
            }
            let tip = model.needs.first?.title ?? localized("Nothing needs you")
            if item.button?.toolTip != tip { item.button?.toolTip = tip }
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }

    /// An item that's too wide would be gone without a word, so the settings say it.
    private func checkRoom() {
        Task {
            // macOS needs a moment to move everything.
            try? await Task.sleep(for: .seconds(0.6))
            guard let place = item.button?.window, let screen = place.screen else { return }
            let isHidden = place.frame.minX < (screen.auxiliaryTopRightArea?.minX ?? screen.frame.minX)
            if isHidden != model.isHiddenByNotch { model.isHiddenByNotch = isHidden }
        }
    }

    // MARK: The menu on a right click

    private func showMenu() {
        close()
        guard let button = item.button else { return }
        let menu = Self.menu(model, target: self, #selector(pickIcon), #selector(pickNumber), #selector(stack))
        menu.addItem(.separator())
        add(localized("Check Again"), #selector(check), "r", to: menu)
        add(localized("Settings…"), #selector(settings), ",", to: menu)
        menu.addItem(.separator())
        add(localized("Quit \(Product.name)"), #selector(quit), "q", to: menu)
        button.highlight(true)
        // Returns when the menu is gone and what was chosen in it is done.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 6), in: button)
        button.highlight(model.isOpen)
    }

    private func add(_ title: String, _ action: Selector, _ key: String, to menu: NSMenu) {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        menu.addItem(entry)
    }

    /// The same choices as in the settings.
    static func menu(_ model: AppModel, target: AnyObject, _ icon: Selector, _ number: Selector, _ stack: Selector) -> NSMenu {
        let menu = NSMenu(), preferences = model.preferences
        func add(_ title: String, _ action: Selector, _ value: Any?, isOn: Bool, isEnabled: Bool = true, image: NSImage? = nil) {
            let entry = NSMenuItem(title: title, action: isEnabled ? action : nil, keyEquivalent: "")
            entry.target = target
            entry.representedObject = value
            entry.state = isOn ? .on : .off
            entry.image = image
            menu.addItem(entry)
        }
        menu.addItem(.sectionHeader(title: localized("Icon")))
        for icon_ in MenuBarLook.Icon.allCases {
            add(icon_.name, icon, icon_.rawValue, isOn: preferences.menuBarIcon == icon_, isEnabled: preferences.canUse(icon_), image: icon_ == .none ? nil : MenuBarLook.sample(icon_, model).image())
        }
        menu.addItem(.sectionHeader(title: localized("Numbers")))
        for number_ in MenuBarLook.Number.allCases { add(number_.name, number, number_.rawValue, isOn: preferences.menuBarNumbers.contains(number_)) }
        add(localized("In Two Lines"), stack, nil, isOn: preferences.menuBarStacked, isEnabled: preferences.menuBarNumbers.count > 1)
        return menu
    }

    @objc private func pickIcon(_ sender: NSMenuItem) {
        if let icon = (sender.representedObject as? String).flatMap(MenuBarLook.Icon.init) { model.preferences.use(icon) }
    }

    @objc private func pickNumber(_ sender: NSMenuItem) {
        if let number = (sender.representedObject as? String).flatMap(MenuBarLook.Number.init) { model.preferences.toggle(number) }
    }

    @objc private func stack() { model.preferences.menuBarStacked.toggle() }
    @objc private func check() { Task { await model.checkAgain() } }
    @objc private func settings() { open(at: .settings) }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Where the panel goes. It has to be seen, whatever macOS says about the icon.
enum PanelPlace {
    /// The screen whose menu bar holds the icon. Nil until macOS has found a place for it, and when there are so many that it leaves some out.
    static func screen(of icon: NSRect, among screens: [NSRect]) -> Int? {
        screens.firstIndex { icon.width > 0 && $0.minX <= icon.minX && icon.maxX <= $0.maxX && abs(icon.midY - $0.maxY) < 60 }
    }

    /// The upper left corner of the sheet: under the icon, or at the upper right of the screen if there is none. `area` is what the menu bar and the Dock leave free.
    static func corner(under icon: NSRect?, in area: NSRect) -> NSPoint {
        let left = (icon?.midX ?? area.maxX) - Theme.width / 2
        return NSPoint(x: max(min(left, area.maxX - Theme.width - 8), area.minX + 8), y: min((icon?.minY ?? area.maxY) - 6, area.maxY))
    }
}

/// A clear window that only holds the sheet. Clicks beside the sheet go to whatever is behind it.
@MainActor
final class SheetWindow: NSPanel {
    private let model: AppModel
    var onDismiss: () -> Void = {}

    init(model: AppModel) {
        self.model = model
        let size = NSSize(width: Theme.width + 2 * Theme.shadowRoom, height: Theme.height + Theme.shadowRoom)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        // The sheet draws its own, because the system's would be cut to the window.
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onDismiss() }

    override func resignKey() {
        super.resignKey()
        // A file picker opened from the sheet takes the focus without closing it.
        if NSApp.modalWindow == nil { onDismiss() }
    }

    func show(under icon: NSRect?, on screen: NSScreen?) {
        if let screen {
            let corner = PanelPlace.corner(under: icon, in: screen.visibleFrame)
            setFrameTopLeftPoint(NSPoint(x: corner.x - Theme.shadowRoom, y: corner.y))
        }
        // A new view each time, so nothing in it keeps running while it's hidden.
        contentView = FirstClickView(rootView: PanelView(model: model))
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        model.isOpen = true
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; animator().alphaValue = 1 }
    }

    func hide() {
        model.isOpen = false
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.14; animator().alphaValue = 0 }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.model.isOpen else { return }
                self.orderOut(nil)
                self.contentView = nil
            }
        })
    }

    private final class FirstClickView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
