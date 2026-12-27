import Foundation
import Testing
@testable import AppCore
@testable import MenuApp

/// The app's own engine from end to end, in a made-up home folder and with a key of its own.
@Suite struct EngineTests {
    let home: FakeHome
    let engine: Engine
    let key = BackupKey()
    let place: URL

    init() throws {
        home = try FakeHome()
        let key = key
        engine = Engine(home: home.url, keys: Keys(load: { key }, loadOrMake: { key }), quiet: 0.2)
        place = home.url.appending(path: "Other disk")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    }

    func item(_ action: Action) -> Item { Item(id: "x", name: "x", bytes: 0, action: action) }
    func perform(_ action: Action) async -> CleanResult? {
        await engine.perform([item(action)], JobSettings(backupFolder: place), started: { _ in }, finished: { _ in }).first
    }

    @Test func aDeletedProjectIsNoticedAndComesBack() async throws {
        let blog = home.url.appending(path: "Documents/blog")
        try await home.project("Documents/blog")
        try home.file("Documents/blog/draft.md", text: "not committed")
        try home.file("Documents/blog/.env", text: "KEY=1")
        #expect(await engine.projects().projects.map(\.needsBackup) == [true])
        try await eventually { try await engine.versions?.list(blog).isEmpty == false }

        home.delete("Documents/blog")
        var rescue: Rescue?
        try await eventually { rescue = await engine.projects().rescues.first; return rescue != nil }
        let found = try #require(rescue)
        #expect(found.folder.path == blog.path)

        let result = await perform(.putBack(found.folder, found.before))
        #expect(result?.outcome == .done && result?.place?.path == blog.path)
        #expect(home.read("Documents/blog/draft.md") == "not committed")
        #expect(home.read("Documents/blog/.env") == "KEY=1")
        let after = await engine.projects()
        #expect(after.rescues.isEmpty && after.projects.count == 1 && after.unread.isEmpty)
        await engine.stop()
    }

    /// The panel opens while the regular look is still going on.
    @Test func aLookWaitsForTheOneBefore() async throws {
        try await home.project("Documents/blog")
        #expect(await engine.projects().projects.first?.changedFiles == 0)
        for n in 1...3 {
            try home.file("Documents/blog/\(n).md", text: "new")
            let before = await engine.looking, first = Task { await engine.projects() }
            try await eventually { await engine.looking != before }
            // macOS hasn't said anything about the file yet. The first look is what finds it.
            #expect(await engine.projects(fully: false).projects.first?.changedFiles == n)
            #expect(await first.value.projects.first?.changedFiles == n)
        }
        await engine.stop()
    }

    @Test func aBackupOpensHereAndElsewhere() async throws {
        try await home.project("Documents/blog")
        try home.file("Documents/blog/draft.md", text: "first")
        let project = try #require(await engine.projects(watching: false).projects.first)
        let made = await perform(.backUp(project))
        #expect(made?.outcome == .done && (made?.written ?? 0) > 0)
        #expect(await engine.projects(watching: false).projects.map(\.needsBackup) == [false])
        // A change that came after the list was made is part of the next backup.
        try home.file("Documents/blog/draft.md", text: "second")
        #expect(await perform(.backUp(project))?.outcome == .done)
        let record = try #require(await engine.detail(project).backups.first), file = URL(fileURLWithPath: record.file)
        #expect(await engine.opens(file))
        let opened = try #require(await perform(.unpack(file, code: nil, into: home.url.appending(path: "Documents")))?.place)
        #expect(opened.lastPathComponent != "blog")
        #expect(try String(contentsOf: opened.appending(path: "draft.md"), encoding: .utf8) == "second")

        // On another Mac, only the code from the first one opens it.
        let other = BackupKey(), there = Engine(home: home.url.appending(path: "Other Mac"), keys: Keys(load: { other }, loadOrMake: { other }))
        #expect(await !there.opens(file))
        let wrong = await there.perform([item(.unpack(file, code: other.code, into: place))], JobSettings(), started: { _ in }, finished: { _ in }).first
        #expect(wrong?.outcome == .failed("The code doesn’t fit this backup, or the file is damaged"))
        let right = await there.perform([item(.unpack(file, code: key.code.lowercased(), into: place))], JobSettings(), started: { _ in }, finished: { _ in }).first
        #expect(right?.outcome == .done && right?.place != nil)
    }

    /// Two pages may ask one right after the other. That must not make a busy program look idle.
    @Test func whoIsBusyStaysBusyWhenAskedTwice() async throws {
        let busy = Process()
        busy.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        busy.standardOutput = FileHandle.nullDevice
        try busy.run()
        defer { busy.terminate() }
        func load() async -> Double { await engine.apps().filter { !$0.isTheRest }.reduce(0) { $0 + $1.load } }
        let first = await load(), second = await load()
        #expect(first > 0.15 && second > 0.15, "\(first), then \(second)")
    }

    /// If the versions can't be read, nobody may believe that they're being kept.
    @Test func saysSoWhenNothingIsKept() async throws {
        try await home.project("Documents/blog")
        let versions = "Library/Application Support/\(Product.name)/Versions"
        try home.file(versions, text: "Not a folder")
        #expect(await engine.projects().uncovered == [home.url.path + "/Documents/blog": "The versions can’t be read"])
        // The next look is the next try.
        home.delete(versions)
        #expect(await engine.projects().uncovered.isEmpty)
        try await eventually { try await engine.versions?.list(home.url.appending(path: "Documents/blog")).isEmpty == false }
        await engine.stop()
    }

    /// Git would delete it together with the copy it's in.
    @Test func aCopyWithAnotherProjectInItIsNotFinished() async throws {
        try await home.project("Documents/blog")
        for name in ["a", "b"] { try await home.git("Documents/blog", "worktree", "add", "--quiet", "-b", name, ".claude/worktrees/" + name) }
        // Git ignores this folder, so it doesn't say a word about what's in there.
        try await home.git("Documents", "clone", "--quiet", "blog", "blog/.claude/worktrees/b/certs/inner")
        #expect(await engine.projects(watching: false).projects.map(\.name).sorted() == ["blog", "inner"])
        #expect(await engine.finishedCopies(foldersInUse: [], now: .now).isEmpty)
        #expect(await engine.finishedCopies(foldersInUse: [], now: .now + 2 * 86400).map(\.folder.lastPathComponent) == ["a"])
    }

    @Test func saysWhyWhenItCannot() async throws {
        try await home.project("Documents/blog")
        try home.file("Documents/blog/draft.md", text: "x")
        let project = try #require(await engine.projects(watching: false).projects.first)
        let noPlace = await engine.perform([item(.backUp(project))], JobSettings(), started: { _ in }, finished: { _ in }).first
        #expect(noPlace?.outcome == .skipped("Choose where backups go first"))
        let gone = await engine.perform([item(.backUp(project))], JobSettings(backupFolder: URL(fileURLWithPath: "/Volumes/Not here")), started: { _ in }, finished: { _ in }).first
        #expect(gone?.outcome != .done)
        #expect(await perform(.unpack(home.url.appending(path: "Documents/blog/draft.md"), code: nil, into: place))?.outcome == .failed("This isn’t a backup made by \(Product.name)"))
        #expect(await perform(.unpack(place, code: "ABCD", into: place))?.outcome == .skipped("The recovery code isn’t complete"))
    }
}
