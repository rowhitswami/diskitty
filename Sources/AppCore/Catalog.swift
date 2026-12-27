import Foundation

/// If a running process matches `pattern`, the folder is in use.
public struct BusyCheck: Sendable {
    let pattern: String
    let message: String
}

public struct FolderEntry: Sendable {
    public let name: String
    /// Relative to the home folder.
    public let path: String
    public let busy: [BusyCheck]
}

public struct FolderRule: Sendable {
    public let id: String
    public let name: String
    public let note: String
    public let tier: Tier
    public let entries: [FolderEntry]
}

/// The only plain folders the app will ever delete. To cover another cache, add it here.
public enum Catalog {
    static let xcode = BusyCheck(pattern: #"/Xcode[^/]*\.app/Contents/MacOS/Xcode( |$)"#, message: localized("Xcode is open"))
    static let xcodebuild = BusyCheck(pattern: #"(^|/)xcodebuild( |$)"#, message: localized("A build is running"))
    static let chrome = BusyCheck(pattern: #"/Google Chrome\.app/Contents/MacOS/Google Chrome( |$)"#, message: localized("Chrome is open"))
    static let gradle = BusyCheck(pattern: #"org\.gradle\.(launcher|wrapper)"#, message: localized("Gradle is running"))
    static let androidStudio = BusyCheck(pattern: #"/Android Studio[^/]*\.app/Contents/MacOS/"#, message: localized("Android Studio is open"))
    static let npm = BusyCheck(pattern: #"(^|/|\s)npm (i|install|ci|add|update)( |$)"#, message: localized("npm is installing"))
    static let pod = BusyCheck(pattern: #"/pod (install|update)( |$)"#, message: localized("CocoaPods is installing"))
    static let uv = BusyCheck(pattern: #"(^|/)uvx? "#, message: localized("uv is running"))
    static let pnpm = BusyCheck(pattern: #"(^|/|\s)pnpm (i|install|add|update)( |$)"#, message: localized("pnpm is installing"))
    static let brew = BusyCheck(pattern: #"Homebrew/brew\.(rb|sh)"#, message: localized("Homebrew is running"))
    static let pip = BusyCheck(pattern: #"(^|/|\s)pip3? (install|download)( |$)"#, message: localized("pip is installing"))
    static let antigravity = BusyCheck(pattern: #"/Antigravity[^/]*\.app/Contents/MacOS/"#, message: localized("Antigravity is open"))
    static let ollama = BusyCheck(pattern: #"(^|/)[Oo]llama( |$)"#, message: localized("Ollama is running"))

    public static let folders: [FolderRule] = [
        FolderRule(id: "derived-data", name: localized("Xcode build files"), note: localized("Next build of each app is slower"), tier: .safe, entries: [
            FolderEntry(name: "DerivedData", path: "Library/Developer/Xcode/DerivedData", busy: [xcode, xcodebuild]),
        ]),
        FolderRule(id: "device-support", name: localized("Xcode device support"), note: localized("Next iPhone connection is slow"), tier: .safe, entries: [
            FolderEntry(name: localized("iPhone and iPad"), path: "Library/Developer/Xcode/iOS DeviceSupport", busy: [xcode, xcodebuild]),
            FolderEntry(name: "Apple Watch", path: "Library/Developer/Xcode/watchOS DeviceSupport", busy: [xcode, xcodebuild]),
            FolderEntry(name: "Apple TV", path: "Library/Developer/Xcode/tvOS DeviceSupport", busy: [xcode, xcodebuild]),
        ]),
        FolderRule(id: "npm", name: localized("npm cache"), note: localized("Packages download again"), tier: .safe, entries: [
            FolderEntry(name: localized("Packages"), path: ".npm/_cacache", busy: [npm]),
            FolderEntry(name: localized("npx tools"), path: ".npm/_npx", busy: []),
            FolderEntry(name: localized("Logs"), path: ".npm/_logs", busy: []),
        ]),
        FolderRule(id: "chrome", name: localized("Chrome cache"), note: localized("Keeps bookmarks, passwords and logins"), tier: .safe, entries: [
            FolderEntry(name: "Chrome", path: "Library/Caches/Google/Chrome", busy: [chrome]),
            FolderEntry(name: localized("Chrome for automation"), path: "Library/Caches/Google/Chrome-headless", busy: [chrome]),
        ]),
        FolderRule(id: "gradle", name: localized("Gradle cache"), note: localized("Next Android build is slower"), tier: .safe, entries: [
            FolderEntry(name: localized("Caches"), path: ".gradle/caches", busy: [gradle, androidStudio]),
        ]),
        FolderRule(id: "cocoapods", name: localized("CocoaPods cache"), note: localized("Pods download again"), tier: .safe, entries: [
            FolderEntry(name: "Pods", path: "Library/Caches/CocoaPods", busy: [pod]),
        ]),
        FolderRule(id: "uv", name: localized("uv cache"), note: localized("Python packages download again"), tier: .safe, entries: [
            FolderEntry(name: localized("Packages"), path: ".cache/uv", busy: [uv]),
        ]),
        FolderRule(id: "tools", name: localized("Other tool caches"), note: localized("Downloaded again when needed"), tier: .safe, entries: [
            FolderEntry(name: "React Native", path: "Library/Caches/ReactNative", busy: [pod]),
            FolderEntry(name: "Homebrew", path: "Library/Caches/Homebrew", busy: [brew]),
            FolderEntry(name: "pnpm", path: "Library/Caches/pnpm", busy: [pnpm]),
            FolderEntry(name: "pip", path: "Library/Caches/pip", busy: [pip]),
            FolderEntry(name: "TypeScript", path: "Library/Caches/typescript", busy: []),
            FolderEntry(name: "node-gyp", path: "Library/Caches/node-gyp", busy: [npm, pnpm]),
            FolderEntry(name: localized("Antigravity updates"), path: "Library/Caches/antigravity-updater", busy: [antigravity]),
            FolderEntry(name: localized("Antigravity installer"), path: "Library/Caches/com.google.antigravity.ShipIt", busy: [antigravity]),
        ]),
        FolderRule(id: "playwright", name: localized("Playwright browsers"), note: localized("Then run: npx playwright install"), tier: .checkFirst, entries: [
            FolderEntry(name: localized("Browsers"), path: "Library/Caches/ms-playwright", busy: []),
            FolderEntry(name: localized("Browsers (Go)"), path: "Library/Caches/ms-playwright-go", busy: []),
        ]),
        FolderRule(id: "models", name: localized("Local AI models"), note: localized("Large to download again"), tier: .checkFirst, entries: [
            FolderEntry(name: "Ollama", path: ".ollama/models", busy: [ollama]),
            // Only the downloads: the folder above this one holds the login token.
            FolderEntry(name: "Hugging Face", path: ".cache/huggingface/hub", busy: []),
        ]),
    ]

    static let archivesPath = "Library/Developer/Xcode/Archives"
    static let chatsPath = ".claude/projects"
    static let chatSessionsPath = ".claude/sessions"

    static func entry(for url: URL, home: URL) -> FolderEntry? {
        folders.lazy.flatMap(\.entries).first { home.appending(path: $0.path).path == url.path }
    }

    /// Why a folder is in use, or nil if it's free.
    static func busyReason(checks: [BusyCheck], path: String, processes: [String]) -> String? {
        for check in checks {
            guard let regex = try? NSRegularExpression(pattern: check.pattern) else { return localized("Couldn’t check if it’s in use") }
            if processes.contains(where: { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) {
                return check.message
            }
        }
        // Anything running from inside the folder also counts, whatever it's called.
        return processes.contains { $0.contains(path + "/") } ? localized("A program is using it") : nil
    }
}

/// Last line of defence before a folder is deleted.
enum PathGuard {
    static func refusal(for url: URL, home: URL) -> String? {
        let path = url.path, homePath = home.path
        // "..", "." and empty steps could lead out of the home folder again.
        guard path.hasPrefix(homePath + "/"), !path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().contains(where: { ["", ".", ".."].contains($0) }) else { return localized("It’s outside your home folder") }

        let archives = home.appending(path: Catalog.archivesPath).path
        let isArchive = url.pathExtension == "xcarchive"
            && url.deletingLastPathComponent().deletingLastPathComponent().path == archives
        guard isArchive || Catalog.entry(for: url, home: home) != nil else { return localized("It isn’t on the allowed list") }

        // If any folder on the way is a link, the real files live somewhere we haven't checked.
        var step = homePath
        for part in path.dropFirst(homePath.count + 1).split(separator: "/") {
            step += "/" + part
            if let type = try? FileManager.default.attributesOfItem(atPath: step)[.type] as? FileAttributeType,
               type == .typeSymbolicLink {
                return localized("It’s a link to another place")
            }
        }
        return nil
    }
}
