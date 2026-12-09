// ModelPickerSheet.swift
//
// Which model answers. Hermes' API server routes a requested model through its
// raw-request path, so picking one here takes effect on the very next message —
// no restart, no Mac-side edit.

import SwiftUI

struct ModelPickerSheet: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 5) {
                Text("Model")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                ForEach(Config.selectableModels, id: \.id) { model in
                    Button {
                        settings.modelName = model.id
                        HermesHapticService.shared.play(.heartbeat)
                        dismiss()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: settings.modelName == model.id
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(settings.modelName == model.id ? .green : .secondary)
                                .font(.footnote)

                            VStack(alignment: .leading, spacing: 0) {
                                Text(model.label)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Text(model.note)
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(settings.modelName == model.id ? 0.13 : 0.06))
                        )
                    }
                    .buttonStyle(.plain)
                }

                Text("Requests are routed to the chosen model; the Mac's default is used when set to Default.")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 3)
        }
    }
}
