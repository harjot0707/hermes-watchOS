// HermesPhoneApp.swift
//
// The iPhone half of the relay.
//
// Why it exists: the watch cannot reach the Mac off the home network, cannot
// join a tailnet itself, and cannot use Telegram's Bot API to wake anything
// (a bot cannot send *as* you). The phone is the one device that is always with
// you, always online, and can hold a tailnet connection — so it carries the
// request the last few metres.
//
//     watch  --WatchConnectivity-->  iPhone  --tailnet/LAN-->  Mac (:8642)
//
// Nothing is exposed to the internet: the phone dials out, exactly like any app.

import SwiftUI

@main
struct HermesPhoneApp: App {
    @StateObject private var relay = PhoneRelay()

    var body: some Scene {
        WindowGroup {
            PhoneStatusView()
                .environmentObject(relay)
        }
    }
}

struct PhoneStatusView: View {
    @EnvironmentObject private var relay: PhoneRelay

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "applewatch.radiowaves.left.and.right")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tint)

            Text("Hermes relay")
                .font(.title2.weight(.semibold))

            VStack(spacing: 6) {
                row("Watch", relay.watchReachable ? "connected" : "not reachable",
                    good: relay.watchReachable)
                row("Mac", relay.lastEndpoint ?? "not checked",
                    good: relay.lastEndpoint != nil)
                row("Requests", "\(relay.relayedCount)", good: true)
            }
            .padding()
            .background(RoundedRectangle(cornerRadius: 14).fill(.quaternary.opacity(0.4)))

            if let error = relay.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }

            Text("Keep this app installed. It only has to be on the phone — the watch talks to it in the background.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button("Check the Mac now") {
                Task { await relay.checkMac() }
            }
            .buttonStyle(.borderedProminent)

            Spacer()
        }
        .padding()
        .onAppear { relay.activate() }
    }

    private func row(_ label: String, _ value: String, good: Bool) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).foregroundStyle(good ? .primary : .secondary)
        }
        .font(.subheadline)
    }
}
