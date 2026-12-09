// VoicePickerSheet.swift
//
// Choose which system voice reads replies. Premium/Enhanced voices (installed
// from iPhone → Watch app → Accessibility → Spoken Content → Voices) appear here
// automatically and sound dramatically better than the default.

import SwiftUI
import AVFoundation

struct VoicePickerSheet: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    private var voices: [AVSpeechSynthesisVoice] { AppSettings.selectableVoices() }

    var body: some View {
        ScrollView {
            VStack(spacing: 5) {
                Button {
                    settings.voiceIdentifier = ""
                    dismiss()
                } label: {
                    row(title: "Automatic", subtitle: "Best installed voice",
                        selected: settings.voiceIdentifier.isEmpty)
                }
                .buttonStyle(.plain)

                ForEach(voices, id: \.identifier) { voice in
                    Button {
                        settings.voiceIdentifier = voice.identifier
                        dismiss()
                    } label: {
                        row(title: voice.name,
                            subtitle: "\(voice.language) · \(qualityLabel(voice))",
                            selected: settings.voiceIdentifier == voice.identifier)
                    }
                    .buttonStyle(.plain)
                }

                Text("More voices: iPhone → Watch app → Accessibility → Spoken Content → Voices")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 3)
        }
    }

    private func row(title: String, subtitle: String, selected: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundColor(selected ? .green : .secondary)
                .font(.footnote)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.footnote).lineLimit(1)
                Text(subtitle).font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.white.opacity(selected ? 0.13 : 0.06))
        )
    }

    private func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .premium: return "Premium"
        case .enhanced: return "Enhanced"
        default: return "Standard"
        }
    }
}
