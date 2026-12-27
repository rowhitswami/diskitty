import SwiftUI
import AppCore

/// The first view: five readings that are also the way around, one of them in detail, and one button that fits.
struct Dashboard: View {
    let model: AppModel
    let topic: AppModel.Page

    var body: some View {
        VStack(spacing: 0) {
            Strip(model: model, topic: topic)
            ZStack {
                switch topic {
                case .memory: MemoryTopic(model: model).transition(.blurReplace)
                case .processor: ProcessorTopic(model: model).transition(.blurReplace)
                case .disk: DiskTopic(model: model).transition(.blurReplace)
                case .backup: BackupTopic(model: model).transition(.blurReplace)
                default: AgentsTopic(model: model).transition(.blurReplace)
                }
            }
            .frame(maxHeight: .infinity)
            footer
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            if model.isScanning {
                ProgressView().controlSize(.small).frame(width: 28, height: 28).accessibilityLabel("Checking")
            } else {
                IconButton(symbol: "arrow.clockwise", label: localized("Check again")) { Task { await model.checkAgain() } }
            }
            if model.lastScan != nil {
                IconButton(symbol: "chart.bar", label: localized("History")) { model.go(.history) }
                IconButton(symbol: "gearshape", label: localized("Settings")) { model.go(.settings) }
            }
            Spacer(minLength: 8)
            action.buttonStyle(MainStyle()).monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 2)
    }

    @ViewBuilder
    private var action: some View {
        switch topic {
        case .disk:
            let bytes = model.selection.reduce(0) { $0 + $1.bytes }
            if !model.categories.isEmpty {
                Button(bytes == 0 ? localized("Nothing selected") : localized("Clear \(formatBytes(bytes))")) { model.reviewClear() }.disabled(bytes == 0)
            }
        case .backup:
            let open = model.unprotected
            if model.preferences.backupFolder == nil {
                Button("Choose where backups go") { BackupPlacePicker.choose(model.preferences) }
            } else if !open.isEmpty {
                Button("Back up \(open.count) projects") { Task { await model.backUp(open) } }
            }
        default:
            if model.canTidyUp { Button("Tidy up") { model.reviewTidyUp() } }
        }
    }
}

// MARK: Readings

private struct Strip: View {
    let model: AppModel
    let topic: AppModel.Page
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppModel.Page.topics, id: \.self) { page in
                let cell = cell(page), level = model.level(of: page)
                Button { model.go(page) } label: {
                    VStack(spacing: 6) {
                        Dial(symbol: cell.symbol, reading: cell.reading, level: level, isLive: model.isOpen && cell.value != nil)
                            .animation(.smooth(duration: 0.6), value: model.isOpen)
                            .animation(.smooth(duration: 0.35), value: cell.reading)
                        // The open one says its name, because its number is right below. The others say their number.
                        Text(page == topic ? cell.name : cell.value ?? "–").font(.system(size: 11, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background {
                        if page == topic {
                            RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous).fill(Color.ink.opacity(0.08)).matchedGeometryEffect(id: "chosen", in: space)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(listed([cell.name, cell.words ?? cell.value ?? localized("checking")]))
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(page == topic ? [.isButton, .isSelected] : .isButton)
                .accessibilityLabel(listed([cell.name, cell.words ?? cell.value ?? localized("checking")]))
            }
        }
        .padding(8)
    }

    private struct Cell {
        let name: String, symbol: String
        /// Nil while it's being read.
        let value: String?
        /// The same for the tooltip and for people who listen.
        var words: String?
        let reading: Dial.Reading
    }

    /// In hundredths, for what changes every few seconds. A ring can't show less, and what nobody can see shouldn't move.
    private func moving(_ share: Double?) -> Dial.Reading { .share(((share ?? 0) * 100).rounded() / 100) }

    private func cell(_ page: AppModel.Page) -> Cell {
        switch page {
        case .memory:
            let m = model.memory
            return Cell(name: localized("Memory"), symbol: "memorychip", value: m.map { formatMemory($0.used) }, reading: moving(m.map { Double($0.used) / Double(max($0.total, 1)) }))
        case .processor:
            let share = model.processor?.share
            return Cell(name: localized("Processor"), symbol: "cpu", value: share.map { $0.formatted(.percent.precision(.fractionLength(0))) }, reading: moving(share))
        case .disk:
            let s = model.space
            return Cell(name: localized("Disk"), symbol: "internaldrive", value: s.map { formatBytes($0.free) }, words: s.map { localized("\(formatBytes($0.free)) free") }, reading: .share(s.map { Double($0.used) / Double(max($0.total, 1)) } ?? 0))
        case .backup:
            let all = model.projects ?? [], safe = all.count - model.unprotected.count
            return Cell(name: localized("Backup"), symbol: "checkmark.shield", value: model.projects.map { "\($0.count - model.unprotected.count)/\($0.count)" }, words: model.projects == nil ? nil : localized("\(safe) of \(all.count) projects safe"),
                        reading: .share(all.isEmpty ? 0 : Double(safe) / Double(all.count)))
        default:
            let all = model.agents ?? []
            return Cell(name: localized("Agents"), symbol: "terminal", value: model.agents.map { $0.isEmpty ? "0" : "\(model.working.count)/\($0.count)" }, words: model.agents == nil ? nil : all.isEmpty ? localized("No agents open") : localized("\(model.working.count) of \(all.count) working"), reading: .pieces(all.map(\.state)))
        }
    }
}

/// Something that needs the user, on top of the topic it belongs to.
struct NeedRow: View {
    let model: AppModel
    let need: Need

    var body: some View {
        HStack(spacing: 8) {
            Symbol(name: symbol, level: need.level)
            Text(need.title).font(.system(size: 13, weight: .medium)).lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(listed([need.title, need.detail]))
            Spacer(minLength: 4)
            if let button = need.button {
                Button(button) { Task { await model.act(on: need) } }.buttonStyle(PillStyle()).accessibilityLabel(listed([button, need.title]))
            }
        }
        .padding(.horizontal, Theme.reach)
        .padding(.vertical, 7)
        .background(need.level.color.opacity(0.13), in: .rect(cornerRadius: 10, style: .continuous))
        .help(need.title + "\n" + need.detail)
    }

    private var symbol: String {
        switch need.kind {
        case .rescue: "arrow.uturn.backward.circle.fill"
        case .question: "questionmark.bubble.fill"
        case .leftovers: "stop.circle.fill"
        case .disk: "internaldrive.fill"
        case .memory: "memorychip.fill"
        case .heat: "thermometer.high"
        case .code: "key.fill"
        case .backup: "exclamationmark.shield.fill"
        }
    }
}

/// One of the five readings in detail: what needs the user first, then the rest.
struct Topic<Content: View>: View {
    let model: AppModel
    let page: AppModel.Page
    var focus: String?
    @ViewBuilder let content: Content

    var body: some View {
        Scroller(focus: focus) {
            // Questions have a button in the list of agents, and projects that aren't backed up have their own list.
            let needs = model.needs.filter { $0.topic == page && $0.kind != .question && $0.kind != .backup }
            if !needs.isEmpty { VStack(spacing: 4) { ForEach(needs) { NeedRow(model: model, need: $0) } } }
            content
        }
    }
}
