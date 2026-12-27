import Foundation

/// A text in the user's language. The English one is the key, all others are in Texts/Localizable.xcstrings.
/// A number in it decides between "1 file" and "2 files", so a sentence with two numbers is better split.
public func localized(_ english: String.LocalizationValue) -> String { String(localized: english) }

/// "Blog, Claude Code, working", with the comma of the user's language.
public func listed(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: localized(", ")) }

/// "3 changed files and 5 commits". macOS forgets the space Chinese puts between its own characters and other letters or numbers.
public func together(_ parts: [String]) -> String {
    parts.formatted(.list(type: .and)).replacing(#/和(?=[A-Za-z0-9])/#, with: "和 ").replacing(#/([A-Za-z0-9])和/#) { "\($0.1) 和" }
}

/// What Finder calls a folder: "Dokumente" for Documents on a German Mac.
public func folderName(_ folder: URL) -> String { FileManager.default.displayName(atPath: folder.path) }
