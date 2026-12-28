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
    /// Asked directly and not through `xcrun`. That starts a script, which first installs parts of Xcode when they are out of date. It takes minutes and a lot of space, and nobody wants it just because the app has a look.
    /// A Mac that never had simulators doesn't have this file.
    static let tool = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl"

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
        await env.run(tool, arguments).status == 0
    }

    private static func simctl<T: Decodable>(_ env: AppEnvironment, _ arguments: [String]) async -> T? {
        let result = await env.run(tool, arguments)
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
