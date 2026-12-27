import Foundation
import AppCore

/// Everything known about the projects on this Mac.
struct ProjectList: Sendable, Equatable {
    var projects: [ProjectState] = []
    /// Projects git gave no answer about. They're mentioned, because silence would look like "safe".
    var unread: [URL] = []
    /// Deleted a short while ago, with everything still saved.
    var rescues: [Rescue] = []
    var putAway: [CopyKeeper.Record] = []
    /// Names the key that opens the newest backup.
    var backupKey: String?
    /// Folders no versions can be kept of, and why.
    var uncovered: [String: String] = [:]
    var hasTimeMachine = false
}

/// Where a project can go back to.
struct ProjectDetail: Sendable, Equatable {
    struct Place: Sendable, Equatable, Identifiable {
        let folder: URL
        let name: String
        let versions: [Version]
        /// The folder isn't there any more, but what was saved of it is.
        var isGone = false
        var id: String { folder.path }
    }

    /// The project's own folder first, then the copies agents made of it.
    var places: [Place] = []
    var backups: [Backups.Record] = []
    /// Backup files that can't be reached now, usually because their disk isn't connected.
    var away: Set<String> = []
}

/// What a job needs to know from the user's settings.
struct JobSettings: Sendable {
    var chatAgeDays = 7
    var backupFolder: URL?
}
