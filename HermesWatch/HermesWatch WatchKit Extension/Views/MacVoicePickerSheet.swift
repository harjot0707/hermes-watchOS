// MacVoicePickerSheet.swift
//
// Voices the Mac can synthesise with, fetched live from the bridge (`/voices`).
// Premium and Enhanced voices (downloaded in System Settings → Accessibility →
// Spoken Content → Manage Voices) sort to the top and sound dramatically better.

import SwiftUI

struct MacVoicePickerSheet: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    struct Voice: Decodable, Identifiable {
        let name: String
        let locale: String
        let quality: Int
        var id: String { name }
    }

    private struct Response: Decodable { let voices: [Voice] }

    @State private var voices: [Voice] = []
    @State private var loadError: String?
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            VStack(spacing: 5) {
                Button {
                    settings.macVoice = ""
                    dismiss()
                } label: {
                    row(title: "Automatic", subtitle: "Best voice installed on the Mac",
                        selected: settings.macVoice.isEmpty)
                }
                .buttonStyle(.plain)

                if isLoading {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Reading Mac voices…").font(.footnote).foregroundColor(.secondary)
                    }
                    .padding(.top, 6)
                } else if let loadError {
                    Text(loadError)
                        .font(.system(size: 9))
                        .foregroundColor(.orange)
                        .multilineTextAlignment(.center)
                }

                ForEach(voices) { voice in
                    Button {
                        settings.macVoice = voice.name
                        dismiss()
                    } label: {
                        row(title: voice.name,
                            subtitle: "\(voice.locale) · \(qualityLabel(voice.quality))",
                            selected: settings.macVoice == voice.name)
                    }
                    .buttonStyle(.plain)
                }

                Text("Better voices: System Settings → Accessibility → Spoken Content → Manage Voices → download a Premium English voice.")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 3)
        }
        .task { await load() }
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

    private func qualityLabel(_ quality: Int) -> String {
        switch quality {
        case 3: return "Neural, offline"
        case 2: return "Premium"
        case 1: return "Enhanced"
        default: return "Standard"
        }
    }

    private func load() async {
        guard let url = URL(string: Config.voiceBridgeBaseURL + "/voices") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Bearer \(Config.apiKey)", forHTTPHeaderField: "Authorization")

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            // Hide novelty voices (Bells, Boing, Bad News…) so the list is usable.
            let novelty: Set<String> = ["Bad News", "Bahh", "Bells", "Boing", "Bubbles",
                                        "Cellos", "Good News", "Jester", "Organ", "Superstar",
                                        "Trinoids", "Whisper", "Wobble", "Zarvox"]
            voices = decoded.voices.filter { !novelty.contains($0.name) }
        } catch {
            loadError = "Can't reach the voice bridge: \(error.localizedDescription)"
        }
        isLoading = false
    }
}
