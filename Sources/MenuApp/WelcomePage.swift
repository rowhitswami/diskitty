import ServiceManagement
import SwiftUI
import AppCore

/// Shown once. Says what the app does and why macOS is about to ask for access, then gets to work.
struct WelcomePage: View {
    let model: AppModel
    @State private var isShown = false
    @State private var opensAtLogin = true

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Dial(symbol: "terminal", reading: .pieces([.working, .working, .idle]), size: 44, isLive: isShown)
                Dial(symbol: "memorychip", reading: .share(0.72), size: 44, isLive: isShown)
                Dial(symbol: "cpu", reading: .share(0.38), size: 44, isLive: isShown)
                Dial(symbol: "internaldrive", reading: .share(0.55), size: 44, isLive: isShown)
                Dial(symbol: "checkmark.shield", reading: .share(1), size: 44, isLive: isShown)
            }
            .animation(.smooth(duration: 1.1), value: isShown)
            Text("Your Mac at a glance").font(.number).accessibilityAddTraits(.isHeader).padding(.top, 24)
            VStack(alignment: .leading, spacing: 14) {
                point("lock", localized("Everything stays on this Mac"))
                point("hand.raised", localized("It asks before it removes anything"))
                point("folder", localized("macOS asks about your folders first"))
            }
            .padding(.vertical, 24)
            Spacer(minLength: 0)
            HStack {
                Toggle("Open at login", isOn: $opensAtLogin).toggleStyle(SwitchStyle()).labelsHidden().accessibilityLabel("Open at login")
                Text("Open at login")
                Spacer(minLength: 8)
                Button("Check my Mac") {
                    if opensAtLogin { try? SMAppService.mainApp.register() }
                    Task { await model.start() }
                }
                .buttonStyle(MainStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.edge)
        .task { isShown = true }
    }

    private func point(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 10) { Symbol(name: symbol); Text(title).foregroundStyle(Color.muted) }.accessibilityElement(children: .combine)
    }
}
