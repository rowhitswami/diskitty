import SwiftUI
import AppCore

/// The sheet of glass under the menu bar icon. It has one size, whatever is on it.
struct PanelView: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var wantsLessMotion

    var body: some View {
        let isAsking = model.page == .plan
        ZStack(alignment: .bottom) {
            page
                .frame(width: Theme.width, height: Theme.height)
                .blur(radius: isAsking ? 5 : 0)
                .opacity(isAsking ? 0.35 : 1)
                .allowsHitTesting(!isAsking)
                .accessibilityHidden(isAsking)
            if isAsking {
                PlanCard(model: model).transition(wantsLessMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .font(.body)
        .foregroundStyle(Color.ink)
        .frame(width: Theme.width, height: Theme.height)
        .clipShape(.rect(cornerRadius: Theme.corner, style: .continuous))
        .modifier(Sheet())
        .background { shortcuts }
        .scaleEffect(model.isOpen || wantsLessMotion ? 1 : 0.94, anchor: .top)
        .padding(.horizontal, Theme.shadowRoom)
        .padding(.bottom, Theme.shadowRoom)
        .animation(wantsLessMotion ? nil : .spring(duration: 0.38, bounce: 0.16), value: model.isOpen)
        // While somebody is looking, the numbers move along.
        .task {
            while !Task.isCancelled {
                model.sample()
                if model.preferences.hasStarted { await model.refreshAgents() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// A question stays in front of the page it came from.
    @ViewBuilder
    private var page: some View {
        let page = model.shownPage
        ZStack {
            switch page {
            case .agents, .memory, .processor, .disk, .backup: Dashboard(model: model, topic: page).transition(.blurReplace)
            case .welcome: WelcomePage(model: model).transition(.blurReplace)
            case .project: ProjectPage(model: model).transition(.blurReplace)
            case .code: CodePage(model: model).transition(.blurReplace)
            case .unpack: UnpackPage(model: model).transition(.blurReplace)
            case .history: HistoryView(model: model).transition(.blurReplace)
            case .settings: SettingsView(model: model).transition(.blurReplace)
            // A question is always on top of another page.
            case .plan: EmptyView()
            }
        }
    }

    /// The same keys as in every other Mac app.
    private var shortcuts: some View {
        ZStack {
            ForEach(Array(AppModel.Page.topics.enumerated()), id: \.element) { i, topic in
                Button("") { model.go(topic) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Button("") { model.go(.settings) }.keyboardShortcut(",", modifiers: .command)
            Button("") { Task { await model.checkAgain() } }.keyboardShortcut("r", modifiers: .command)
            Button("") { NSApp.terminate(nil) }.keyboardShortcut("q", modifiers: .command)
        }
        .disabled(model.page == .plan)
        .opacity(0)
        .accessibilityHidden(true)
    }
}
