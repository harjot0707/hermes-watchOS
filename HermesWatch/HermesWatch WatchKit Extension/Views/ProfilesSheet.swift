// ProfilesSheet.swift
//
// The "what am I talking to" sheet, opened from the person icon on the Talk page.
//
// It used to list profiles from a socket that never existed in Hermes (nothing
// ever appeared). It now reads the Mac's real configuration over the voice
// bridge, and holds the two destructive actions you actually want on a watch:
// clear the transcript, and reset the endpoint.

import SwiftUI

struct ProfilesSheet: View {
    @EnvironmentObject var conversation: HermesConversation
    @Environment(\.dismiss) private var dismiss

    @StateObject private var info = HermesInfoService()
    @State private var confirmingClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Agent")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)

                if info.isLoading && info.info == nil {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text("Reading the Mac…").font(.footnote).foregroundColor(.secondary)
                    }
                } else if let info = info.info {
                    // "Profile: default" alone is noise — Hermes runs one profile
                    // unless you have created others. Show it only when it matters.
                    if let profiles = info.profiles, profiles.count > 1 {
                        row("Profile", info.profile ?? "default")
                    }
                    row("Model", info.model ?? "unknown")
                    row("Provider", info.provider ?? "unknown")
                    row("Gateway", info.gatewayModel ?? "hermes-agent")

                    Text("Model and provider live in the Mac's config — Hermes serves one model per server.")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .padding(.top, 2)
                } else if let errorText = info.errorText {
                    Text(errorText)
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                }

                Button("Refresh") {
                    Task { await info.load() }
                }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundColor(.cyan)
                .padding(.top, 4)

                Divider().padding(.vertical, 2)

                // Start fresh: wipe what the watch remembers, nothing on the Mac.
                Button(role: .destructive) {
                    confirmingClear = true
                } label: {
                    Label("Clear chat history", systemImage: "trash")
                        .font(.footnote)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.18)))
            }
            .padding(.horizontal, 2)
        }
        .task { await info.load() }
        .confirmationDialog("Clear the transcript on this watch?",
                            isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                conversation.clearHistory()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.06)))
    }
}
