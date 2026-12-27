import AppKit
import AppCore

/// What the menu bar shows. The settings draw their preview with this too, so what people pick is what they get.
struct MenuBarLook: Equatable {
    enum Icon: String, CaseIterable {
        // These follow the Mac …
        case memory, agents, processor, levels
        // … and these stay as they are.
        case gauge, terminal, pulse, none

        var name: String {
            switch self {
            case .memory: localized("Memory")
            case .agents: localized("Agents")
            case .processor: localized("Processor")
            case .levels: localized("All three")
            case .gauge: localized("Gauge")
            case .terminal: localized("Terminal")
            case .pulse: localized("Pulse")
            case .none: localized("No icon")
            }
        }

        var hint: String {
            switch self {
            case .memory: localized("A ring that fills up with memory")
            case .agents: localized("A ring with one piece for each agent, bright while it works")
            case .processor: localized("How busy the processor was in the last minutes")
            case .levels: localized("Memory, processor and disk side by side")
            case .gauge, .terminal, .pulse: localized("Always looks the same")
            case .none: localized("Only the numbers")
            }
        }

        /// Icons that stay as they are.
        var symbol: String? {
            switch self {
            case .gauge: "gauge.with.dots.needle.50percent"
            case .terminal: "terminal"
            case .pulse: "waveform.path.ecg"
            default: nil
            }
        }
    }

    enum Number: String, CaseIterable {
        case agents, memory, swap, processor, disk

        var name: String {
            switch self {
            case .agents: localized("Agents")
            case .memory: localized("Memory")
            case .swap: localized("Swap")
            case .processor: localized("Processor")
            case .disk: localized("Disk")
            }
        }

        var hint: String {
            switch self {
            case .agents: localized("How many agents are working")
            case .memory: localized("Memory in use")
            case .swap: localized("Memory macOS has moved to the disk")
            case .processor: localized("How busy the processor is")
            case .disk: localized("Free space on the disk")
            }
        }

        var symbol: String {
            switch self {
            case .agents: "terminal"
            case .memory: "memorychip"
            case .swap: "arrow.left.arrow.right"
            case .processor: "cpu"
            case .disk: "internaldrive"
            }
        }
    }

    struct Entry: Equatable {
        let number: Number
        let text: String
    }

    var icon: Icon = .memory
    var entries: [Entry] = []
    /// Two numbers above each other take half the room.
    var isStacked = false
    /// A dot that says that something needs the user.
    var alert = false
    var memory = 0.0
    var processor = 0.0
    var disk = 0.0
    var agents: [AgentSession.State] = []
    /// The processor over the last minutes, oldest first.
    var history: [Double] = []

    @MainActor
    init(_ model: AppModel) {
        let preferences = model.preferences
        icon = preferences.menuBarIcon
        isStacked = preferences.menuBarStacked
        alert = model.needsAttention || model.needs.contains(where: \.isUrgent)
        memory = model.memory.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0
        processor = model.processor?.share ?? 0
        disk = model.space.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0
        agents = (model.agents ?? []).map(\.state)
        if icon == .processor { history = Self.history(model) }
        entries = Number.allCases.filter(preferences.menuBarNumbers.contains).map { number in
            let text = switch number {
            case .agents: "\(model.working.count)"
            case .memory: model.memory.map { formatMemory($0.used) }
            case .swap: model.memory.map { formatMemory($0.swap) }
            case .processor: model.processor.map { formatShare(($0.share * 100).rounded() / 100) }
            case .disk: model.space.map { formatBytes($0.free) }
            }
            return Entry(number: number, text: text ?? "–")
        }
        // An empty place in the menu bar can't be found again.
        if icon == .none, entries.isEmpty { icon = .memory }
    }

    /// The same moment with another icon and nothing beside it, for the choices in the settings.
    @MainActor
    static func sample(_ icon: Icon, _ model: AppModel) -> MenuBarLook {
        var look = MenuBarLook(model)
        look.icon = icon
        look.entries = []
        look.alert = false
        if icon == .processor { look.history = history(model) }
        return look
    }

    @MainActor
    private static func history(_ model: AppModel) -> [Double] { model.processorTrend.points.suffix(columns).map { Double($0.value) / 1000 } }

    /// For people who listen to the menu bar.
    var words: String {
        let numbers = entries.map { "\($0.number.name) \($0.text)" }
        return listed([Product.name, alert ? localized("something needs you") : nil] + numbers)
    }

    // MARK: Drawing

    private struct Piece {
        let width: CGFloat
        let draw: (_ x: CGFloat) -> Void
    }

    private static let height: CGFloat = 22
    private static let columns = 5

    /// One picture in plain black. macOS gives it the colour the menu bar needs.
    func image() -> NSImage {
        var pieces: [Piece] = []
        if let mark { pieces.append(mark) }
        if alert, icon == .none { pieces.append(Piece(width: 5) { Self.dot(NSRect(x: $0, y: Self.height / 2 - 2.5, width: 5, height: 5)) }) }
        if isStacked, entries.count > 1 {
            for i in stride(from: 0, to: entries.count, by: 2) { pieces.append(column(Array(entries[i..<min(i + 2, entries.count)]))) }
        } else {
            pieces += entries.map { line($0) }
        }
        let gap: CGFloat = 7
        let width = pieces.reduce(0) { $0 + $1.width } + gap * CGFloat(max(pieces.count - 1, 0))
        let image = NSImage(size: NSSize(width: max(width, 1).rounded(.up), height: Self.height), flipped: false) { _ in
            NSColor.black.set()
            var x: CGFloat = 0
            for piece in pieces {
                piece.draw(x)
                x += piece.width + gap
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = words
        return image
    }

    private var mark: Piece? {
        let middle = Self.height / 2
        switch icon {
        case .memory: return Piece(width: 16) { x in
            Self.ring(NSPoint(x: x + 8, y: middle), 0, 1, 0.3)
            Self.ring(NSPoint(x: x + 8, y: middle), 0, max(min(memory, 1), 0.02), 1)
            if alert { Self.dot(NSRect(x: x + 5.5, y: middle - 2.5, width: 5, height: 5)) }
        }
        case .agents: return Piece(width: 16) { x in
            let center = NSPoint(x: x + 8, y: middle), count = Double(agents.count)
            if agents.isEmpty || agents.count > 8 {
                Self.ring(center, 0, 1, 0.3)
                if !agents.isEmpty { Self.ring(center, 0, Double(agents.filter { $0 == .working }.count) / count, 1) }
            } else {
                let gap = agents.count == 1 ? 0 : 0.055
                for (i, state) in agents.enumerated() { Self.ring(center, Double(i) / count + gap, Double(i + 1) / count - gap, state == .working || state == .asking ? 1 : 0.3) }
            }
            if alert { Self.dot(NSRect(x: x + 5.5, y: middle - 2.5, width: 5, height: 5)) }
        }
        case .processor: return Piece(width: alert ? 24 : 18) { x in
            // The newest column is on the right.
            let levels = Array(repeating: 0, count: max(Self.columns - history.count, 0)) + history
            for (i, level) in levels.enumerated() { Self.bar(NSRect(x: x + CGFloat(i) * 4, y: middle - 6.5, width: 2, height: 13), level) }
            if alert { Self.dot(NSRect(x: x + 19, y: middle + 1.5, width: 5, height: 5)) }
        }
        case .levels: return Piece(width: alert ? 21 : 15) { x in
            for (i, level) in [memory, processor, disk].enumerated() { Self.bar(NSRect(x: x + CGFloat(i) * 5.5, y: middle - 7, width: 4, height: 14), level) }
            if alert { Self.dot(NSRect(x: x + 16, y: middle + 2, width: 5, height: 5)) }
        }
        case .gauge, .terminal, .pulse:
            guard let symbol = Self.symbol(icon.symbol ?? "", 14) else { return nil }
            let size = symbol.size
            return Piece(width: size.width + (alert ? 6 : 0)) { x in
                symbol.draw(at: NSPoint(x: x, y: middle - size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
                if alert { Self.dot(NSRect(x: x + size.width + 1, y: middle + 2, width: 5, height: 5)) }
            }
        case .none: return nil
        }
    }

    /// The icon already says what the number next to it is about.
    private func isExplained(_ number: Number) -> Bool {
        entries.count == 1 && [.memory: .memory, .agents: .agents, .processor: .processor][icon] == number
    }

    private func line(_ entry: Entry) -> Piece {
        let text = Self.string(entry.text, 12), size = text.size()
        let symbol = isExplained(entry.number) ? nil : Self.symbol(entry.number.symbol, 11)
        let room = symbol.map { $0.size.width + 3 } ?? 0
        return Piece(width: room + size.width) { x in
            symbol?.draw(at: NSPoint(x: x, y: (Self.height - (symbol?.size.height ?? 0)) / 2), from: .zero, operation: .sourceOver, fraction: 1)
            text.draw(at: NSPoint(x: x + room, y: (Self.height - size.height) / 2))
        }
    }

    private func column(_ pair: [Entry]) -> Piece {
        let lines = pair.map { (text: Self.string($0.text, 9), symbol: Self.symbol($0.number.symbol, 7.5)) }
        let widest = lines.map { $0.text.size().width }.max() ?? 0, room: CGFloat = 12
        return Piece(width: room + widest) { x in
            for (i, line) in lines.enumerated() {
                let size = line.text.size(), y = lines.count == 1 ? Self.height / 2 : i == 0 ? 15.8 : 6.2
                if let symbol = line.symbol { symbol.draw(at: NSPoint(x: x + (10 - symbol.size.width) / 2, y: y - symbol.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1) }
                line.text.draw(at: NSPoint(x: x + room, y: y - size.height / 2))
            }
        }
    }

    private static func string(_ text: String, _ size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.black])
    }

    private static func symbol(_ name: String, _ size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    private static func ring(_ center: NSPoint, _ from: Double, _ to: Double, _ strength: Double) {
        guard to > from else { return }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: 6.5, startAngle: 90 - 360 * from, endAngle: 90 - 360 * to, clockwise: true)
        arc.lineWidth = 2.2
        arc.lineCapStyle = to - from < 0.999 ? .round : .butt
        NSColor.black.withAlphaComponent(strength).setStroke()
        arc.stroke()
    }

    private static func bar(_ rect: NSRect, _ level: Double) {
        let radius = rect.width / 2
        NSColor.black.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        NSColor.black.setFill()
        let height = max(rect.width, rect.height * min(max(level, 0), 1))
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height), xRadius: radius, yRadius: radius).fill()
    }

    private static func dot(_ rect: NSRect) {
        NSColor.black.setFill()
        NSBezierPath(ovalIn: rect).fill()
    }
}
