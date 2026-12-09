// MainScreenView.swift
//
// Navigation for the watch, built so that *getting back* never depends on
// scrolling.
//
// The previous design paged three screens vertically with a TabView. That looks
// right until the middle page is a transcript: a pager hands vertical drags to
// the ScrollView inside the page, so to move from the transcript (page 2) back
// to the face (page 1) you first had to scroll to the very top of the entire
// conversation. With a long chat that is dozens of crown turns to travel one
// screen — the exact complaint this fixes.
//
// So: Talk is the root and the only thing you page nothing to. Anything long and
// scrollable — the transcript, the status/settings page — is *pushed*, which
// gives a Back button pinned in the navigation bar: one tap, or one swipe from
// the left edge, from any scroll position. Talk is then always one tap away.
//
// Approvals still take over the screen, because that one is a decision, not
// reading.

import SwiftUI

struct MainScreenView: View {
    @EnvironmentObject var conversation: HermesConversation
    @EnvironmentObject var speechService: HermesSpeechService
    @EnvironmentObject var settings: AppSettings

    @State private var route: Route?
    @State private var showingProfiles = false

    enum Route: Hashable {
        case chat
        case status
    }

    var body: some View {
        NavigationStack {
            TalkView(
                openChat: { route = .chat },
                openStatus: { route = .status },
                openProfiles: { showingProfiles = true }
            )
            .navigationDestination(item: $route) { route in
                switch route {
                case .chat:
                    ConversationView()
                case .status:
                    SessionView()
                }
            }
            .sheet(isPresented: $showingProfiles) {
                ProfilesSheet()
            }
            // An approval request takes over the screen: buzz, then show the
            // buttons. This is a decision, so interrupting is correct.
            .onChange(of: conversation.hasPendingApproval) { _, pending in
                guard pending else { return }
                route = .status
            }
            // Approval needed while you are not looking → notification with
            // Approve/Deny actions, so the wrist alone is enough.
            .onChange(of: conversation.hasPendingApproval) { _, pending in
                guard pending, HermesNotifications.appIsInactive,
                      let runID = conversation.runID else { return }
                HermesNotifications.shared.notifyApproval(
                    runID: runID,
                    prompt: conversation.lastPrompt
                )
            }
            // Complication tap → straight back to the face.
            .onReceive(NotificationCenter.default.publisher(for: .hermesOpenTalk)) { _ in
                route = nil
            }
            // Notification tapped → show the chat and read the reply out loud.
            .onReceive(NotificationCenter.default.publisher(for: .hermesSpeakReply)) { note in
                guard let text = note.object as? String else { return }
                route = .chat
                guard !settings.textOnly else { return }
                Task {
                    await speechService.say(
                        text,
                        source: settings.ttsSource,
                        macVoice: settings.macVoice
                    )
                }
            }
        }
        .onAppear {
            // Start the phone relay so the wrist can reach the Mac off-Wi-Fi.
            PhoneRelayClient.shared.activate()
            // A reply that finishes while you are not looking goes to the lock
            // screen instead of vanishing.
            conversation.onReply = { reply in
                guard HermesNotifications.appIsInactive else { return }
                HermesNotifications.shared.notifyReply(reply, prompt: nil)
            }
            // Probe on launch so the Status page already says whether the Mac answers.
            Task {
                await conversation.refreshEndpoint()
            }
        }
    }
}
