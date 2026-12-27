import Foundation

struct SimDevice: Decodable {
    let udid: String
    let name: String
    let state: String
    let isAvailable: Bool?
    let dataPathSize: Int64?
    let logPathSize: Int64?
    let lastUsedAt: String?
}

struct SimRuntime: Decodable {
    let identifier: String
    let runtimeIdentifier: String?
    let build: String?
    let sizeBytes: Int64?
    let deletable: Bool?
    let lastUsedAt: String?
}

enum Simulators {
    static func devices(_ env: AppEnvironment) async -> [(runtime: String, device: SimDevice)]? {
        struct List: Decodable { let devices: [String: [SimDevice]] }
        guard let list: List = await simctl(env, ["list", "devices", "-j"]) else { return nil }
        return list.devices.sorted { $0.key < $1.key }.flatMap { key, value in value.map { (key, $0) } }
    }

    static func runtimes(_ env: AppEnvironment) async -> [SimRuntime]? {
        guard let list: [String: SimRuntime] = await simctl(env, ["runtime", "list", "-j"]) else { return nil }
        return Array(list.values)
    }

    static func delete(_ env: AppEnvironment, _ arguments: [String]) async -> Bool {
        await env.run("/usr/bin/xcrun", ["simctl"] + arguments).status == 0
    }

    private static func simctl<T: Decodable>(_ env: AppEnvironment, _ arguments: [String]) async -> T? {
        // Without developer tools, xcrun would pop up an install window.
        guard await env.run("/usr/bin/xcode-select", ["-p"]).status == 0 else { return nil }
        let result = await env.run("/usr/bin/xcrun", ["simctl"] + arguments)
        return result.status == 0 ? try? JSONDecoder().decode(T.self, from: result.output) : nil
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-27-0" → "iOS 27.0"
    static func systemName(_ runtime: String) -> String {
        let parts = (runtime.split(separator: ".").last.map(String.init) ?? runtime).split(separator: "-")
        guard let first = parts.first else { return runtime }
        let platform = first == "xrOS" ? "visionOS" : String(first)
        return parts.count > 1 ? platform + " " + parts.dropFirst().joined(separator: ".") : platform
    }

    static func lastUsed(_ text: String?) -> String? {
        guard let text, let date = try? Date(text, strategy: .iso8601) else { return nil }
        return localized("last used \(formatDay(date))")
    }
}
