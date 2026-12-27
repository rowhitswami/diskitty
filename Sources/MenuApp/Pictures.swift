import AppKit
import SwiftUI
import AppCore

// MARK: Dial

/// How full something is, or what each agent is up to.
struct Dial: View {
    enum Reading: Equatable {
        case share(Double)
        /// One piece for each.
        case pieces([AgentSession.State])
    }

    let symbol: String
    let reading: Reading
    var level: Level = .ok
    var size: CGFloat = 38
    /// Starts empty and fills when the panel opens.
    var isLive = true

    private var stroke: CGFloat { size * 0.1 }

    var body: some View {
        ZStack {
            switch reading {
            case .pieces(let states) where (1...12).contains(states.count):
                let count = Double(states.count), gap = states.count == 1 ? 0 : 0.045
                ForEach(states.indices, id: \.self) { i in
                    Arc(from: Double(i) / count + gap, to: Double(i + 1) / count - gap)
                        .stroke(isLive ? color(states[i]) : .track, style: StrokeStyle(lineWidth: stroke, lineCap: states.count == 1 ? .butt : .round))
                }
            case .pieces(let states):
                fill(states.isEmpty ? 0 : Double(states.filter { $0 == .working }.count) / Double(states.count))
            case .share(let share):
                fill(share)
            }
            Image(systemName: symbol)
                .font(.system(size: size * 0.32, weight: .medium))
                .foregroundStyle(level == .ok ? Color.ink.opacity(0.8) : level.textColor)
        }
        .padding(stroke / 2)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func fill(_ share: Double) -> some View {
        Circle().stroke(Color.track, lineWidth: stroke)
        Arc(from: 0, to: isLive ? min(max(share, 0), 1) : 0)
            .stroke(level.color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
            .opacity(share > 0.004 ? 1 : 0)
    }

    private func color(_ state: AgentSession.State) -> Color {
        switch state {
        case .asking: Level.watch.color
        case .working: .ink
        case .idle, .quiet: .ink.opacity(0.25)
        }
    }

    private struct Arc: Shape {
        var from: Double
        var to: Double
        var animatableData: AnimatablePair<Double, Double> {
            get { .init(from, to) }
            set { (from, to) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            Path { $0.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2,
                             startAngle: .degrees(from * 360 - 90), endAngle: .degrees(to * 360 - 90), clockwise: false) }
        }
    }
}

// MARK: Bar

/// One bar that shows who uses how much of something.
struct ShareBar: View {
    struct Part: Identifiable, Equatable {
        let id: String
        let value: Double
        /// How strongly it's drawn, from 0 to 1.
        let shade: Double
        var color: Color = .ink
    }

    let parts: [Part]
    /// The value of the whole bar. What the parts don't fill is free.
    let total: Double
    var lit: String?
    var isLive = true
    /// Said inside the free part, if it's wide enough.
    var room: String?
    var height: CGFloat = 14

    /// What nobody can see shouldn't move: each frame of it is work.
    private var steps: [Int] { parts.map { Int(($0.value / max(total, 0.001) * 200).rounded()) } }

    var body: some View {
        GeometryReader { g in
            let shown = parts.filter { $0.value / max(total, 0.001) > 0.012 }
            let gap: CGFloat = shown.count > 30 ? 1 : 2
            let sum = max(shown.reduce(0) { $0 + $1.value }, total, 0.001), space = g.size.width - CGFloat(shown.count) * gap
            HStack(spacing: gap) {
                ForEach(shown) { part in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(part.color.opacity(lit == nil ? part.shade : lit == part.id ? 1 : part.shade * 0.35))
                        .frame(width: isLive ? max(2, space * part.value / sum) : 2)
                }
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Color.track.opacity(0.7))
                    .overlay { if let room, isLive, space * (1 - shown.reduce(0) { $0 + $1.value } / sum) > 26 { Text(room).font(.small).foregroundStyle(Color.muted).fixedSize() } }
            }
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: 5, style: .continuous))
        .animation(.smooth(duration: 0.35), value: steps)
        .animation(.smooth(duration: 0.7), value: isLive)
        .animation(.easeOut(duration: 0.15), value: lit)
        .accessibilityHidden(true)
    }
}

extension ShareBar {
    /// Agents in their own order from dark to light, then everything else.
    static func parts(_ agents: [AgentSession], _ value: (AgentSession) -> Double, all used: Double) -> [Part] {
        let shades = [0.95, 0.78, 0.64, 0.52, 0.43, 0.36]
        var parts = agents.enumerated().map { Part(id: $1.id, value: value($1), shade: shades[min($0, shades.count - 1)]) }
        parts.append(Part(id: "others", value: max(used - parts.reduce(0) { $0 + $1.value }, 0), shade: 0.2))
        return parts
    }
}

// MARK: Trend

/// How full something was over time. The box is the whole of it, so what's empty is free.
struct LevelChart: View {
    let levels: [Double]
    /// A second reading in the same measure.
    var others: [Double] = []
    let color: Color

    var body: some View {
        let top = max(1, levels.max() ?? 0, others.max() ?? 0)
        ZStack {
            Color.ink.opacity(0.06)
            Line(levels: levels, top: top, closed: true).fill(LinearGradient(colors: [color.opacity(0.26), color.opacity(0.10)], startPoint: .top, endPoint: .bottom))
            Line(levels: levels, top: top, closed: false).stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            if !others.isEmpty { Line(levels: others, top: top, closed: true).fill(Color.ink.opacity(0.45)) }
        }
        .frame(height: 56)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .accessibilityHidden(true)
    }

    private struct Line: Shape {
        let levels: [Double]
        let top: Double
        let closed: Bool

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let values = levels.count == 1 ? [levels[0], levels[0]] : levels
            guard values.count > 1 else { return path }
            // In small steps, because older compilers give up on all of it at once.
            let step = rect.width / CGFloat(values.count - 1)
            let points = values.enumerated().map { i, value -> CGPoint in
                let share = CGFloat(min(max(value / top, 0), 1))
                return CGPoint(x: CGFloat(i) * step, y: 1 + (rect.height - 1) * (1 - share))
            }
            path.move(to: points[0])
            // Curves through the midpoints, so the line is smooth but never overshoots a reading.
            for (a, b) in zip(points, points.dropFirst()) {
                path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
            }
            path.addLine(to: points[points.count - 1])
            if closed {
                path.addLine(to: CGPoint(x: rect.width, y: rect.height))
                path.addLine(to: CGPoint(x: 0, y: rect.height))
                path.closeSubpath()
            }
            return path
        }
    }
}

/// How busy one agent was in the last four minutes, the newest on the right.
struct PulseChart: View {
    /// As a share of the whole processor.
    let levels: [Double]
    let isBusy: Bool

    var body: some View {
        Canvas { context, size in
            for (i, level) in levels.enumerated() {
                // The root makes a small load visible next to a large one.
                let height = max(2, size.height * CGFloat(min(max(level, 0), 1).squareRoot()))
                let bar = CGRect(x: CGFloat(i) * 3.5, y: (size.height - height) / 2, width: 2, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(.ink.opacity(isBusy ? 0.85 : 0.3)))
            }
        }
        .frame(width: 3.5 * CGFloat(Pulse.count) - 1.5, height: 16)
        .accessibilityHidden(true)
    }
}

extension Trend {
    /// Readings as a share of the total, averaged down to what fits in a small chart.
    func levels(of total: Int64, atMost count: Int = 60) -> [Double] {
        let size = max(1, points.count / count)
        return stride(from: 0, to: points.count, by: size).map { start in
            let slice = points[start..<min(start + size, points.count)]
            return slice.reduce(0) { $0 + Double($1.value) } / Double(slice.count) / Double(max(total, 1))
        }
    }

    /// "+16 GB in 6 days", or nil when it's steady.
    func changeText(noise: Int64, format: (Int64) -> String) -> String? {
        guard let change, abs(change.by) >= noise else { return nil }
        return localized("\((change.by > 0 ? "+" : "−") + format(abs(change.by))) in \(formatSpan(change.over))")
    }
}

// MARK: Small pictures

/// Real app icons, so lines can be recognised without reading.
@MainActor
enum AppIcon {
    private static var cache: [String: NSImage] = [:]

    static func forApp(at path: String) -> NSImage { image(path) }

    static func forCategory(_ id: String) -> NSImage {
        let bundle = switch id {
        case "derived-data", "device-support", "archives", "simulators", "runtimes": "com.apple.dt.Xcode"
        case "chrome": "com.google.Chrome"
        case "chats": "com.anthropic.claudefordesktop"
        case "gradle": "com.google.android.studio"
        default: "com.apple.Terminal"
        }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
        if id == "simulators" || id == "runtimes", let url {
            // Simulator lives inside Xcode, where macOS can't always find it by itself.
            let simulator = url.path + "/Contents/Developer/Applications/Simulator.app"
            if FileManager.default.fileExists(atPath: simulator) { return image(simulator) }
        }
        return image(url?.path ?? "/System/Applications/Utilities/Terminal.app")
    }

    private static func image(_ path: String) -> NSImage {
        if let hit = cache[path] { return hit }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache[path] = icon
        return icon
    }
}

struct AppPicture: View {
    let image: NSImage
    var body: some View { Image(nsImage: image).resizable().frame(width: 18, height: 18).accessibilityHidden(true) }
}

struct Symbol: View {
    let name: String
    var level: Level = .ok

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(level == .ok ? Color.ink.opacity(0.75) : level.color)
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
    }
}

struct CategoryPicture: View {
    let id: String

    var body: some View {
        switch id {
        case "backup": Symbol(name: "checkmark.shield")
        case "programs": Symbol(name: "stop.circle")
        case "agents": Symbol(name: "terminal")
        case "copies", "copies-own": Symbol(name: "square.on.square")
        case "deleted": Symbol(name: "clock.arrow.circlepath")
        case "putback": Symbol(name: "arrow.uturn.backward")
        case "unpack": Symbol(name: "lock.open")
        default: AppPicture(image: AppIcon.forCategory(id))
        }
    }
}

struct StateDot: View {
    let state: AgentSession.State

    var body: some View {
        // Told apart by shape as well, for everyone who doesn't see the colours.
        Group {
            switch state {
            case .asking: Circle().fill(Level.watch.color)
            case .working: Circle().fill(Color.good)
            case .idle, .quiet: Circle().strokeBorder(Color.ink.opacity(0.45), lineWidth: 1.5)
            }
        }
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
    }
}
