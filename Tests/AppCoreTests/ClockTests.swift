import Foundation
import Testing
@testable import AppCore

/// What's too old is deleted for good. A clock that's wrong for a while mustn't be enough for that.
@Suite struct ClockTests {
    let start = Date(timeIntervalSince1970: 1_790_000_000), hour = 3600.0, day = 86400.0, year = 365 * 86400.0

    func clock(_ home: FakeHome) -> SureDate { SureDate(home.url.appending(path: "Clock.json")) }

    /// A Mac that sleeps for sixteen hours a day. What's too old has to be found on time all the same.
    @Test func sleepingIsNoReasonToWait() throws {
        let home = try FakeHome(), clock = clock(home)
        for i in 0..<10 {
            for h in 0..<8 {
                let hours = Double(i * 24 + h), date = start + hours * hour
                #expect(abs(clock.now(date, uptime: Double(i * 8 + h) * hour, withSleep: hours * hour).timeIntervalSince(date)) < 1)
            }
        }
        // Set ahead right before the night. When the user comes back, it hasn't been a day of use yet.
        let late = clock.now(start + year, uptime: 80 * hour, withSleep: 240 * hour), next = clock.now(start + year + 30 * hour, uptime: 80.1 * hour, withSleep: 270 * hour)
        #expect(late == start + 240 * hour && next == start + 270 * hour)
    }

    @Test func followsTheDate() throws {
        let home = try FakeHome(), clock = clock(home)
        for i in 0..<100 {
            let date = start + Double(i) * hour
            #expect(clock.now(date, uptime: Double(i) * hour, withSleep: Double(i) * hour) == date)
        }
    }

    @Test func aJumpAheadCountsOnlyOnceItHasLasted() throws {
        let home = try FakeHome(), clock = clock(home)
        for i in 0...5 { _ = clock.now(start + Double(i) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) }
        // For an hour, the clock is a year ahead.
        #expect(clock.now(start + year, uptime: 5.5 * hour, withSleep: 5.5 * hour) == start + 5.5 * hour)
        #expect(clock.now(start + year + hour, uptime: 6.5 * hour, withSleep: 6.5 * hour) == start + 6.5 * hour)
        // Then it's right again, and the wrong one is no longer spoken of.
        for i in 7...60 { #expect(clock.now(start + Double(i) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) == start + Double(i) * hour) }
        // This time it stays. After a day of use, it must be right.
        #expect(clock.now(start + year, uptime: 61 * hour, withSleep: 61 * hour) < start + 3 * day)
        for i in 62...84 { #expect(clock.now(start + year + Double(i - 61) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) < start + 5 * day, "\(i)") }
        for i in 85...87 { _ = clock.now(start + year + Double(i - 61) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) }
        #expect(clock.now(start + year + 27 * hour, uptime: 88 * hour, withSleep: 88 * hour) == start + year + 27 * hour)
    }

    @Test func aClockSetBackOnlyMakesItWait() throws {
        let home = try FakeHome(), clock = clock(home)
        for i in 0...3 { _ = clock.now(start + Double(i) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) }
        #expect(clock.now(start - year, uptime: 4 * hour, withSleep: 4 * hour) == start - year)
        #expect(clock.now(start + 5 * hour, uptime: 5 * hour, withSleep: 5 * hour) == start - year + hour)
    }

    @Test func timeAsleepOrClosedIsNoProof() throws {
        let home = try FakeHome()
        for i in 0...3 { _ = clock(home).now(start + Double(i) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) }
        let first = clock(home)
        for i in 0...3 { _ = first.now(start + day + Double(i) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) }
        // The Mac was off for a month, or somebody has set its clock ahead. Nobody can tell yet.
        let second = clock(home)
        #expect(second.now(start + 31 * day, uptime: 10, withSleep: 10) < start + 2 * day)
        for i in 1...26 { _ = second.now(start + 31 * day + Double(i) * hour, uptime: Double(i) * hour, withSleep: Double(i) * hour) }
        #expect(second.now(start + 32 * day + 3 * hour, uptime: 27 * hour, withSleep: 27 * hour) == start + 32 * day + 3 * hour)
    }

    @Test func aDateInTheFutureIsNotRecent() {
        #expect((start - 10).isWithin(60, of: start) && start.isWithin(60, of: start))
        #expect(!(start - 60).isWithin(60, of: start) && !(start + 10).isWithin(60, of: start))
    }

    /// Backups count in the order they were made in, whatever the clock said.
    @Test func theLastBackupIsTheNewest() async throws {
        let home = try FakeHome(), support = home.url.appending(path: "support"), place = home.url.appending(path: "Other disk")
        try home.fm.createDirectory(at: place, withIntermediateDirectories: true)
        let backups = Backups(git: git, support: support), key = BackupKey(), other = BackupKey()
        try await home.project("Documents/blog", online: false)
        let state = try await home.state("Documents/blog")
        #expect(await backups.backUp(state, to: place, key: key, now: start + year, sure: start) == .done)
        #expect(await backups.backUp(state, to: place, key: other, now: start) == .done)
        #expect(await backups.records(of: state.id).map(\.date) == [start, start + year])
        #expect(await backups.newestKey == other.name)
        // Older ones of the same second keep their files.
        for i in 1...4 { #expect(await backups.backUp(state, to: place, key: other, now: start, sure: start) == .done, "\(i)") }
        let files = await backups.records(of: state.id).map(\.file)
        #expect(Set(files).count == files.count && files.allSatisfy { home.fm.fileExists(atPath: $0) })
        // Six backups from different days, and then the clock jumps: with a sure date, none of them is too old.
        for i in 1...8 { #expect(await backups.backUp(state, to: place, key: other, now: start + Double(i) * day, sure: start + Double(i) * day) == .done) }
        let before = await backups.records(of: state.id).count
        #expect(await backups.backUp(state, to: place, key: other, now: start + 2 * year, sure: start + 9 * day) == .done)
        #expect(await backups.records(of: state.id).count == before + 1)
    }

    /// Chats are deleted for good as well.
    @Test func ageOfChatsIsCountedFromTheGivenDate() async throws {
        let home = try FakeHome()
        let chat = try home.file(".claude/projects/-app/\(oldChat).jsonl", daysOld: 9)
        #expect(await Scanner(env: home.env(), minimumBytes: 0, now: .now - 5 * day).scan().allSatisfy { $0.id != "chats" })
        let found = await Scanner(env: home.env(), minimumBytes: 0).scan().filter { $0.id == "chats" }.flatMap(\.items)
        #expect(found.count == 1)
        #expect(await Cleaner(env: home.env(), now: .now - 5 * day).clean(found).map(\.outcome) == [.skipped("Kept 1 used since the last check")])
        #expect(home.fm.fileExists(atPath: chat.path))
    }

    // MARK: Tools that hang

    @Test func nobodyWaitsForAToolThatHangs() async throws {
        let began = Uptime.now
        async let hangs = Shell.run("/bin/sleep", ["600"], limit: 0.3)
        // This one doesn't listen when it's asked to end.
        async let refuses = Shell.run("/bin/sh", ["-c", "trap '' TERM; while true; do /bin/sleep 0.1; done"], limit: 0.3)
        #expect(await hangs.status != 0)
        #expect(await refuses.status != 0)
        // On a busy Mac, everything takes its time. But the first one alone would have taken ten minutes.
        #expect(Uptime.now - began < 300)
        #expect(await Shell.run("/bin/echo", ["hello"]).text == "hello\n")
    }

    /// A tool can leave something running that still holds on to where it wrote.
    @Test func nobodyWaitsForWhatAToolLeavesBehind() async throws {
        let began = Uptime.now, large = 3_000_000
        let result = await Shell.run("/bin/sh", ["-c", "/bin/sleep 600 & echo $!; exit 3"])
        #expect(result.status == 3 && Uptime.now - began < 300)
        // It's still there, and nobody needs it any more.
        let left = try #require(pid_t(result.text.trimmingCharacters(in: .newlines)))
        #expect(left > 1 && kill(left, SIGTERM) == 0)
        // Pauses are no reason to stop listening, and nothing is lost.
        let all = await Shell.run("/bin/sh", ["-c", "echo one; /bin/sleep 2.5; /usr/bin/head -c \(large) /dev/zero; echo two"]).output
        #expect(all.count == large + 8 && all.prefix(4) == Data("one\n".utf8) && all.suffix(4) == Data("two\n".utf8))
    }

    /// Listening goes on in rounds of a second. What a tool writes right after a quiet round, just before it ends, counts as well.
    @Test func hearsTheLastWords() async throws {
        await withTaskGroup(of: String.self) { group in
            for i in 0..<120 {
                // Not all of them at once, or every other test has to queue behind them.
                if i >= 20, let text = await group.next() { #expect(text == "bye\n") }
                group.addTask { await Shell.run("/bin/sh", ["-c", "/bin/sleep \(0.97 + Double(i % 40) / 1000); echo bye"]).text }
            }
            for await text in group { #expect(text == "bye\n") }
        }
    }

    /// Both of its outputs can be larger than a pipe holds, and so can what it's given.
    @Test func readsEverythingAToolWrites() async throws {
        let size = 2_000_000, text = Data(repeating: 65, count: size)
        func run(_ script: String, input: Data? = nil) throws -> (process: Process, answers: [Data]) {
            let process = Process(), out = Pipe(), problem = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            process.standardOutput = out
            process.standardError = problem
            return (process, try process.run(within: 300, reading: [out, problem], input: input))
        }
        let both = try run("/usr/bin/head -c \(size) /dev/zero >&2; /usr/bin/head -c \(size) /dev/zero; exit 4")
        #expect(both.answers.map(\.count) == [size, size] && both.process.terminationStatus == 4)
        #expect(try run("/bin/cat", input: text).answers[0] == text)
        // One that ends before it has read everything mustn't take the app with it.
        for _ in 0..<5 { #expect(try run("exit 0", input: text).process.terminationStatus == 0) }
        // Ended by a signal, or not there at all.
        #expect(try run("kill -9 $$").process.terminationReason == .uncaughtSignal)
        #expect(await Shell.run("/no/such/tool", []).status == -1)
    }

    /// Waiting for the end once went wrong about every two thousandth time.
    @Test func neverMissesTheEnd() async throws {
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask { for _ in 0..<100 { if await Shell.run("/usr/bin/true", [], limit: 120).status != 0 { return false } }; return true } }
            for await isFine in group { #expect(isFine) }
        }
    }

    /// An old one that somebody installed long ago doesn't know some of the questions.
    @Test func knowsHowOldGitIs() throws {
        #expect(try #require(Git.version(of: git.program)) >= 2.36)
        let home = try FakeHome()
        for (text, version) in [("git version 2.9.1", 2.09), ("git version 2.39.5 (Apple Git-154)", 2.39), ("git version 3.0.0", 3.0), ("not found", nil)] {
            let fake = try home.file("git", text: "#!/bin/sh\necho '\(text)'\n")
            chmod(fake.path, 0o755)
            #expect(Git.version(of: fake) == version, "\(text)")
        }
    }
}
