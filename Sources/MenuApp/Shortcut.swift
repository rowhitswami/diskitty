import AppCore
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Keys that open the panel, whatever app is in front.
struct Shortcut: Codable, Equatable {
    let key: UInt16
    let modifiers: UInt
    /// The way menus write it, such as "⌃⌥Space".
    let title: String

    private static let names: [Int: String] = [kVK_Space: localized("Space"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                               kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]

    /// Nil without Command, Option or Control, or it would get in the way of typing.
    init?(key: UInt16, characters: String?, flags: NSEvent.ModifierFlags) {
        let flags = flags.intersection([.control, .option, .shift, .command])
        guard !flags.isDisjoint(with: [.control, .option, .command]),
              let name = Self.names[Int(key)] ?? characters?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).uppercased(), !name.isEmpty else { return nil }
        self.key = key
        modifiers = flags.rawValue
        title = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { flags.contains($0.0) }.map(\.1).joined() + name
    }

    fileprivate var carbon: UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        return [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)].filter { flags.contains($0.0) }.reduce(0) { $0 | UInt32($1.1) }
    }
}

/// macOS tells this app when the keys are pressed. It never sees any others, so it needs no permission.
@MainActor
final class ShortcutListener {
    static let shared = ShortcutListener()
    var onPress: () -> Void = {}
    private var keys: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func listen(for shortcut: Shortcut?) {
        if let keys { UnregisterEventHotKey(keys) }
        keys = nil
        guard let shortcut else { return }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(), { _, _, _ in
                MainActor.assumeIsolated { ShortcutListener.shared.onPress() }
                return noErr
            }, 1, &kind, nil, &handler)
        }
        RegisterEventHotKey(UInt32(shortcut.key), shortcut.carbon, EventHotKeyID(signature: 0x50414E4C, id: 1), GetEventDispatcherTarget(), 0, &keys)
    }
}

/// Shows the keys, and takes new ones after a click.
struct ShortcutField: View {
    @Binding var shortcut: Shortcut?
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button(monitor != nil ? localized("Press the keys") : shortcut?.title ?? localized("Choose keys")) { monitor == nil ? record() : stop() }
                .buttonStyle(PillStyle())
                .accessibilityLabel(monitor != nil ? localized("Press the keys") : shortcut.map { localized("\($0.title), choose other keys") } ?? localized("Choose keys to open the panel"))
            if shortcut != nil, monitor == nil {
                Button { shortcut = nil } label: { Image(systemName: "xmark") }.buttonStyle(PillStyle(isQuiet: true)).help("Use no keys").accessibilityLabel("Use no keys")
            }
        }
        .onDisappear(perform: stop)
    }

    private func record() {
        // Or the old keys would close the panel now.
        ShortcutListener.shared.listen(for: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) != kVK_Escape {
                guard let new = Shortcut(key: event.keyCode, characters: event.charactersIgnoringModifiers, flags: event.modifierFlags) else { NSSound.beep(); return nil }
                shortcut = new
            }
            stop()
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        ShortcutListener.shared.listen(for: shortcut)
    }
}
