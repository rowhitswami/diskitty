import AppKit
import AppCore

/// Brings the window an agent is in to the front, with the right tab or chat in it if the app can do that.
@MainActor
enum AgentWindow {
    static func show(_ session: AgentSession) async {
        guard var path = session.place.app else { return }
        var terminal = session.place.terminal
        if let tmux = session.place.tmux, let pane = terminal {
            terminal = await Tmux(command: tmux).show(pane)
            if let terminal, let app = ProcessTable.current().app(showing: terminal) { path = app }
        }
        let app = URL(fileURLWithPath: path), id = Bundle(url: app)?.bundleIdentifier ?? ""
        let setup = NSWorkspace.OpenConfiguration()
        if Editor.isOne(id) {
            let folder = Editor.window(for: session.place.folder ?? session.folder, bundleID: id, home: FileManager.default.homeDirectoryForCurrentUser)
            _ = try? await NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: setup)
            // The link goes to the window in front, so that has to be the right one by then.
            if session.place.isChat, id == "com.microsoft.VSCode", let chat = URL(string: "vscode://anthropic.claude-code/open?session=\(session.id)"), await isInFront(app) { NSWorkspace.shared.open(chat) }
            return
        }
        if let terminal {
            if let script = scripts[id], await Shell.run("/usr/bin/osascript", ["-e", script, terminal]).text.hasPrefix("found") { return }
            if id == "com.github.wez.wezterm" { await pickWezTermTab(app, terminal) }
        }
        // Without permission, or in any other app, its window at least comes to the front.
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: setup)
    }

    private static func isInFront(_ app: URL) async -> Bool {
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            guard NSWorkspace.shared.frontmostApplication?.bundleURL?.path == app.path else { continue }
            try? await Task.sleep(for: .milliseconds(400))
            return true
        }
        return false
    }

    /// Both can say which terminal each of their tabs has. macOS asks the user once whether this app may ask them.
    private static let scripts = [
        "com.apple.Terminal": """
            on run {device}
                tell application id "com.apple.Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is device then
                                set selected of t to true
                                if miniaturized of w then set miniaturized of w to false
                                set index of w to 1
                                activate
                                return "found"
                            end if
                        end repeat
                    end repeat
                end tell
                return "none"
            end run
            """,
        "com.googlecode.iterm2": """
            on run {device}
                tell application id "com.googlecode.iterm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is device then
                                    select w
                                    select t
                                    select s
                                    activate
                                    return "found"
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                return "none"
            end run
            """,
    ]

    private static func pickWezTermTab(_ app: URL, _ terminal: String) async {
        struct Pane: Decodable { let pane_id: Int, tty_name: String? }
        let tool = app.appending(path: "Contents/MacOS/wezterm").path
        let list = await Shell.run(tool, ["cli", "list", "--format", "json"]).output
        guard let pane = (try? JSONDecoder().decode([Pane].self, from: list))?.first(where: { $0.tty_name == terminal }) else { return }
        _ = await Shell.run(tool, ["cli", "activate-pane", "--pane-id", String(pane.pane_id)])
    }
}
