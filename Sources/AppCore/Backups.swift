import Foundation

/// Saves what exists only on this Mac to a place the user chose, as one locked file per project.
public actor Backups {
    public struct Record: Codable, Hashable, Identifiable, Sendable {
        public var id: String { file }
        public let project: String
        public let date: Date
        public let fingerprint: String
        public let file: String
        public let bytes: Int64
        /// What was too large to include, or couldn't be read.
        public let leftOut: [String]
        /// Names the key that opens it, without giving it away.
        public var key: String?

        public init(project: String, date: Date, fingerprint: String, file: String, bytes: Int64, leftOut: [String], key: String? = nil) {
            self.project = project
            self.date = date
            self.fingerprint = fingerprint
            self.file = file
            self.bytes = bytes
            self.leftOut = leftOut
            self.key = key
        }
    }

    struct About: Codable {
        struct Copy: Codable { var folder: String, branch: String?, head: String?, deleted: [String] }
        struct Ref: Codable { var name: String, commit: String }
        var format = 1
        var name: String
        var folder: String
        var date: Date
        /// Everything git knows is in the backup. If not, only what isn't online is.
        var isComplete: Bool
        var remotes: [String: String]
        var refs: [Ref]
        var copies: [Copy]
        /// Newest first.
        var stashes: [String]
        /// Where the history stops, if the project was downloaded without all of it.
        var shallow: String?
        var leftOut: [String]
    }

    public struct Problem: Error { public let text: String }

    private let git: Git
    private let support: URL
    /// Projects larger than this, in KB, only save what isn't online.
    private let wholeUpTo: Int
    private var index: [Record]
    private var indexFile: URL { support.appending(path: "Backups.json") }

    public init(git: Git, support: URL, wholeUpTo: Int = 200_000) {
        self.git = git
        self.wholeUpTo = wholeUpTo
        self.support = support
        index = (try? Self.index(support)) ?? []
    }

    static func index(_ support: URL) throws -> [Record] { try JSONDecoder().decode([Record].self, from: Data(contentsOf: support.appending(path: "Backups.json"))) }

    /// Newest first. The order they were made in counts, because a date can be wrong.
    public func records(of project: String) -> [Record] { index.filter { $0.project == project }.reversed() }

    /// The key the newest backup was locked with.
    public var newestKey: String? { index.last?.key }

    /// Where files lie unlocked while a backup is made or opened. The name says which run of the app that is.
    private func workplace() -> URL { support.appending(path: "Working/\(getpid()) \(UUID().uuidString)") }

    /// Removes what was left there when the Mac or the app stopped in the middle.
    public func clearLeftovers(now: Date = .now) {
        let place = support.appending(path: "Working")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? [] {
            let folder = place.appending(path: name), made = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.creationDate] as? Date
            let hasEnded = name.split(separator: " ").first.flatMap { pid_t($0) }.map { kill($0, 0) != 0 && errno == ESRCH } ?? false
            // Another program may have that number by now, so after some hours the age decides.
            if hasEnded || made.map({ now.timeIntervalSince($0) > 6 * 3600 }) ?? true { Locks.discard(folder) }
        }
    }

    /// Adds what the last backup says about a project.
    public func check(_ project: ProjectState) -> ProjectState {
        guard let last = records(of: project.id).first else { return project }
        let file = URL(fileURLWithPath: last.file)
        // A disk that isn't plugged in can't be looked at, but the backup on it is still there.
        let isThere = FileManager.default.fileExists(atPath: file.path) || !FileManager.default.fileExists(atPath: file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path)
        return project.backedUp(last.date, isCovered: isThere && last.fingerprint == project.fingerprint)
    }

    // MARK: Making one

    /// `sure` is a date that can be relied on. It decides which old backups can go.
    public func backUp(_ project: ProjectState, to place: URL, key: BackupKey, now: Date = .now, sure: Date? = nil) async -> Outcome {
        guard FileManager.default.fileExists(atPath: place.path) else { return .failed(localized("The backup folder isn’t there. Is the disk plugged in?")) }
        guard FileManager.default.fileExists(atPath: project.folder.path) else { return .skipped(localized("The project is gone")) }
        let work = workplace()
        defer { Locks.discard(work) }
        do {
            try FileManager.default.createDirectory(at: work.appending(path: "pack"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let leftOut = try await pack(project, into: work.appending(path: "pack"), now)
            let archive = work.appending(path: "pack.tar.gz")
            guard await Shell.run("/usr/bin/tar", ["--no-mac-metadata", "-czf", archive.path, "-C", work.appending(path: "pack").path, "."], limit: 1800).status == 0 else { throw Problem(text: localized("It couldn’t be packed")) }

            let folder = place.appending(path: Product.backupFolder).appending(path: Self.fileName(project.name))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = now.formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))
            // Two within a second, or after the clock was set back.
            let names = [stamp] + (2..<100).map { "\(stamp) \($0)" }, places = names.map { folder.appending(path: "\(Self.fileName(project.name)) \($0).\(Product.fileType)") }
            guard let file = places.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) else { throw Problem(text: localized("It couldn’t be packed")) }
            let unfinished = folder.appending(path: ".\(UUID().uuidString).unfinished")
            defer { try? FileManager.default.removeItem(at: unfinished) }
            let went = try SealedFile.seal(archive, to: unfinished, key: key)
            // A backup only counts once it has been read back.
            guard try SealedFile.open(unfinished, to: nil, key: key) == went else { throw Problem(text: localized("It couldn’t be read back")) }
            try FileManager.default.moveItem(at: unfinished, to: file)

            let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
            index.append(Record(project: project.id, date: now, fingerprint: project.fingerprint, file: file.path, bytes: bytes, leftOut: leftOut, key: key.name))
            try save()
            thinOut(project.id, sure ?? now)
            return .done
        } catch let problem as Problem {
            return .failed(problem.text)
        } catch {
            return .failed((error as NSError).code == NSFileWriteOutOfSpaceError ? localized("The backup disk is full") : localized("It couldn’t be saved: \(error.localizedDescription)"))
        }
    }

    private func pack(_ project: ProjectState, into pack: URL, _ now: Date) async throws -> [String] {
        let folder = project.folder
        let counts = await git.run(in: folder, ["count-objects", "-v"]).text.split(separator: "\n").reduce(into: [String: Int]()) { all, line in
            let words = line.split(separator: ":")
            if words.count == 2 { all[String(words[0])] = Int(words[1].trimmingCharacters(in: .whitespaces)) }
        }
        // Some projects were fetched without the contents of old files. Git gets those when they're needed, and a backup of all of it would need all.
        let isPartial = await git.run(in: folder, ["config", "--get-regexp", #"^remote\..*\.promisor$"#]).ok
        let isComplete = !isPartial && ((counts["size"] ?? 0) + (counts["size-pack"] ?? 0) <= wholeUpTo || !project.hasOnline)
        let list = await git.run(in: folder, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/tags", "refs/remotes"])
        let stashList = await git.run(in: folder, ["stash", "list", "--format=%H"])
        guard list.ok, stashList.ok else { throw Problem(text: localized("Git couldn’t list its branches")) }
        let refs = list.text.split(separator: "\n").compactMap { line -> About.Ref? in
            let words = line.split(separator: " ", maxSplits: 1).map(String.init)
            return words.count == 2 ? About.Ref(name: words[1], commit: words[0]) : nil
        }
        let stashes = stashList.text.split(separator: "\n").map(String.init)

        // Every commit is named one by one, so stashes and copies without a branch can't be missed.
        var wanted = refs.map(\.commit) + stashes + project.copies.compactMap(\.head)
        if !isComplete {
            // The user's own branches are deleted online as soon as they're merged. So only what others can be relied on to keep is left out.
            let main: Set = ["main", "master", "develop", "trunk"], own = Set(refs.filter { $0.name.hasPrefix("refs/heads/") }.map { $0.name.dropFirst(11) })
            let near = project.copies.first?.near ?? []
            let online = refs.filter { ref in ref.name.hasPrefix("refs/remotes/") && !near.contains { ref.name.hasPrefix("refs/remotes/\($0)/") } }
            let kept = online.filter { let name = $0.name.split(separator: "/", maxSplits: 3).last ?? ""; return !own.contains(name) || main.contains(String(name)) }
            wanted += ["--not"] + (kept.isEmpty ? online : kept).map(\.commit)
        }
        let packed = pack.appending(path: "history.pack")
        FileManager.default.createFile(atPath: packed.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let made = await git.run(in: folder, ["pack-objects", "--revs", "--stdout", "--quiet", "--delta-base-offset"] + (isPartial ? ["--exclude-promisor-objects"] : []), timeout: 1800, input: Data((wanted.joined(separator: "\n") + "\n").utf8), output: packed)
        guard made.ok else { throw Problem(text: localized("Git couldn’t pack its history")) }

        var remotes: [String: String] = [:]
        for name in await git.run(in: folder, ["remote"]).text.split(separator: "\n").map(String.init) { remotes[name] = await git.run(in: folder, ["config", "--get", "remote.\(name).url"]).line }
        let common = await git.run(in: folder, ["rev-parse", "--path-format=absolute", "--git-common-dir"]).line

        var copies: [About.Copy] = [], leftOut: [String] = []
        for (i, copy) in project.copies.enumerated() {
            guard let changes = await Changes(of: copy.folder, git) else { throw Problem(text: localized("Git couldn’t list its files")) }
            for file in changes.files {
                let from = copy.folder.appending(path: file.path)
                do { try CopyKeeper.clone(from, to: pack.appending(path: "copies/\(i)").appending(path: file.path)) } catch {
                    // If it was deleted since the list was made, the next backup will notice. If it's still there, nobody should think it's safe.
                    if FileManager.default.fileExists(atPath: from.path) { leftOut.append(file.path) }
                }
            }
            leftOut += changes.leftOut
            copies.append(About.Copy(folder: copy.folder.path, branch: copy.branch, head: copy.head, deleted: changes.deleted))
        }
        // Large files kept outside the history by Git LFS.
        let large = URL(fileURLWithPath: common).appending(path: "lfs/objects")
        if !common.isEmpty, FileManager.default.fileExists(atPath: large.path) {
            if let size = TrueSize.of(large, within: 20), size < 500_000_000 { try CopyKeeper.clone(large, to: pack.appending(path: "lfs")) } else { leftOut.append(localized("Git LFS files")) }
        }
        let shallow = common.isEmpty ? nil : try? String(contentsOf: URL(fileURLWithPath: common).appending(path: "shallow"), encoding: .utf8)
        let about = About(name: project.name, folder: folder.path, date: now, isComplete: isComplete, remotes: remotes, refs: refs, copies: copies, stashes: stashes, shallow: shallow, leftOut: leftOut)
        try JSONEncoder().encode(about).write(to: pack.appending(path: "about.json"))
        return leftOut
    }

    /// Keeps the last five, then the last one of each day for a month. `records` are the newest first.
    static func expired(_ records: [Record], now: Date) -> [Record] {
        var days: Set<DateComponents> = []
        return records.enumerated().filter { i, record in
            let isLastOfDay = days.insert(Calendar.current.dateComponents([.year, .month, .day], from: record.date)).inserted
            return i >= 5 && !(isLastOfDay && now.timeIntervalSince(record.date) < 31 * 86400)
        }.map(\.element)
    }

    /// Only ever removes files it wrote itself.
    private func thinOut(_ project: String, _ now: Date) {
        for record in Self.expired(records(of: project), now: now) {
            let file = URL(fileURLWithPath: record.file)
            guard file.pathExtension == Product.fileType else { continue }
            try? FileManager.default.removeItem(at: file)
            if !FileManager.default.fileExists(atPath: file.path) { index.removeAll { $0 == record } }
        }
        try? save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(index).write(to: indexFile, options: .atomic)
    }

    static func fileName(_ name: String) -> String {
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
        return clean.isEmpty || clean.hasPrefix(".") ? "Project" + clean : clean
    }

    // MARK: Getting one back

    /// Unpacks a backup into a new folder inside `parent`, never over anything that's there. Returns the new folder.
    public func restore(_ file: URL, key: BackupKey, into parent: URL) async throws -> URL {
        do { return try await unpack(file, key, parent) }
        catch SealedFile.Problem.notABackup { throw Problem(text: localized("This isn’t a backup made by \(Product.name)")) }
        catch SealedFile.Problem.wrongKeyOrDamaged { throw Problem(text: localized("The code doesn’t fit this backup, or the file is damaged")) }
        catch let problem as Problem { throw problem }
        catch { throw Problem(text: error.localizedDescription) }
    }

    /// Whether this key opens the file, without unpacking it.
    public nonisolated func fits(_ file: URL, _ key: BackupKey) -> Bool { SealedFile.starts(file, key) }

    private func unpack(_ file: URL, _ key: BackupKey, _ parent: URL) async throws -> URL {
        let work = workplace()
        defer { Locks.discard(work) }
        let pack = work.appending(path: "pack")
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try SealedFile.open(file, to: work.appending(path: "pack.tar.gz"), key: key)
        guard await Shell.run("/usr/bin/tar", ["-xzf", work.appending(path: "pack.tar.gz").path, "-C", pack.path], limit: 1800).status == 0 else { throw Problem(text: localized("It couldn’t be unpacked")) }
        let about = try JSONDecoder().decode(About.self, from: Data(contentsOf: pack.appending(path: "about.json")))

        let day = about.date.formatted(.dateTime.day().month(.abbreviated))
        var target = parent.appending(path: "\(Self.fileName(about.name)) (backup \(day))")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = parent.appending(path: "\(Self.fileName(about.name)) (backup \(day) \(n))")
            n += 1
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)

        // It may come from somebody else, so nothing in it may be mistaken for an instruction to git.
        let remotes = about.remotes.filter { !$0.key.hasPrefix("-") && !$0.value.hasPrefix("-") }
        func isCommit(_ text: String) -> Bool { text.count >= 40 && text.allSatisfy(\.isHexDigit) }
        // Whatever goes wrong from here on, the files that are in the backup still come back.
        var isWhole = true, isFetched = true
        // Named, because newer versions of git may start a new project in another way than the one in the backup.
        let isLong = (about.refs.map(\.commit) + about.stashes + about.copies.compactMap(\.head)).contains { $0.count == 64 }
        guard await git.run(in: target, ["init", "--quiet", "--object-format=" + (isLong ? "sha256" : "sha1")]).ok else { throw Problem(text: localized("Git couldn’t make the folder")) }
        for (name, url) in remotes.sorted(by: { $0.key < $1.key }) { _ = await git.run(in: target, ["remote", "add", name, url]) }
        // The rest of the history is online, and not all of it has to be in the same place. The user's own sign-in is used to fetch it.
        if !about.isComplete {
            for name in remotes.keys.sorted(by: { ($0 == "origin" ? 0 : 1, $0) < ($1 == "origin" ? 0 : 1, $1) }) where await !git.run(in: target, ["fetch", "--quiet", name], timeout: 1800).ok { isFetched = false }
        }
        let store = target.appending(path: ".git")
        if let shallow = about.shallow { try shallow.write(to: store.appending(path: "shallow"), atomically: true, encoding: .utf8) }
        let packed = pack.appending(path: "history.pack")
        // A pack of nothing is 32 bytes long.
        if (try? FileManager.default.attributesOfItem(atPath: packed.path)[.size] as? NSNumber)?.intValue ?? 0 > 32 {
            if await !git.run(in: target, ["index-pack", "--stdin", "--fix-thin"], timeout: 1800, input: packed).ok { isWhole = false }
        }
        let large = pack.appending(path: "lfs")
        if FileManager.default.fileExists(atPath: large.path), !CopyKeeper.isLink(large) { try CopyKeeper.clone(large, to: store.appending(path: "lfs/objects")) }
        for ref in about.refs where ref.name.hasPrefix("refs/") && isCommit(ref.commit) { _ = await git.run(in: target, ["update-ref", ref.name, ref.commit]) }
        // Oldest first, so they end up in the order they were in.
        for stash in about.stashes.reversed() where isCommit(stash) { _ = await git.run(in: target, ["stash", "store", "-m", "From a backup", stash]) }

        for (i, copy) in about.copies.enumerated() where copy.head.map(isCommit) ?? true && copy.branch?.hasPrefix("-") != true {
            var place = target
            if i == 0 {
                if let branch = copy.branch { _ = await git.run(in: target, ["symbolic-ref", "HEAD", "refs/heads/" + branch]) }
                if let head = copy.head {
                    if copy.branch == nil { _ = await git.run(in: target, ["update-ref", "--no-deref", "HEAD", head]) }
                    // The folder was made a moment ago, so there's nothing in it to lose.
                    if await !git.run(in: target, ["reset", "--hard", "--quiet"], timeout: 600).ok { isWhole = false }
                }
            } else {
                let files = pack.appending(path: "copies/\(i)")
                guard FileManager.default.fileExists(atPath: files.path) || !copy.deleted.isEmpty, let head = copy.head else { continue }
                place = target.deletingLastPathComponent().appending(path: "\(target.lastPathComponent), \(Self.fileName(copy.branch ?? "copy \(i)"))")
                guard !FileManager.default.fileExists(atPath: place.path) else { continue }
                let added = await git.run(in: target, ["worktree", "add", "--quiet", place.path] + (copy.branch.map { [$0] } ?? ["--detach", head]), timeout: 600)
                guard added.ok else { continue }
            }
            try Self.lay(pack.appending(path: "copies/\(i)"), over: place)
            for path in copy.deleted { if let gone = Self.place(for: path, in: place, clearing: false) { try? FileManager.default.removeItem(at: gone) } }
        }
        let wanted = about.refs.filter { $0.name.hasPrefix("refs/heads/") }.map(\.commit) + about.stashes + about.copies.compactMap(\.head)
        if !wanted.isEmpty {
            let whole = await git.run(in: target, ["rev-list", "--objects", "--quiet", "--stdin"], timeout: 1800, input: Data(wanted.filter(isCommit).joined(separator: "\n").utf8))
            if !whole.ok { isWhole = false }
        }
        if isWhole { return target }
        throw Problem(text: isFetched ? localized("Part of its history is missing. What could be read is in \(target.lastPathComponent)") : localized("Its online copy couldn’t be reached. What’s in the backup itself is in \(target.lastPathComponent)"))
    }

    /// Where a file of a backup belongs inside the new folder. Nil if it has no business there: nothing may lead out of the folder, or into git's own files.
    private static func place(for path: String, in folder: URL, clearing: Bool) -> URL? {
        // Some disks take ".git" with an invisible letter in it for ".git".
        func isGit(_ part: Substring) -> Bool { String(String.UnicodeScalarView(part.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint })).lowercased() == ".git" }
        let parts = path.split(separator: "/")
        guard !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." || isGit($0) }) else { return nil }
        var step = folder
        for part in parts.dropLast() {
            step.append(path: String(part))
            guard CopyKeeper.isLink(step) else { continue }
            // The last commit has a link here, and the user had made it a real folder.
            guard clearing, (try? FileManager.default.removeItem(at: step)) != nil else { return nil }
        }
        return folder.appending(path: path)
    }

    /// Puts the changed files on top of the checked-out ones.
    private static func lay(_ files: URL, over folder: URL) throws {
        guard !CopyKeeper.isLink(files), let walker = FileManager.default.enumerator(atPath: files.path) else { return }
        for case let path as String in walker {
            let from = files.appending(path: path)
            var info = stat()
            guard lstat(from.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR, let to = place(for: path, in: folder, clearing: true) else { continue }
            try? FileManager.default.removeItem(at: to)
            try CopyKeeper.clone(from, to: to)
        }
    }
}
