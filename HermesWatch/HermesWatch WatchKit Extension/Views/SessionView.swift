// SessionView.swift
//
// Page 3: the quiet page. Settings you actually use at a glance, plus the
// approval takeover when Hermes needs an answer.
//
// Layout rules learned the hard way on a 45-49 mm screen: nothing fixed-size,
// every row is one line, controls are full width, and the whole thing scrolls
// if the wearer's text size is large.

import SwiftUI
import AVFoundation

struct SessionView: View {
    @EnvironmentObject var conversation: HermesConversation
    @EnvironmentObject var settings: AppSettings
    @State private var sheet: SheetKind?

    /// One sheet slot, not three. SwiftUI on watchOS only honours a single
    /// `.sheet` per view, which is why tapping Model did nothing.
    enum SheetKind: String, Identifiable {
        case voices, macVoices, models
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()

            if conversation.hasPendingApproval {
                approval
            } else {
                status
            }
        }
        .sheet(item: $sheet) { kind in
            switch kind {
            case .voices:
                VoicePickerSheet().environmentObject(settings)
            case .macVoices:
                MacVoicePickerSheet().environmentObject(settings)
            case .models:
                ModelPickerSheet().environmentObject(settings)
            }
        }
        .navigationTitle("Status")
    }

    // MARK: - Approval takeover

    private var approval: some View {
        VStack(spacing: 6) {
            Label("Approval needed", systemImage: "hand.raised.fill")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.white)

            if !conversation.lastPrompt.isEmpty {
                Text(conversation.lastPrompt)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
            }

            Spacer(minLength: 0)

            VStack(spacing: 5) {
                Button {
                    conversation.approve()
                } label: {
                    Label("Approve", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)

                Button {
                    conversation.deny()
                } label: {
                    Label("Deny", systemImage: "xmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            .font(.headline)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 4)
    }

    // MARK: - Status + settings

    private var status: some View {
        ScrollView {
            VStack(spacing: 6) {
                // Status line — one row, no logo competing for space
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(headline)
                        .font(.headline)
                        .foregroundColor(.white)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 2)

                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 2)
                }

                // Diagnostics you can read off the wrist: exactly which build is
                // running, and which transport the last request used.
                HStack(spacing: 4) {
                    Text("Build \(buildLabel)")
                    Spacer(minLength: 0)
                    Text(conversation.endpointLabel)
                        .foregroundColor(.secondary)
                }
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .padding(.horizontal, 2)

                // Silent mode
                Toggle(isOn: $settings.textOnly) {
                    Label("Text only", systemImage: settings.textOnly ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.footnote)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))

                // Where the voice is made
                HStack(spacing: 4) {
                    ForEach(AppSettings.TTSSource.allCases) { source in
                        Button {
                            settings.ttsSource = source
                            HermesHapticService.shared.play(.heartbeat)
                        } label: {
                            Text(source.title)
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(Color.white.opacity(settings.ttsSource == source ? 0.22 : 0.07))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Which model answers
                Button {
                    sheet = .models
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "cpu")
                        Text("Model: \(modelLabel)")
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)

                if settings.ttsSource != .watch {
                    Button {
                        sheet = .macVoices
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform.circle")
                            Text("Mac voice: \(macVoiceLabel)")
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                        }
                        .font(.footnote)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }

                // Voice
                Button {
                    sheet = .voices
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform")
                        Text(voiceName)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)

                // Diagnostics
                Button {
                    HermesHapticService.shared.play(.heartbeat)
                    Task { await conversation.refreshEndpoint() }
                } label: {
                    Label("Test connection", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Text(conversation.endpointLabel)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 1)
            .padding(.top, 2)
            .padding(.bottom, 4)
        }
    }

    // MARK: - Bits

    private var voiceName: String {
        if settings.voiceIdentifier.isEmpty { return "Voice: Automatic" }
        return "Voice: \(AVSpeechSynthesisVoice(identifier: settings.voiceIdentifier)?.name ?? "Custom")"
    }

    private var macVoiceLabel: String {
        if settings.macVoice.isEmpty { return "Automatic" }
        return settings.macVoice.replacingOccurrences(of: " (Premium)", with: "")
            .replacingOccurrences(of: " (Enhanced)", with: "")
    }

    private var modelLabel: String {
        guard !settings.modelName.isEmpty else { return "Default" }
        return Config.selectableModels.first { $0.id == settings.modelName }?.label ?? settings.modelName
    }

    /// "1.1 (8)" — read from the bundle so it can never drift from what was built.
    private var buildLabel: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private var statusColor: Color {
        switch conversation.mode {
        case .idle: return .green
        case .running: return .blue
        case .waitingForApproval: return .red
        case .finished: return .green
        case .failed: return .orange
        }
    }

    private var background: Color {
        switch conversation.mode {
        case .waitingForApproval: return Color.red.opacity(0.42)
        case .running: return Color.blue.opacity(0.18)
        case .failed: return Color.orange.opacity(0.18)
        case .idle, .finished: return .black
        }
    }

    private var headline: String {
        switch conversation.mode {
        case .idle: return "Ready"
        case .running: return "Working…"
        case .waitingForApproval: return "Needs approval"
        case .finished: return "Done"
        case .failed: return "Something broke"
        }
    }

    private var detail: String? {
        if let error = conversation.lastError, conversation.mode == .failed { return error }
        switch conversation.mode {
        case .idle: return "Ask on the Talk page"
        // No "swipe down for the transcript" hint: the reply is already on the
        // Talk page and the Chat page is one tap away.
        default: return nil
        }
    }
}
