import Foundation

/// Keeps what is known about every project, and only asks git again about the ones that changed.
/// Asking takes a dozen runs of git for each, which adds up when it happens all day.
public final class ProjectReader {
    public struct Result: Sendable {
        public var projects: [ProjectState] = []
        public var copies: [WorkCopy] = []
        /// Projects git gave no answer about.
        public var unread: [URL] = []
        public var targets: [VersionKeeper.Target] = []
        /// How many were really read this time.
        public var read = 0
    }

    private struct Known { let project: ProjectState, targets: [VersionKeeper.Target], read: Date }

    private let git: Git
    private let home: URL
    private var known: [String: Known] = [:]
    private var folders: (found: [URL], at: Date)?
    /// Even without a sign of change, a project is read again after this long. Only a few at a time, so it never adds up to a burst.
    static let longest: TimeInterval = 6 * 3600
    static let inOneGo = 2

    public init(git: Git, home: URL) {
        self.git = git
        self.home = home
    }

    /// `changed` are the folders something happened in since the last time. Nil reads everything.
    public func read(hints: [URL], changed: Set<String>?, now: Date = .now) async -> Result {
        // Both of these make git go through all files of a project, and two parts of this want to know.
        let git = git.asking(once: [Changes.question, Changes.ignored]), finder = Projects(git: git, home: home)
        // Agents tell where new projects are, so the whole home folder doesn't have to be searched each time.
        if let last = folders, changed != nil, last.at.isWithin(3600, of: now) {
            folders = (Self.unique(last.found + finder.find(hints: hints, everywhere: false)), last.at)
        } else {
            folders = (finder.find(hints: hints), now)
        }
        var same = changed.map { changed in known.filter { isSame($0.value, changed) } } ?? [:]
        for old in same.filter({ !$0.value.read.isWithin(Self.longest, of: now) }).sorted(by: { ($0.value.read, $0.key) < ($1.value.read, $1.key) }).prefix(Self.inOneGo) { same[old.key] = nil }
        // Projects inside others, such as submodules, can be anywhere in them, also where nobody looks for projects. What was found once is asked again.
        let again = known.filter { same[$0.key] == nil && FileManager.default.fileExists(atPath: $0.key) }.map(\.value.project.folder)
        var seen = Set(same.values.flatMap { $0.project.copies.map(\.folder.path) } + same.keys)
        var next = same, unread: [URL] = [], open = Self.unique((folders?.found ?? []) + again).filter { !seen.contains($0.path) }
        // Each round looks at what's inside the projects from the one before.
        for _ in 0..<5 where !open.isEmpty {
            let found = await finder.inspect(open), projects = await finder.group(found.copies)
            // Some gave an answer about their files, but not about their history.
            unread += found.unread + Set(found.copies.map(\.project)).subtracting(projects.map(\.folder)).filter { FileManager.default.fileExists(atPath: $0.path) }
            for project in projects {
                var targets: [VersionKeeper.Target] = []
                for copy in project.copies { targets.append(.init(folder: copy.folder, project: copy.project, ignored: await IgnoredFolders.of(copy.folder, git) ?? [])) }
                next[project.id] = Known(project: project, targets: targets, read: now)
            }
            seen.formUnion(open.map(\.path) + found.copies.map(\.folder.path))
            open = Self.unique(projects.flatMap(\.inside)).filter { !seen.contains($0.path) }
        }
        known = next
        let all = next.values.sorted { $0.project.id < $1.project.id }
        return Result(projects: all.map(\.project), copies: all.flatMap(\.project.copies), unread: Self.unique(unread), targets: all.flatMap(\.targets), read: next.count - same.count)
    }

    /// The same folder can be written in more than one way, so the real place counts.
    private static func unique(_ folders: [URL]) -> [URL] { Dictionary(folders.map(\.real).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }).values.sorted { $0.path < $1.path } }

    private func isSame(_ known: Known, _ changed: Set<String>) -> Bool {
        known.project.copies.allSatisfy { copy in
            let path = copy.folder.path
            // A project inside another keeps some of its history in the outer one.
            return !changed.contains { path == $0 || path.hasPrefix($0 + "/") } && FileManager.default.fileExists(atPath: path)
        } && !changed.contains(known.project.id)
    }

    /// Reads everything the next time.
    public func forget() { known = [:] }
}
