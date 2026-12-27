import AppKit
import SwiftUI
import AppCore

// MARK: Buttons

/// The one main action of a view.
struct MainStyle: ButtonStyle {
    var isWarning = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.bodyStrong)
            .foregroundStyle(isWarning ? .white : Color.inverse)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(isWarning ? Color.danger : Color.ink, in: .capsule)
            .overlay { Capsule().fill(Color.inverse.opacity(isHovering && isEnabled ? 0.12 : 0)) }
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The way out, beside the main button.
struct SideStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(Color.ink.opacity(configuration.isPressed ? 0.18 : isHovering ? 0.13 : 0.08), in: .capsule)
            .contentShape(.capsule)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

/// Small actions inside lines.
struct PillStyle: ButtonStyle {
    var isWarning = false
    /// Only words until the pointer is on it.
    var isQuiet = false
    /// For the one line that waits for the user.
    var tint: Color?
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.button)
            .foregroundStyle(isWarning ? .white : isQuiet && !isHovering ? Color.muted : .ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, isQuiet ? 6 : 9)
            .frame(height: 22)
            .background(isWarning ? Color.danger : (tint ?? .ink).opacity((configuration.isPressed ? 0.20 : isHovering ? 0.14 : isQuiet ? 0 : 0.08) + (tint == nil ? 0 : 0.12)), in: .capsule)
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }.buttonStyle(IconStyle()).help(label).accessibilityLabel(label)
    }
}

struct IconStyle: ButtonStyle {
    var size: CGFloat = 28
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size < 28 ? 10 : 12, weight: size < 28 ? .semibold : .medium))
            .foregroundStyle(size < 28 && !isHovering ? Color.muted : Color.ink.opacity(0.8))
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: size, height: size)
            .background(Color.ink.opacity(configuration.isPressed ? 0.18 : isHovering ? 0.10 : 0), in: .circle)
            .contentShape(.circle)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
    }
}

struct TickStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        let isFilled = configuration.isOn || configuration.isMixed
        Button { configuration.isOn.toggle() } label: {
            shape.fill(isFilled ? Color.ink : .clear)
                .overlay { shape.strokeBorder(Color.ink.opacity(isFilled ? 0 : 0.45), lineWidth: 1.5) }
                .overlay {
                    Image(systemName: configuration.isMixed ? "minus" : "checkmark")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(Color.inverse).opacity(isFilled ? 1 : 0)
                }
                .frame(width: 16, height: 16)
                .padding(4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isFilled)
    }
}

struct SwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule().fill(configuration.isOn ? Color.ink : Color.ink.opacity(0.18))
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(configuration.isOn ? Color.inverse : .white).padding(2).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                }
                .frame(width: 32, height: 18)
                .padding(.vertical, 4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(.smooth(duration: 0.2), value: configuration.isOn)
    }
}

/// What can be done with one line. Where that isn't what the list is for, it waits until the pointer is there.
struct RowButton: View {
    let symbol: String
    let label: String
    /// Whose line it is, if the label doesn't say it. People who listen don't see it.
    var line: String?
    var isQuiet = false
    let action: () -> Void
    @Environment(\.isPointed) private var isPointed

    var body: some View {
        if !isQuiet || isPointed { Button(action: action) { Image(systemName: symbol) }.buttonStyle(IconStyle(size: 22)).help(label).accessibilityLabel(listed([label, line])) }
    }
}

// "@Entry" would be shorter, but it only works where all of Xcode is installed.
private struct IsPointed: EnvironmentKey { static let defaultValue = false }
private struct ShowsEveryButton: EnvironmentKey {
    static var defaultValue: Bool { NSApplication.shared.isFullKeyboardAccessEnabled || NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled }
}

extension EnvironmentValues {
    /// The pointer is on this line.
    var isPointed: Bool {
        get { self[IsPointed.self] }
        set { self[IsPointed.self] = newValue }
    }
    /// For everyone who gets around without a pointer: nothing waits for one.
    var showsEveryButton: Bool {
        get { self[ShowsEveryButton.self] }
        set { self[ShowsEveryButton.self] = newValue }
    }
}

// MARK: Lines

/// The bar behind a line, and a soft light under the pointer.
struct Backdrop: ViewModifier {
    /// How large the line's number is next to the largest one.
    var share: Double?
    /// Lines that lead somewhere light up.
    var leads = true
    @State private var isHovering = false
    @Environment(\.showsEveryButton) private var showsEveryButton

    func body(content: Content) -> some View {
        content
            .environment(\.isPointed, isHovering || showsEveryButton)
            .background {
                ZStack {
                    Bar(share: 1).fill(Color.ink.opacity(leads && isHovering ? 0.05 : 0))
                    if let share { Bar(share: share).fill(Color.ink.opacity(isHovering ? 0.11 : 0.075)) }
                }
            }
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .animation(.smooth(duration: 0.5), value: share)
    }

    private struct Bar: Shape {
        var share: Double
        var animatableData: Double { get { share } set { share = newValue } }

        func path(in rect: CGRect) -> Path {
            Path(roundedRect: CGRect(x: 0, y: 0, width: max(rect.width * min(max(share, 0), 1), 8), height: rect.height), cornerRadius: 8, style: .continuous)
        }
    }
}

/// One line: a picture, a name and a number. Everything else is in the tooltip.
struct Row<Picture: View, Trailing: View>: View {
    let title: String
    var value: String?
    var share: Double?
    /// The rest of the story, for whoever wants to know.
    var hint: String?
    /// What a click does, for people who listen, if the title doesn't say it.
    var spoken: String?
    /// Where a click leads.
    var action: (() -> Void)?
    @ViewBuilder let picture: Picture
    @ViewBuilder let trailing: Trailing

    var body: some View {
        ZStack {
            // Below everything, so the whole line can be pressed and its own buttons still work.
            if let action {
                Button(action: action) { Color.clear.contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(listed([spoken ?? title, value, hint]))
            }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    picture
                    Text(title).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(action == nil)
                .spoken(listed([title, value, hint]))
                .accessibilityHidden(action != nil)
                trailing
                if let value { Amount(value).allowsHitTesting(action == nil).accessibilityHidden(true) }
            }
            .padding(.horizontal, Theme.reach)
        }
        .lineLimit(1)
        .frame(height: Theme.row)
        .modifier(Backdrop(share: share, leads: action != nil))
        .help(hint.map { "\(title)\n\($0)" } ?? title)
    }
}

extension View {
    /// Said as one thing, for people who listen. Never on a button: it would lose what it does.
    func spoken(_ words: String, value: String = "") -> some View {
        accessibilityElement(children: .ignore).accessibilityLabel(words).accessibilityValue(value).accessibilityAddTraits(.isStaticText)
    }
}

/// The number at the end of a line. The names lead, the numbers follow.
struct Amount: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.button).foregroundStyle(Color.muted).monospacedDigit().contentTransition(.numericText()).lineLimit(1).fixedSize() }
}

/// How many of something, with a small picture instead of a word.
struct Count: View {
    let symbol: String
    let count: Int
    var level: Level = .ok

    var body: some View {
        if count > 0 {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                Text(count.formatted()).font(.button).monospacedDigit()
            }
            .foregroundStyle(level.textColor)
            .fixedSize()
            .accessibilityHidden(true)
        }
    }
}

/// Points at a page, or down at what has unfolded.
struct Arrow: View {
    var isOpen = false

    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.muted)
            .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 9).accessibilityHidden(true)
    }
}

/// Lines that belong together. They get a title only if they need one.
struct RowGroup<Rows: View>: View {
    var title: String?
    var value: String?
    /// Something to do with all of them.
    var button: (symbol: String, label: String, action: () -> Void)?
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(spacing: 2) {
            if let title {
                HStack(spacing: 8) {
                    Text(title)
                    Spacer(minLength: 0)
                    if let button { Button(action: button.action) { Image(systemName: button.symbol) }.buttonStyle(IconStyle(size: 22)).help(button.label).accessibilityLabel(button.label) }
                    if let value { Text(value).monospacedDigit() }
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.muted)
                .lineLimit(1)
                .padding(.horizontal, Theme.reach)
                .frame(height: 22)
                .accessibilityElement(children: button == nil ? .combine : .contain)
                .accessibilityAddTraits(button == nil ? .isHeader : [])
            }
            rows
        }
    }
}

/// At the end of a list that goes on.
struct MoreButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button { withAnimation(.smooth(duration: 0.25)) { action() } } label: { Image(systemName: "chevron.compact.down").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.muted).frame(maxWidth: .infinity).frame(height: 20).contentShape(.rect) }
            .buttonStyle(.plain).modifier(Backdrop()).help("Show all \(count)").accessibilityLabel("Show all \(count)")
    }
}

/// The answer of a page: one number, a second one beside it, and a picture as wide as the page.
struct Hero<Side: View, Picture: View>: View {
    let value: String
    var unit = ""
    @ViewBuilder let side: Side
    @ViewBuilder let picture: Picture

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.number).monospacedDigit().contentTransition(.numericText()).layoutPriority(1)
                if !unit.isEmpty { Text(unit).font(.small).foregroundStyle(Color.muted) }
                Spacer(minLength: 8)
                side
            }
            .frame(height: 24)
            picture
        }
        .lineLimit(1)
        .padding(.horizontal, Theme.reach)
    }
}

/// A second number, with the shade it has in the picture.
struct Aside: View {
    let value: String
    var unit = ""
    var shade: Double?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let shade { RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Color.ink.opacity(shade)).frame(width: 7, height: 7) }
            Text(value).font(.bodyStrong).monospacedDigit().contentTransition(.numericText())
            if !unit.isEmpty { Text(unit).font(.small).foregroundStyle(Color.muted) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A reading that needs no words: a symbol and its value.
struct Fact: View {
    let symbol: String
    let value: String
    var level: Level = .ok
    let name: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium))
            Text(value).font(.button).monospacedDigit().contentTransition(.numericText())
        }
        .foregroundStyle(level.textColor)
        .help(name)
        .spoken(listed([name, value]))
    }
}

struct Placeholder: View {
    /// Nil shows a spinner.
    let symbol: String?
    let title: String
    var text = ""

    var body: some View {
        VStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(Color.muted).accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.small)
            }
            VStack(spacing: 2) {
                Text(title).font(.bodyStrong)
                if !text.isEmpty { Text(text).font(.small).foregroundStyle(Color.muted).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Pages

/// Everything that can be longer than the panel scrolls in here, and melts away at the edges.
struct Scroller<Content: View>: View {
    /// The part to bring into view first.
    var focus: String?
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) { content }
                    .padding(.horizontal, Theme.edge - Theme.reach)
                    .padding(.top, 6)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { if let focus { reader.scrollTo(focus, anchor: .center) } }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.never)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 6)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16)
            }
        }
    }
}

/// A page behind the first view: a way back, a title, and its buttons at the bottom.
struct PageView<Content: View, Actions: View>: View {
    let title: String
    let model: AppModel
    var back: AppModel.Page?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                IconButton(symbol: "chevron.left", label: localized("Back")) { model.go(back ?? model.topic) }.keyboardShortcut(.cancelAction)
                Text(title).font(.heading).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, Theme.reach)
            .padding(.top, 10)
            .padding(.bottom, 4)
            Scroller { content }
            HStack(spacing: 8) { actions }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
    }
}
