// HermesNotifications.swift
//
// Local notifications, so a reply that lands while the watch is in standby is
// not lost. The reply text rides in the notification's userInfo; tapping it opens
// the app on the Chat page and reads it aloud with the voice you picked.
//
// This is a *local* notification fired by the app when it finishes a request. It
// needs no server, no APNs certificate and no paid account. The trade-off: if
// watchOS has already suspended the app, the notification can't be posted — the
// app gets a short grace period in the background, which covers normal replies.

import Foundation
import UserNotifications
#if canImport(WatchKit)
import WatchKit
#endif

@MainActor
final class HermesNotifications: NSObject, ObservableObject {
    static let shared = HermesNotifications()

    @Published private(set) var authorized = false

    /// Ask once, on launch. Failure is not fatal: the app still works, you just
    /// have to be looking at it when the answer arrives.
    func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        // Approve/Deny straight from the wrist, without opening the app.
        let approve = UNNotificationAction(identifier: Action.approve, title: "Approve", options: [])
        let deny = UNNotificationAction(identifier: Action.deny, title: "Deny", options: [.destructive])
        let category = UNNotificationCategory(
            identifier: Category.approval,
            actions: [approve, deny],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])

        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Task { @MainActor in
                self.authorized = granted
                print("[HermesNotify] authorized=\(granted) error=\(String(describing: error))")
            }
        }
    }

    enum Category {
        static let approval = "hermes.approval"
    }

    enum Action {
        static let approve = "hermes.approve"
        static let deny = "hermes.deny"
    }

    /// True when the app is not the thing on screen — i.e. the wearer looked away.
    static var appIsInactive: Bool {
        #if canImport(WatchKit)
        return WKApplication.shared().applicationState != .active
        #else
        return true
        #endif
    }

    /// A run is blocked waiting on you. Carries the run id so Approve/Deny can be
    /// answered from the notification itself, with no app launch and no Mac.
    func notifyApproval(runID: String, prompt: String) {
        let content = UNMutableNotificationContent()
        content.title = "Hermes needs approval"
        content.body = prompt.isEmpty ? "A command is waiting for you." : String(prompt.prefix(200))
        content.sound = .default
        content.categoryIdentifier = Category.approval
        content.threadIdentifier = "hermes.approvals"
        content.userInfo = ["runID": runID]

        let request = UNNotificationRequest(
            identifier: "approval-\(runID)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("[HermesNotify] approval notification failed: \(error)")
            } else {
                print("[HermesNotify] approval requested for run \(runID)")
            }
        }
    }

    /// Outcome toast after an Approve/Deny action, so the wrist confirms it.
    func notifyApprovalSent(_ choice: String) {
        let content = UNMutableNotificationContent()
        content.title = "Sent"
        content.body = "\(choice) — Hermes is carrying on."
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func notifyReply(_ text: String, prompt: String?, needsApproval: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = needsApproval ? "Hermes needs approval" : "Hermes"
        if let prompt, !prompt.isEmpty {
            content.subtitle = String(prompt.prefix(60))
        }
        content.body = String(text.prefix(220))
        content.sound = .default
        content.threadIdentifier = "hermes.replies"
        content.userInfo = [
            "speak": String(text.prefix(1200)),
            "approval": needsApproval,
        ]

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil                       // deliver now
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                print("[HermesNotify] failed to deliver: \(error)")
            } else {
                print("[HermesNotify] reply delivered to the lock screen")
            }
        }
    }
}

extension HermesNotifications: UNUserNotificationCenterDelegate {
    /// Show the banner even if the app happens to be frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// Tapped: hand the reply back to the app so it can speak it.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo

        // Approve/Deny answered from the wrist: no app launch, no Mac interaction.
        if let runID = info["runID"] as? String,
           response.actionIdentifier == Action.approve || response.actionIdentifier == Action.deny {
            let choice: ApprovalChoice = response.actionIdentifier == Action.approve ? .once : .deny
            Task {
                let accepted = await HermesRunClient().respond(runID: runID, choice: choice)
                await MainActor.run {
                    HermesNotifications.shared.notifyApprovalSent(
                        accepted ? (choice == .once ? "Approved" : "Denied")
                                 : "Couldn't reach Hermes — open the app"
                    )
                }
            }
            completionHandler()
            return
        }

        if let text = info["speak"] as? String, !text.isEmpty {
            NotificationCenter.default.post(name: .hermesSpeakReply, object: text)
        }
        completionHandler()
    }
}

extension Notification.Name {
    /// Carries the reply text to read aloud (`object` is the String).
    static let hermesSpeakReply = Notification.Name("hermesSpeakReply")
}
