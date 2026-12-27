import Foundation
import Testing
@testable import AppCore

@Suite struct RoutineTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    func agent(_ state: AgentSession.State, since: Double, id: String = "a") -> AgentSession {
        AgentSession(id: id, agent: "Claude Code", folder: URL(fileURLWithPath: "/Users/sam/Documents/blog"), name: "blog", state: state, since: now + since, pid: 1)
    }

    @Test func saysOnceThatAnAgentAsks() {
        var watch = AgentWatch()
        #expect(watch.check([agent(.asking, since: -500, id: "old")], now: now).isEmpty)
        let ask = agent(.asking, since: 10)
        #expect(watch.check([ask], now: now + 12).isEmpty)
        #expect(watch.check([ask], now: now + 30) == [.asks(ask)])
        #expect(watch.check([ask], now: now + 60).isEmpty)
        // The next question is a new one.
        let next = agent(.asking, since: 100)
        #expect(watch.check([next], now: now + 120) == [.asks(next)])
        // Once it has its answer, nobody needs to be told any more. The first question was from before.
        #expect(watch.check([agent(.working, since: 130)], now: now + 130) == [.answered("a")])
        #expect(watch.check([agent(.working, since: 130)], now: now + 140).isEmpty)
        #expect(watch.check([agent(.asking, since: 150)], now: now + 170).count == 1)
        #expect(watch.check([], now: now + 180) == [.answered("a")])
    }

    @Test func saysWhenALongJobIsDone() {
        var watch = AgentWatch()
        #expect(watch.check([agent(.working, since: 0)], now: now).isEmpty)
        let done = agent(.idle, since: 90)
        #expect(watch.check([done], now: now + 90) == [.finished(done)])
        #expect(watch.check([done], now: now + 100).isEmpty)
        #expect(watch.check([agent(.working, since: 200)], now: now + 200).isEmpty)
        #expect(watch.check([agent(.idle, since: 220)], now: now + 220).isEmpty)
        // Waiting for an answer isn't being done.
        #expect(watch.check([agent(.working, since: 300)], now: now + 300).isEmpty)
        #expect(watch.check([agent(.asking, since: 500)], now: now + 505).isEmpty)
    }

    func part(_ gb: Double, _ tier: Tier = .safe, blocked: String? = nil) -> AppCore.Category {
        AppCore.Category(id: "\(gb)\(tier)", name: "x", note: "", tier: tier, items: [Item(id: "\(gb)\(tier)", name: "x", bytes: Int64(gb * 1e9), action: .simulator(udid: "x"), blocked: blocked)])
    }

    @Test func tidiesOnlyWhatIsSafeAndUsual() {
        #expect(Alone.isTimeToTidy(last: nil, idleFor: Alone.away + 60, now: now))
        #expect(!Alone.isTimeToTidy(last: nil, idleFor: Alone.away - 60, now: now))
        #expect(!Alone.isTimeToTidy(last: now - 3600, idleFor: Alone.away + 60, now: now))
        // Done while the clock was wrong, so nobody knows when that was.
        #expect(Alone.isTimeToTidy(last: now + 86400, idleFor: Alone.away + 60, now: now))
        #expect(Alone.tidyUp([part(5), part(9, .checkFirst), part(3, blocked: "Chrome is open")], leftovers: []) == .go(part(5).items))
        #expect(Alone.tidyUp([part(9, .checkFirst)], leftovers: []) == .nothing)
        #expect(Alone.tidyUp([part(0.2)], leftovers: []) == .nothing)
        #expect(Alone.tidyUp([part(61)], leftovers: []) == .ask(61_000_000_000))
        // An agent's work is only cleared when the user says so.
        let copy = WorkCopy(folder: URL(fileURLWithPath: "/a/.claude/worktrees/b"), project: URL(fileURLWithPath: "/a"), branch: "b", head: "c", isLocked: false, changedFiles: 0, commitsOnlyHere: 0, hasOnline: true, lastTouched: nil)
        #expect(Alone.tidyUp([AppCore.Category(id: "copies", name: "x", note: "", tier: .safe, items: [Item(id: "x", name: "x", bytes: 5_000_000_000, action: .copy(copy))])], leftovers: []) == .nothing)
    }

    @Test func stopsOnlyWhatNobodyHasUsedForHours() {
        func program(unused hours: Double, isBusy: Bool = false, mayBeAtAJob: Bool = false) -> Program {
            var p = Proc(pid: 9, parent: 1, started: now - 90 * 3600, path: "/node")
            p.isBusy = isBusy
            return Program(processes: [p], name: "vite", project: nil, ports: [5173], mayBeAtAJob: mayBeAtAJob, unused: hours * 3600)
        }
        if case .go(let items) = Alone.tidyUp([], leftovers: [program(unused: 4)]) { #expect(items.count == 1) } else { Issue.record("It should stop it") }
        // It has been running for days, but somebody was there an hour ago.
        #expect(Alone.tidyUp([], leftovers: [program(unused: 1)]) == .nothing)
        // In these cases, a person has to decide.
        #expect(Alone.tidyUp([], leftovers: [program(unused: 9, isBusy: true), program(unused: 9, mayBeAtAJob: true)]) == .nothing)
    }

    @Test func backsUpInPeace() {
        let copy = WorkCopy(folder: URL(fileURLWithPath: "/a"), project: URL(fileURLWithPath: "/a"), branch: "main", head: "a", isLocked: false, changedFiles: 1, commitsOnlyHere: 0, hasOnline: true, lastTouched: now)
        let project = ProjectState(folder: copy.folder, name: "a", copies: [copy], commitsOnlyHere: 0)
        #expect(Alone.shouldBackUp(project, last: nil, now: now))
        #expect(!Alone.shouldBackUp(project, last: now - 60, now: now))
        #expect(Alone.shouldBackUp(project, last: now + 86400, now: now))
        #expect(Alone.shouldBackUp(project, last: now - 1000, size: 5_000_000, now: now))
        #expect(!Alone.shouldBackUp(project, last: now - 1000, size: 200_000_000, now: now))
        #expect(Alone.shouldBackUp(project, last: now - 7300, size: 200_000_000, now: now))
        #expect(!Alone.shouldBackUp(project.backedUp(now, isCovered: true), last: nil, now: now))
    }
}
