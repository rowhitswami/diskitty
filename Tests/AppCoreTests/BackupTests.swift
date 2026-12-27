import Foundation
import Testing
@testable import AppCore

@Suite struct SealTests {
    let folder = try! FakeHome()

    @Test(arguments: [0, 1, 1 << 20, (1 << 20) + 1, 3 << 20])
    func comesBackTheSame(size: Int) throws {
        let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        let plain = folder.url.appending(path: "plain"), locked = folder.url.appending(path: "locked"), again = folder.url.appending(path: "again")
        try data.write(to: plain)
        let key = BackupKey()
        let went = try SealedFile.seal(plain, to: locked, key: key)
        #expect(try SealedFile.open(locked, to: again, key: key) == went)
        #expect(try Data(contentsOf: again) == data)
        #expect(try SealedFile.open(locked, to: nil, key: BackupKey(code: key.code)!) == went)
    }

    @Test func noticesEveryKindOfDamage() throws {
        let plain = folder.url.appending(path: "plain"), locked = folder.url.appending(path: "locked"), bad = folder.url.appending(path: "bad")
        try Data(repeating: 7, count: (2 << 20) + 500).write(to: plain)
        let key = BackupKey()
        try SealedFile.seal(plain, to: locked, key: key)
        let whole = try Data(contentsOf: locked)
        #expect(!whole.contains(Data(repeating: 7, count: 32)))
        let head = 16 + 32, block = (1 << 20) + 16
        #expect(whole.count == head + 2 * block + 516)
        var broken: [Data] = [Data(), whole.prefix(20), whole.prefix(head), whole.dropLast(), whole.prefix(head + block), whole.prefix(head + 2 * block), whole + [0]]
        // Two blocks swapped, and one repeated
        let first = whole[head..<head + block], second = whole[(head + block)..<(head + 2 * block)], rest = whole[(head + 2 * block)...]
        for blocks in [[second, first], [first, first]] { broken.append(whole.prefix(head) + Data(blocks.joined()) + rest) }
        // Any single changed bit
        for place in [0, 15, 16, 47, 48, head + block - 1, head + block + 5, whole.count - 1] {
            var copy = whole
            copy[place] ^= 1
            broken.append(copy)
        }
        for data in broken {
            try data.write(to: bad)
            #expect(throws: (any Error).self) { try SealedFile.open(bad, to: nil, key: key) }
        }
        #expect(throws: (any Error).self) { try SealedFile.open(locked, to: nil, key: BackupKey()) }
    }

    @Test func theCodeOnPaperIsTheKey() throws {
        for _ in 0..<200 {
            let key = BackupKey()
            #expect(key.code.count == 34 && key.code.split(separator: "-").count == 7)
            #expect(BackupKey(code: key.code) == key)
            #expect(BackupKey(code: key.code.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l")) == key)
        }
        // One wrong letter is caught nearly always. "Nearly" is 1 in 1024, so a few may slip through.
        let key = BackupKey(), letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        var slipped = 0, tried = 0
        for (i, old) in key.code.enumerated() where old != "-" {
            for new in letters where new != old {
                var code = Array(key.code)
                code[i] = new
                tried += 1
                if BackupKey(code: String(code)) != nil { slipped += 1 }
            }
        }
        #expect(tried == 28 * 31 && slipped < 8)
        #expect(BackupKey(code: "") == nil && BackupKey(code: "ABCD-EFGH") == nil && BackupKey(code: key.code + "0") == nil)
    }
}

@Suite struct BackupTests {
    let home: FakeHome
    let backups: Backups
    let key = BackupKey()
    var place: URL { home.url.appending(path: "Disk") }
    var restored: URL { home.url.appending(path: "Restored") }

    init() throws {
        home = try FakeHome()
        backups = Backups(git: AppCoreTests.git, support: home.url.appending(path: "support"))
        try home.fm.createDirectory(at: place, withIntermediateDirectories: true)
        try home.fm.createDirectory(at: restored, withIntermediateDirectories: true)
    }

    func files(_ folder: URL) -> [String: String] {
        var all: [String: String] = [:]
        for case let path as String in home.fm.enumerator(atPath: folder.path)! where !path.hasPrefix(".git/") && path != ".git" && !path.hasPrefix(".claude") {
            if let text = try? String(contentsOf: folder.appending(path: path), encoding: .utf8) { all[path] = text }
        }
        return all
    }

    func last(_ project: ProjectState) async throws -> URL { URL(fileURLWithPath: try #require(try Backups.index(home.url.appending(path: "support")).filter { $0.project == project.id }.max { $0.date < $1.date }).file) }

    @Test(arguments: [true, false])
    func bringsBackEverything(online: Bool) async throws {
        let blog = "Documents/blog"
        try await home.project(blog, online: online)
        try await home.commit(blog, "second.txt", "Second")
        try await home.git(blog, "tag", "v1")
        try await home.git(blog, "switch", "--quiet", "-c", "idea")
        try await home.commit(blog, "idea.txt", "Idea")
        try await home.git(blog, "switch", "--quiet", "main")
        for text in ["older stash", "newer stash"] {
            try home.file(blog + "/main.swift", text: text)
            try await home.git(blog, "stash", "--quiet")
        }
        try await home.git(blog, "worktree", "add", "--quiet", "--detach", ".claude/worktrees/agent-1")
        try await home.commit(blog + "/.claude/worktrees/agent-1", "loose.txt", "On no branch")
        try home.file(blog + "/.claude/worktrees/agent-1/draft.md", text: "draft")
        try home.file(blog + "/main.swift", text: "changed")
        try home.file(blog + "/folder with space/ünïcode.txt", text: "new")
        try home.file(blog + "/.env", text: "KEY=secret")
        try home.file(blog + "/certs/dev.pem", text: "pem")
        try home.file(blog + "/node_modules/x/index.js", text: "x")
        try home.fm.removeItem(at: home.url.appending(path: blog + "/second.txt"))
        try home.fm.createSymbolicLink(atPath: home.url.path + "/" + blog + "/link", withDestinationPath: "main.swift")
        let before = files(home.url.appending(path: blog)).filter { !$0.key.hasPrefix("node_modules") }

        let state = try await home.state(blog)
        #expect(state.needsBackup)
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        let after = await backups.check(try home.state(blog))
        #expect(after.isCovered && !after.needsBackup && after.isOnlyHere)
        // Nothing readable is left lying around, and nothing half-done.
        let file = try await last(state)
        #expect(try !Data(contentsOf: file).contains(Data("KEY=secret".utf8)))
        #expect(try home.fm.contentsOfDirectory(atPath: home.url.path + "/support/Working").isEmpty)
        #expect(try home.fm.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).count == 1)

        // The Mac is gone, and so is the online copy if there was none.
        try home.fm.moveItem(at: home.url.appending(path: blog), to: home.url.appending(path: "gone"))
        let fresh = Backups(git: AppCoreTests.git, support: home.url.appending(path: "other-mac"))
        let folder = try await fresh.restore(file, key: BackupKey(code: key.code)!, into: restored)
        #expect(folder.deletingLastPathComponent().path == restored.path)
        #expect(files(folder) == before)
        let name = "Restored/" + folder.lastPathComponent
        #expect(try await home.git(name, "branch", "--show-current") == "main")
        #expect(try await home.git(name, "show", "idea:idea.txt") == "Idea")
        #expect(try await home.git(name, "show", "v1:second.txt") == "Second")
        #expect(try await home.git(name, "stash", "list", "--format=%gd").split(separator: "\n").count == 2)
        #expect(try await home.git(name, "show", "stash@{0}:main.swift") == "newer stash")
        #expect(try await home.git(name, "show", "stash@{1}:main.swift") == "older stash")
        #expect(try await home.git(name, "status", "--porcelain") == home.git("gone", "status", "--porcelain").replacingOccurrences(of: "\n?? .claude/", with: ""))
        #expect(try home.fm.destinationOfSymbolicLink(atPath: folder.path + "/link") == "main.swift")
        let copy = try #require(try home.fm.contentsOfDirectory(atPath: restored.path).first { $0 != folder.lastPathComponent })
        #expect(home.read("Restored/\(copy)/draft.md") == "draft")
        #expect(home.read("Restored/\(copy)/loose.txt") == "On no branch")
    }

    /// Large projects only save what isn't online. The rest is fetched again.
    @Test func aLargeProjectFetchesTheRest() async throws {
        let app = "Documents/app"
        try await home.project(app)
        let backups = Backups(git: AppCoreTests.git, support: home.url.appending(path: "support"), wholeUpTo: 500)
        var generator = SystemRandomNumberGenerator()
        for i in 0..<3 {
            let noise = (0..<50_000).map { _ in generator.next() as UInt64 }
            try noise.withUnsafeBytes { Data($0) }.write(to: home.url.appending(path: app + "/video\(i).bin"))
        }
        try await home.git(app, "add", "-A")
        try await home.git(app, "commit", "--quiet", "-m", "Large")
        try await home.git(app, "push", "--quiet")
        try await home.commit(app, "small.txt", "Only here")
        try home.file(app + "/main.swift", text: "stashed")
        try await home.git(app, "stash", "--quiet")
        // A branch that's online as well, but only until it's merged.
        try await home.git(app, "switch", "--quiet", "-c", "feature/idea", "HEAD~1")
        try await home.commit(app, "idea.txt", "Idea")
        try await home.git(app, "push", "--quiet", "-u", "origin", "feature/idea")
        try await home.git(app, "switch", "--quiet", "main")
        let state = try await home.state(app)
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        #expect(try #require(await backups.records(of: state.id).first).bytes < 20_000)
        try await home.git(FakeHome.online("Documents/app"), "branch", "--quiet", "-D", "feature/idea")
        let folder = try await backups.restore(try await last(state), key: key, into: restored)
        #expect(files(folder)["small.txt"] == "Only here")
        #expect(home.exists("Restored/\(folder.lastPathComponent)/video2.bin"))
        #expect(try await home.git("Restored/" + folder.lastPathComponent, "show", "stash@{0}:main.swift") == "stashed")
        #expect(try await home.git("Restored/" + folder.lastPathComponent, "show", "feature/idea:idea.txt") == "Idea")
        // Without the online copy it says so. What only the backup has comes back all the same.
        try home.file(app + "/.env", text: "KEY=secret")
        try home.file(app + "/main.swift", text: "changed")
        #expect(await backups.backUp(try home.state(app), to: place, key: key, now: .now + 60) == .done)
        try home.fm.removeItem(at: home.url.appending(path: FakeHome.online))
        home.delete("Restored")
        try home.fm.createDirectory(at: restored, withIntermediateDirectories: true)
        let problem = await #expect(throws: Backups.Problem.self) { try await backups.restore(try await last(state), key: key, into: restored) }
        let half = try #require(try home.fm.contentsOfDirectory(atPath: restored.path).first)
        #expect(problem?.text.contains(half) == true)
        #expect(home.read("Restored/\(half)/.env") == "KEY=secret" && home.read("Restored/\(half)/main.swift") == "changed")
    }

    /// Opens a backup, changes what's in it, and locks it again, the way somebody could before sending it on.
    func tamper(_ file: URL, _ change: (inout Backups.About, URL) throws -> Void) async throws -> URL {
        let work = home.url.appending(path: UUID().uuidString), pack = work.appending(path: "pack"), sent = home.url.appending(path: "sent.\(Product.fileType)")
        try home.fm.createDirectory(at: pack, withIntermediateDirectories: true)
        try SealedFile.open(file, to: work.appending(path: "in.tgz"), key: key)
        #expect(await Shell.run("/usr/bin/tar", ["-xzf", work.path + "/in.tgz", "-C", pack.path]).status == 0)
        var about = try JSONDecoder().decode(Backups.About.self, from: Data(contentsOf: pack.appending(path: "about.json")))
        try change(&about, pack)
        try JSONEncoder().encode(about).write(to: pack.appending(path: "about.json"))
        #expect(await Shell.run("/usr/bin/tar", ["-czf", work.path + "/out.tgz", "-C", pack.path, "."]).status == 0)
        try SealedFile.seal(work.appending(path: "out.tgz"), to: sent, key: key)
        return sent
    }

    /// A backup can come from somebody else. Opening it mustn't run anything, or reach outside the new folder.
    @Test func trustsNothingInABackup() async throws {
        let blog = "Documents/blog", mark = home.url.path + "/it-ran"
        try await home.project(blog)
        try home.fm.createSymbolicLink(atPath: home.url.path + "/" + blog + "/link", withDestinationPath: "../outside")
        try home.fm.createSymbolicLink(atPath: home.url.path + "/" + blog + "/other", withDestinationPath: "../outside")
        try await home.commit(blog, "a.txt", "Second")
        try home.file("Restored/outside/keep.txt", text: "keep")
        let state = try await home.state(blog)
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        let online = home.url.appending(path: FakeHome.online("Documents/blog")).path
        for remotes in [["--upload-pack=touch '\(mark)'; git-upload-pack": "x", "zzz": online], ["origin": "--upload-pack=touch '\(mark)'"], ["origin": "ext::touch \(mark)"]] {
            let sent = try await tamper(try await last(state)) { about, pack in
                about.isComplete = false
                about.remotes = remotes
                about.copies[0].deleted = ["../outside/keep.txt", "other/keep.txt", ".git/HEAD", "a.txt"]
                about.refs.append(.init(name: "refs/heads/evil", commit: "--stdin"))
                for path in ["link/evil.txt", ".git/hooks/post-checkout", ".GIT/config", ".g\u{200C}it/config", "sub/.git/config", "fine.txt"] {
                    let to = pack.appending(path: "copies/0/" + path)
                    try home.fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data("evil".utf8).write(to: to)
                }
            }
            _ = try? await backups.restore(sent, key: key, into: restored)
            #expect(!home.exists("it-ran"), "\(remotes)")
            #expect(try home.fm.contentsOfDirectory(atPath: home.url.path + "/Restored/outside") == ["keep.txt"])
            let folder = try #require(try home.fm.contentsOfDirectory(atPath: restored.path).first { $0 != "outside" })
            #expect(home.read("Restored/\(folder)/fine.txt") == "evil" && home.read("Restored/\(folder)/link/evil.txt") == "evil" && !home.exists("Restored/\(folder)/a.txt"))
            #expect(!home.exists("Restored/\(folder)/.git/hooks/post-checkout") && !home.exists("Restored/\(folder)/sub") && home.read("Restored/\(folder)/.git/config")?.contains("evil") == false)
            home.delete("Restored/" + folder)
        }
    }

    /// Nobody should think a file is safe when it isn't, or that a code they wrote down opens what it doesn't.
    @Test func isHonestAboutWhatItHas() async throws {
        let blog = "Documents/blog"
        try await home.project(blog, online: false)
        let closed = try home.file(blog + "/closed.txt", text: "secret")
        chmod(closed.path, 0)
        defer { chmod(closed.path, 0o644) }
        let state = try await home.state(blog)
        #expect(await backups.newestKey == nil)
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        #expect(try #require(await backups.records(of: state.id).first).leftOut == ["closed.txt"])
        #expect(await backups.newestKey == key.name && BackupKey(code: key.code)?.name == key.name)
        let other = BackupKey()
        #expect(await backups.backUp(state, to: place, key: other, now: .now + 60) == .done)
        #expect(await backups.newestKey == other.name && other.name != key.name)
    }

    @Test func clearsWhatAnInterruptedBackupLeft() async throws {
        try home.file("support/Working/old/pack/copies/0/.env", text: "KEY=secret")
        #expect(home.exists("support/Working/old"))
        // It may be one that's still being made.
        await backups.clearLeftovers()
        #expect(home.exists("support/Working/old"))
        await backups.clearLeftovers(now: .now + 7 * 3600)
        #expect(!home.exists("support/Working/old"))
        // When the run that made it has ended, nobody has to wait.
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        _ = try ended.run(within: 60, reading: [])
        try home.file("support/Working/\(ended.processIdentifier) a/pack/.env", text: "KEY=secret")
        try home.file("support/Working/\(getpid()) b/pack/.env", text: "KEY=secret")
        await backups.clearLeftovers()
        #expect(!home.exists("support/Working/\(ended.processIdentifier) a") && home.exists("support/Working/\(getpid()) b"))
    }

    /// A copy of a locked file is locked too. If it can't be removed, it stays behind for everybody to read.
    @Test func leavesNothingUnlockedBehind() async throws {
        try await home.project("Documents/blog", online: false)
        for name in [".env", "certs/dev.pem", "certs/old/dev.pem", "notes.txt"] { try home.file("Documents/blog/" + name, text: "KEY=secret") }
        let blog = home.url.appending(path: "Documents/blog").path
        lchflags(blog + "/.env", UInt32(UF_IMMUTABLE))
        lchflags(blog + "/certs/old/dev.pem", UInt32(UF_IMMUTABLE))
        lchflags(blog + "/certs/old", UInt32(UF_IMMUTABLE))
        chmod(blog + "/certs", 0o555)
        defer { chmod(blog + "/certs", 0o755) }
        let state = try await home.state("Documents/blog")
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        #expect(try home.fm.contentsOfDirectory(atPath: home.url.path + "/support/Working").isEmpty)
        let folder = try await backups.restore(try await last(state), key: key, into: restored)
        #expect(files(folder).filter { $0.value == "KEY=secret" }.count == 4)
        #expect(try home.fm.contentsOfDirectory(atPath: home.url.path + "/support/Working").isEmpty)
        // The same if the app was stopped in the middle.
        try home.file("support/Working/old/pack/.env", text: "KEY=secret")
        lchflags(home.url.path + "/support/Working/old/pack/.env", UInt32(UF_IMMUTABLE))
        chmod(home.url.path + "/support/Working/old/pack", 0)
        await backups.clearLeftovers(now: .now + 7 * 3600)
        #expect(!home.exists("support/Working/old"))
    }

    /// The parts of a history can be in different places online.
    @Test func fetchesTheRestFromEveryPlace() async throws {
        let app = "Documents/app", second = "Library/Mobile Documents/com~apple~CloudDocs/second.git", backups = Backups(git: AppCoreTests.git, support: home.url.appending(path: "support"), wholeUpTo: 500)
        try await home.project(app)
        // Only one of them has this file, and another remote on this Mac's own disk doesn't count.
        try Data((0..<900_000).map { _ in UInt8.random(in: 0...255) }).write(to: home.url.appending(path: app + "/video.bin"))
        try await home.commit(app, "a.txt", "Second")
        for (name, path) in [("second", second), ("near", "near.git")] {
            try home.fm.createDirectory(at: home.url.appending(path: path), withIntermediateDirectories: true)
            try await home.git(path, "init", "--quiet", "--bare")
            try await home.git(app, "remote", "add", name, home.url.appending(path: path).path)
        }
        try await home.git(app, "push", "--quiet", "second", "main")
        try await home.commit(app, "b.txt", "Only near")
        try await home.git(app, "push", "--quiet", "near", "main")
        let state = try await home.state(app)
        #expect(state.commitsOnlyHere == 1)
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        #expect(try #require(await backups.records(of: state.id).first).bytes < 20_000)
        home.delete("near.git")
        home.delete(app)
        let folder = try await backups.restore(try await last(state), key: key, into: restored)
        #expect(files(folder)["b.txt"] == "Only near" && home.exists("Restored/\(folder.lastPathComponent)/video.bin"))
    }

    @Test func aProjectWithoutCommitsAndAShallowOne() async throws {
        try home.file("Documents/new/notes.txt", text: "first words")
        try await home.git("Documents/new", "init", "--quiet")
        let new = try await home.state("Documents/new")
        #expect(new.needsBackup)
        #expect(await backups.backUp(new, to: place, key: key) == .done)
        #expect(files(try await backups.restore(try await last(new), key: key, into: restored)) == ["notes.txt": "first words"])

        try await home.project("Documents/blog")
        try await home.commit("Documents/blog", "b.txt", "Second")
        try await home.git("Documents/blog", "push", "--quiet")
        try await home.git("Documents", "clone", "--quiet", "--depth", "1", "file://" + home.url.appending(path: FakeHome.online("Documents/blog")).path, "short")
        try await home.commit("Documents/short", "c.txt", "Only here")
        let short = try await home.state("Documents/short")
        #expect(await backups.backUp(short, to: place, key: key) == .done)
        try home.fm.removeItem(at: home.url.appending(path: FakeHome.online))
        let folder = try await backups.restore(try await last(short), key: key, into: restored)
        #expect(files(folder)["c.txt"] == "Only here" && files(folder)["b.txt"] == "Second")
    }

    @Test func knowsWhenABackupNoLongerCounts() async throws {
        try await home.project("Documents/blog", online: false)
        let state = try await home.state("Documents/blog")
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        #expect(await backups.check(state).isCovered)
        // A change
        try home.file("Documents/blog/main.swift", text: "more")
        let changed = await backups.check(try home.state("Documents/blog"))
        #expect(!changed.isCovered && changed.lastBackup != nil)
        // A disk that isn't plugged in still has it. A deleted file doesn't.
        try home.fm.moveItem(at: place, to: home.url.appending(path: "Unplugged"))
        #expect(await backups.check(state).isCovered)
        #expect(await backups.backUp(state, to: place, key: key) != .done)
        try home.fm.moveItem(at: home.url.appending(path: "Unplugged"), to: place)
        try home.fm.removeItem(at: try await last(state))
        #expect(await !backups.check(state).isCovered)
    }

    @Test func remembersAfterARestartAndThinsOut() async throws {
        try await home.project("Documents/blog", online: false)
        let state = try await home.state("Documents/blog")
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        for hour in 0..<9 { #expect(await backups.backUp(state, to: place, key: key, now: start + Double(hour) * 60) == .done) }
        let kept = await backups.records(of: state.id)
        #expect(kept.count == 5)
        #expect(kept.allSatisfy { home.fm.fileExists(atPath: $0.file) })
        #expect(try home.fm.contentsOfDirectory(atPath: place.path + "/\(Product.backupFolder)/blog").count == 5)
        let again = Backups(git: AppCoreTests.git, support: home.url.appending(path: "support"))
        #expect(await again.records(of: state.id) == kept)
        #expect(await again.check(state).isCovered)
    }

    @Test func keepsOneADayForAMonth() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let all = stride(from: 0, to: 24 * 60, by: 3).map { Backups.Record(project: "a", date: now - Double($0) * 3600, fingerprint: "", file: "", bytes: 0, leftOut: []) }
        let gone = Set(Backups.expired(all, now: now))
        let kept = all.filter { !gone.contains($0) }
        #expect(Array(kept.prefix(5)) == Array(all.prefix(5)))
        #expect((33...37).contains(kept.count))
        #expect(kept.allSatisfy { now.timeIntervalSince($0.date) < 31 * 86400 })
        let days = Dictionary(grouping: kept.dropFirst(5)) { Calendar.current.startOfDay(for: $0.date) }
        #expect(days.values.allSatisfy { $0.count == 1 })
        // Even after a year away, the last five stay.
        #expect(all.count - Backups.expired(all, now: now + 365 * 86400).count == 5)
    }

    @Test func theWrongCodeOpensNothing() async throws {
        try await home.project("Documents/blog", online: false)
        let state = try await home.state("Documents/blog")
        #expect(await backups.backUp(state, to: place, key: key) == .done)
        await #expect(throws: (any Error).self) { try await backups.restore(try await last(state), key: BackupKey(), into: restored) }
        #expect(try home.fm.contentsOfDirectory(atPath: restored.path).isEmpty)
    }
}
