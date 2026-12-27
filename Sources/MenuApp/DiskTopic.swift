import AppKit
import SwiftUI
import AppCore

/// Free space, and everything that can go.
struct DiskTopic: View {
    let model: AppModel

    var body: some View {
        let categories = model.categories, all = categories.reduce(0) { $0 + $1.bytes }, most = Double(max(categories.map(\.bytes).max() ?? 0, 1))
        Topic(model: model, page: .disk) {
            if let space = model.space {
                Hero(value: formatBytes(space.free), unit: localized("free")) {
                    if all > 0 { Aside(value: formatBytes(all), unit: localized("can go"), shade: 0.95) }
                } picture: {
                    // What can go is next to what's free, because that's where it ends up.
                    ShareBar(parts: [.init(id: "used", value: Double(space.used - all), shade: 0.3), .init(id: "clear", value: Double(all), shade: 0.95)], total: Double(space.total), isLive: model.isOpen, height: 20)
                }
                .help(listed([localized("free of \(formatBytes(space.total))"), model.diskTrend.changeText(noise: 1_000_000_000, format: formatBytes).map { localized("Used: \($0)") }]) + "\n" + localized("Dark can be cleared, light stays, and the rest is free."))
            }
            if categories.isEmpty {
                Placeholder(symbol: model.lastScan == nil ? nil : "checkmark.circle",
                            title: model.lastScan == nil ? localized("Looking for files…") : localized("Nothing worth clearing"),
                            text: model.lastScan == nil ? localized("The first time can take a minute.") : "")
            }
            // What's ticked is safe. Only the rest has to be thought about.
            let safe = categories.filter { $0.tier == .safe }, others = categories.filter { $0.tier == .checkFirst }
            if !safe.isEmpty { RowGroup { ForEach(safe) { CategoryRow(model: model, category: $0, share: Double($0.bytes) / most) } } }
            if !others.isEmpty { RowGroup(title: localized("Check first")) { ForEach(others) { CategoryRow(model: model, category: $0, share: Double($0.bytes) / most) } } }
            if let putAway = model.list?.putAway, !putAway.isEmpty {
                RowGroup(title: localized("Put away")) {
                    ForEach(putAway) { record in
                        let name = record.branch ?? URL(fileURLWithPath: record.folder).lastPathComponent
                        Row(title: name, hint: listed([URL(fileURLWithPath: record.project).lastPathComponent, localized("Undo for 30 days")])) { Symbol(name: "square.on.square") } trailing: {
                            RowButton(symbol: "arrow.uturn.backward", label: localized("Bring \(name) back")) { Task { await model.bringBack(record) } }
                        }
                    }
                }
            }
        }
    }
}

private struct CategoryRow: View {
    let model: AppModel
    let category: Category
    let share: Double

    private var isOpen: Bool { model.expanded.contains(category.id) }
    private var blocked: String? { category.items.allSatisfy { $0.blocked != nil } ? category.items.first?.blocked : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Checkbox(items: category.items, category: category, model: model, label: category.name).padding(.leading, -4)
                Button {
                    withAnimation(.smooth(duration: 0.25)) { model.expanded.formSymmetricDifference([category.id]) }
                } label: {
                    HStack(spacing: 8) {
                        CategoryPicture(id: category.id)
                        Text(category.name)
                        if blocked != nil { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Level.watch.textColor) }
                        Spacer(minLength: 0)
                        Amount(formatBytes(category.bytes))
                    }
                    .lineLimit(1)
                    .frame(height: Theme.row)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(listed([category.name, formatBytes(category.bytes), blocked ?? category.note]))
                .accessibilityHint(isOpen ? localized("Hides what’s inside") : localized("Shows what’s inside"))
            }
            .padding(.horizontal, Theme.reach)
            .modifier(Backdrop(share: share))
            .help(category.name + "\n" + (blocked ?? category.note))
            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    Text(blocked ?? category.note).font(.small).foregroundStyle(blocked == nil ? Color.muted : Level.watch.textColor).frame(height: 22)
                    ForEach(category.items) { ItemRow(model: model, category: category, item: $0) }
                }
                .padding(.leading, 32)
                .padding(.trailing, Theme.reach)
                .padding(.bottom, 8)
            }
        }
    }
}

private struct ItemRow: View {
    let model: AppModel
    let category: Category
    let item: Item

    var body: some View {
        HStack(spacing: 4) {
            Checkbox(items: [item], category: category, model: model, label: item.name).padding(.leading, -4)
            Text(item.name).truncationMode(.middle).layoutPriority(1)
            if let note = item.blocked ?? item.detail { Text(note).font(.small).foregroundStyle(item.blocked == nil ? Color.muted : Level.watch.textColor).padding(.leading, 4) }
            Spacer(minLength: 4)
            if let url = item.revealURL { RowButton(symbol: "folder", label: localized("Show \(item.name) in Finder"), isQuiet: true) { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            Amount(formatBytes(item.bytes))
        }
        .lineLimit(1)
        .frame(height: 24)
        .modifier(Backdrop(leads: false))
        .help(listed([item.name, item.blocked ?? item.detail]))
    }
}

/// The system checkbox, which shows a dash when only some items are ticked.
private struct Checkbox: View {
    let items: [Item]
    let category: Category
    let model: AppModel
    let label: String

    var body: some View {
        let bindings = items.filter { $0.blocked == nil }.map { item in
            Binding(get: { model.isSelected(item, in: category) }, set: { model.setSelected($0, [item], in: category) })
        }
        Group {
            if bindings.isEmpty {
                Toggle(label, isOn: .constant(false)).disabled(true)
            } else {
                Toggle(label, sources: bindings, isOn: \.self)
            }
        }
        .toggleStyle(TickStyle())
        .labelsHidden()
        .accessibilityLabel(label)
    }
}
