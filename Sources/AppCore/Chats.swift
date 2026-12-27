import Foundation

/// Finds old Claude Code chats. Memory notes sit beside the chats and are never touched.
enum Chats {
    static func isChatID(_ name: String) -> Bool { name.count == 36 && UUID(uuidString: name) != nil }

    /// Text that names every open chat: running commands plus Claude Code's own session records.
    static func liveText(home: URL, processes: [String]) -> String {
        let dir = home.appending(path: Catalog.chatSessionsPath)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let records = files.filter { $0.pathExtension == "json" }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        return (processes + records).joined(separator: "\n").lowercased()
    }

    static func old(inProject project: URL, cutoff: Date, live: String) -> [Chat] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: project.path) else { return [] }
        var groups: [String: [URL]] = [:]
        for name in names {
            let id = name.hasSuffix(".jsonl") ? String(name.dropLast(6)) : name
            if isChatID(id) { groups[id, default: []].append(project.appending(path: name)) }
        }
        return groups.compactMap { id, urls in
            guard !live.contains(id.lowercased()), let (last, bytes) = measure(urls), last < cutoff else { return nil }
            return Chat(id: id, urls: urls.sorted { $0.path < $1.path }, lastUsed: last, bytes: bytes)
        }.sorted { $0.lastUsed < $1.lastUsed }
    }

    /// Newest change and total size, or nil if anything about the chat is unexpected.
    static func measure(_ urls: [URL]) -> (Date, Int64)? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        var newest: Date?
        var bytes: Int64 = 0
        func add(_ url: URL) -> Bool {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            if v.isDirectory == true { return url.lastPathComponent != "memory" }
            bytes += Int64(v.totalFileAllocatedSize ?? 0)
            if let date = v.contentModificationDate { newest = max(newest ?? date, date) }
            return true
        }
        for original in urls {
            // A new URL each time: resource values are cached per URL, and a stale date could delete a reopened chat.
            let url = URL(fileURLWithPath: original.path)
            let v = try? url.resourceValues(forKeys: Set(keys))
            if v == nil || v?.isSymbolicLink == true || !add(url) { return nil }
            if v?.isDirectory == true {
                guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return nil }
                for case let file as URL in walker where !add(file) { return nil }
            }
        }
        return newest.map { ($0, bytes) }
    }

    /// "-Users-me-Documents-my-app" → "my-app"
    static func displayName(_ folder: String, home: URL) -> String {
        var name = folder
        let prefix = home.path.replacingOccurrences(of: "/", with: "-")
        if name == prefix { return localized("Home folder") }
        if name.hasPrefix(prefix + "-") { name = String(name.dropFirst(prefix.count + 1)) }
        if name.hasPrefix("Documents-") { name = String(name.dropFirst(10)) }
        return name
    }
}
