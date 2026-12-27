import AppKit
import SwiftUI
import AppCore

/// One project: whether it's safe, and every point it can go back to.
struct ProjectPage: View {
    let model: AppModel
    @State private var open: Set<String> = []

    var body: some View {
        if let project = model.project {
            PageView(title: project.name, model: model, back: .backup) {
                status(project)
                if let detail = model.detail {
                    ForEach(detail.places) { place($0, isMain: $0.id == project.folder.path) }
                    if !detail.backups.isEmpty { backups(detail) }
                } else {
                    Placeholder(symbol: nil, title: localized("Looking for earlier versions…"))
                }
            } actions: {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }.buttonStyle(SideStyle())
                if project.needsBackup {
                    if model.preferences.backupFolder == nil {
                        Button("Choose where backups go") { BackupPlacePicker.choose(model.preferences) }.buttonStyle(MainStyle())
                    } else {
                        Button("Back up now") { Task { await model.backUp([project], from: .project) } }.buttonStyle(MainStyle())
                    }
                }
            }
            .task(id: project.fingerprint) { await model.refreshDetail() }
        }
    }

    private func status(_ project: ProjectState) -> some View {
        let isSafe = !project.needsBackup
        let title = !isSafe ? localized("Not backed up") : project.isOnlyHere ? localized("Backed up \(formatAgo(project.lastBackup))") : localized("Everything is online")
        let hint = !isSafe ? (project.lastBackup.map { localized("\(workText(project)) since \(formatMoment($0))") } ?? localized("\(workText(project)) only on this Mac")) : project.isOnlyHere ? localized("The backup holds everything as it is now") : localized("Nothing would be lost with this Mac")
        return HStack(spacing: 8) {
            Symbol(name: isSafe ? "checkmark.shield.fill" : "exclamationmark.shield.fill", level: isSafe ? .ok : .watch)
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 4)
            if !isSafe { WorkCounts(project: project) }
        }
        .padding(.horizontal, Theme.reach)
        .help(hint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(listed([title, hint]))
    }

    @ViewBuilder
    private func place(_ place: ProjectDetail.Place, isMain: Bool) -> some View {
        let shown = open.contains(place.id) ? place.versions : Array(place.versions.prefix(isMain ? 4 : 2))
        RowGroup(title: isMain ? localized("Earlier versions") : place.name) {
            let reason = model.list?.uncovered[place.id]
            // What was saved before is still there to go back to.
            if let reason {
                HStack(spacing: 8) {
                    Symbol(name: "exclamationmark.triangle", level: .watch)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Changes aren’t being saved").font(.system(size: 13, weight: .medium))
                        Text(reason).font(.small).foregroundStyle(Level.watch.textColor)
                    }
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.reach).padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            if place.versions.isEmpty {
                if reason == nil { Row(title: localized("Nothing yet"), hint: localized("Every change from now on can be undone")) { Symbol(name: "clock.arrow.circlepath") } trailing: {} }
            } else {
                // The further back, the more is different: that's what the dots grow with.
                let most = Double(max(place.versions.map(\.changed).max() ?? 0, 1))
                VStack(spacing: 0) {
                    ForEach(shown) { version in
                        let date = formatMoment(version.date)
                        Row(title: date.capitalizedFirst, hint: localized("\(version.changed) files changed since"), spoken: localized("Go back to \(date)"), action: { model.review(version, of: place) }) {
                            Stop(size: (Double(version.changed) / most).squareRoot(), isFirst: version.id == shown.first?.id, isLast: version.id == shown.last?.id)
                        } trailing: {
                            Count(symbol: "doc", count: version.changed)
                            Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.ink).frame(width: 22).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                }
                if shown.count < place.versions.count { MoreButton(count: place.versions.count) { _ = open.insert(place.id) } }
            }
        }
        .help(isMain ? "" : place.isGone ? localized("\(place.name), a deleted agent copy") : localized("\(place.name), an agent’s copy"))
    }

    private func backups(_ detail: ProjectDetail) -> some View {
        let all = detail.backups, shown = open.contains("backups") ? all : Array(all.prefix(2))
        return RowGroup(title: localized("Backups")) {
            ForEach(shown) { record in
                let isThere = !detail.away.contains(record.file), missing = record.leftOut.isEmpty ? nil : localized("Not in this backup: \(listed(record.leftOut))")
                Row(title: formatMoment(record.date).capitalizedFirst, value: isThere ? formatBytes(record.bytes) : nil, hint: isThere ? missing : localized("disk not connected"), action: isThere ? { model.review(record) } : nil) { Symbol(name: "lock.doc") } trailing: {
                    if !isThere { Image(systemName: "externaldrive.badge.xmark").font(.system(size: 11)).foregroundStyle(Color.muted).allowsHitTesting(false).accessibilityHidden(true) }
                    if missing != nil { Image(systemName: "exclamationmark.circle").font(.system(size: 11, weight: .medium)).foregroundStyle(Level.watch.textColor).allowsHitTesting(false).accessibilityHidden(true) }
                }
            }
            if shown.count < all.count { MoreButton(count: all.count) { _ = open.insert("backups") } }
        }
    }

    /// A stop on the way back.
    private struct Stop: View {
        /// From 0 to 1.
        let size: Double
        let isFirst: Bool
        let isLast: Bool

        var body: some View {
            let dot = 5 + 5 * size
            ZStack {
                VStack(spacing: dot + 5) {
                    Rectangle().fill(Color.ink.opacity(isFirst ? 0 : 0.22))
                    Rectangle().fill(Color.ink.opacity(isLast ? 0 : 0.22))
                }
                .frame(width: 1.5)
                Circle().fill(Color.ink.opacity(0.85)).frame(width: dot, height: dot)
            }
            .frame(width: 18, height: Theme.row)
            .accessibilityHidden(true)
        }
    }
}

/// The code that opens the user's backups on any Mac.
struct CodePage: View {
    let model: AppModel
    @State private var code: String?
    @State private var isLooking = true
    @State private var isCopied = false

    var body: some View {
        PageView(title: localized("Recovery code"), model: model, back: .backup) {
            Text("It opens your backups on another Mac. Without it, nobody can.")
                .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true).padding(.horizontal, Theme.reach)
            if let code {
                let groups = code.split(separator: "-").map(String.init)
                VStack(spacing: 8) {
                    ForEach([Array(groups.prefix(4)), Array(groups.dropFirst(4))], id: \.self) { Text($0.joined(separator: " - ")) }
                }
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
                .background(Color.ink.opacity(0.06), in: .rect(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, Theme.reach)
                .accessibilityElement()
                .accessibilityLabel("Your recovery code")
                .accessibilityValue(code)
            } else if isLooking {
                Placeholder(symbol: nil, title: localized("Asking the Keychain…"))
            } else {
                Placeholder(symbol: "key.slash", title: localized("The code isn’t available"), text: localized("The Keychain on this Mac didn’t hand it over. Unlock it and try again."))
            }
            if code != nil { Label("Keep it in a password manager or on paper", systemImage: "key").font(.small).foregroundStyle(Color.muted).padding(.horizontal, Theme.reach) }
        } actions: {
            if let code {
                Button(isCopied ? localized("Copied") : localized("Copy")) { copy(code) }.buttonStyle(SideStyle())
                Button("I’ve saved it") { model.didSave(code: code) }.buttonStyle(MainStyle())
            }
        }
        .task {
            code = await model.recoveryCode()
            isLooking = false
        }
    }

    private func copy(_ code: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(code, forType: .string)
        // Asks clipboard history apps not to keep it.
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        isCopied = true
    }
}

/// Opens a backup file, also one from another Mac.
struct UnpackPage: View {
    let model: AppModel
    @State private var code = ""
    @State private var parent = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    @FocusState private var isTyping: Bool

    var body: some View {
        let needsCode = model.file?.needsCode == true, isComplete = BackupKey(code: code) != nil
        PageView(title: localized("Open a backup"), model: model, back: .backup) {
            RowGroup {
                Row(title: model.file?.url.deletingPathExtension().lastPathComponent ?? "") { Symbol(name: "lock.doc") } trailing: {}
            }
            RowGroup(title: localized("Into a new folder in")) {
                Row(title: folderName(parent)) { Symbol(name: "folder") } trailing: {
                    Button("Change…") { if let url = BackupPlacePicker.folder() { parent = url } }.buttonStyle(PillStyle())
                }
            }
            if needsCode {
                RowGroup(title: localized("Recovery code from the Mac that made it")) {
                    TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $code)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .focused($isTyping)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Color.ink.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.ink.opacity(isTyping ? 0.6 : 0.15), lineWidth: isTyping ? 1.5 : 1) }
                        .padding(.horizontal, Theme.reach)
                        .accessibilityLabel("Recovery code")
                    // 28 letters and digits in all.
                    if !isComplete, code.filter({ $0.isLetter || $0.isNumber }).count >= 28 {
                        Label("Something in this code isn’t right. Please compare it again.", systemImage: "exclamationmark.triangle.fill")
                            .font(.small).foregroundStyle(Level.watch.textColor).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .task { isTyping = true }
            }
        } actions: {
            Button("Open backup") { Task { await model.unpack(code: needsCode ? code : nil, into: parent) } }
                .buttonStyle(MainStyle())
                .disabled(needsCode && !isComplete)
                .keyboardShortcut(.defaultAction)
        }
    }
}
