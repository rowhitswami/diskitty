import AppKit
import ServiceManagement
import SwiftUI
import AppCore

struct SettingsView: View {
    let model: AppModel
    @State private var opensAtLogin = false
    @State private var loginProblem: String?
    @State private var notificationsOff = false
    @State private var isSure = false

    var body: some View {
        @Bindable var preferences = model.preferences
        PageView(title: localized("Settings"), model: model) {
            MenuBarChoices(model: model)
            RowGroup(title: localized("Messages")) {
                if notificationsOff {
                    line(localized("Messages are off")) { Button("Turn on…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }.buttonStyle(PillStyle()) }
                        .foregroundStyle(Level.watch.textColor)
                }
                toggle(localized("Agent asks"), $preferences.questionAlerts)
                toggle(localized("Agent finishes"), $preferences.finishedAlerts)
                toggle(localized("Low memory or heat"), $preferences.memoryAlerts)
                choice(localized("Swap above"), $preferences.swapLimitGB, [4, 6, 8, 12, 16]) { localized("\($0.formatted()) GB") }
                choice(localized("Free space below"), $preferences.lowSpaceGB, [10, 20, 50]) { localized("\($0.formatted()) GB") }
                choice(localized("Disk grows by"), $preferences.growthGB, [5, 10, 25, 50]) { localized("\($0.formatted()) GB") }
            }
            RowGroup(title: localized("By itself")) {
                toggle(localized("Back up my projects"), $preferences.backsUpAlone, hint: localized("Back up projects I’ve worked on"))
                toggle(localized("Tidy up"), $preferences.tidiesAlone, hint: localized("Tidy up once a day while I’m away"))
            }
            RowGroup(title: localized("Storage")) {
                choice(localized("Old chats after"), $preferences.chatAgeDays, [7, 14, 30], hint: localized("List Claude Code chats unused for")) { localized("\($0) days") }
                line(localized("Earlier versions")) {
                    if !isSure, let size = model.versionSize { Amount(formatBytes(size)).padding(.trailing, 4) }
                    if isSure {
                        Button("Keep") { isSure = false }.buttonStyle(PillStyle())
                        Button("Delete all") { isSure = false; Task { await model.deleteVersions() } }.buttonStyle(PillStyle(isWarning: true))
                    } else {
                        Button("Delete…") { isSure = true }.buttonStyle(PillStyle()).disabled((model.versionSize ?? 0) == 0).accessibilityLabel("Delete the saved versions of your projects")
                    }
                }
            }
            RowGroup(title: Product.name) {
                line(localized("Shortcut")) { ShortcutField(shortcut: $preferences.shortcut) }
                toggle(localized("Open at login"), Binding(get: { opensAtLogin }, set: setLogin))
                if let loginProblem { Text(loginProblem).font(.small).foregroundStyle(Level.watch.textColor).padding(.horizontal, Theme.reach).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading) }
                line(localized("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")) {
                    Button("Report a problem") { NSWorkspace.shared.open(URL(string: Product.source + "/issues")!) }.buttonStyle(PillStyle())
                    Button("Quit") { NSApp.terminate(nil) }.buttonStyle(PillStyle()).accessibilityLabel("Quit \(Product.name)")
                }
            }
        } actions: {}
        .task {
            opensAtLogin = SMAppService.mainApp.status == .enabled
            notificationsOff = await Notifier.shared.isTurnedOff()
            await model.refreshVersionSize()
        }
        .onChange(of: model.preferences.chatAgeDays) { Task { await model.scan() } }
    }

    private func line(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 4) { Text(title); Spacer(minLength: 4); control() }.lineLimit(1).padding(.horizontal, Theme.reach).frame(minHeight: 30)
    }

    private func toggle(_ title: String, _ value: Binding<Bool>, hint: String? = nil) -> some View {
        line(title) { Toggle(title, isOn: value).toggleStyle(SwitchStyle()).labelsHidden().accessibilityLabel(hint ?? title) }.help(hint ?? title)
    }

    private func choice<Value: Hashable>(_ title: String, _ value: Binding<Value>, _ all: [Value], hint: String? = nil, _ name: @escaping (Value) -> String) -> some View {
        line(title) {
            Menu(name(value.wrappedValue)) {
                Picker(title, selection: value) { ForEach(all, id: \.self) { Text(name($0)).tag($0) } }.pickerStyle(.inline).labelsHidden()
            }
            .menuStyle(.button)
            .buttonStyle(PillStyle())
            .fixedSize()
            .accessibilityLabel(hint ?? title)
            .accessibilityValue(name(value.wrappedValue))
        }
        .help(hint ?? title)
    }

    private func setLogin(_ on: Bool) {
        loginProblem = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginProblem = localized("Couldn’t change this: \(error.localizedDescription)")
        }
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled
        if status == .requiresApproval { loginProblem = localized("Allow \(Product.name) in System Settings, under Login Items.") }
    }
}

/// What the menu bar shows: an icon, and any numbers beside it.
private struct MenuBarChoices: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        let icons = MenuBarLook.Icon.allCases
        RowGroup(title: localized("Menu bar")) {
            VStack(spacing: 8) {
                preview
                HStack(spacing: 4) { ForEach(icons, id: \.self, content: tile) }
                HStack(spacing: 4) { ForEach(MenuBarLook.Number.allCases, id: \.self, content: chip) }
                if model.isHiddenByNotch {
                    Text("This doesn’t fit beside the notch, so macOS hides it. Show less, or use two lines.").font(.small).foregroundStyle(Level.watch.textColor).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                // One number has nothing to be stacked on.
                if preferences.menuBarNumbers.count > 1 {
                    HStack {
                        Text("Two lines")
                        Spacer(minLength: 4)
                        Toggle("Two lines", isOn: $preferences.menuBarStacked).toggleStyle(SwitchStyle()).labelsHidden().accessibilityLabel("Two lines, to save room")
                    }
                    .transition(.blurReplace)
                }
            }
            .padding(.horizontal, Theme.reach)
        }
    }

    /// The end of a menu bar, with the real thing in it.
    private var preview: some View {
        let look = MenuBarLook(model)
        return HStack(spacing: 12) {
            Spacer(minLength: 0)
            Image(nsImage: look.image()).renderingMode(.template)
            Text(Date.now, format: .dateTime.weekday(.abbreviated).hour().minute()).font(.button).opacity(0.4)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Color.ink.opacity(0.06), in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Preview: \(look.words)")
    }

    private func tile(_ icon: MenuBarLook.Icon) -> some View {
        let preferences = model.preferences, isOn = preferences.menuBarIcon == icon, isAllowed = preferences.canUse(icon)
        return Button { preferences.use(icon) } label: {
            Group {
                if icon == .none { Text("12").font(.button) } else { Image(nsImage: MenuBarLook.sample(icon, model).image()).renderingMode(.template) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .modifier(Choice(isOn: isOn, corner: 10))
        }
        .buttonStyle(.plain)
        .disabled(!isAllowed)
        .opacity(isAllowed ? 1 : 0.4)
        .help(isAllowed ? icon.name + "\n" + icon.hint : localized("Choose a number first"))
        .accessibilityLabel("Icon: \(icon.name)")
        .accessibilityHint(icon.hint)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func chip(_ number: MenuBarLook.Number) -> some View {
        let isOn = model.preferences.menuBarNumbers.contains(number)
        return Button { withAnimation(.smooth(duration: 0.25)) { model.preferences.toggle(number) } } label: {
            // The same symbols as on the dials, and beside the numbers in the menu bar.
            Image(systemName: number.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(isOn ? Color.ink : .muted)
                .frame(maxWidth: .infinity).frame(height: 28)
                .modifier(Choice(isOn: isOn, corner: 10))
        }
        .buttonStyle(.plain)
        .help(number.name + "\n" + number.hint)
        .accessibilityLabel("Show \(number.name)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private struct Choice: ViewModifier {
        let isOn: Bool
        let corner: CGFloat

        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            content
                .background(Color.ink.opacity(isOn ? 0.10 : 0.05), in: shape)
                .overlay { shape.strokeBorder(Color.ink.opacity(isOn ? 0.8 : 0), lineWidth: 1.5) }
                .contentShape(shape)
                .animation(.easeOut(duration: 0.12), value: isOn)
        }
    }
}
