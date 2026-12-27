import Foundation
import Testing
@testable import AppCore

@Suite struct VersionTests {
    let home: FakeHome
    let versions: Versions
    var app: URL { home.url.appending(path: "Documents/app") }
    let start = Date(timeIntervalSince1970: 1_790_000_000)

    init() throws {
        home = try FakeHome()
        versions = try Versions(root: home.url.appending(path: "versions"))
        try home.file("Documents/app/src/main.swift", text: "one")
        try home.file("Documents/app/.env", text: "KEY=1")
        try home.file("Documents/app/node_modules/x/index.js", text: "x")
    }

    func all() -> [String: String] {
        var found: [String: String] = [:]
        for case let path as String in home.fm.enumerator(atPath: app.path)?.allObjects ?? [] where !path.hasPrefix("node_modules") {
            if let text = try? String(contentsOf: app.appending(path: path), encoding: .utf8) { found[path] = text }
        }
        return found
    }

    func rm(_ path: String) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/rm"); p.arguments = ["-rf", path]; _ = try? p.run(within: 60, reading: []) }

    @Test func goesBackAndForth() throws {
        let one = try #require(try versions.take(app))
        #expect(one.changed == 2)
        #expect(try versions.take(app) == nil)
        let first = all()
        try home.file("Documents/app/src/main.swift", text: "two")
        try home.file("Documents/app/src/deep/er/new.swift", text: "new")
        try home.fm.removeItem(at: app.appending(path: ".env"))
        let second = all()
        #expect(try versions.putBack(app, to: one) == 3)
        #expect(all() == first)
        #expect(!home.exists("Documents/app/src/deep"))
        #expect(home.exists("Documents/app/node_modules/x/index.js"))
        // What was there a moment ago was saved first, so putting back can be undone.
        let list = try versions.list(app)
        #expect(list.count == 3)
        try versions.putBack(app, to: list[1])
        #expect(all() == second)
    }

    @Test func survivesDeletingEverything() async throws {
        try await home.project("Documents/app", online: false)
        try versions.take(app)
        let before = all(), head = try await home.git("Documents/app", "rev-parse", "HEAD")
        rm(app.path)
        #expect(!home.exists("Documents/app"))
        let gone = try #require(try versions.take(app))
        #expect(gone.changed == 4)
        let loss = try #require(try versions.list(app).last)
        try versions.putBack(app, to: loss)
        #expect(all().filter { !$0.key.hasPrefix(".git/") } == before.filter { !$0.key.hasPrefix(".git/") })
        #expect(try await home.git("Documents/app", "rev-parse", "HEAD") == head)
        #expect(try await home.git("Documents/app", "fsck", "--no-progress") == "")
    }

    /// While git's own files are there they belong to git. Going back only changes the user's files.
    @Test func leavesGitAlone() async throws {
        try await home.project("Documents/app", online: false)
        let one = try #require(try versions.take(app))
        try await home.commit("Documents/app", "later.txt", "Later")
        let head = try await home.git("Documents/app", "rev-parse", "HEAD")
        try versions.putBack(app, to: one)
        #expect(!home.exists("Documents/app/later.txt"))
        #expect(try await home.git("Documents/app", "rev-parse", "HEAD") == head)
    }

    @Test func noticesALargeLoss() throws {
        for i in 0..<30 { try home.file("Documents/app/src/f\(i).swift", text: "\(i)") }
        try versions.take(app)
        #expect(try versions.rescues().isEmpty)
        rm(app.path + "/src")
        try versions.take(app)
        let rescue = try #require(try versions.rescues().first)
        #expect(rescue.files == 31 && rescue.folder.path == app.path && !rescue.isCopy)
        try versions.putBack(app, to: rescue.before)
        #expect(all().count == 32)
        #expect(try versions.rescues().isEmpty)
        // Deleting it on purpose
        rm(app.path)
        try versions.take(app)
        try versions.dismiss(try #require(try versions.rescues().first))
        #expect(try versions.rescues().isEmpty)
        #expect(try !versions.list(app).isEmpty)
    }

    /// Deleting something large has to free its space one day, and at once if the user says so.
    @Test func letsGoOfWhatWasDeleted() throws {
        func large(_ path: String) throws { truncate(try home.file(path, text: "").path, 400_000_000) }
        try large("Documents/app/film.mov")
        try versions.take(app)
        #expect(!versions.hasGrown)
        rm(app.path)
        try versions.take(app)
        #expect(versions.hasGrown)
        let rescue = try #require(try versions.rescues().first)
        #expect(rescue.bytes == 400_000_008)
        #expect(try versions.letGo(rescue) && versions.rescues().isEmpty && versions.list(app).count == 1)
        let store = home.url.path + "/versions/files"
        #expect(try home.fm.subpathsOfDirectory(atPath: store).filter { $0.contains("/") } == [])
        // What was there once is no reason to delete what came after.
        try home.file("Documents/app/new.txt", text: "new")
        try versions.take(app)
        #expect(try !versions.letGo(rescue))
        // Copies that agents delete don't have to stay for a week.
        let copy = home.url.appending(path: "Documents/app/.claude/worktrees/x")
        for i in 0..<20 { try home.file("Documents/app/.claude/worktrees/x/\(i)", text: "x") }
        try versions.take(copy, project: app)
        rm(copy.path)
        try versions.take(copy, project: app)
        try versions.thinOut(keepDays: 30, now: .now + 86400)
        #expect(try versions.rescues(in: copy).count == 1)
        try versions.shrink(to: 0)
        #expect(try versions.rescues(in: copy).isEmpty)
    }

    /// Something new in the folder doesn't make the loss any smaller.
    @Test func remembersALossForAWeek() throws {
        for i in 0..<30 { try home.file("Documents/app/src/f\(i).swift", text: "\(i)") }
        try versions.take(app, now: start)
        rm(app.path)
        try versions.take(app, now: start + 86400)
        for i in 1..<6 {
            try home.file("Documents/app/notes.txt", text: "\(i)")
            try versions.take(app, now: start + 86400 + Double(i) * 60)
        }
        #expect(try versions.rescues().isEmpty)
        try versions.thinOut(keepDays: 30, now: start + 3 * 86400)
        try versions.shrink(to: 0, now: start + 3 * 86400)
        try versions.putBack(app, to: try #require(try versions.list(app).last), now: start + 3 * 86400)
        #expect(all().count == 32)
    }

    @Test func aSlowDeletionIsOneLoss() throws {
        for i in 0..<30 { try home.file("Documents/app/src/f\(i).swift", text: "\(i)") }
        try versions.take(app, now: start)
        for (step, files) in [0..<4, 4..<9, 9..<22].enumerated() {
            for i in files { rm(app.path + "/src/f\(i).swift") }
            try versions.take(app, now: start + Double(step + 1) * 20)
        }
        rm(app.path)
        try versions.take(app, now: start + 80)
        let rescue = try #require(try versions.rescues().first)
        #expect(rescue.files == 32)
        try versions.putBack(app, to: rescue.before, now: start + 100)
        #expect(all().count == 32)
    }

    /// Another branch can have far fewer files. Git still has the others, so nothing is lost.
    @Test func aBranchSwitchIsNoLoss() async throws {
        try await home.project("Documents/app", online: false)
        try await home.git("Documents/app", "switch", "--quiet", "-c", "big")
        for i in 0..<30 { try home.file("Documents/app/src/f\(i).swift", text: "\(i)") }
        try await home.git("Documents/app", "add", "-A")
        try await home.git("Documents/app", "commit", "--quiet", "-m", "Big")
        try versions.take(app)
        try await home.git("Documents/app", "switch", "--quiet", "main")
        #expect(try #require(try versions.take(app)).changed == 30)
        #expect(try versions.rescues().isEmpty)
    }

    @Test func offersOnlyVersionsThatDiffer() throws {
        try versions.take(app, now: start)
        for (i, text) in ["two", "three", "one"].enumerated() {
            try home.file("Documents/app/src/main.swift", text: text)
            try versions.take(app, now: start + Double(i + 1) * 60)
        }
        try home.file("Documents/app/new.txt", text: "new")
        try versions.take(app, now: start + 600)
        let list = try versions.choices(app)
        #expect(list.map(\.changed) == [1, 2, 2, 2])
        #expect(try versions.list(app).count == 5)
    }

    @Test func deletesEverythingWhenAsked() throws {
        try versions.take(app)
        try versions.protectIndex()
        try versions.deleteAll()
        #expect(try versions.list(app).isEmpty && versions.size == 0)
        #expect(try home.fm.contentsOfDirectory(atPath: home.url.path + "/versions/files").isEmpty)
        #expect(try versions.take(app) != nil)
    }

    @Test func keepsRightsAndLinksAndStaysInsideTheProject() throws {
        let script = try home.file("Documents/app/run.sh", text: "#!/bin/sh")
        try home.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try home.file("outside/secret.txt", text: "keep")
        try home.fm.createSymbolicLink(atPath: app.path + "/link", withDestinationPath: "src/main.swift")
        try home.file("Documents/app/data/a.txt", text: "a")
        let one = try #require(try versions.take(app))
        #expect(try home.fm.contentsOfDirectory(atPath: home.url.path + "/versions/files").count > 1)
        rm(script.path); rm(app.path + "/link"); rm(app.path + "/data")
        // The folder is a link to somewhere else now. The link goes, and nothing is written through it.
        try home.fm.createSymbolicLink(atPath: app.path + "/data", withDestinationPath: home.url.path + "/outside")
        try versions.putBack(app, to: one)
        #expect(try home.fm.contentsOfDirectory(atPath: home.url.path + "/outside") == ["secret.txt"])
        #expect(home.fm.isExecutableFile(atPath: script.path))
        #expect(try home.fm.destinationOfSymbolicLink(atPath: app.path + "/link") == "src/main.swift")
        #expect(home.read("Documents/app/data/a.txt") == "a")
        // The files put back are the user's own again, not locked ones.
        try "changed".write(to: app.appending(path: "src/main.swift"), atomically: false, encoding: .utf8)
        rm(app.path)
        #expect(!home.exists("Documents/app"))
    }

    @Test func aStrayDeleteCannotReachTheStore() throws {
        try versions.take(app)
        try versions.protectIndex()
        rm(home.url.path + "/versions")
        // The locked files are still there, and the index comes back from its locked copy.
        #expect(home.exists("versions/files"))
        #expect(!home.exists("versions/index.db"))
        let again = try Versions(root: home.url.appending(path: "versions"))
        let list = try again.list(app)
        #expect(list.count == 1)
        rm(app.path)
        try again.putBack(app, to: list[0])
        #expect(home.read("Documents/app/src/main.swift") == "one")
    }

    @Test func keepsFewerOldOnes() throws {
        var texts: [Int64: String] = [:]
        // Every 5 minutes for 40 days
        for i in stride(from: 0, to: 40 * 288, by: 1) where i < 12 || i % 24 == 0 || i > 40 * 288 - 40 {
            try home.file("Documents/app/src/main.swift", text: "version \(i)")
            if let v = try versions.take(app, now: start + Double(i) * 300) { texts[v.id] = "version \(i)" }
        }
        let now = start + 40 * 86400
        try versions.thinOut(keepDays: 30, now: now)
        let list = try versions.list(app)
        #expect(list.count > 30 && list.count < 140)
        // The oldest may have been taken a little earlier. It's how the project was at that time.
        let oldest = now.addingTimeInterval(-30 * 86400 - 7200)
        #expect(list.dropFirst().allSatisfy { $0.date >= oldest })
        // The ones that are left are still whole.
        for version in [list[1], list[list.count / 2], list[list.count - 1]] {
            try versions.putBack(app, to: version, now: now)
            #expect(home.read("Documents/app/src/main.swift") == texts[version.id])
            #expect(home.read("Documents/app/.env") == "KEY=1")
        }
        // What nobody can go back to any more is really gone from the disk.
        let blobs = home.fm.enumerator(atPath: home.url.path + "/versions/files")!.compactMap { $0 as? String }.filter { $0.contains("/") }
        #expect(blobs.count < 150)
    }

    @Test func staysUnderItsLimit() throws {
        for i in 0..<20 {
            try Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: ($0 &* 7919 &+ i) >> 5) }).write(to: app.appending(path: "big.bin"))
            try versions.take(app, now: start + Double(i) * 60)
        }
        let size = try versions.shrink(to: 5_000_000)
        #expect(size <= 5_000_000)
        #expect(try versions.list(app).count >= 1)
        try versions.putBack(app, to: try #require(try versions.list(app).last))
    }

    @Test func aClosedFolderIsNotADeletedOne() throws {
        for i in 0..<12 { try home.file("Documents/app/data/f\(i).txt", text: "\(i)") }
        try versions.take(app)
        let data = app.appending(path: "data").path
        defer { chmod(data, 0o755); chmod(app.path, 0o755) }
        // One folder inside can't be read any more. The rest is saved as always.
        chmod(data, 0)
        #expect(try versions.take(app) == nil)
        try home.file("Documents/app/src/main.swift", text: "two")
        #expect(try versions.take(app)?.changed == 1)
        // macOS can take back its permission for the whole folder.
        chmod(app.path, 0)
        #expect(throws: Versions.Problem.self) { try versions.take(app) }
        #expect(try versions.rescues().isEmpty)
        chmod(app.path, 0o755)
        chmod(data, 0o755)
        #expect(try versions.take(app) == nil)
        try home.file("Documents/app/data/f1.txt", text: "changed")
        #expect(try versions.take(app)?.changed == 1)
        // A closed folder that is deleted for good does count.
        rm(data)
        #expect(try versions.take(app)?.changed == 12)
    }

    @Test func seesEveryKindOfChange() throws {
        // More files than macOS lists in one answer, with names of every kind.
        for i in 0..<900 { try home.file("Documents/app/many/a file with a rather long name, number \(i).txt", text: "\(i)") }
        try home.file("Documents/app/Übersicht 日本語 🐈/é.md", text: "x")
        try home.file("Documents/app/empty", text: "")
        try home.fm.createSymbolicLink(atPath: app.path + "/link", withDestinationPath: "src/main.swift")
        #expect(try versions.take(app)?.changed == 905)
        #expect(try versions.take(app) == nil)
        chmod(app.path + "/empty", 0o755)
        #expect(try versions.take(app)?.changed == 1)
        try home.fm.removeItem(atPath: app.path + "/link")
        try home.fm.createSymbolicLink(atPath: app.path + "/link", withDestinationPath: ".env")
        #expect(try versions.take(app)?.changed == 1)
        // The same size, only newer.
        try home.file("Documents/app/src/main.swift", text: "six")
        #expect(try versions.take(app)?.changed == 1)
        try home.fm.moveItem(atPath: app.path + "/Übersicht 日本語 🐈", toPath: app.path + "/new")
        // It's in another folder now, and nothing was deleted.
        #expect(try versions.take(app)?.changed == 1)
        #expect(try versions.take(app) == nil)
        #expect(try versions.rescues().isEmpty)
    }

    /// The only version of a project nobody touched for weeks is how it was until the moment it was deleted.
    @Test func keepsWhatWasDeletedLately() throws {
        for i in 0..<30 { try home.file("Documents/app/src/f\(i).swift", text: "\(i)") }
        try versions.take(app, now: start)
        let now = start + 40 * 86400
        rm(app.path)
        try versions.take(app, now: now)
        try versions.thinOut(keepDays: 30, now: now + 60)
        try versions.shrink(to: 0, now: now + 60)
        try versions.putBack(app, to: try #require(try versions.rescues().first).before, now: now + 120)
        #expect(all().count == 32)
        // After a week it counts like any other.
        rm(app.path)
        try versions.take(app, now: now + 180)
        try versions.thinOut(keepDays: 3, now: now + 6 * 86400)
        #expect(try versions.rescues().count == 1)
        try versions.thinOut(keepDays: 3, now: now + 8 * 86400)
        #expect(try versions.rescues().isEmpty && versions.list(app).count == 1)
    }

    @Test func goingBackCanBeUndoneForAWeek() throws {
        let one = try #require(try versions.take(app, now: start))
        let now = start + 20 * 86400
        try home.file("Documents/app/src/main.swift", text: "never saved by hand")
        try versions.putBack(app, to: one, now: now)
        #expect(home.read("Documents/app/src/main.swift") == "one")
        for i in 1..<9 {
            try home.file("Documents/app/src/main.swift", text: "later \(i)")
            try versions.take(app, now: now + Double(i) * 60)
        }
        // By now, only one version an hour is left.
        try versions.thinOut(keepDays: 30, now: now + 2 * 86400)
        try versions.shrink(to: 0, now: now + 2 * 86400)
        let left = try versions.list(app)
        #expect(left.count == 2)
        try versions.putBack(app, to: try #require(left.last), now: now + 2 * 86400)
        #expect(home.read("Documents/app/src/main.swift") == "never saved by hand")
    }

    /// A folder inside becomes a project of its own. Nothing in it is lost, and going back mustn't touch it.
    @Test func leavesProjectsInsideAlone() async throws {
        for i in 0..<15 { try home.file("Documents/app/lib/f\(i).swift", text: "old") }
        let one = try #require(try versions.take(app))
        try await home.git("Documents/app/lib", "init", "--quiet")
        try versions.take(app)
        #expect(try versions.rescues().isEmpty)
        for i in 0..<15 { try home.file("Documents/app/lib/f\(i).swift", text: "new work") }
        try home.file("Documents/app/src/main.swift", text: "two")
        #expect(try versions.putBack(app, to: one) == 1)
        #expect(home.read("Documents/app/lib/f3.swift") == "new work" && home.read("Documents/app/src/main.swift") == "one")
        // The same for a folder that git has ignored since, such as the results of a build.
        try home.file("Documents/app/out/page.html", text: "first")
        let two = try #require(try versions.take(app))
        try home.file("Documents/app/out/page.html", text: "second")
        try versions.putBack(app, to: two, ignored: ["out"])
        #expect(home.read("Documents/app/out/page.html") == "second")
        // Once the whole project is gone, all of it comes back.
        rm(app.path)
        try versions.take(app)
        try versions.putBack(app, to: one)
        #expect(home.read("Documents/app/lib/f3.swift") == "old")
    }

    /// An agent keeps writing while the user goes back. Whatever it writes has to end up somewhere.
    @Test func losesNothingThatIsWrittenMeanwhile() async throws {
        let count = 1000, folder = app
        func name(_ i: Int) -> String { "src/f\(i).swift" }
        for i in 0..<count { try home.file("Documents/app/" + name(i), text: "old \(i)") }
        let one = try #require(try versions.take(app))
        for i in 0..<count { try home.file("Documents/app/" + name(i), text: "newer \(i)") }
        let writer = Task.detached {
            for i in 0..<200 {
                try? Data("late \(i)".utf8).write(to: folder.appending(path: name(i * 5)))
                if i % 10 == 0 { try? FileManager.default.removeItem(at: folder.appending(path: name(i * 5 + 1))) }
                usleep(1500)
            }
        }
        // It may give up with a word about it, but not after half a second.
        try versions.putBack(app, to: one)
        await writer.value
        try versions.take(app)
        let store = home.url.path + "/versions/files", saved = Set(try home.fm.subpathsOfDirectory(atPath: store).compactMap { try? String(contentsOfFile: store + "/" + $0, encoding: .utf8) })
        for i in 0..<200 { #expect(saved.contains("late \(i)"), "late \(i) is lost") }
        #expect(try !home.fm.subpathsOfDirectory(atPath: app.path).contains { $0.hasSuffix(".new") })
    }

    /// One database that never rests would push the versions of everything else out of the store.
    @Test func keepsLargeBusyFilesLessOften() throws {
        func write(_ name: String, _ byte: UInt8, at seconds: Double, size: Int = 2_000_000) throws {
            let file = app.appending(path: name)
            try Data(repeating: byte, count: size).write(to: file)
            try home.fm.setAttributes([.modificationDate: start + seconds], ofItemAtPath: file.path)
        }
        func first(_ name: String) throws -> UInt8? { try Data(contentsOf: app.appending(path: name)).first }
        try write("data.sqlite", 1, at: 0)
        let one = try #require(try versions.take(app, now: start + 1))
        #expect(versions.postponed == nil)
        // 2 MB are kept again after 40 seconds.
        try write("data.sqlite", 2, at: 10)
        #expect(try versions.take(app, now: start + 11) == nil)
        #expect(versions.postponed.map { abs($0 - 29) < 1 } == true)
        // Everything else doesn't wait for it.
        try home.file("Documents/app/src/main.swift", text: "two")
        #expect(try versions.take(app, now: start + 12)?.changed == 1)
        // The parts of a database wait together, or one of them would be from another moment.
        try write("data.sqlite-wal", 2, at: 13, size: 100)
        #expect(try versions.take(app, now: start + 14) == nil)
        #expect(try versions.take(app, now: start + 45)?.changed == 2)
        #expect(versions.postponed == nil)
        home.delete("Documents/app/data.sqlite-wal")
        try write("data.sqlite", 3, at: 46)
        #expect(try versions.take(app, now: start + 47) == nil)
        // Before anything is put back, all of it is saved, however lately that was done.
        try versions.putBack(app, to: one, now: start + 48)
        #expect(try first("data.sqlite") == 1 && home.read("Documents/app/src/main.swift") == "one")
        try versions.putBack(app, to: try #require(try versions.list(app).dropFirst().first), now: start + 49)
        #expect(try first("data.sqlite") == 3 && !home.exists("Documents/app/data.sqlite-wal"))
        // A file that's gone doesn't wait either: that's what the versions are for.
        try versions.take(app, now: start + 200)
        home.delete("Documents/app/data.sqlite")
        #expect(try versions.take(app, now: start + 201)?.changed == 1)
        // With the clock set back, nothing waits for a time long gone.
        try write("data.sqlite", 4, at: 300)
        try versions.take(app, now: start + 300)
        try write("data.sqlite", 5, at: -9000)
        #expect(try versions.take(app, now: start - 9000)?.changed == 1)
    }

    /// Between two upkeeps, an agent can write more than fits.
    @Test func staysUnderItsLimitWhileItGrows() throws {
        let store = home.url.appending(path: "versions/small"), small = try Versions(root: store, most: 8_000_000, least: 2_000_000)
        var runs = 0
        func tidy(_ i: Int, free: Int64 = .max, always: Bool = false) throws { try small.tidy(free: { runs += 1; return free }(), always: always, now: start + Double(i) * 60) }
        func change(_ i: Int) throws {
            try Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: ($0 &* 7919 &+ i) >> 5) }).write(to: app.appending(path: "big.bin"))
            try small.take(app, now: start + Double(i) * 60)
        }
        try change(0)
        // Going through the whole store costs time, so it's not done without a reason.
        try tidy(0)
        #expect(runs == 0)
        try tidy(0, always: true)
        #expect(runs == 1)
        for i in 1...30 {
            try change(i)
            try tidy(i)
            #expect(small.size <= 9_000_000, "\(i)")
        }
        #expect((2...15).contains(runs))
        #expect(try small.list(app).count >= 4)
        // On a full disk, it takes much less.
        try tidy(31, free: 0, always: true)
        #expect(small.size <= 2_000_000)
        #expect(try !small.list(app).isEmpty)
    }

    /// Half old and half new would be worse than either.
    @Test func changesNothingWhenSomethingIsLocked() throws {
        for i in 0..<6 { try home.file("Documents/app/src/f\(i).swift", text: "old") }
        let one = try #require(try versions.take(app))
        for i in 0..<6 { try home.file("Documents/app/src/f\(i).swift", text: "new") }
        try home.file("Documents/app/src/deep/added.swift", text: "new")
        let before = all()
        func refuses(_ name: String) {
            let problem = #expect(throws: Versions.Problem.self) { try versions.putBack(app, to: one) }
            #expect(problem?.text == "\(name) is locked, so nothing was changed" && all() == before)
        }
        for name in ["src/f3.swift", "src/deep/added.swift"] {
            let path = app.appending(path: name).path
            lchflags(path, UInt32(UF_IMMUTABLE))
            refuses(name)
            lchflags(path, 0)
        }
        let deep = app.appending(path: "src/deep").path
        chmod(deep, 0o555)
        refuses("src/deep/added.swift")
        chmod(deep, 0o755)
        // One that stays as it is may be locked.
        lchflags(app.appending(path: ".env").path, UInt32(UF_IMMUTABLE))
        defer { lchflags(app.appending(path: ".env").path, 0) }
        #expect(try versions.putBack(app, to: one) == 7)
        #expect(home.read("Documents/app/src/f3.swift") == "old" && !home.exists("Documents/app/src/deep"))
    }

    /// Without its history, nobody knows what git ignores. What a tool or the user has put there since stays.
    @Test func takesNothingAwayThatGitMayIgnore() throws {
        try home.file("Documents/app/out/page.html", text: "old")
        let one = try #require(try versions.take(app))
        for name in ["out/film.mp4", "docs/build/render.png", "src/extra.swift"] { try home.file("Documents/app/" + name, text: "mine") }
        try home.file("Documents/app/out/page.html", text: "new")
        try versions.putBack(app, to: one, ignored: nil)
        #expect(home.read("Documents/app/out/film.mp4") == "mine" && home.read("Documents/app/docs/build/render.png") == "mine")
        #expect(!home.exists("Documents/app/src/extra.swift") && home.read("Documents/app/out/page.html") == "old")
    }

    /// A folder with an empty ".git" in it is no project, so somebody has to look after it.
    @Test func onlyARealProjectLooksAfterItself() async throws {
        try home.file("Documents/app/lib/main.swift", text: "one")
        try home.file("Documents/app/lib/.git/nothing", text: "x")
        #expect(try versions.take(app)?.changed == 4)
        let one = try #require(try versions.list(app).first)
        try home.file("Documents/app/lib/main.swift", text: "two")
        try versions.putBack(app, to: one)
        #expect(home.read("Documents/app/lib/main.swift") == "one")
    }

    /// The copies of the index are told apart by their number, and the clock mustn't turn that around.
    @Test func theLastCopyOfTheIndexIsTheNewest() throws {
        try versions.take(app)
        for seconds in [0.0, 100_000, 50, 200, -500_000] {
            try home.file("Documents/app/src/main.swift", text: "\(seconds)")
            try versions.take(app, now: start + seconds)
            try versions.protectIndex(now: start + seconds)
        }
        let wanted = try versions.list(app).count, index = home.url.path + "/versions/index.db"
        for end in ["", "-wal", "-shm"] { try? home.fm.removeItem(atPath: index + end) }
        #expect(try Versions(root: home.url.appending(path: "versions")).list(app).count == wanted)
    }

    @Test func leavesHugeFoldersAlone() throws {
        let few = try Versions(root: home.url.appending(path: "versions/few"), mostFiles: 20)
        for i in 0..<20 { try home.file("Documents/many/\(i % 4)/\(i)", text: "x") }
        let many = home.url.appending(path: "Documents/many")
        #expect(try few.take(many) != nil)
        try home.file("Documents/many/one-more", text: "x")
        #expect(throws: (any Error).self) { try few.take(many) }
        #expect(try few.list(many).count == 1)
    }
}
