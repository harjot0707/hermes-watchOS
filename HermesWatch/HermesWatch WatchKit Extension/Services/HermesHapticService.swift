// HermesHapticService.swift
//
// Provides haptic feedback patterns for different Hermes events.
// Uses the Apple Watch Taptic Engine (WKInterfaceDevice).
//
// Guarded with canImport(WatchKit) so the file also typechecks off-device
// (e.g. against the macOS SDK in CI) as a no-op.

import Foundation
#if canImport(WatchKit)
import WatchKit
#endif

enum HapticPattern {
    case approval       // Sharp, positive click
    case denial         // Negative buzz
    case taskReceived   // Double tap pattern
    case notification   // Gentle pulse
    case heartbeat      // Subtle tick
    case success        // Strong positive feedback
    case error          // Error buzz pattern
    case actionRequired // Urgent: approve/reject needed
}

final class HermesHapticService {
    static let shared = HermesHapticService()

    private init() {}

    func play(_ pattern: HapticPattern) {
        guard Config.hapticsEnabled else { return }

        #if canImport(WatchKit)
        let device = WKInterfaceDevice.current()

        switch pattern {
        case .taskReceived:
            // Double tap
            device.play(.click)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                device.play(.click)
            }
        case .approval, .success:
            device.play(.success)
        case .denial, .error:
            device.play(.failure)
        case .notification, .heartbeat:
            device.play(.click)
        case .actionRequired:
            // Urgent: two strong pulses so it reads through a sleeve.
            device.play(.notification)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                device.play(.retry)
            }
        }
        #endif
    }
}
