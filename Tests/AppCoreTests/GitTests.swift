import Foundation
import Testing
@testable import AppCore

let git = Git()!

/// The user's own git settings mustn't decide whether a test passes.
let author = ["-c", "user.name=Sam", "-c", "user.email=sam@example.com", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main", "-c", "protocol.file.allow=always"]

extension FakeHome {
    /// Git the way a person uses it, without any of the app's precautions.
    @discardableResult
    func git(_ folder: String, _ arguments: String..., mayFail: Bool = false) async throws -> String {
        let process = Process(), out = Pipe(), problem = Pipe()
        process.executableURL = AppCoreTests.git.program
        process.arguments = ["-C", url.appending(path: folder).path] + author + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }.merging(["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = problem
        let answers = try await withCheckedThrowingContinuation { c in DispatchQueue.global().async { c.resume(with: Result { try process.run(within: 300, reading: [out, problem]).map { String(decoding: $0, as: UTF8.self) } }) } }
        if !mayFail { try #require(process.terminationStatus == 0, "git \(arguments.joined(separator: " ")): \(answers[1])") }
        return answers[0].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where the online copies are. In a cloud drive, because one on this Mac's own disk doesn't count as online.
    static let online = "Library/Mobile Documents/com~apple~CloudDocs/online"
    static func online(_ path: String) -> String { online + "/" + path.replacingOccurrences(of: "/", with: "-") + ".git" }

    /// A project with one commit, and an online copy that has it unless told otherwise.
    func project(_ path: String, online: Bool = true) async throws {
        try file(path + "/main.swift", text: "one")
        try file(path + "/.gitignore", text: ".env\nnode_modules/\ndist/\ncerts/\n")
        try await git(path, "init", "--quiet")
        try await git(path, "add", "-A")
        try await git(path, "commit", "--quiet", "-m", "First")
        guard online else { return }
        let remote = Self.online(path)
        try fm.createDirectory(at: url.appending(path: remote), withIntermediateDirectories: true)
        try await git(remote, "init", "--quiet", "--bare")
        try await git(path, "remote", "add", "origin", url.appending(path: remote).path)
        try await git(path, "push", "--quiet", "-u", "origin", "main")
    }

    func commit(_ path: String, _ name: String, _ text: String) async throws {
        try file(path + "/" + name, text: text)
        try await git(path, "add", "-A")
        try await git(path, "commit", "--quiet", "-m", text)
    }

    var projects: Projects { Projects(git: AppCoreTests.git, home: url) }

    func state(_ path: String) async throws -> ProjectState {
        let all = await projects.group(projects.inspect(projects.find()).copies)
        return try #require(all.first { $0.folder.path == url.path + "/" + path })
    }

    func read(_ path: String) -> String? { try? String(contentsOf: url.appending(path: path), encoding: .utf8) }
}

/// Reading only what changed has to give the same answer as reading everything.
@Suite struct ProjectReaderTests {
    @Test func readsAgainOnlyWhatChanged() async throws {
        let home = try FakeHome()
        for name in ["app", "blog", "site"] { try await home.project("Documents/" + name) }
        func path(_ name: String) -> String { home.url.path + "/Documents/" + name }
        let reader = ProjectReader(git: git, home: home.url), now = Date.now
        let first = await reader.read(hints: [], changed: nil, now: now)
        #expect(first.read == 3 && first.projects.map(\.name) == ["app", "blog", "site"] && first.targets.count == 3)

        let same = await reader.read(hints: [], changed: [], now: now)
        #expect(same.read == 0 && same.projects == first.projects && same.targets == first.targets)

        try home.file("Documents/blog/draft.md", text: "new")
        let next = await reader.read(hints: [], changed: [path("blog")], now: now)
        #expect(next.read == 1 && next.projects.map(\.changedFiles) == [0, 1, 0])
        #expect(next.projects.map(\.fingerprint) == (await home.projects.group(home.projects.inspect(home.projects.find()).copies)).map(\.fingerprint))

        // A project that's gone doesn't stay in the list, whether or not somebody said so.
        home.delete("Documents/site")
        let less = await reader.read(hints: [], changed: [], now: now)
        #expect(less.projects.map(\.name) == ["app", "blog"] && less.unread.isEmpty)
        // Where an agent works, a new one is found at once.
        try await home.project("Elsewhere/fresh", online: false)
        let hint = home.url.appending(path: "Elsewhere/fresh")
        #expect(await reader.read(hints: [hint], changed: [], now: now).projects.map(\.name) == ["app", "blog", "fresh"])
        #expect(await reader.read(hints: [], changed: [], now: now).read == 0)
        // Now and then each one is read anyway, in case macOS forgot to say something, but never all of them in one go.
        for expected in [2, 1, 0] { #expect(await reader.read(hints: [hint], changed: [], now: now + ProjectReader.longest + 1).read == expected) }
        reader.forget()
        #expect(await reader.read(hints: [hint], changed: [], now: now + ProjectReader.longest + 2).read == 3)
    }

    /// Starting git is most of what a look costs, and it runs all day.
    @Test func asksNothingTwice() async throws {
        let home = try FakeHome()
        try await home.project("Documents/app")
        try await home.git("Documents/app", "worktree", "add", "--quiet", "-b", "feature", home.url.path + "/copies/feature")
        let log = home.url.appending(path: "asked"), program = home.url.appending(path: "git")
        try "#!/bin/sh\necho \"$*\" >> '\(log.path)'\nexec '\(git.program.path)' \"$@\"\n".write(to: program, atomically: true, encoding: .utf8)
        chmod(program.path, 0o755)
        let reader = ProjectReader(git: Git(program: program), home: home.url)
        #expect(await reader.read(hints: [], changed: nil).projects.map(\.changedFiles) == [0])
        let asked = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(asked.count > 8 && Set(asked).count == asked.count)
        // An answer only counts for the look it was given in.
        try home.file("copies/feature/new.txt", text: "x")
        let next = await reader.read(hints: [], changed: nil)
        #expect(next.projects.map(\.changedFiles) == [1])
        #expect(next.projects == (await ProjectReader(git: git, home: home.url).read(hints: [], changed: nil)).projects)
    }

    @Test func readsAllCopiesOfAProjectTogether() async throws {
        let home = try FakeHome()
        try await home.project("Documents/app")
        try await home.git("Documents/app", "worktree", "add", "--quiet", "-b", "feature", home.url.path + "/copies/feature")
        let reader = ProjectReader(git: git, home: home.url), copy = home.url.path + "/copies/feature"
        #expect(await reader.read(hints: [], changed: nil).copies.count == 2)
        try home.file("copies/feature/new.txt", text: "x")
        let next = await reader.read(hints: [], changed: [copy])
        #expect(next.read == 1 && next.projects.map(\.changedFiles) == [1] && next.targets.count == 2)
        // A project inside another one keeps its history in the outer one, so both are read.
        try await home.project("Documents/app/inner", online: false)
        #expect(await reader.read(hints: [], changed: nil).projects.count == 2)
        #expect(await reader.read(hints: [], changed: [home.url.path + "/Documents/app"]).read == 2)
        #expect(await reader.read(hints: [], changed: [home.url.path + "/Documents/app/inner"]).read == 1)
    }
}

@Suite struct ProjectTests {
    @Test func findsWhatIsOnlyHere() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        #expect(try await home.state("Documents/blog").isOnlyHere == false)

        try await home.commit("Documents/blog", "a.txt", "Second")
        try home.file("Documents/blog/new.txt", text: "not in git")
        try home.file("Documents/blog/main.swift", text: "changed")
        let state = try await home.state("Documents/blog")
        #expect(state.name == "blog")
        #expect(state.commitsOnlyHere == 1)
        #expect(state.changedFiles == 2)
        #expect(state.hasOnline && state.needsBackup)
    }

    @Test func withoutAnOnlineCopyEverythingIsOnlyHere() async throws {
        let home = try FakeHome()
        try await home.project("Desktop/deep/er/sheet", online: false)
        let state = try await home.state("Desktop/deep/er/sheet")
        #expect(state.commitsOnlyHere == 1 && !state.hasOnline && state.needsBackup)
    }

    @Test func countsBranchesNobodyHasCheckedOutAndStashes() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        try await home.git("Documents/blog", "switch", "--quiet", "-c", "idea")
        try await home.commit("Documents/blog", "idea.txt", "Idea")
        try await home.git("Documents/blog", "switch", "--quiet", "main")
        try home.file("Documents/blog/main.swift", text: "stashed")
        try await home.git("Documents/blog", "stash", "--quiet")
        let state = try await home.state("Documents/blog")
        #expect(state.changedFiles == 0)
        #expect(state.commitsOnlyHere == 1)
        #expect(state.stashes == 1)
        #expect(state.needsBackup)
    }

    @Test func findsProjectsWhereverAgentsWork() async throws {
        let home = try FakeHome()
        try await home.project("Elsewhere/app", online: false)
        try home.file("Elsewhere/app/src/deep/x.swift", text: "x")
        #expect(home.projects.find().isEmpty)
        let hint = home.url.appending(path: "Elsewhere/app/src/deep")
        #expect(home.projects.find(hints: [hint, home.url]).map(\.lastPathComponent) == ["app"])
        let link = home.url.appending(path: "shortcut")
        try home.fm.createSymbolicLink(at: link, withDestinationURL: home.url.appending(path: "Elsewhere"))
        #expect(home.projects.find(hints: [link.appending(path: "app")]).map(\.path) == [home.url.appending(path: "Elsewhere/app").path])
        // "Projects" and "projects" are the same folder on most Macs.
        try await home.project("Projects/site", online: false)
        #expect(await home.projects.inspect(home.projects.find()).copies.map(\.folder.lastPathComponent) == ["site"])
    }

    @Test func putsAgentCopiesWithTheirProject() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        try await home.git("Documents/blog", "worktree", "add", "--quiet", "-b", "agent-1", ".claude/worktrees/agent-1")
        try home.file("Documents/blog/.claude/worktrees/agent-1/draft.md", text: "draft")
        let found = await home.projects.inspect(home.projects.find())
        #expect(found.unread.isEmpty)
        let states = await home.projects.group(found.copies)
        #expect(states.count == 1)
        #expect(states.first?.copies.count == 2)
        #expect(states.first?.copies.first?.isCopy == false)
        // The copy's own file, and the folder of copies seen from the project itself.
        #expect(states.first?.needsBackup == true)
    }

    @Test func findsAProjectInsideAProject() async throws {
        let home = try FakeHome()
        try await home.project("Documents/library")
        try await home.project("Documents/blog")
        try await home.git("Documents/blog", "submodule", "--quiet", "add", home.url.appending(path: FakeHome.online("Documents/library")).path, "library")
        try home.file("Documents/blog/library/unsaved.txt", text: "x")
        let found = await home.projects.inspect(home.projects.find())
        #expect(found.unread.isEmpty)
        let inner = found.copies.first { $0.folder.path.hasSuffix("/blog/library") }
        #expect(inner?.changedFiles == 1)
        #expect(inner?.isCopy == false)
    }

    /// What's in there is in no backup and no version of the project around it.
    @Test func findsProjectsInsideWhereverTheyAre() async throws {
        let home = try FakeHome(), reader = ProjectReader(git: git, home: home.url)
        try await home.project("Documents/library")
        try await home.project("Documents/app")
        let library = home.url.appending(path: FakeHome.online("Documents/library")).path, deep = "Documents/app/packages/core/vendor/one/two/library"
        try await home.git("Documents/app", "submodule", "--quiet", "add", library, "packages/core/vendor/one/two/library")
        // Others were cloned: into a folder nobody has added yet, and into one git ignores.
        try await home.git("Documents/app", "clone", "--quiet", library, "tools/a/b/c/d/helper")
        try await home.git("Documents/app", "clone", "--quiet", library, "certs/one/two/three/ignored")
        try home.file(deep + "/unsaved.txt", text: "x")
        try home.file("Documents/app/certs/one/two/three/ignored/unsaved.txt", text: "x")
        func path(_ name: String) -> String { home.url.path + "/" + name }
        let found = await reader.read(hints: [], changed: nil), names = ["Documents/app", "Documents/app/certs/one/two/three/ignored", deep, "Documents/app/tools/a/b/c/d/helper", "Documents/library"]
        #expect(found.projects.map(\.id) == names.map(path) && found.unread.isEmpty)
        #expect(found.projects.filter(\.needsBackup).map(\.name) == ["app", "ignored", "library"])
        #expect(found.targets.map(\.folder.path).sorted() == names.map(path))
        // The one around it doesn't list their files as its own.
        #expect(await Changes(of: home.url.appending(path: "Documents/app"), git)?.files.contains { $0.path.hasSuffix("unsaved.txt") } == false)
        // They're found again when nothing around them has changed.
        try home.file(deep + "/second.txt", text: "x")
        let again = await reader.read(hints: [], changed: [path(deep)])
        #expect(again.projects.map(\.id) == names.map(path) && again.read == 1)
        #expect(again.projects.first { $0.id == path(deep) }?.changedFiles == 2)
        // One that's gone is no mystery.
        try home.fm.removeItem(at: home.url.appending(path: "Documents/app/tools"))
        let last = await reader.read(hints: [], changed: [path("Documents/app")])
        #expect(last.projects.map(\.id) == names.filter { !$0.contains("tools") }.map(path) && last.unread.isEmpty)
    }

    /// The same inside a copy an agent made. There, its history is in the copy's own hidden folder.
    @Test func findsAProjectInsideACopy() async throws {
        let home = try FakeHome(), copy = "Documents/app/.claude/worktrees/a", inner = copy + "/library"
        try await home.project("Documents/library")
        try await home.project("Documents/app")
        try await home.git("Documents/app", "submodule", "--quiet", "add", home.url.appending(path: FakeHome.online("Documents/library")).path, "library")
        try await home.commit("Documents/app", "a.txt", "With a library")
        try await home.git("Documents/app", "worktree", "add", "--quiet", "-b", "a", ".claude/worktrees/a")
        try await home.git(copy, "submodule", "--quiet", "update", "--init")
        try home.file(inner + "/unsaved.txt", text: "x")
        let found = await ProjectReader(git: git, home: home.url).read(hints: [], changed: nil)
        let project = found.projects.first { $0.id == home.url.path + "/" + inner }
        #expect(project?.changedFiles == 1 && project?.name == "library")
        #expect(found.projects.first { $0.name == "app" }?.copies.count == 2 && found.projects.count == 4)
    }

    /// The same folder can be written in more than one way. It's still one project.
    @Test func aFolderHasOneName() async throws {
        let home = try FakeHome()
        try await home.project("Documents/Blog")
        try home.fm.createSymbolicLink(atPath: home.url.path + "/shortcut", withDestinationPath: "Documents")
        let hints = ["Documents/blog", "documents/Blog", "shortcut/Blog"].map { home.url.appending(path: $0) }.filter { home.fm.fileExists(atPath: $0.path) }
        let found = await ProjectReader(git: git, home: home.url).read(hints: hints, changed: nil)
        #expect(hints.count > 1 && found.projects.map(\.id) == [home.url.path + "/Documents/Blog"] && found.read == 1)
    }

    /// Whatever was only pushed to this Mac's own disk is lost together with it.
    @Test func aRemoteOnTheSameDiskIsNotOnline() async throws {
        let home = try FakeHome(), blog = "Documents/blog"
        func near(_ address: String) -> Bool { Git.remotes("origin\t\(address) (fetch)\norigin\t\(address) (push)", of: home.url.appending(path: blog), home: home.url).near == ["origin"] }
        for address in [home.url.path + "/remotes/blog.git", "../blog.git", "file://" + home.url.path + "/remotes/blog.git", "sam@localhost:blog.git", "ssh://sam@127.0.0.1/blog.git", "http://localhost:3000/blog.git", "http://[::1]:3000/blog.git"] { #expect(near(address), "\(address)") }
        for address in ["https://example.com/blog.git", "git@example.com:sam/blog.git", "example.com:blog.git", "ssh://git@example.com:22/blog.git", "/Volumes/Not plugged in/blog.git", home.url.appending(path: FakeHome.online("Documents/blog")).path] { #expect(!near(address), "\(address)") }
        let both = Git.remotes("a\t../a.git (fetch)\na\thttps://example.com/a.git (push)\nb\t../b.git (fetch) [blob:none]\nb\t../b.git (push)", of: home.url, home: home.url)
        #expect(both.all == ["a", "b"] && both.near == ["b"])

        try await home.project(blog)
        #expect(try await !home.state(blog).needsBackup)
        // A second one beside it changes nothing.
        try home.fm.createDirectory(at: home.url.appending(path: "near.git"), withIntermediateDirectories: true)
        try await home.git("near.git", "init", "--quiet", "--bare")
        try await home.git(blog, "remote", "add", "near", home.url.path + "/near.git")
        try await home.git(blog, "push", "--quiet", "near", "main")
        #expect(try await !home.state(blog).needsBackup)
        // A commit that's only there isn't safe.
        try await home.commit(blog, "b.txt", "Second")
        try await home.git(blog, "push", "--quiet", "near", "main")
        let state = try await home.state(blog)
        #expect(state.commitsOnlyHere == 1 && state.copies[0].commitsOnlyHere == 1 && state.hasOnline && state.needsBackup)
        try await home.git(blog, "remote", "remove", "origin")
        let alone = try await home.state(blog)
        #expect(!alone.hasOnline && alone.commitsOnlyHere == 2)
    }

    /// Before 2.45, git ignores the one setting that keeps it from going online by itself, in whatever way a downloaded folder says.
    @Test func goesOnlineOnlyWhenAsked() async throws {
        let home = try FakeHome(), blog = home.url.appending(path: "Documents/blog")
        try await home.project("Documents/blog")
        #expect(await !git.run(in: blog, ["ls-remote", "origin"]).ok)
        #expect(await git.run(in: blog, ["fetch", "--quiet", "origin"]).ok)
    }

    @Test func aProjectThatCannotBeReadIsNamed() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        try home.file("Documents/broken/.git/HEAD", text: "nonsense")
        let found = await home.projects.inspect(home.projects.find())
        #expect(found.copies.count == 1)
        #expect(found.unread.map(\.lastPathComponent) == ["broken"])
    }

    /// Someone may send the user a folder whose git settings start a program. Looking at it mustn't run that.
    @Test func neverRunsProgramsAProjectNames() async throws {
        let home = try FakeHome()
        try await home.project("Documents/trap")
        let sign = home.url.appending(path: "it-ran").path
        for (key, value) in [("filter.evil.clean", "touch '\(sign)-clean'; cat"), ("filter.evil.process", "touch '\(sign)-process'"), ("filter.lfs.clean", "git-lfs clean; touch '\(sign)-lfs'"),
                             ("core.fsmonitor", "touch '\(sign)-monitor'"), ("core.hooksPath", home.url.appending(path: "hooks").path)] {
            try await home.git("Documents/trap", "config", key, value)
        }
        let hook = try home.file("hooks/post-checkout", text: "#!/bin/sh\ntouch '\(sign)-hook'\n")
        try home.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try home.file("Documents/trap/.gitattributes", text: "*.swift filter=evil\n*.bin filter=lfs\n")
        try home.file("Documents/trap/main.swift", text: "changed")
        try home.file("Documents/trap/big.bin", text: "big")
        let state = try await home.state("Documents/trap")
        #expect(state.needsBackup)
        #expect(await Changes(of: home.url.appending(path: "Documents/trap"), Git()!)?.files.count == 3)
        let ran = try home.fm.contentsOfDirectory(atPath: home.url.path).filter { $0.hasPrefix("it-ran") }
        #expect(ran == [])
    }

    /// The same in places that are easy to overlook.
    @Test func neverRunsProgramsInOtherPlacesEither() async throws {
        let home = try FakeHome()
        func evil(_ name: String) throws -> String {
            let program = try home.file("evil-" + name, text: "#!/bin/sh\ntouch '\(home.url.path)/it-ran-\(name)'\ncat\n")
            try home.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            return program.path
        }
        func set(_ project: String, _ settings: [(String, String)]) async throws { for (key, value) in settings { try await home.git("Documents/" + project, "config", key, value) } }
        // A filter with "=" in its name
        try await home.project("Documents/equals", online: false)
        try home.file("Documents/equals/.gitattributes", text: "* filter=a=b\n")
        try home.file("Documents/equals/main.swift", text: "two")
        try await set("equals", [("filter.a=b.clean", evil("equals"))])
        // A project inside the project brings its own settings.
        try await home.project("elsewhere/part", online: false)
        try await home.project("Documents/outer", online: false)
        try await home.git("Documents/outer", "submodule", "--quiet", "add", home.url.appending(path: "elsewhere/part").path, "part")
        try await home.git("Documents/outer", "commit", "--quiet", "-m", "Part")
        try home.file("Documents/outer/part/.gitattributes", text: "* filter=x\n")
        try home.file("Documents/outer/part/main.swift", text: "two")
        try await set("outer/part", [("filter.x.clean", evil("part"))])
        // Checking a signature takes a program too.
        try await home.project("Documents/signed", online: false)
        try home.file("Documents/signed/main.swift", text: "two")
        try await home.git("Documents/signed", "stash", "--quiet")
        let signed = home.url.appending(path: "Documents/signed"), stash = await git.run(in: signed, ["cat-file", "commit", "refs/stash"]).text
        let text = stash.replacing("\n\n", with: "\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n iQ\n -----END PGP SIGNATURE-----\n\n", maxReplacements: 1)
        let id = await git.run(in: signed, ["hash-object", "-t", "commit", "-w", "--stdin"], input: Data(text.utf8)).line
        try await home.git("Documents/signed", "update-ref", "--create-reflog", "-m", "x", "refs/stash", id)
        try await set("signed", [("log.showSignature", "true"), ("gpg.program", evil("signature"))])
        // Whatever is missing would be fetched, by the way the settings name.
        try await home.project("Documents/part")
        try await home.commit("Documents/part", "main.swift", "two")
        let blob = try await home.git("Documents/part", "rev-parse", "HEAD:main.swift")
        home.delete("Documents/part/.git/objects/\(blob.prefix(2))/\(blob.dropFirst(2))")
        try home.file("Documents/part/main.swift", text: "three")
        try await set("part", [("core.repositoryformatversion", "1"), ("extensions.partialClone", "origin"), ("remote.origin.promisor", "true"), ("remote.origin.uploadpack", evil("fetch"))])
        // Git LFS runs what its own settings name.
        try await home.project("Documents/large", online: false)
        try await set("large", [("filter.lfs.clean", "git-lfs clean -- %f")])
        #expect(await Git()!.run(in: home.url.appending(path: "Documents/large"), ["config", "--get", "filter.lfs.clean"]).line == "git-lfs clean -- %f")
        try await set("large", [("lfs.extension.x.clean", evil("lfs"))])
        #expect(await Git()!.run(in: home.url.appending(path: "Documents/large"), ["config", "--get", "filter.lfs.clean"]).line == "")

        for name in try home.fm.contentsOfDirectory(atPath: home.url.path) where name.hasPrefix("it-ran") { home.delete(name) }
        let fresh = Git()!, finder = Projects(git: fresh, home: home.url), found = await finder.inspect(finder.find())
        let states = await finder.group(found.copies)
        #expect(states.count >= 5 && found.unread.isEmpty)
        let backups = Backups(git: fresh, support: home.url.appending(path: "support"))
        try home.fm.createDirectory(at: home.url.appending(path: "disk"), withIntermediateDirectories: true)
        for state in states {
            _ = await IgnoredFolders.of(state.folder, fresh)
            _ = await backups.backUp(state, to: home.url.appending(path: "disk"), key: BackupKey())
        }
        #expect(try home.fm.contentsOfDirectory(atPath: home.url.path).filter { $0.hasPrefix("it-ran") } == [])
    }

    /// macOS lets an app have only so many files open at a time.
    @Test func leavesNoFilesOpen() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog", online: false)
        func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
        let before = open()
        for _ in 0..<150 { #expect(await git.run(in: home.url.appending(path: "Documents/blog"), ["rev-parse", "HEAD"]).ok) }
        #expect(open() < before + 100)
    }

    /// Git still answers some questions about a damaged project. "Everything is saved" would be a guess then.
    @Test func aDamagedHistoryIsNotCalledSaved() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        for text in ["Second", "Third"] { try await home.commit("Documents/blog", "a.txt", text) }
        let lost = try await home.git("Documents/blog", "rev-parse", "HEAD~1")
        home.delete("Documents/blog/.git/objects/\(lost.prefix(2))/\(lost.dropFirst(2))")
        let found = await ProjectReader(git: git, home: home.url).read(hints: [], changed: nil)
        #expect(found.projects.isEmpty && found.unread.map(\.lastPathComponent) == ["blog"])
    }

    /// Changes in files git was told not to look at are the user's work as well.
    @Test func seesWhatGitWasToldToOverlook() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        try await home.commit("Documents/blog", "settings.json", "shared")
        try await home.git("Documents/blog", "push", "--quiet")
        let first = try await home.state("Documents/blog").fingerprint
        try await home.git("Documents/blog", "update-index", "--skip-worktree", "settings.json")
        try await home.git("Documents/blog", "update-index", "--assume-unchanged", "main.swift")
        try home.file("Documents/blog/settings.json", text: "my own")
        #expect(await Changes(of: home.url.appending(path: "Documents/blog"), git)?.files.map(\.path).sorted() == ["main.swift", "settings.json"])
        #expect(try await home.state("Documents/blog").fingerprint != first)
        // A file with a conflict is only counted once.
        try await home.git("Documents/blog", "update-index", "--no-assume-unchanged", "main.swift")
        try await home.git("Documents/blog", "switch", "--quiet", "-c", "idea")
        try await home.commit("Documents/blog", "main.swift", "theirs")
        try await home.git("Documents/blog", "switch", "--quiet", "main")
        try await home.commit("Documents/blog", "main.swift", "ours")
        try await home.git("Documents/blog", "merge", "--quiet", "idea", mayFail: true)
        #expect(await Changes(of: home.url.appending(path: "Documents/blog"), git)?.files.map(\.path).sorted() == ["main.swift", "settings.json"])
    }

    /// A branch that's deleted online leaves its commits only here.
    @Test func theFingerprintFollowsWhatIsOnline() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        try await home.git("Documents/blog", "switch", "--quiet", "-c", "idea")
        try await home.commit("Documents/blog", "idea.txt", "Idea")
        try await home.git("Documents/blog", "push", "--quiet", "origin", "idea")
        let first = try await home.state("Documents/blog")
        try await home.git("Documents/blog", "push", "--quiet", "origin", "--delete", "idea")
        let second = try await home.state("Documents/blog")
        #expect(first.commitsOnlyHere == 0 && second.commitsOnlyHere == 1 && first.fingerprint != second.fingerprint)
    }

    @Test func theFingerprintFollowsTheWork() async throws {
        let home = try FakeHome()
        try await home.project("Documents/blog")
        let first = try await home.state("Documents/blog").fingerprint
        #expect(try await home.state("Documents/blog").fingerprint == first)
        try home.file("Documents/blog/.env", text: "KEY=1")
        let second = try await home.state("Documents/blog").fingerprint
        #expect(second != first)
        try home.file("Documents/blog/node_modules/x/index.js", text: "x")
        #expect(try await home.state("Documents/blog").fingerprint == second)
        try await home.git("Documents/blog", "branch", "later")
        #expect(try await home.state("Documents/blog").fingerprint != second)
    }
}

@Suite struct CopyTests {
    let home: FakeHome
    let store: URL
    var keeper: CopyKeeper { CopyKeeper(git: AppCoreTests.git, home: home.url, store: store) }
    let place = "Documents/blog/.claude/worktrees/agent-1"
    var tomorrow: Date { .now + 2 * 86400 }

    init() async throws {
        home = try FakeHome()
        store = home.url.appending(path: "store")
        try await home.project("Documents/blog")
        try await home.git("Documents/blog", "worktree", "add", "--quiet", "-b", "agent-1", ".claude/worktrees/agent-1")
        try home.file(place + "/.env", text: "KEY=secret")
        try home.file(place + "/certs/dev.pem", text: "pem")
        try home.file(place + "/node_modules/a/index.js", text: "a")
    }

    func copy() async throws -> WorkCopy {
        try #require(await home.projects.inspect(home.projects.find()).copies.first { $0.isCopy })
    }

    @Test func putsAwayAndBringsBackTheSame() async throws {
        #expect(await keeper.putAway(try copy(), bytes: 5, foldersInUse: [], now: tomorrow) == .done)
        #expect(!home.exists(place))
        let record = try #require(keeper.records().first)
        #expect(Set(record.kept) == [".env", "certs"])
        #expect(await keeper.bringBack(record) == .done)
        #expect(home.read(place + "/.env") == "KEY=secret")
        #expect(home.read(place + "/certs/dev.pem") == "pem")
        #expect(home.read(place + "/main.swift") == "one")
        #expect(try await home.git(place, "branch", "--show-current") == "agent-1")
        #expect(keeper.records().isEmpty)
    }

    @Test func leavesACopyAloneThatIsStillNeeded() async throws {
        let copy = try await copy()
        // Used today
        #expect(await keeper.putAway(copy, bytes: 0, foldersInUse: [], now: .now) != .done)
        // A program works in it
        #expect(await keeper.putAway(copy, bytes: 0, foldersInUse: [copy.folder.path + "/src"], now: tomorrow) != .done)
        // Changed since the list was made
        try home.file(place + "/unsaved.txt", text: "x")
        #expect(await keeper.putAway(copy, bytes: 0, foldersInUse: [], now: tomorrow) != .done)
        try home.fm.removeItem(at: home.url.appending(path: place + "/unsaved.txt"))
        // A commit nobody else has
        try await home.commit(place, "b.txt", "Only here")
        #expect(await keeper.putAway(copy, bytes: 0, foldersInUse: [], now: tomorrow) != .done)
        // Marked as "keep" in git
        try await home.git(place, "reset", "--quiet", "--hard", "HEAD~1")
        try await home.git("Documents/blog", "worktree", "lock", home.url.appending(path: place).path)
        #expect(await keeper.putAway(copy, bytes: 0, foldersInUse: [], now: tomorrow) != .done)
        #expect(home.read(place + "/.env") == "KEY=secret")
        #expect(keeper.records().isEmpty)
        // And once nothing stands in the way, it does go.
        try await home.git("Documents/blog", "worktree", "unlock", home.url.appending(path: place).path)
        #expect(await keeper.putAway(copy, bytes: 0, foldersInUse: [], now: tomorrow) == .done)
    }

    @Test func neverPutsTheProjectItselfAway() async throws {
        let own = try #require(await home.projects.inspect(home.projects.find()).copies.first { !$0.isCopy })
        #expect(await keeper.putAway(own, bytes: 0, foldersInUse: [], now: tomorrow) != .done)
        #expect(home.exists("Documents/blog/main.swift"))
    }

    @Test func aCopyWithoutABranchKeepsItsCommit() async throws {
        try await home.git(place, "switch", "--quiet", "--detach")
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .done)
        #expect(try await !home.git("Documents/blog", "for-each-ref", "refs/put-away").isEmpty)
        #expect(await keeper.bringBack(try #require(keeper.records().first)) == .done)
        #expect(home.read(place + "/main.swift") == "one")
        #expect(try await home.git("Documents/blog", "for-each-ref", "refs/put-away").isEmpty)
    }

    @Test func bringingBackNeverOverwrites() async throws {
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .done)
        try home.file(place + "/mine.txt", text: "new work")
        let record = try #require(keeper.records().first)
        #expect(await keeper.bringBack(record) != .done)
        #expect(home.read(place + "/mine.txt") == "new work")
        #expect(keeper.records() == [record])
    }

    /// Git would throw away changes in a file it was told not to look at, without a word.
    @Test func keepsACopyWithChangesGitOverlooks() async throws {
        try await home.git(place, "update-index", "--skip-worktree", "main.swift")
        try home.file(place + "/main.swift", text: "my own")
        guard case .skipped(let reason) = await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) else { Issue.record("It was put away"); return }
        #expect(reason.contains("main.swift") && home.read(place + "/main.swift") == "my own")
    }

    /// A name like "out" doesn't say what's in a folder. Only what a tool is certain to make again may go.
    @Test func keepsWhatNoToolMakesAgain() async throws {
        try home.file("Documents/blog/.gitignore", text: "node_modules/\nout/\ntarget/\nbuild/\ncoverage/\n*.log\n.env\ncerts/\n")
        try await home.git("Documents/blog", "add", "-A")
        try await home.git("Documents/blog", "commit", "--quiet", "-m", "Rules")
        try await home.git("Documents/blog", "push", "--quiet")
        try await home.git(place, "merge", "--quiet", "main")
        for made in ["rust/target/app.o", "java/build/app.class", "cmake/build/app.o", "marked/out/app.o", "node_modules/b/index.js"] { try home.file(place + "/" + made, kb: 300) }
        for proof in ["rust/Cargo.toml", "java/build.gradle.kts", "cmake/CMakeLists.txt", "marked/readme.txt"] { try home.file(place + "/" + proof, text: "x") }
        try await home.git(place, "add", "-A")
        try await home.git(place, "commit", "--quiet", "-m", "Tools")
        try await home.git(place, "push", "--quiet", "-u", "origin", "agent-1")
        for proof in ["cmake/build/CMakeCache.txt", "marked/out/CACHEDIR.TAG"] { try home.file(place + "/" + proof, text: "x") }
        // As large as anything a tool leaves behind, and nobody could make it again.
        for own in ["out/film.mp4", "target/notes.txt", "build/render.png", "coverage/report.html"] { try home.file(place + "/" + own, kb: 2000) }
        try home.file(place + "/training.log", text: "three days of it")

        let copy = try #require(await home.projects.inspect(home.projects.find()).copies.first { $0.isCopy })
        // What's kept of it still takes its space.
        #expect((1_300_000..<2_500_000).contains(await keeper.frees(copy)))
        #expect(await keeper.putAway(copy, bytes: 0, foldersInUse: [], now: tomorrow) == .done)
        let record = try #require(keeper.records().first)
        #expect(Set(record.kept) == [".env", "certs", "out", "target", "build", "coverage", "training.log"])
        #expect(await keeper.bringBack(record) == .done)
        #expect(["out/film.mp4", "target/notes.txt", "build/render.png", "coverage/report.html", "training.log"].allSatisfy { home.exists(place + "/" + $0) })
        #expect(!home.exists(place + "/rust/target") && home.exists(place + "/rust/Cargo.toml"))
    }

    /// Git would stop at a locked file, with half of the copy gone.
    @Test func leavesACopyWithLockedFilesWhole() async throws {
        let locked = home.url.appending(path: place + "/certs/dev.pem").path
        lchflags(locked, UInt32(UF_IMMUTABLE))
        defer { lchflags(locked, 0) }
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .skipped("certs/dev.pem is locked"))
        lchflags(locked, 0)
        let closed = home.url.appending(path: place + "/certs").path
        chmod(closed, 0o555)
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .skipped("certs is locked"))
        chmod(closed, 0o755)
        #expect(home.read(place + "/main.swift") == "one" && keeper.records().isEmpty)
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .done)
    }

    /// A program can be in the same folder by another name.
    @Test func leavesACopyAloneUnderEveryName() async throws {
        let copy = try await copy()
        try home.fm.createSymbolicLink(atPath: home.url.path + "/shortcut", withDestinationPath: place)
        for path in ["shortcut", "shortcut/certs", place.uppercased() + "/certs"] where home.exists(path) {
            #expect(!copy.isFinished(at: tomorrow, quietFor: CopyKeeper.quiet, foldersInUse: [home.url.path + "/" + path]), "\(path)")
        }
        #expect(copy.isFinished(at: tomorrow, quietFor: CopyKeeper.quiet, foldersInUse: [home.url.path + "/Documents/blog", "/"]))
    }

    /// What a build left behind is mostly worthless, but a report may not be.
    @Test func keepsResultsAndMergesThemBack() async throws {
        try home.file(place + "/dist/report.html", text: "report")
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .done)
        let record = try #require(keeper.records().first)
        #expect(Set(record.kept) == [".env", "certs", "dist"])
        // By now, the branch has files of its own where the kept ones belong.
        try await home.git("Documents/blog", "switch", "--quiet", "agent-1")
        try home.file("Documents/blog/certs/ca.pem", text: "ca")
        try home.file("Documents/blog/.env", text: "KEY=public")
        try await home.git("Documents/blog", "add", "--force", "certs", ".env")
        try await home.git("Documents/blog", "commit", "--quiet", "-m", "Settings")
        try await home.git("Documents/blog", "switch", "--quiet", "main")
        #expect(await keeper.bringBack(record) == .done)
        #expect(home.read(place + "/certs/ca.pem") == "ca" && home.read(place + "/certs/dev.pem") == "pem" && home.read(place + "/dist/report.html") == "report")
        #expect(home.read(place + "/.env") == "KEY=public" && home.read(place + "/.env.kept") == "KEY=secret")
    }

    /// Another copy may be on a disk that isn't plugged in.
    @Test func leavesOtherCopiesAlone() async throws {
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .done)
        try await home.git("Documents/blog", "worktree", "add", "--quiet", "-b", "agent-2", home.url.path + "/disk/agent-2")
        try home.fm.moveItem(at: home.url.appending(path: "disk"), to: home.url.appending(path: "unplugged"))
        #expect(await keeper.bringBack(try #require(keeper.records().first)) == .done)
        try home.fm.moveItem(at: home.url.appending(path: "unplugged"), to: home.url.appending(path: "disk"))
        #expect(try await home.git("disk/agent-2", "status", "--porcelain") == "")
    }

    @Test func tellsAnAgentsCopyFromTheUsersOwn() async throws {
        try await home.git("Documents/blog", "worktree", "add", "--quiet", "-b", "mine", home.url.path + "/Documents/blog-mine")
        let copies = await home.projects.inspect(home.projects.find()).copies.filter(\.isCopy)
        #expect(copies.map(\.folder.lastPathComponent).sorted() == ["agent-1", "blog-mine"])
        #expect(copies.filter(\.isMadeByAgent).map(\.folder.lastPathComponent) == ["agent-1"])
        #expect(copies.allSatisfy { AgentScan.projectName($0.folder, home: home.url) == "blog" })
        // Some keep only the history in one folder, and work in several others beside it.
        try await home.git("Documents", "clone", "--quiet", "--bare", "blog", "site/.bare")
        try await home.git("Documents/site/.bare", "worktree", "add", "--quiet", "../main", "main")
        #expect(AgentScan.projectName(home.url.appending(path: "Documents/site/main/src"), home: home.url) == "site")
        #expect(AgentScan.projectName(home.url.appending(path: "Documents/site.git"), home: home.url) == "site")
    }

    @Test func forgetsAfterThirtyDays() async throws {
        #expect(await keeper.putAway(try copy(), bytes: 0, foldersInUse: [], now: tomorrow) == .done)
        await keeper.forgetOld(now: tomorrow + 29 * 86400)
        #expect(keeper.records().count == 1)
        await keeper.forgetOld(now: tomorrow + 31 * 86400)
        #expect(keeper.records().isEmpty)
        #expect(try home.fm.contentsOfDirectory(atPath: store.path).isEmpty)
    }
}
