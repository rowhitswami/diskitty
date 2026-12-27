import AppKit
import SwiftUI
import AppCore

/// Memory and swap, and which apps hold on to them.
struct MemoryTopic: View {
    let model: AppModel

    var body: some View {
        Topic(model: model, page: .memory) {
            if let m = model.memory {
                Hero(value: formatMemory(m.used), unit: localized("of \(formatMemory(m.total))")) {
                    Aside(value: formatMemory(m.swap), unit: localized("swap"), shade: 0.45)
                } picture: {
                    LevelChart(levels: model.memoryTrend.levels(of: m.total), others: model.swapTrend.levels(of: m.total), color: model.health.memory.color)
                }
                .help([(localized("Memory"), model.memoryTrend.changeText(noise: 300 << 20, format: formatMemory)), (localized("Swap"), model.swapTrend.changeText(noise: 100 << 20, format: formatMemory))]
                    .map { "\($0): \($1 ?? localized("Steady"))" }.joined(separator: "\n"))
            }
            if model.allApps.isEmpty {
                Placeholder(symbol: nil, title: localized("Reading memory…"))
            } else {
                AppList(model: model, agents: Double(model.agentMemory), apps: model.apps, value: { Double($0.bytes) }) { formatMemory(Int64($0)) }
            }
        }
        .modifier(KeepsAppsFresh(model: model))
    }
}

/// How busy and how hot it is, and which apps are to blame.
struct ProcessorTopic: View {
    let model: AppModel

    var body: some View {
        Topic(model: model, page: .processor) {
            if let p = model.processor {
                let share = p.share.formatted(.percent.precision(.fractionLength(0)))
                Hero(value: share) {
                    HStack(spacing: 10) {
                        if let g = p.graphics { Fact(symbol: "display", value: g.formatted(.percent.precision(.fractionLength(0))), name: localized("Graphics")) }
                        if let b = p.battery {
                            Fact(symbol: Self.symbol(b), value: formatShare(b.share), level: !b.isPluggedIn && b.share < 0.2 ? .watch : .ok,
                                 name: b.isPluggedIn ? localized("Battery, plugged in") : b.left.map { localized("Battery, \(formatSpan($0)) left") } ?? localized("Battery"))
                        }
                        Fact(symbol: p.heat == .normal ? "thermometer.low" : p.heat == .warm ? "thermometer.medium" : "thermometer.high", value: heat(p.heat), level: model.health.processor, name: localized("Heat"))
                    }
                } picture: {
                    LevelChart(levels: model.processorTrend.levels(of: 1000), color: .ink)
                }
                .help("\(share) \(localized("of \(p.cores) cores"))")
            }
            if model.allApps.isEmpty {
                Placeholder(symbol: nil, title: localized("Reading the processor…"))
            } else if model.busiest.isEmpty, model.agentLoad < 0.005 {
                Placeholder(symbol: "checkmark.circle", title: localized("Nothing is busy"))
            } else {
                AppList(model: model, agents: model.agentLoad >= 0.005 ? model.agentLoad : 0, apps: model.busiest, value: { $0.load / model.cores }, format: formatShare)
            }
        }
        .modifier(KeepsAppsFresh(model: model))
    }

    private static func symbol(_ b: Battery) -> String {
        b.isPluggedIn ? "battery.100percent.bolt" : b.share < 0.125 ? "battery.0percent" : b.share < 0.375 ? "battery.25percent" : b.share < 0.625 ? "battery.50percent" : b.share < 0.875 ? "battery.75percent" : "battery.100percent"
    }

    private func heat(_ heat: Heat) -> String {
        switch heat {
        case .normal: localized("Cool")
        case .warm: localized("Warm")
        case .hot: localized("Hot")
        case .tooHot: localized("Too hot")
        }
    }
}

private struct KeepsAppsFresh: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content.task {
            while !Task.isCancelled {
                await model.refreshApps()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
}

/// Apps in order, with the agents as one line that leads to them. Each line is as long as what it uses.
private struct AppList: View {
    let model: AppModel
    /// Zero leaves them out.
    let agents: Double
    let apps: [AppUsage]
    let value: (AppUsage) -> Double
    let format: (Double) -> String

    var body: some View {
        let most = max(apps.map(value).max() ?? 0, agents, .leastNonzeroMagnitude)
        RowGroup {
            if agents > 0 {
                Row(title: localized("\((model.agents ?? []).count) agents"), value: format(agents), share: agents / most, action: { model.go(.agents) }) { Symbol(name: "terminal") } trailing: {}
            }
            ForEach(apps) { AppRow(model: model, app: $0, value: format(value($0)), share: value($0) / most) }
        }
    }
}

private struct AppRow: View {
    let model: AppModel
    let app: AppUsage
    let value: String
    let share: Double

    private var state: AppModel.QuitState? { model.quitStates[app.id] }

    /// What would stop along with it.
    private var inside: [String] {
        let agents = (model.agents ?? []).filter { $0.app == app.bundlePath && app.bundlePath != nil }.count
        return (agents == 0 ? [] : [localized("\(agents) agents")]) + app.guests
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Row(title: app.name, value: value, share: share, hint: app.isTheRest ? localized("macOS itself, and programs of other users") : app.guests.isEmpty ? nil : localized("with \(names(app.guests))")) {
                if app.isTheRest { Symbol(name: "gearshape.2") } else { AppPicture(image: AppIcon.forApp(at: app.bundlePath ?? "/System/Applications/Utilities/Terminal.app")) }
            } trailing: {
                if state == .working {
                    ProgressView().controlSize(.small)
                } else if app.canQuit, state != .asking {
                    RowButton(symbol: "xmark", label: localized("Quit \(app.name)"), isQuiet: true) { withAnimation(.easeOut(duration: 0.18)) { model.askToQuit(app) } }
                }
            }
            if state == .stillOpen { note(localized("Still open. It may ask you to save."), color: Level.watch.textColor) }
            if state == .asking {
                VStack(alignment: .leading, spacing: 6) {
                    note(inside.isEmpty ? localized("It will ask about unsaved work.") : localized("This also stops \(together(inside)) running inside it."), color: .muted)
                    HStack(spacing: 4) {
                        Button("Quit now") { Task { await model.quit(app) } }.buttonStyle(PillStyle(isWarning: true))
                        Button("Cancel") { model.cancelQuit(app) }.buttonStyle(PillStyle())
                    }
                    .padding(.leading, 34)
                }
                .padding(.bottom, 8)
            }
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text).font(.small).foregroundStyle(color).fixedSize(horizontal: false, vertical: true).padding(.leading, 34).padding(.trailing, Theme.reach).padding(.top, 2)
    }
}
