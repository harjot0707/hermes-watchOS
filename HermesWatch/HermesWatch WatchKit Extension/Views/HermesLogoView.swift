// HermesLogoView.swift
//
// The Hermes face: the brand mark, animated by what the agent is doing.
//
// The artwork is pure black-and-white line art with transparency, so
// `colorMultiply` tints the white strokes per state while the black stays black.
// Around it: a soft glow, and (while speaking) expanding rings.
//
//   idle              slow breath, dim white
//   listening         quick pulse, red tint
//   thinking          rotating highlight sweep, cyan tint
//   speaking          expanding rings, green tint
//   needsApproval     hard red throb — impossible to miss on a wrist
//
// No watchOS-only API is used here, so the file also typechecks off-device.

import SwiftUI

enum HermesState: String, CaseIterable {
    case idle
    case listening
    case thinking
    case speaking
    case needsApproval

    var tint: Color {
        switch self {
        case .idle: return Color(white: 0.92)
        case .listening: return Color(red: 1.0, green: 0.45, blue: 0.45)
        case .thinking: return Color(red: 0.45, green: 0.90, blue: 1.0)
        case .speaking: return Color(red: 0.45, green: 1.0, blue: 0.65)
        case .needsApproval: return Color(red: 1.0, green: 0.30, blue: 0.30)
        }
    }

    var glow: Color { tint.opacity(0.55) }

    /// Seconds per animation cycle — faster means more urgent.
    var pace: Double {
        switch self {
        case .idle: return 3.4
        case .listening: return 1.3
        case .thinking: return 2.0
        case .speaking: return 1.0
        case .needsApproval: return 0.8
        }
    }

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        case .needsApproval: return "Needs approval"
        }
    }
}

struct HermesLogoView: View {
    let state: HermesState
    var size: CGFloat = 112

    @State private var breathing = false
    @State private var spinning = false
    @State private var ringPhase: CGFloat = 0

    var body: some View {
        Image("HermesLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .colorMultiply(state.tint)
            .scaleEffect(breathing ? 1.03 : 1.0)
            .animation(
                state == .idle ? nil : .easeInOut(duration: state.pace).repeatForever(autoreverses: true),
                value: breathing
            )
            .shadow(color: state.glow, radius: state == .needsApproval ? 14 : 8)
            .accessibilityLabel("Hermes, \(state.label)")
            // Decoration is drawn *outside* the layout box so the view only ever
            // occupies `size` × `size` — the old 1.6× frame pushed buttons off-screen.
            .background(alignment: .center) { glowLayer.offset(y: 0) }
            .overlay { if state == .thinking { sweepLayer } }
            .overlay { if state == .speaking { ringLayer } }
            .allowsHitTesting(false)
            .onAppear(perform: startAnimations)
            .onChange(of: state) { _, _ in
                breathing = false
                spinning = false
                ringPhase = 0
                startAnimations()
                HermesHapticService.shared.play(haptic)
            }
    }

    // MARK: - Layers

    private var glowLayer: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [state.glow.opacity(0.55), state.glow.opacity(0.0)],
                    center: .center,
                    startRadius: size * 0.10,
                    endRadius: size * 0.78
                )
            )
            .frame(width: size * 1.5, height: size * 1.5)
            .scaleEffect(breathing ? 1.08 : 0.92)
            .opacity(state == .idle ? 0.55 : 0.9)
            .animation(.easeInOut(duration: state.pace).repeatForever(autoreverses: true), value: breathing)
    }

    /// Expanding rings for "speaking".
    private var ringLayer: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                let offset = CGFloat(index) / 3.0
                Circle()
                    .stroke(state.tint.opacity(0.5), lineWidth: 1.5)
                    .frame(width: size * 0.9, height: size * 0.9)
                    .scaleEffect(1.0 + ((ringPhase + offset).truncatingRemainder(dividingBy: 1.0)) * 0.55)
                    .opacity(1.0 - ((ringPhase + offset).truncatingRemainder(dividingBy: 1.0)))
            }
        }
        .animation(.linear(duration: state.pace).repeatForever(autoreverses: false), value: ringPhase)
    }

    /// A rotating highlight for "thinking".
    private var sweepLayer: some View {
        Circle()
            .fill(
                AngularGradient(
                    colors: [.clear, state.glow.opacity(0.7), .clear],
                    center: .center
                )
            )
            .frame(width: size * 1.25, height: size * 1.25)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: state.pace).repeatForever(autoreverses: false), value: spinning)
            .blur(radius: 8)
    }

    // MARK: - Animation & feedback

    private func startAnimations() {
        // Idle is a still face on purpose: a forever-repeating animation is a
        // constant redraw, and this app spends most of its life idle on a wrist.
        guard state != .idle else {
            breathing = false
            spinning = false
            ringPhase = 0
            return
        }
        breathing = true
        if state == .thinking { spinning = true }
        if state == .speaking { ringPhase = 1 }
    }

    private var haptic: HapticPattern {
        switch state {
        case .idle: return .heartbeat
        case .listening: return .notification
        case .thinking: return .heartbeat
        case .speaking: return .approval
        case .needsApproval: return .actionRequired
        }
    }
}

// MARK: - Deriving the state from the live services

extension HermesState {
    /// Single source of truth for the face, used by both the face screen and the
    /// session screen. Order matters: needing approval outranks everything.
    static func current(
        hasPendingApproval: Bool,
        isListening: Bool,
        isStreaming: Bool,
        isSpeaking: Bool
    ) -> HermesState {
        if hasPendingApproval { return .needsApproval }
        if isListening { return .listening }
        if isStreaming { return .thinking }
        if isSpeaking { return .speaking }
        return .idle
    }
}
