// TalkView.swift
//
// Home screen — and, since the redesign, the *root* of the navigation stack.
// One thing to do: ask Hermes something.
//
// The face is the hero and doubles as the state indicator; the button under it
// opens a full-screen composer, which is where the watch keyboard (and its
// dictation mic) lives. Nothing needs typing on a 1-line field.
//
// The two pills under the state line are the only way into the long screens
// (Chat, Status). They are always one tap away and never scroll out of reach,
// which is what stops a long transcript from trapping you on its own page.

import SwiftUI

struct TalkView: View {
    @EnvironmentObject var conversation: HermesConversation
    @EnvironmentObject var speechService: HermesSpeechService
    @EnvironmentObject var recorder: HermesRecorder
    @EnvironmentObject var settings: AppSettings

    var openChat: () -> Void
    var openStatus: () -> Void
    var openProfiles: () -> Void

    @State private var showingComposer = false

    var body: some View {
        VStack(spacing: 5) {
            Spacer(minLength: 0)

            HermesLogoView(state: state, size: faceSize)

            Text(state.label.uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(1.2)
                .foregroundColor(state.tint.opacity(0.85))

            if settings.textOnly {
                Label("Text only", systemImage: "speaker.slash.fill")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }

            if recorder.isTranscribing {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Transcribing…").font(.footnote).foregroundColor(.secondary)
                }
            } else if recorder.isRecording {
                Text("Listening…")
                    .font(.footnote)
                    .foregroundColor(.red)
            } else if !conversation.displayText.isEmpty {
                latestReply
            } else if speechService.isPreparingVoice {
                voiceStatusLine
            }

            if let error = conversation.lastError ?? recorder.lastError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundColor(.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 2)
            }

            Spacer(minLength: 0)

            shortcuts
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        // Pinned to the bottom safe area so it can never slide off the screen.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 3) {
                actionButton
                if !recorder.isBusy && !conversation.isBusy {
                    Button("Type instead") { showingComposer = true }
                        .font(.system(size: 10))
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
        }
        .sheet(isPresented: $showingComposer) {
            ComposerView { prompt in
                conversation.send(prompt)
            }
        }
        .onChange(of: conversation.mode) { _, mode in
            guard mode == .finished,
                  Config.speakReplies,
                  !settings.textOnly,
                  !conversation.replyText.isEmpty
            else { return }
            Task {
                await speechService.say(
                    conversation.replyText,
                    source: settings.ttsSource,
                    macVoice: settings.macVoice
                )
            }
        }
        .onChange(of: settings.voiceIdentifier) { _, _ in
            speechService.preferredVoiceIdentifier = settings.effectiveVoiceIdentifier
        }
        .onChange(of: settings.textOnly) { _, silent in
            // Flip text-only on mid-sentence: cut the voice immediately.
            if silent { speechService.stop() }
        }
        .onAppear {
            recorder.onTranscript = { transcript in
                conversation.send(transcript)
            }
            speechService.preferredVoiceIdentifier = settings.effectiveVoiceIdentifier
        }
    }

    // MARK: - Pieces

    /// The face gives up room when there is an answer to read, so a reply plus an
    /// error line can never push the buttons off a 41 mm screen.
    private var faceSize: CGFloat {
        conversation.displayText.isEmpty && recorder.lastError == nil ? 80 : 62
    }

    /// Chat and Status, always visible at the bottom of the home screen. Small
    /// pills rather than a toolbar so they are tappable with one thumb and never
    /// hidden behind a scroll position.
    private var shortcuts: some View {
        HStack(spacing: 4) {
            shortcut(
                title: conversation.turns.isEmpty ? "Chat" : "Chat \(conversation.turns.count)",
                systemImage: "bubble.left.and.bubble.right.fill",
                badge: conversation.hasPendingApproval ? nil : (conversation.mode == .running ? .busy : nil),
                action: openChat
            )

            shortcut(
                title: "Status",
                systemImage: conversation.hasPendingApproval ? "hand.raised.fill" : "antenna.radiowaves.left.and.right",
                badge: conversation.hasPendingApproval ? .alert : nil,
                action: openStatus
            )

            // Profiles is a setting, and settings live behind the status page —
            // but switching the active agent is common enough to keep one tap
            // away. Drawn here rather than in a `.toolbar`, because watchOS
            // renders toolbars as a bottom bar that would collide with this row.
            Button {
                HermesHapticService.shared.play(.heartbeat)
                openProfiles()
            } label: {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 26)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Agent")
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.bottom, 1)
    }

    private enum Badge { case busy, alert }

    private func shortcut(
        title: String,
        systemImage: String,
        badge: Badge?,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            HermesHapticService.shared.play(.heartbeat)
            action()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .lineLimit(1)
                if badge == .busy {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(badge == .alert ? Color.red.opacity(0.35) : Color.white.opacity(0.09))
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var latestReply: some View {
        Button(action: openChat) {
            Text(conversation.displayText)
                .font(.footnote)
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.white.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Latest reply. Tap to read all.")
    }

    /// While the Mac is synthesising there is nothing to show yet, so say so
    /// rather than leaving an empty card under the logo.
    private var voiceStatusLine: some View {
        HStack(spacing: 4) {
            ProgressView().controlSize(.mini)
            Text("Getting voice…")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
    }

    private var actionButton: some View {
        Group {
            if recorder.isRecording {
                Button(role: .destructive) {
                    recorder.toggle()          // stop → upload → transcribe → send
                } label: {
                    Label("Stop & send", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)

            } else if recorder.isTranscribing {
                Button {} label: {
                    Label("Transcribing…", systemImage: "waveform")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(true)

            } else if conversation.isBusy || speechService.isSpeaking {
                Button(role: .destructive) {
                    speechService.stop()
                    conversation.cancel()
                    HermesHapticService.shared.play(.denial)
                } label: {
                    Label(conversation.hasPendingApproval ? "Waiting for approval" : "Stop",
                          systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

            } else {
                Button {
                    HermesHapticService.shared.play(.heartbeat)
                    // Free the audio session before grabbing the mic.
                    if speechService.isSpeaking { speechService.stop() }
                    recorder.toggle()          // tap → start recording
                } label: {
                    Label("Ask Hermes", systemImage: "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(state.tint.opacity(0.85))
                .accessibilityHint("Records your voice, then sends it to Hermes")
            }
        }
        .font(.headline)
    }

    private var state: HermesState {
        HermesState.current(
            hasPendingApproval: conversation.hasPendingApproval,
            isListening: recorder.isRecording,
            isStreaming: conversation.mode == .running || recorder.isTranscribing,
            isSpeaking: speechService.isSpeaking
        )
    }
}

// MARK: - Composer

/// Full-screen sheet so the watch keyboard (with its dictation mic) has room.
struct ComposerView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    let onSend: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(spacing: 6) {
            TextField("Ask Hermes", text: $text, axis: .vertical)
                .focused($focused)
                .font(.body)
                .lineLimit(3...5)

            HStack(spacing: 6) {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.plain)

                Button {
                    let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !prompt.isEmpty else { return }
                    onSend(prompt)
                    dismiss()
                } label: {
                    Text("Send").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.footnote)
        }
        .padding(.horizontal, 4)
        .onAppear { focused = true }
    }
}
