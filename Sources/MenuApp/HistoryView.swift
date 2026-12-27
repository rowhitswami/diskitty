import Charts
import SwiftUI
import AppCore

/// What the app has done for this Mac so far.
struct HistoryView: View {
    let model: AppModel

    var body: some View {
        let ledger = model.ledger
        PageView(title: ledger.since.map { localized("Since \(formatDay($0))") } ?? localized("History"), model: model) {
            if ledger.isEmpty {
                Placeholder(symbol: "chart.bar", title: localized("Nothing here yet"), text: localized("After the first clean-up you’ll see what \(Product.name) has done for you."))
            } else {
                totals(ledger)
                if !ledger.cleanUps.isEmpty {
                    weekly(ledger)
                    let most = Double(max(ledger.byCategory.first?.bytes ?? 0, 1))
                    RowGroup {
                        ForEach(ledger.byCategory.prefix(4), id: \.category) { part in
                            Row(title: part.name, value: formatBytes(part.bytes), share: Double(part.bytes) / most) { CategoryPicture(id: part.category) } trailing: {}
                        }
                    }
                    RowGroup(title: localized("Latest")) {
                        ForEach(ledger.cleanUps.suffix(5).reversed()) { cleanUp in
                            Row(title: formatMoment(cleanUp.date).capitalizedFirst, value: formatBytes(cleanUp.freed), hint: listed(cleanUp.parts.map(\.name))) { CategoryPicture(id: cleanUp.parts.first?.category ?? "") } trailing: {}
                        }
                    }
                }
            }
        } actions: {}
    }

    private func totals(_ ledger: Ledger) -> some View {
        HStack(alignment: .top, spacing: 12) {
            total(formatBytes(ledger.freed), localized("cleared"))
            total(ledger.backups.count.formatted(), ledger.backups.count == 1 ? localized("backup") : localized("backups"))
            total(formatMemory(ledger.memoryFreed), localized("memory freed"))
        }
        .padding(.horizontal, Theme.reach)
    }

    private func total(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.number).monospacedDigit().minimumScaleFactor(0.8)
            Text(name).font(.small).foregroundStyle(Color.muted)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func weekly(_ ledger: Ledger) -> some View {
        let weeks = ledger.weeks(8, endingAt: .now), most = weeks.map(\.bytes).max()
        return Chart(weeks) { week in
                BarMark(x: .value(localized("Week of"), formatDay(week.start)), y: .value(localized("GB cleared"), max(Double(week.bytes) / 1_000_000_000, 0.02 * Double(most ?? 0) / 1_000_000_000)), width: .ratio(0.7))
                    .foregroundStyle(Color.ink.opacity(week.bytes == most ? 1 : week.bytes > 0 ? 0.45 : 0.15))
                    .cornerRadius(4)
                    .accessibilityLabel(listed([formatDay(week.start), formatBytes(week.bytes)]))
                    // One number is enough to read the others by.
                    .annotation(position: .top, spacing: 3) { if week.bytes > 0, week.bytes == most { Text(formatBytes(week.bytes)).font(.small).monospacedDigit().foregroundStyle(Color.muted).fixedSize() } }
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: [weeks.first, weeks.last].compactMap { $0.map { formatDay($0.start) } }) { day in
                    // They may reach a little beyond the bars. Nothing is there.
                    AxisValueLabel(collisionResolution: .disabled) { Text(day.as(String.self) ?? "").font(.small).fixedSize() }
                }
            }
            .frame(height: 104)
            .padding(.horizontal, Theme.reach)
            .help("Cleared each week")
    }
}
