import Foundation
import AppCore
import UserNotifications

/// One kind of message. A new one replaces the last of its kind instead of piling up.
enum Notice: String {
    case rescue, disk, memory, heat, question, finished, backup, done

    @MainActor var page: AppModel.Page {
        switch self {
        case .rescue: .backup
        case .disk: .disk
        case .memory: .memory
        case .heat: .processor
        case .question, .finished: .agents
        case .backup: .backup
        case .done: .history
        }
    }
}

struct Message: Equatable {
    let notice: Notice
    let title: String
    let body: String
    /// The agent it comes from. Each has a message of its own.
    var agent: AgentSession.ID?

    var id: String { Self.id(notice, agent) }
    static func id(_ notice: Notice, _ agent: AgentSession.ID?) -> String { agent.map { notice.rawValue + " " + $0 } ?? notice.rawValue }
}

/// Sends notifications and reports when one is clicked.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    var onOpen: (Notice, AgentSession.ID?) -> Void = { _, _ in }

    /// The notification system only works from inside an app bundle.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : .current()
    }

    /// Messages that wait for the user to allow them.
    private var waiting: [UNNotificationRequest] = []

    func start() {
        guard let center else { return }
        center.delegate = self
        func category(_ id: String, _ button: String) -> UNNotificationCategory {
            UNNotificationCategory(identifier: id, actions: [UNNotificationAction(identifier: "show", title: button, options: .foreground)], intentIdentifiers: [])
        }
        center.setNotificationCategories([category("alert", localized("Show")), category("agent", localized("Open window"))])
    }

    func isTurnedOff() async -> Bool {
        guard let center else { return false }
        return await center.notificationSettings().authorizationStatus == .denied
    }

    /// Takes back a message that no longer matters.
    func withdraw(_ id: String) { center?.removeDeliveredNotifications(withIdentifiers: [id]) }

    func send(_ message: Message) async {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        content.categoryIdentifier = message.agent == nil ? "alert" : "agent"
        content.sound = [.rescue, .question].contains(message.notice) ? .default : nil
        content.userInfo = ["notice": message.notice.rawValue, "agent": message.agent ?? ""]
        let request = UNNotificationRequest(identifier: message.id, content: content, trigger: nil)
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { try? await center.add(request); return }
        // macOS asks when there's really something to say, and nothing here waits for the answer.
        waiting.append(request)
        guard waiting.count == 1 else { return }
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            for request in waiting { try? await center.add(request) }
            waiting = []
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        let info = response.notification.request.content.userInfo
        let notice = (info["notice"] as? String).flatMap(Notice.init) ?? .disk, agent = (info["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        await MainActor.run { onOpen(notice, agent) }
    }
}
