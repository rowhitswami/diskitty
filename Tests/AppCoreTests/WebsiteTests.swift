import Foundation
import Testing
@testable import AppCore

/// What the website says about the app has to stay true when the app changes.
@Suite struct WebsiteTests {
    private static let site = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../website").standardizedFileURL

    private static func text(_ path: String) throws -> String { try String(contentsOf: site.appending(path: path), encoding: .utf8) }

    /// Every language has the same figures, however it writes them.
    private static var guides: [URL] {
        let folder = site.appending(path: "src/guides"), files = FileManager.default
        let inside = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return ([folder] + inside.filter(\.hasDirectoryPath)).map { $0.appending(path: "how-many-ai-agents-mac.html") }.filter { files.fileExists(atPath: $0.path) }
    }

    @Test func theTableOfAgentsFollowsTheRuleOfTheApp() throws {
        #expect(!Self.guides.isEmpty)
        for guide in Self.guides {
            let page = try String(contentsOf: guide, encoding: .utf8)
            var sizes: [Int] = []
            for row in page.matches(of: #/<tr><td>([\d.,]+)\D+</td><td class="n">([\d.,]+)\D+</td><td class="n">(\d+)\D*</td><td class="n">(\d+)\D*</td></tr>/#) {
                let total = Int(row.1) ?? 0, used = Double(row.2.replacing(",", with: ".")) ?? 0
                func fits(_ each: Double) -> Int { Room.fits(Int64(each * 1_073_741_824), total: Int64(total) << 30, used: Int64(used * 1_073_741_824)) }
                sizes.append(total)
                #expect(Int(row.3) == fits(1.5), "\(total) GB in \(guide.path)")
                #expect(Int(row.4) == fits(3), "\(total) GB in \(guide.path)")
            }
            #expect(sizes == [8, 16, 24, 32, 48], "\(guide.path)")
        }
    }

    @Test func theNameIsTheOneInTheApp() throws {
        let config = try #require(try JSONSerialization.jsonObject(with: Data(Self.text("site.config.json").utf8)) as? [String: Any])
        #expect(config["name"] as? String == Product.name)
    }
}
