// For the trial: reads the panel the way VoiceOver does, and presses what's in it.
//   press <pid>                      lists what's there
//   press <pid> <words>              presses the first button with these words
//   press <pid> --item press         presses the menu bar item the way VoiceOver does
//   press <pid> --item left|right|control    clicks it
//   press <pid> --type <text>        types
//   press <pid> --key <code> [c][o]  presses a key, with Control or Option
//   press <pid> --seen               fails if not all of the panel is on the screen
import AppKit
import ApplicationServices

func fail(_ why: String) -> Never { print("✘ " + why); exit(1) }

let a = CommandLine.arguments
guard a.count > 1, let pid = pid_t(a[1]) else { fail("It isn't running") }
let app = AXUIElementCreateApplication(pid), order = a.count > 2 ? a[2] : "", what = a.count > 3 ? a[3] : ""

func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
}
func children(_ e: AXUIElement) -> [AXUIElement] { get(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func words(_ e: AXUIElement) -> String {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].compactMap { get(e, $0).map { "\($0)".replacingOccurrences(of: "\n", with: " / ") } }.filter { !$0.isEmpty }.joined(separator: " | ")
}
func menuBarItems() -> [AXUIElement] { get(app, "AXExtrasMenuBar").map { children($0 as! AXUIElement) } ?? [] }
func send(_ event: CGEvent?) {
    event?.post(tap: .cghidEventTap)
    usleep(40_000)
}

/// Every part with words, from the top. Stops at the first button that has the wanted ones, and presses it.
func walk(_ e: AXUIElement, wanted: String, _ lines: inout [String]) -> Bool {
    let role = get(e, kAXRoleAttribute) as? String ?? "?", text = words(e), isOn = get(e, kAXEnabledAttribute) as? Bool ?? true
    if !text.isEmpty { lines.append("  \(role)  \(text)\(isOn ? "" : "  (off)")") }
    if !wanted.isEmpty, isOn, [kAXButtonRole, kAXCheckBoxRole, kAXMenuItemRole].contains(role), text.contains(wanted) {
        let isDone = AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
        print("pressing “\(text)”\(isDone ? "" : ": refused")")
        return true
    }
    return children(e).contains { walk($0, wanted: wanted, &lines) }
}

switch order {
case "--item":
    guard let item = menuBarItems().first else { fail("There's no menu bar item") }
    if what == "press" {
        AXUIElementPerformAction(item, kAXPressAction as CFString)
    } else {
        var place = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(get(item, kAXPositionAttribute) as! AXValue, .cgPoint, &place)
        AXValueGetValue(get(item, kAXSizeAttribute) as! AXValue, .cgSize, &size)
        let middle = CGPoint(x: place.x + size.width / 2, y: place.y + size.height / 2)
        for kind: CGEventType in what == "right" ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: middle, mouseButton: what == "right" ? .right : .left)
            event?.flags = what == "control" ? .maskControl : []
            send(event)
        }
    }
case "--key":
    for isDown in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(what)!, keyDown: isDown)
        event?.flags = (a.count > 4 ? a[4] : "").reduce(into: []) { $0.insert($1 == "c" ? .maskControl : .maskAlternate) }
        send(event)
    }
case "--type":
    for letter in what {
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: isDown), units = Array(String(letter).utf16)
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            send(event)
        }
    }
case "--seen":
    let screen = CGDisplayBounds(CGMainDisplayID()), all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    // The panel's window is 36 points wider on both sides and at the bottom, for its shadow.
    let panels = all.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowAlpha as String] as? Double == 1 }
        .compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }.filter { $0.height > 200 }
        .map { CGRect(x: $0.minX + 36, y: $0.minY, width: $0.width - 72, height: $0.height - 36) }
    print("panel \(panels), screen \(screen)")
    exit(panels.contains(where: screen.contains) ? 0 : 1)
default:
    var lines: [String] = []
    // SwiftUI only describes itself once somebody has asked.
    for _ in 0..<10 {
        var tops = get(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if tops.isEmpty, let window = get(app, kAXFocusedWindowAttribute) { tops = [window as! AXUIElement] }
        lines = []
        if (tops + menuBarItems().flatMap(children)).contains(where: { walk($0, wanted: order, &lines) }) { exit(0) }
        if lines.count > 1 { break }
        usleep(300_000)
    }
    if !order.isEmpty { fail("There's no button “\(order)”") }
    print(lines.joined(separator: "\n"))
}
