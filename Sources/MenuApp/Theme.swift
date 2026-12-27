import AppKit
import SwiftUI
import AppCore

/// Every size and colour the panel uses. Spacing steps are 4, 8, 12, 16 and 20. Text is 11, 12, 13, 15 or 20 points.
enum Theme {
    /// One size for every page. Something new has to find its place in here, the panel doesn't grow for it.
    static let width: CGFloat = 340
    static let height: CGFloat = 440
    /// Where text starts and ends.
    static let edge: CGFloat = 16
    /// How far the highlight of a line reaches beyond its text.
    static let reach: CGFloat = 8
    static let row: CGFloat = 28
    static let corner: CGFloat = 26
    /// Follows the curve of the sheet, one step further in.
    static let innerCorner: CGFloat = corner - 8
    /// Clear space around the sheet, for its shadow.
    static let shadowRoom: CGFloat = 36

    static let motion = Animation.smooth(duration: 0.3)
}

extension Font {
    static let number = Font.system(size: 20, weight: .semibold)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 13)
    static let bodyStrong = Font.system(size: 13, weight: .semibold)
    static let button = Font.system(size: 12, weight: .medium)
    static let small = Font.system(size: 11, weight: .medium)
}

extension Color {
    static let ink = Color(light: 0x0B0C0F, dark: 0xFFFFFF)
    static let inverse = Color(light: 0xFFFFFF, dark: 0x0B0C0F)
    /// Quiet text. Checked against the sheet over light, dark and busy wallpapers.
    static let muted = Color(light: 0x454A54, dark: 0xC2C6CF)
    static let track = ink.opacity(0.13)
    static let line = ink.opacity(0.09)
    /// A veil over the glass, so text stays readable whatever is behind it. Measured, not guessed: see docs/design.md.
    static let sheetTint = Color(light: 0xF3F5F9, dark: 0x15171C, opacity: 0.55, darkOpacity: 0.66)
    static let sheetSolid = Color(light: 0xF1F3F7, dark: 0x1B1D22)
    /// The card that asks a question, above everything else.
    static let card = Color(light: 0xFDFDFE, dark: 0x2A2D34)
    static let paneEdge = Color(light: 0xFFFFFF, dark: 0xFFFFFF, opacity: 0.75, darkOpacity: 0.12)
    static let good = Color(light: 0x1F9D45, dark: 0x4CD971)
    static let danger = Color(light: 0xC9211E, dark: 0xD93A34)

    init(light: Int, dark: Int, opacity: Double = 1, darkOpacity: Double? = nil) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(c >> 16) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: isDark ? darkOpacity ?? opacity : opacity)
        })
    }
}

/// The panel has no colour of its own. When colour appears, it means something.
extension Level {
    var color: Color {
        switch self {
        case .ok: .ink
        case .watch: Color(light: 0xE07A00, dark: 0xFFB340)
        case .act: Color(light: 0xE0322B, dark: 0xFF6961)
        }
    }

    /// Dark enough to read as text on a light background.
    var textColor: Color {
        switch self {
        case .ok: .muted
        case .watch: Color(light: 0x8A4300, dark: 0xFFC266)
        case .act: Color(light: 0xB01212, dark: 0xFF9C94)
        }
    }
}

/// The glass everything sits on.
struct Sheet: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var wantsSolid
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
        Group {
            if wantsSolid {
                content.background(Color.sheetSolid, in: shape).overlay { shape.strokeBorder(Color.line) }
            } else if #available(macOS 26, *) {
                content.background(Color.sheetTint, in: shape).glassEffect(.regular, in: shape)
            } else {
                content.background(Color.sheetTint, in: shape).background(.ultraThinMaterial, in: shape).overlay { shape.strokeBorder(Color.paneEdge, lineWidth: 0.5) }
            }
        }
        .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.20), radius: 20, y: 10)
    }
}
