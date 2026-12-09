// HermesWatchApp.swift
//
// Entry point. One screen that matters (Talk), with Chat and Status pushed from it.
//
// Transports, in the order the app tries them:
//   1. the Mac on the home LAN (or its tailnet address)
//   2. the iPhone, which forwards to the Mac over the tailnet (WatchConnectivity)
//   3. nothing reachable — say so plainly instead of hanging

import SwiftUI

@main
struct HermesWatchApp: App {
    @StateObject private var conversation = HermesConversation()
    @StateObject private var apiClient = HermesAPIClient()
    @StateObject private var speechService = HermesSpeechService()
    @StateObject private var recorder = HermesRecorder()
    @StateObject private var settings = AppSettings()

    init() {
        // Ask for notification permission the first time the app runs.
        HermesNotifications.shared.register()
    }

    var body: some Scene {
        WindowGroup {
            MainScreenView()
                .environmentObject(conversation)
                .environmentObject(apiClient)
                .environmentObject(speechService)
                .environmentObject(recorder)
                .environmentObject(settings)
                .onOpenURL { url in
                    // Complication taps land here: hermes://talk
                    guard url.scheme == "hermes" else { return }
                    NotificationCenter.default.post(name: .hermesOpenTalk, object: nil)
                }
        }
    }
}

extension Notification.Name {
    static let hermesOpenTalk = Notification.Name("hermesOpenTalk")
}
