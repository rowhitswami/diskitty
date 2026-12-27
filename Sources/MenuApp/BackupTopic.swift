import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AppCore

/// Which work exists only on this Mac, and where the backups go.
struct BackupTopic: View {
    let model: AppModel
    @State private var showsSafe = false

    var body: some View {
        let open = model.unprotected, all = model.projects ?? []
        let safe = all.filter { !$0.needsBackup }
        let unread = model.list?.unread ?? []
        Topic(model: model, page: .backup) {
            Hero(value: model.projects == nil ? "–" : localized("\(safe.count) of \(all.count)"), unit: all.count == 1 ? localized("project safe") : localized("projects safe")) { place } picture: {
                ShareBar(parts: safe.map { .init(id: $0.id, value: 1, shade: 0.95) } + open.map { .init(id: $0.id, value: 1, shade: 0.9, color: Level.watch.color) }, total: Double(max(all.count, 1)), isLive: model.isOpen, height: 20)
            }
            if model.projects == nil {
                Placeholder(symbol: nil, title: localized("Looking for projects…"))
            } else if all.isEmpty && unread.isEmpty {
                Placeholder(symbol: "folder", title: localized("No projects found"), text: localized("\(Product.name) looks for folders that use Git in Documents, Desktop, Developer and similar places."))
            }
            // The latest one is on top of the page already.
            if model.rescues.count > 1 {
                RowGroup(title: localized("Deleted")) {
                    ForEach(model.rescues.dropFirst()) { rescue in
                        Row(title: rescue.folder.lastPathComponent, hint: listed([localized("\(rescue.files) files"), formatAgo(rescue.date)])) { Symbol(name: "trash", level: .act) } trailing: {
                            RowButton(symbol: "arrow.uturn.backward", label: localized("Put \(rescue.folder.lastPathComponent) back")) { model.review(rescue) }
                        }
                    }
                }
            }
            if !open.isEmpty { RowGroup { ForEach(open) { project($0) } } }
            if !unread.isEmpty {
                RowGroup(title: localized("Couldn’t be checked")) {
                    ForEach(unread, id: \.path) { folder in
                        Row(title: folder.lastPathComponent, hint: listed([folderName(folder.deletingLastPathComponent()), localized("Git gave no answer")]), action: { NSWorkspace.shared.activateFileViewerSelecting([folder]) }) { Symbol(name: "questionmark.folder", level: .watch) } trailing: {}
                    }
                }
            }
            if !safe.isEmpty {
                // Short lists don't need folding.
                let isLong = safe.count > 4 && !showsSafe
                RowGroup {
                    ForEach(isLong ? Array(safe.prefix(3)) : safe) { project($0) }
                    if isLong { MoreButton(count: safe.count) { showsSafe = true } }
                }
            }
        }
    }

    private func project(_ p: ProjectState) -> some View {
        let isUncovered = model.list?.uncovered[p.id] != nil
        let state = p.needsBackup ? localized("\(workText(p)) only on this Mac") : p.isOnlyHere ? localized("backed up \(formatAgo(p.lastBackup))") : localized("online")
        return Row(title: p.name, hint: listed([state, isUncovered ? localized("changes aren’t being saved") : nil]), action: { Task { await model.open(p) } }) {
            Symbol(name: p.needsBackup ? "exclamationmark.shield" : "checkmark.shield", level: p.needsBackup || isUncovered ? .watch : .ok)
        } trailing: {
            HStack(spacing: 10) {
                if isUncovered { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Level.watch.color) }
                if p.needsBackup {
                    WorkCounts(project: p)
                } else {
                    Image(systemName: p.isOnlyHere ? "lock" : "icloud").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    /// Where the backups go, and whatever else there is to do with them.
    private var place: some View {
        let place = model.preferences.backupFolder.map { BackupPlace($0, home: FileManager.default.homeDirectoryForCurrentUser) }
        return Menu {
            Button(place == nil ? localized("Choose Where Backups Go…") : localized("Change Where Backups Go…")) { BackupPlacePicker.choose(model.preferences) }
            Button("Show the Recovery Code") { model.go(.code) }
            Button("Open a Backup…") { if let file = BackupPlacePicker.file(model.preferences) { Task { await model.choose(file) } } }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: place == nil ? "questionmark.folder" : place!.isSafe ? "lock" : "exclamationmark.triangle").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
                Text(place?.name ?? localized("No place yet"))
            }
            .foregroundStyle(place?.isSafe == false ? Level.watch.textColor : .ink)
        }
        .menuStyle(.button)
        .buttonStyle(PillStyle())
        .menuIndicator(.hidden)
        .frame(maxWidth: 150, alignment: .trailing)
        .help(place == nil ? localized("iCloud Drive or another disk is best") : place!.isSafe ? localized("Your backups go here, locked") : localized("On this Mac’s own disk, so it’s lost with it"))
        .accessibilityLabel("More about backups")
        .accessibilityValue(place?.name ?? localized("No place yet"))
    }
}

/// What exists only here: changed files, commits and stashes.
struct WorkCounts: View {
    let project: ProjectState

    var body: some View {
        HStack(spacing: 8) {
            Count(symbol: "pencil", count: project.changedFiles)
            Count(symbol: "arrow.up", count: project.commitsOnlyHere)
            Count(symbol: "tray", count: project.stashes)
        }
    }
}

@MainActor
enum BackupPlacePicker {
    static func choose(_ preferences: Preferences) {
        let panel = folderPanel(localized("Use this folder"))
        panel.message = localized("Pick a place that isn’t on this Mac’s own disk, such as iCloud Drive.")
        let cloud = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
        if preferences.backupFolder == nil, FileManager.default.fileExists(atPath: cloud.path) { panel.directoryURL = cloud }
        if let url = Picker.run(panel) { preferences.backupFolder = url }
    }

    static func folder() -> URL? { Picker.run(folderPanel(localized("Put it here"))) }

    static func file(_ preferences: Preferences) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: Product.fileType) ?? .data]
        panel.prompt = localized("Open")
        panel.message = localized("Choose a backup made by \(Product.name).")
        panel.directoryURL = preferences.backupFolder?.appending(path: Product.backupFolder)
        return Picker.run(panel)
    }

    private static func folderPanel(_ button: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = button
        return panel
    }

    /// The sheet floats above everything, so it steps back while the system's file window is open.
    @MainActor private enum Picker {
        static func run(_ panel: NSOpenPanel) -> URL? {
            let sheet = NSApp.keyWindow
            let level = sheet?.level ?? .normal
            sheet?.level = .normal
            NSApp.activate(ignoringOtherApps: true)
            defer {
                sheet?.level = level
                sheet?.makeKeyAndOrderFront(nil)
            }
            return panel.runModal() == .OK ? panel.url : nil
        }
    }
}
