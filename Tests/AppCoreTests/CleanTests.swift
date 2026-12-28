import Darwin
import Foundation
import Testing
@testable import AppCore

/// Waits until something is true, for up to a minute. Most Macs need a second or two, but the ones that test every change on GitHub are slow and busy.
func eventually(_ what: () async throws -> Bool, at line: SourceLocation = #_sourceLocation) async throws {
    let end = Uptime.now + 60
    while Uptime.now < end {
        if try await what() { return }
        try await Task.sleep(for: .milliseconds(50))
    }
    Issue.record("It never happened", sourceLocation: line)
}

/// A throwaway home folder. Nothing in these tests can reach the real one.
final class FakeHome {
    let url: URL
    let fm = FileManager.default

    init() throws {
        // Resolved, because /var is itself a link, and git always gives the real place.
        let real = realpath(fm.temporaryDirectory.path, nil)!
        defer { free(real) }
        url = URL(fileURLWithPath: String(cString: real) + "/tidy-" + UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        if (try? fm.removeItem(at: url)) != nil { return }
        // Versions are locked, so they have to be unlocked before they can go.
        for case let path as String in fm.enumerator(atPath: url.path)?.allObjects ?? [] { lchflags(url.path + "/" + path, 0) }
        try? fm.removeItem(at: url)
    }

    func delete(_ path: String) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/rm"); p.arguments = ["-rf", url.appending(path: path).path]; _ = try? p.run(within: 60, reading: []) }

    @discardableResult
    func file(_ path: String, daysOld: Double = 0, kb: Int = 64, text: String? = nil) throws -> URL {
        let f = url.appending(path: path)
        try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text.map { Data($0.utf8) } ?? Data(repeating: 1, count: kb * 1024)).write(to: f)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86400)], ofItemAtPath: f.path)
        return f
    }

    func exists(_ path: String) -> Bool { fm.fileExists(atPath: url.path + "/" + path) }

    func env(processes: [String] = [], simctl: @escaping @Sendable ([String]) -> CommandResult = { _ in .init(status: 1, output: Data()) }) -> AppEnvironment {
        AppEnvironment(home: url, run: { tool, args in
            switch tool {
            case "/usr/bin/du": return await Shell.run(tool, args)
            case "/usr/bin/xcode-select": return .init(status: 0, output: Data())
            case "/usr/bin/xcrun": return simctl(args)
            default: return .init(status: 1, output: Data())
            }
        }, processes: { processes })
    }

    func scan(_ processes: [String] = []) async -> [AppCore.Category] {
        await Scanner(env: env(processes: processes), minimumBytes: 0).scan()
    }
}

let oldChat = "11111111-1111-4111-8111-111111111111"
let newChat = "22222222-2222-4222-8222-222222222222"
let openChat = "33333333-3333-4333-8333-333333333333"

@Suite struct FolderTests {
    @Test func deletesOnlyTheListedCache() async throws {
        let home = try FakeHome()
        try home.file(".gradle/caches/a/b.jar")
        try home.file(".gradle/gradle.properties", text: "signing=secret")
        try home.file(".cache/huggingface/hub/model.bin")
        try home.file(".cache/huggingface/token", text: "secret")
        try home.file("Documents/project/main.swift")
        let items = await home.scan().flatMap(\.items)
        #expect(Set(items.map(\.id)) == [".gradle/caches", ".cache/huggingface/hub"])
        let results = await Cleaner(env: home.env()).clean(items)
        #expect(results.allSatisfy { $0.outcome == .done })
        #expect(!home.exists(".gradle/caches") && !home.exists(".cache/huggingface/hub"))
        #expect(home.exists(".gradle/gradle.properties") && home.exists(".cache/huggingface/token") && home.exists("Documents/project/main.swift"))
    }

    @Test func refusesAnythingNotOnTheList() async throws {
        let home = try FakeHome()
        try home.file("Documents/project/main.swift")
        try home.file(".gradle/caches/x")
        let bad = [home.url, home.url.appending(path: "Documents"), home.url.appending(path: ".gradle"),
                   home.url.appending(path: "outside/not-listed"),
                   URL(fileURLWithPath: home.url.path + "/.gradle/caches/../../Documents")]
        for url in bad {
            #expect(PathGuard.refusal(for: url, home: home.url) != nil, "\(url.path)")
            let r = await Cleaner(env: home.env()).clean([Item(id: "x", name: "x", bytes: 1, action: .folder(url))])
            guard case .skipped = r[0].outcome else { Issue.record("\(url.path) was not refused"); continue }
        }
        // Real system paths are only ever asked about, never handed to the cleaner.
        #expect(PathGuard.refusal(for: URL(fileURLWithPath: "/Applications"), home: home.url) != nil)
        #expect(home.exists("Documents/project/main.swift") && home.exists(".gradle/caches/x"))
    }

    @Test func neverFollowsLinks() async throws {
        let home = try FakeHome()
        try home.file("Documents/precious/a.txt")
        try home.fm.createDirectory(at: home.url.appending(path: ".cache"), withIntermediateDirectories: true)
        let link = home.url.appending(path: ".cache/uv")
        try home.fm.createSymbolicLink(at: link, withDestinationURL: home.url.appending(path: "Documents/precious"))
        try home.fm.createSymbolicLink(at: home.url.appending(path: ".npm"), withDestinationURL: home.url.appending(path: "Documents"))
        try home.file("Documents/_cacache/keep.txt")
        // A link inside a cache is removed, but what it points to stays.
        try home.file(".gradle/caches/real")
        try home.fm.createSymbolicLink(at: home.url.appending(path: ".gradle/caches/link"), withDestinationURL: home.url.appending(path: "Documents/precious"))
        let items = await home.scan().flatMap(\.items)
        #expect(items.map(\.id) == [".gradle/caches"])
        let forced = [link, home.url.appending(path: ".npm/_cacache")].map { Item(id: $0.path, name: "x", bytes: 1, action: .folder($0)) }
        let results = await Cleaner(env: home.env()).clean(items + forced)
        #expect(results.map(\.outcome) == [.done, .skipped("It’s a link to another place"), .skipped("It’s a link to another place")])
        #expect(home.exists("Documents/precious/a.txt") && home.exists("Documents/_cacache/keep.txt"))
    }

    @Test(arguments: [
        ("Library/Developer/Xcode/DerivedData", "/Applications/Xcode-beta.app/Contents/MacOS/Xcode", "Xcode is open"),
        ("Library/Caches/Google/Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome --flag", "Chrome is open"),
        (".gradle/caches", "/usr/bin/java -cp x org.gradle.launcher.daemon.bootstrap.GradleDaemon 9.1", "Gradle is running"),
        (".npm/_cacache", "npm install react", "npm is installing"),
        (".ollama/models", "/opt/homebrew/bin/ollama serve", "Ollama is running"),
    ])
    func skipsWhatIsInUse(path: String, process: String, message: String) async throws {
        let home = try FakeHome()
        try home.file(path + "/x")
        let blocked = await home.scan([process]).flatMap(\.items)
        #expect(blocked.first?.blocked == message)
        // Started after the scan: the cleaner has to notice by itself.
        let free = await home.scan().flatMap(\.items)
        try #require(free.count == 1)
        #expect(free[0].blocked == nil)
        let r = await Cleaner(env: home.env(processes: [process])).clean(free)
        #expect(r[0].outcome == .skipped(message))
        #expect(home.exists(path + "/x"))
    }

    @Test func noticesProgramsRunningFromInsideAFolder() async throws {
        let home = try FakeHome()
        try home.file(".npm/_npx/abc/server.js")
        try home.file(".npm/_cacache/x")
        let items = await home.scan(["node \(home.url.path)/.npm/_npx/abc/server.js", "npm run dev"]).flatMap(\.items)
        #expect(items.first { $0.id == ".npm/_npx" }?.blocked == "A program is using it")
        #expect(items.count == 2 && items.first { $0.id == ".npm/_cacache" }?.blocked == nil)
    }

    @Test func archivesAreListedOneByOne() async throws {
        let home = try FakeHome()
        let root = "Library/Developer/Xcode/Archives/2026-12-18/"
        try home.file(root + "App 1.xcarchive/dSYMs/a")
        try home.file(root + "App 2.xcarchive/dSYMs/a")
        let archives = try #require(await home.scan().first { $0.id == "archives" })
        #expect(archives.tier == .checkFirst && archives.items.count == 2)
        let one = archives.items.filter { $0.id.contains("App 1") }
        #expect(await Cleaner(env: home.env()).clean(one).map(\.outcome) == [.done])
        #expect(!home.exists(root + "App 1.xcarchive") && home.exists(root + "App 2.xcarchive/dSYMs/a"))
    }
}

@Suite struct ChatTests {
    let p = ".claude/projects/-Users-me-app/"

    func setUp() throws -> FakeHome {
        let home = try FakeHome()
        try home.file(p + oldChat + ".jsonl", daysOld: 20)
        try home.file(p + oldChat + "/subagents/a.jsonl", daysOld: 20)
        try home.file(p + newChat + ".jsonl", daysOld: 1)
        try home.file(p + openChat + ".jsonl", daysOld: 20)
        try home.file(p + "memory/MEMORY.md", daysOld: 90, text: "notes")
        try home.file(".claude/sessions/1.json", text: #"{"sessionId":"\#(openChat)"}"#)
        return home
    }

    @Test func deletesOldChatsAndKeepsEverythingElse() async throws {
        let home = try setUp()
        let items = await home.scan().flatMap(\.items)
        #expect(items.count == 1 && items.first?.detail?.hasPrefix(localized("\(1) chats")) == true)
        #expect(await Cleaner(env: home.env()).clean(items).map(\.outcome) == [.done])
        #expect(!home.exists(p + oldChat + ".jsonl") && !home.exists(p + oldChat))
        #expect(home.exists(p + newChat + ".jsonl"), "recent chat")
        #expect(home.exists(p + openChat + ".jsonl"), "open chat")
        #expect(home.exists(p + "memory/MEMORY.md"), "memory")
    }

    @Test func oldTranscriptWithRecentSubagentCountsAsRecent() async throws {
        let home = try setUp()
        try home.file(p + oldChat + "/subagents/b.jsonl", daysOld: 1)
        #expect(await home.scan().isEmpty)
    }

    @Test func keepsAChatReopenedAfterTheScan() async throws {
        let home = try setUp()
        let items = await home.scan().flatMap(\.items)
        try home.file(p + oldChat + ".jsonl")
        #expect(await Cleaner(env: home.env()).clean(items).map(\.outcome) == [.skipped("Kept 1 used since the last check")])
        #expect(home.exists(p + oldChat + ".jsonl"))
    }
}

@Suite struct SimulatorTests {
    static let devices = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"udid":"A","name":"iPhone 17","state":"Shutdown","isAvailable":true,"dataPathSize":500,"logPathSize":5,"lastUsedAt":"2026-11-17T18:32:00Z"},{"udid":"B","name":"Running","state":"Booted","isAvailable":true,"dataPathSize":9}],"com.apple.CoreSimulator.SimRuntime.xrOS-26-5":[{"udid":"C","name":"Vision","state":"Shutdown","isAvailable":false}]}}"#
    static let runtimes = #"{"R1":{"identifier":"R1","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-0","build":"24A434","sizeBytes":8000,"deletable":true},"R2":{"identifier":"R2","runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-5","build":"23F77","sizeBytes":7000,"deletable":true},"R3":{"identifier":"R3","sizeBytes":1,"deletable":false}}"#

    /// simctl is faked here, so no real simulator is touched.
    @Test func readsSimctlAndBlocksRunningOnes() async throws {
        let home = try FakeHome()
        let log = Log()
        let env = home.env { args in
            log.add(args.joined(separator: " "))
            let text = args.contains("runtime") ? Self.runtimes : args.contains("list") ? Self.devices : ""
            return .init(status: 0, output: Data(text.utf8))
        }
        // Apple's service may take a minute to answer, or not answer at all. The rest doesn't ask it, so it can't be held up.
        _ = await Scanner(env: env, minimumBytes: 0).scan()
        #expect(log.lines.isEmpty)
        let found = await Scanner(env: env, minimumBytes: 0).simulators()
        let sims = try #require(found.first { $0.id == "simulators" })
        #expect(sims.items.map(\.name) == ["iPhone 17", "Running", "Vision"])
        #expect(sims.items.map(\.blocked) == [nil, "Shut it down first", nil])
        #expect(sims.items.last?.detail == "visionOS 26.5, not installed")
        let systems = try #require(found.first { $0.id == "runtimes" })
        #expect(systems.items.map(\.name) == ["iOS 26.5", "iOS 27.0"])
        #expect(systems.items.map(\.blocked) == [nil, "A simulator is using it"])
        let results = await Cleaner(env: env).clean(sims.items)
        #expect(results.map(\.outcome) == [.done, .skipped("Shut it down first"), .done])
        #expect(log.lines.filter { $0.hasPrefix("simctl delete") } == ["simctl delete A", "simctl delete C"])
    }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var lines: [String] { lock.withLock { stored } }
        func add(_ s: String) { lock.withLock { stored.append(s) } }
    }
}

@Suite struct GrowthTests {
    let settings = WatchSettings(checkEvery: 86400, growth: 10, lowSpace: 20)
    let start = Date(timeIntervalSince1970: 1_000_000)
    func space(free: Int64) -> DiskSpace { DiskSpace(total: 500, free: free) }

    @Test func reportsGrowthOnceThenStartsAgain() {
        var w = GrowthWatch()
        #expect(w.isDue(at: start, settings))
        #expect(w.check(space(free: 200), at: start, settings) == nil)
        #expect(!w.isDue(at: start + 3600, settings))
        #expect(w.isDue(at: start + 86400, settings))
        #expect(w.check(space(free: 195), at: start + 86400, settings) == nil)
        // Small daily growth adds up from the first day.
        let alert = w.check(space(free: 189), at: start + 172_800, settings)
        #expect(alert == .grew(by: 11, since: start))
        w.didNotify(.grew(by: 11, since: start), space(free: 189), at: start + 172_800)
        #expect(w.check(space(free: 189), at: start + 259_200, settings) == nil)
    }

    @Test func freeingSpaceLowersTheStartingPoint() {
        var w = GrowthWatch()
        _ = w.check(space(free: 100), at: start, settings)
        #expect(w.check(space(free: 200), at: start + 1, settings) == nil)
        #expect(w.check(space(free: 188), at: start + 2, settings) == .grew(by: 12, since: start + 1))
    }

    @Test func warnsAboutLowSpaceAtMostDaily() {
        var w = GrowthWatch()
        #expect(w.check(space(free: 15), at: start, settings) == .low(free: 15))
        w.didNotify(.low(free: 15), space(free: 15), at: start)
        #expect(w.check(space(free: 15), at: start + 3600, settings) == nil)
        #expect(w.check(space(free: 15), at: start + 90_000, settings) == .low(free: 15))
    }
}
