import Foundation
import Testing
@testable import AppCore

private let gb: Int64 = 1 << 30
private func memory(swap: Double = 0, _ pressure: Pressure = .normal) -> MemorySnapshot {
    MemorySnapshot(total: 16 * gb, used: 12 * gb, swap: Int64(swap * Double(gb)), pressure: pressure)
}

@Suite struct MemoryTests {
    @Test func knowsWhatIsAnApp() {
        #expect(AppUsage.bundle("/Applications/A.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper") == "/Applications/A.app")
        #expect(AppUsage.bundle("/opt/homebrew/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python") == nil)
        #expect(AppUsage.bundle("/Applications/B.app/Contents/Python.framework/Resources/Python.app/Contents/MacOS/Python") == "/Applications/B.app")
        #expect(AppUsage.bundle("/opt/homebrew/bin/node") == nil)
    }

    @Test func readsThisMac() throws {
        let m = try #require(MemorySnapshot.current())
        #expect(m.total == Int64(ProcessInfo.processInfo.physicalMemory))
        #expect(m.used > m.total / 20 && m.used <= m.total && m.swap >= 0)
        #expect(AppUsage.current().apps.contains { $0.bytes > 0 })
    }

    @Test func addsHelpersToTheAppThatStartedThem() throws {
        let code = "/Applications/Visual Studio Code.app/Contents/MacOS/Code"
        func p(_ path: String, _ owner: String, _ pid: Int32, _ mb: Int64) -> ProcessUsage { .init(path: path, ownerPID: pid, ownerPath: owner, bytes: mb << 20) }
        let apps = AppUsage.group([
            p(code, code, 10, 200),
            p("/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", code, 10, 500),
            p("/opt/homebrew/bin/node", code, 10, 900), p("/opt/homebrew/bin/node", code, 10, 300),
            p("/Users/me/.local/share/claude/versions/2.1.3", code, 10, 400), p("/bin/zsh", code, 10, 5),
            p("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", 20, 100),
            p("/usr/local/bin/redis", "/usr/local/bin/redis", 30, 50),
        ])
        #expect(apps.map(\.name) == ["Visual Studio Code", "Finder", "redis"])
        #expect(apps[0].bytes == 2305 << 20 && apps[0].processes == 6 && apps[0].pid == 10)
        #expect(apps[0].guests == ["node", "claude"])
        #expect(apps.map(\.canQuit) == [true, false, false])
    }

    @Test func countsWhatEndedAndWhatNobodyOwns() throws {
        let iterm = "/Applications/iTerm.app/Contents/MacOS/iTerm2"
        func p(_ pid: Int32, _ path: String, _ cpu: Double, _ ended: Double = 0, agent: Bool = false) -> ProcessUsage {
            .init(path: path, pid: pid, ownerPID: 10, ownerPath: iterm, bytes: 1 << 20, cpu: cpu, ended: ended, isAgent: agent)
        }
        func use(_ from: [ProcessUsage], _ to: [ProcessUsage], busy: UInt32 = 0, over seconds: Double = 4) -> [AppUsage] {
            // Ticks are counted a hundred times a second on every core: user, system, idle, nice.
            let all = UInt32(seconds * 100 * 10)
            let then = AppUsage.Look(from, ticks: [0, 0, 0, 0], cores: 10, at: 100), now = AppUsage.Look(to, ticks: [busy, 0, all - busy, 0], cores: 10, at: 100 + seconds)
            return AppUsage.group(to, since: then, until: now)
        }
        func close(_ a: Double?, _ b: Double) -> Bool { abs((a ?? -1) - b) < 0.001 }

        // A build in the shell: every compiler was started and gone between the two looks, 12 seconds of work in all.
        let build = use([p(10, iterm, 50), p(11, "/bin/zsh", 1, 100)], [p(10, iterm, 52), p(11, "/bin/zsh", 1, 112)], busy: 2000)
        #expect(close(build.first?.load, 14 / 4))
        // The processor did 20 seconds of work. What the app didn't do gets a line of its own.
        #expect(build.count == 2 && build[1].isTheRest && !build[1].canQuit && close(build[1].load, 6 / 4))

        // An agent that ran for an hour ends, and its hour goes to the shell. That's not what the app does now.
        let agent = p(12, "/x/claude", 3600, 600, agent: true)
        let ended = use([p(10, iterm, 50), p(11, "/bin/zsh", 1), agent], [p(10, iterm, 50.4), p(11, "/bin/zsh", 1, 4201)])
        #expect(close(ended.first?.load, 1.4 / 4))
        // While it runs, it has its own line.
        let running = use([p(10, iterm, 50), agent], [p(10, iterm, 51), p(12, "/x/claude", 3610, 602, agent: true)], busy: 1300)
        #expect(running.count == 1 && close(running.first?.load, 1 / 4))

        // Over a fraction of a second there's nothing to see, and nothing can use more than there is.
        #expect(use([p(10, iterm, 50)], [p(10, iterm, 50.1)], over: 0.1).first?.load == 0)
        #expect(use([p(10, iterm, 50)], [p(10, iterm, 5000)]).first?.load == 10)
    }

    @Test func formats() {
        #expect(formatMemory(16 * gb) == "16 GB" && formatMemory(gb / 2) == "512 MB" && formatMemory(0) == "0 MB")
        #expect([30, 720, 3600, 7200, 86400, 604_800].map { Span($0) } == [.minutes(1), .minutes(12), .hours(1), .hours(2), .days(1), .days(7)])
    }
}

@Suite struct HealthTests {
    let limits = Limits(lowSpace: 20_000_000_000, growth: 10_000_000_000, swap: 8 * gb)
    let plenty = DiskSpace(total: 494_000_000_000, free: 166_000_000_000)
    func health(_ m: MemorySnapshot, space: DiskSpace? = nil, grew: Int64 = 0, swapUp: Double = 0, heat: Heat = .normal) -> Health {
        Health(space: space ?? plenty, growth: Growth(by: grew, since: .now), memory: m,
               swapChange: .init(by: Int64(swapUp * Double(gb)), over: 1800), heat: heat, limits: limits)
    }

    @Test func steadySwapIsFine() {
        #expect(health(memory(swap: 4.2)).worst == .ok)
    }

    @Test func risingOrHighSwapIsNot() {
        #expect(health(memory(swap: 4.2), swapUp: 1.5).swap == .watch)
        #expect(health(memory(swap: 1), swapUp: 1).swap == .ok, "small amounts don't matter")
        #expect(health(memory(swap: 9)).swap == .act)
    }

    @Test func spaceAndHeat() {
        let full = DiskSpace(total: 494_000_000_000, free: 9_000_000_000)
        #expect(health(memory(), space: full).disk == .act)
        #expect(health(memory(), grew: 14_000_000_000).disk == .watch)
        #expect(health(memory(.critical)).memory == .act && health(memory(.warning)).memory == .watch)
        #expect([Heat.normal, .warm, .hot, .tooHot].map { health(memory(), heat: $0).processor } == [.ok, .ok, .watch, .act])
    }

    @Test func ignoresShortSpikesAndDoesNotNag() {
        var w = MemoryWatch()
        let t = Date.now
        #expect(w.check(memory(.warning), swapLimit: 8 * gb, at: t) == nil)
        #expect(w.check(memory(), swapLimit: 8 * gb, at: t + 60) == nil)
        #expect(w.check(memory(.warning), swapLimit: 8 * gb, at: t + 130) == nil, "the clock starts again")
        #expect(w.check(memory(.critical), swapLimit: 8 * gb, at: t + 260) == .tight)
        #expect(w.check(memory(.critical), swapLimit: 8 * gb, at: t + 600) == nil)
        #expect(w.check(memory(.critical), swapLimit: 8 * gb, at: t + 4000) == .tight)
    }

    @Test func swapIsReportedOnceUntilItDrops() {
        var w = MemoryWatch()
        let t = Date.now
        let seen = [8.1, 7.9, 8.2, 5.0, 8.3].enumerated().map { w.check(memory(swap: $1), swapLimit: 8 * gb, at: t + Double($0)) }
        #expect(seen == [.swapHigh, nil, nil, nil, .swapHigh])
    }

    @Test func trendKeepsItsWindowAndSpacing() {
        var t = Trend(keep: 100, spacing: 10)
        let s = Date(timeIntervalSince1970: 0)
        for i in 0...30 { t.add(Int64(i), at: s + Double(i) * 5) }
        #expect(t.points.first!.date >= s + 50 && t.points.count <= 12)
        #expect(t.points.last?.value == 30)
        #expect(t.change!.by == 30 - t.points.first!.value)
        t.add(1, at: s)
        #expect(t.points.count == 1 && t.change == nil)
    }

    @Test func pulseKeepsTheLastMinutes() {
        var pulse = Pulse()
        let s = Date(timeIntervalSinceReferenceDate: 1_000 * Pulse.step), last = Double(Pulse.count - 1) * Pulse.step
        #expect(pulse.levels(at: s) == Array(repeating: 0, count: Pulse.count))
        // Two readings in one step are averaged, and a step without one is like the one before it.
        pulse.add(2, at: s)
        pulse.add(4, at: s + 10)
        pulse.add(1, at: s + 2 * Pulse.step)
        #expect(pulse.levels(at: s + 3 * Pulse.step).suffix(5) == [0, 3, 3, 1, 1])
        // What's older than the window is dropped with the next reading.
        pulse.add(5, at: s + last + 3 * Pulse.step)
        let after = pulse.levels(at: s + last + 3 * Pulse.step)
        #expect(after.last == 5 && after.dropLast().allSatisfy { $0 == 0 } && after.count == Pulse.count)
        // The clock was set back: nothing from the "future" stays.
        pulse.add(7, at: s)
        #expect(pulse.levels(at: s).last == 7 && pulse.levels(at: s + last + 3 * Pulse.step).allSatisfy { $0 == 7 })
    }
}
