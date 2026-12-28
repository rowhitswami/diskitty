import AppKit
import SwiftUI
import AppCore

/// Asks, works and reports on one card, over the page it was started from. The same lines get ticked off as it goes.
struct PlanCard: View {
    let model: AppModel

    var body: some View {
        let parts = model.plan?.parts ?? []
        let shape = RoundedRectangle(cornerRadius: Theme.innerCorner, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            heading.padding(.horizontal, Theme.reach)
            // As tall as it has to be, and no taller than the panel.
            ViewThatFits(in: .vertical) {
                list(parts)
                ScrollView { list(parts) }.scrollIndicators(.never)
            }
            actions
        }
        .padding(.top, 14)
        .padding(.horizontal, Theme.reach)
        .padding(.bottom, 12)
        .background(Color.card, in: shape)
        .overlay { shape.strokeBorder(Color.paneEdge, lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.22), radius: 18, y: 6)
        .frame(maxHeight: Theme.height - 48, alignment: .bottom)
        .padding(8)
        .animation(Theme.motion, value: model.stage)
    }

    private func list(_ parts: [Category]) -> some View {
        let safe = parts.filter { $0.tier == .safe }, risky = parts.filter { $0.tier == .checkFirst }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(safe) { PlanRow(model: model, part: $0) }
            if !risky.isEmpty {
                if model.stage == .asking {
                    Label("Make sure you don’t need these", systemImage: "exclamationmark.triangle.fill")
                        .font(.small).foregroundStyle(Level.watch.textColor).padding(.horizontal, Theme.reach).frame(height: 24)
                }
                ForEach(risky) { PlanRow(model: model, part: $0) }
            }
        }
    }

    @ViewBuilder
    private var heading: some View {
        switch model.stage {
        case .asking: words(model.plan?.title ?? "", model.plan?.note ?? "")
        case .working: words(model.plan?.working ?? "", "")
        case .finished(let freed):
            let done = (model.plan?.parts ?? []).map { part in (part, part.items.filter { model.itemStates[$0.id] == .done }.count) }.filter { $0.1 > 0 }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done.isEmpty ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.heading).foregroundStyle(done.isEmpty ? Level.watch.color : .good).accessibilityHidden(true)
                // Another app may have used space meanwhile, so a tiny figure would mislead.
                words(done.isEmpty ? localized("Nothing was changed") : model.plan?.result ?? (freed >= 10_000_000 ? localized("\(formatBytes(freed)) cleared") : localized("Done")), result(done))
            }
        }
    }

    private func words(_ title: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.heading).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            if !note.isEmpty { Text(note).font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
    }

    private func result(_ done: [(Category, Int)]) -> String {
        // The lines below say what was done. Only what they can't say is up here.
        var lines: [String] = []
        if done.contains(where: { $0.0.id == "putback" }) { lines.append(model.plan?.rescue == nil ? localized("You can undo this on the project’s page") : localized("Every file is where it was")) }
        if done.contains(where: { $0.0.id == "unpack" }), let place = model.places.values.first { lines.append(localized("In \(folderName(place.deletingLastPathComponent())), as “\(place.lastPathComponent)”")) }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var actions: some View {
        switch model.stage {
        case .asking:
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let refusal = model.plan?.refusal {
                    Button(refusal) { Task { await model.refuse() } }.buttonStyle(SideStyle())
                    // Escape only closes the question.
                    Button("") { model.leavePlan() }.keyboardShortcut(.cancelAction).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                } else {
                    Button("Cancel") { model.leavePlan() }.buttonStyle(SideStyle()).keyboardShortcut(.cancelAction)
                }
                Button(model.plan?.button ?? "") { Task { await model.perform() } }
                    .buttonStyle(MainStyle(isWarning: model.plan?.isPermanent == true))
            }
            .padding(.horizontal, 4)
        case .working:
            let states = model.itemStates.values
            let done = states.filter { $0 != .waiting && $0 != .working }.count
            Progress(share: Double(done) / Double(max(states.count, 1)), text: current).padding(.horizontal, Theme.reach)
        case .finished:
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let place = model.places.values.first {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([place]) }.buttonStyle(SideStyle())
                }
                Button("Done") { model.leavePlan() }.buttonStyle(MainStyle()).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 4)
        }
    }

    private var current: String {
        let part = model.plan?.parts.first { $0.items.contains { model.itemStates[$0.id] == .working } }
        if let part, part.id == "putback" || part.id == "unpack" { return localized("\(model.plan?.working ?? "")…") }
        return part.map { $0.measure != .disk ? localized("\($0.name)…") : $0.isKept ? localized("Putting copies away…") : localized("Clearing \($0.name)…") } ?? localized("Finishing…")
    }
}

/// How far it is, in the place of the buttons.
private struct Progress: View {
    let share: Double
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.small).foregroundStyle(Color.muted).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.track)
                    Capsule().fill(Color.ink).frame(width: max(6, g.size.width * share))
                }
                .animation(.smooth(duration: 0.4), value: share)
            }
            .frame(height: 6)
        }
        .frame(height: 28)
        .accessibilityRepresentation { ProgressView(value: min(max(share, 0), 1)) { Text(text) } }
    }
}

private struct PlanRow: View {
    let model: AppModel
    let part: Category
    @State private var isOpen = false

    var body: some View {
        let states = part.items.compactMap { model.itemStates[$0.id] }
        let kept = part.items.compactMap { item -> String? in
            guard case .kept(let why) = model.itemStates[item.id] else { return nil }
            return part.items.count > 1 ? localized("\(item.name): \(why)") : why
        }
        // Everything that's about to happen can be looked at first, one by one.
        let canOpen = model.stage == .asking && part.items.count > 1
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if canOpen {
                    Button { withAnimation(.smooth(duration: 0.25)) { isOpen.toggle() } } label: { Color.clear.contentShape(.rect) }.buttonStyle(.plain)
                        .accessibilityLabel(listed([part.name, amount]))
                        .accessibilityHint(isOpen ? localized("Hides what’s inside") : localized("Shows what’s inside"))
                }
                HStack(spacing: 8) {
                    CategoryPicture(id: part.id)
                    Text(part.name).layoutPriority(1)
                    if part.items.count == 1, part.measure == .none, let detail { Text(detail).font(.small).foregroundStyle(Color.muted) }
                    Spacer(minLength: 0)
                    if let amount { Amount(amount) }
                    if !states.isEmpty { status(states).frame(width: 18) } else if canOpen { Arrow(isOpen: isOpen) }
                }
                // The amount makes room for the tick at once. On its way there, it would lie under it.
                .animation(nil, value: states)
                .allowsHitTesting(!canOpen)
                .accessibilityElement(children: .combine)
                .accessibilityHidden(canOpen)
            }
            .lineLimit(1)
            .frame(height: Theme.row)
            if canOpen, isOpen {
                ForEach(part.items) { item in
                    HStack(spacing: 8) {
                        Text(item.name).truncationMode(.middle).layoutPriority(1)
                        if let detail = item.detail { Text(detail) }
                        Spacer(minLength: 0)
                        if part.measure != .none { Text(part.measure == .memory ? formatMemory(item.bytes) : formatBytes(item.bytes)).monospacedDigit() }
                    }
                    .font(.small).foregroundStyle(Color.muted).lineLimit(1).frame(height: 20).padding(.leading, 26).padding(.trailing, 17)
                    .accessibilityElement(children: .combine)
                }
            }
            ForEach(kept, id: \.self) { Text($0).font(.small).foregroundStyle(Level.watch.textColor).fixedSize(horizontal: false, vertical: true).padding(.leading, 26).padding(.bottom, 6) }
        }
        .padding(.horizontal, Theme.reach)
        .modifier(Backdrop(leads: canOpen))
        .help(listed([part.name, detail]))
    }

    private var detail: String? {
        let words = part.items.count == 1 ? part.items[0].detail ?? part.note : part.note
        return words.isEmpty ? nil : words
    }

    private var amount: String? {
        switch part.measure {
        case .disk: formatBytes(part.bytes)
        case .memory: formatMemory(part.bytes)
        case .none: nil
        }
    }

    @ViewBuilder
    private func status(_ states: [AppModel.ItemState]) -> some View {
        if states.contains(.working) || (states.contains(.waiting) && states.contains { $0 != .waiting }) {
            ProgressView().controlSize(.small)
        } else if states.contains(.waiting) {
            Image(systemName: "circle").foregroundStyle(Color.ink.opacity(0.3)).accessibilityLabel("Waiting")
        } else if states.allSatisfy({ $0 == .done }) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.good).accessibilityLabel("Done")
        } else {
            Image(systemName: "minus.circle.fill").foregroundStyle(Level.watch.color).accessibilityLabel("Kept")
        }
    }
}
