import Foundation

/// Where to find an agent on the screen.
public struct AgentPlace: Hashable, Sendable {
    /// The app its window is in.
    public var app: String?
    /// The folder it was started in. By now it may work in another one.
    public var folder: URL?
    /// The terminal it runs in, such as "/dev/ttys003".
    public var terminal: String?
    /// How to reach the tmux that terminal is inside of, if it is.
    public var tmux: [String]?
    /// It's a chat in an editor, not a program in a terminal.
    public var isChat: Bool

    public init(app: String? = nil, folder: URL? = nil, terminal: String? = nil, tmux: [String]? = nil, isChat: Bool = false) {
        self.app = app
        self.folder = folder
        self.terminal = terminal
        self.tmux = tmux
        self.isChat = isChat
    }

    init(_ main: Proc, in table: ProcessTable, isChat: Bool) {
        self.init(app: table.app(showing: main.pid), folder: main.folder.map { URL(fileURLWithPath: $0) }, terminal: main.terminal, isChat: isChat)
        guard let server = table.ancestors(main.pid).first(where: { $0.name == "tmux" }) else { return }
        // tmux has no window of its own, but whoever looks at it does.
        tmux = Tmux.command(server)
        app = table.all.values.lazy.filter { $0.name == "tmux" && $0.terminal != nil }.compactMap { table.app(showing: $0.pid) }.first
    }
}

extension ProcessTable {
    /// The app a program was started in.
    func app(showing pid: pid_t) -> String? {
        let above = ancestors(pid)
        if let app = above.lazy.compactMap(\.bundle).last { return app }
        // iTerm runs its terminals in a helper, which stays when iTerm itself is opened again.
        guard above.contains(where: { $0.name.hasPrefix("iTermServer") }) else { return nil }
        return all.values.lazy.compactMap(\.bundle).first { $0.hasSuffix("/iTerm.app") }
    }

    /// The app that shows a terminal.
    public func app(showing terminal: String) -> String? {
        all.values.lazy.filter { $0.terminal == terminal }.compactMap { app(showing: $0.pid) }.first
    }
}

/// Splits one terminal into many, and only it knows which one is on the screen.
public struct Tmux: Sendable {
    let command: [String]

    public init(command: [String]) { self.command = command }

    /// People can run several, each with a name or a place of its own.
    static func command(_ server: Proc) -> [String] {
        var command = [server.path]
        for (i, word) in server.arguments.enumerated() where ["-L", "-S"].contains(word) && i + 1 < server.arguments.count { command += [word, server.arguments[i + 1]]; break }
        return command
    }

    private func ask(_ arguments: String...) async -> [[String]] {
        let result = await Shell.run(command[0], command.dropFirst() + arguments)
        return result.status == 0 ? result.text.split(separator: "\n").map { $0.split(separator: " ").map(String.init) } : []
    }

    /// Brings a pane to the front inside tmux, and says which terminal shows it now.
    public func show(_ pane: String) async -> String? {
        guard let found = await ask("list-panes", "-a", "-F", "#{pane_tty} #{pane_id} #{session_id}").first(where: { $0.first == pane }), found.count == 3 else { return nil }
        _ = await ask("select-window", "-t", found[1])
        _ = await ask("select-pane", "-t", found[1])
        let viewers = await ask("list-clients", "-F", "#{client_tty} #{session_id}")
        if let viewer = viewers.first(where: { $0.last == found[2] }) { return viewer[0] }
        // Nobody looks at this one, so whoever looks at another is sent here.
        guard let viewer = viewers.first?.first else { return nil }
        _ = await ask("switch-client", "-c", viewer, "-t", found[1])
        return viewer
    }
}

/// Editors that keep one window for each folder.
public enum Editor {
    private static let places = ["com.microsoft.VSCode": "Code", "com.microsoft.VSCodeInsiders": "Code - Insiders", "com.vscodium": "VSCodium", "com.todesktop.230313mzl4w4u92": "Cursor",
                                 "com.exafunction.windsurf": "Windsurf", "com.google.antigravity": "Antigravity", "dev.zed.Zed": ""]

    public static func isOne(_ bundleID: String) -> Bool { places[bundleID] != nil }

    /// The folder to open to get to the window an agent is in. Opening the wrong one would only add another window.
    public static func window(for folder: URL, bundleID: String, home: URL) -> URL {
        struct Window: Decodable { let folder: String? }
        struct State: Decodable { let openedWindows: [Window]?, lastActiveWindow: Window? }
        struct Storage: Decodable { let windowsState: State? }
        guard let place = places[bundleID], !place.isEmpty,
              let data = try? Data(contentsOf: home.appending(path: "Library/Application Support/\(place)/User/globalStorage/storage.json")),
              let state = (try? JSONDecoder().decode(Storage.self, from: data))?.windowsState else { return folder }
        let open = ((state.openedWindows ?? []) + [state.lastActiveWindow].compactMap { $0 }).compactMap { $0.folder.flatMap(URL.init(string:)) }.filter(\.isFileURL)
        return open.filter { folder.path == $0.path || folder.path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count } ?? folder
    }
}
