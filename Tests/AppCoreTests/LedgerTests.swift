import Foundation
import Testing
@testable import AppCore

@Suite struct LedgerTests {
    let a = Item(id: "a", name: "a", bytes: 600, action: .simulator(udid: "a"))
    let b = Item(id: "b", name: "b", bytes: 200, action: .simulator(udid: "b"))
    let c = Item(id: "c", name: "c", bytes: 900, action: .simulator(udid: "c"))
    var categories: [AppCore.Category] {
        [.init(id: "x", name: "X", note: "", tier: .safe, items: [a]), .init(id: "y", name: "Y", note: "", tier: .safe, items: [b, c])]
    }

    @Test func countsOnlySpaceThatWasReallyFreed() {
        let results = [CleanResult(item: a, outcome: .done), .init(item: b, outcome: .done), .init(item: c, outcome: .skipped("busy"))]
        var l = Ledger()
        #expect(l.record(results, in: categories, measured: 400, at: .now) == 400)
        #expect(l.byCategory.map(\.bytes) == [300, 100])
        #expect(l.record(results, in: categories, measured: 5000, at: .now) == 800, "other apps freeing space isn't our doing")
        #expect(l.record(results, in: categories, measured: -50, at: .now) == 0)
        #expect(l.freed == 1200 && l.cleanUps.count == 3)
        #expect(l.record([.init(item: c, outcome: .failed("x"))], in: categories, measured: 900, at: .now) == 0)
        #expect(l.cleanUps.count == 3, "a clean-up that removed nothing isn't counted")
    }

    @Test func groupsByWeekAndSurvivesSaving() throws {
        var cal = Calendar(identifier: .iso8601); cal.timeZone = .gmt
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        var l = Ledger()
        l.record([.init(item: a, outcome: .done)], in: categories, measured: 600, at: now - 14 * 86400)
        l.record([.init(item: b, outcome: .done)], in: categories, measured: 200, at: now)
        #expect(l.weeks(4, endingAt: now, calendar: cal).map(\.bytes) == [0, 600, 0, 200])
        #expect(try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(l)) == l)
    }
}
