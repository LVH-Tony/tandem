import AppKit
import UserNotifications

/// Native macOS banners for phone notifications, incoming calls and received files.
@MainActor
public final class MacNotifier: NSObject, UNUserNotificationCenterDelegate {
    weak var store: PhoneStore?
    private let center: UNUserNotificationCenter?
    public private(set) var authorized = false

    public init(store: PhoneStore) {
        self.store = store
        // UNUserNotificationCenter crashes outside an app bundle (e.g. `swift run`).
        center = Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") ? UNUserNotificationCenter.current() : nil
        super.init()
        guard let center else { return }
        center.delegate = self
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        let dismiss = UNNotificationAction(identifier: "dismiss", title: "Dismiss on phone", options: [])
        let answer = UNNotificationAction(identifier: "answer", title: "Answer", options: [])
        let decline = UNNotificationAction(identifier: "decline", title: "Decline", options: [.destructive])
        let reveal = UNNotificationAction(identifier: "reveal", title: "Show in Finder", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "notif-reply", actions: [reply, dismiss], intentIdentifiers: []),
            UNNotificationCategory(identifier: "notif", actions: [dismiss], intentIdentifiers: []),
            UNNotificationCategory(identifier: "call", actions: [answer, decline], intentIdentifiers: []),
            UNNotificationCategory(identifier: "file", actions: [reveal], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            Task { @MainActor in self.authorized = ok }
        }
    }

    private func attach(_ image: NSImage?, to content: UNMutableNotificationContent, name: String) {
        guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-\(name).png")
        try? png.write(to: url)
        if let a = try? UNNotificationAttachment(identifier: name, url: url) { content.attachments = [a] }
    }

    func post(_ n: PhoneNotification, icon: NSImage?) {
        guard let center else { return }
        let c = UNMutableNotificationContent()
        c.title = n.title.isEmpty ? n.app : n.title
        c.subtitle = n.title.isEmpty ? "" : n.app
        c.body = n.text
        c.threadIdentifier = n.pkg
        c.categoryIdentifier = n.replyAction != nil ? "notif-reply" : "notif"
        c.userInfo = ["key": n.key]
        c.sound = .default
        attach(icon, to: c, name: n.pkg.replacingOccurrences(of: ".", with: "_"))
        center.add(UNNotificationRequest(identifier: n.key, content: c, trigger: nil))
    }

    func remove(key: String) {
        center?.removeDeliveredNotifications(withIdentifiers: [key])
    }

    func removeAll() { center?.removeAllDeliveredNotifications() }

    func removeAll(pkg: String, in list: [PhoneNotification]) {
        center?.removeDeliveredNotifications(withIdentifiers: list.filter { $0.pkg == pkg }.map(\.key))
    }

    func postCall(_ cs: CallState) {
        guard let center else { return }
        let c = UNMutableNotificationContent()
        c.title = cs.name ?? Phone.pretty(cs.number)
        c.subtitle = "Incoming call"
        c.body = cs.name != nil ? Phone.pretty(cs.number) : "on \(store?.phoneName ?? "your phone")"
        c.categoryIdentifier = "call"
        // Critical sounds and time-sensitive delivery need Apple-granted entitlements an ad-hoc build lacks.
        c.sound = .default
        c.interruptionLevel = .active
        center.add(UNNotificationRequest(identifier: "tandem-call", content: c, trigger: nil))
    }

    func removeCall() {
        center?.removeDeliveredNotifications(withIdentifiers: ["tandem-call"])
        center?.removePendingNotificationRequests(withIdentifiers: ["tandem-call"])
    }

    func postFile(name: String, url: URL, from: String) {
        guard let center else { return }
        let c = UNMutableNotificationContent()
        c.title = name
        c.body = "Received from \(from) · saved to Downloads"
        c.categoryIdentifier = "file"
        c.userInfo = ["path": url.path]
        center.add(UNNotificationRequest(identifier: "file-\(UUID().uuidString)", content: c, trigger: nil))
    }

    nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                                   withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                                   withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let key = info["key"] as? String
        let path = info["path"] as? String
        let text = (response as? UNTextInputNotificationResponse)?.userText
        Task { @MainActor in
            defer { completionHandler() }
            guard let store = self.store else { return }
            switch action {
            case "answer": store.answer()
            case "decline": store.decline()
            case "reveal": if let path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            case "dismiss": if let key, let n = store.notifications.first(where: { $0.key == key }) { store.dismiss(n) }
            case "reply":
                if let key, let n = store.notifications.first(where: { $0.key == key }), let a = n.replyAction, let text, !text.isEmpty {
                    store.perform(n, action: a, text: text)
                }
            default:
                if let path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                NSApp.activate()
                NotificationCenter.default.post(name: .tandemOpen, object: key != nil ? "notifications" : (response.notification.request.identifier == "tandem-call" ? "calls" : nil))
            }
        }
    }
}

public extension Notification.Name {
    static let tandemOpen = Notification.Name("tandem.open")
}
