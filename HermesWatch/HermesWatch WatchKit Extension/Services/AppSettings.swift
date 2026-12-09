// AppSettings.swift
//
// Small, persisted preferences: silent (text-only) mode and the chosen voice.

import Foundation
import Combine
#if canImport(AVFoundation)
import AVFoundation
#endif

@MainActor
final class AppSettings: ObservableObject {

    /// True = never speak replies; you still talk, but answers arrive as text.
    /// For trains, offices, anywhere you'd rather not have a voice in your ear.
    @Published var textOnly: Bool {
        didSet { UserDefaults.standard.set(textOnly, forKey: Keys.textOnly) }
    }

    /// Chosen AVSpeechSynthesisVoice identifier; empty = automatic best.
    @Published var voiceIdentifier: String {
        didSet { UserDefaults.standard.set(voiceIdentifier, forKey: Keys.voice) }
    }

    /// Where the voice is generated.
    enum TTSSource: String, CaseIterable, Identifiable {
        case automatic, mac, watch
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: return "Auto"
            case .mac: return "Mac"
            case .watch: return "Watch"
            }
        }
        var detail: String {
            switch self {
            case .automatic: return "Mac voice, on-watch fallback"
            case .mac: return "Neural voice from the Mac"
            case .watch: return "On-watch voice, works offline"
            }
        }
    }

    @Published var ttsSource: TTSSource {
        didSet { UserDefaults.standard.set(ttsSource.rawValue, forKey: Keys.ttsSource) }
    }

    /// Mac voice name from the bridge's /voices list; empty = best installed.
    @Published var macVoice: String {
        didSet { UserDefaults.standard.set(macVoice, forKey: Keys.macVoice) }
    }

    /// Model id sent with every request; empty means "server default".
    @Published var modelName: String {
        didSet { UserDefaults.standard.set(modelName, forKey: Keys.model) }
    }

    /// Read by the API clients, which are structs without an environment.
    static var requestedModel: String {
        UserDefaults.standard.string(forKey: "hermes.model") ?? ""
    }


    private enum Keys {
        static let textOnly = "hermes.textOnly"
        static let voice = "hermes.voiceIdentifier"
        static let ttsSource = "hermes.ttsSource"
        static let macVoice = "hermes.macVoice"
        static let model = "hermes.model"
    }

    init() {
        self.textOnly = UserDefaults.standard.bool(forKey: Keys.textOnly)
        self.voiceIdentifier = UserDefaults.standard.string(forKey: Keys.voice) ?? ""
        self.ttsSource = TTSSource(rawValue: UserDefaults.standard.string(forKey: Keys.ttsSource) ?? "") ?? .automatic
        self.macVoice = UserDefaults.standard.string(forKey: Keys.macVoice) ?? ""
        self.modelName = UserDefaults.standard.string(forKey: Keys.model) ?? ""
    }

    /// Automatic choice: the most natural English voice installed on this watch.
    var effectiveVoiceIdentifier: String {
        if !voiceIdentifier.isEmpty { return voiceIdentifier }
        return Self.bestAvailableVoiceIdentifier() ?? ""
    }

    static func bestAvailableVoiceIdentifier() -> String? {
        #if canImport(AVFoundation)
        let english = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }

        // Prefer premium > enhanced > default, then voices that read naturally.
        func score(_ voice: AVSpeechSynthesisVoice) -> Int {
            var value = 0
            switch voice.quality {
            case .premium: value += 300
            case .enhanced: value += 200
            default: value += 100
            }
            let name = voice.name.lowercased()
            for preferred in ["ava", "zoe", "samantha", "serena", "allison", "siri", "karen", "moira"] {
                if name.contains(preferred) { value += 20; break }
            }
            return value
        }

        return english.max(by: { score($0) < score($1) })?.identifier
        #else
        return nil
        #endif
    }

    /// Voices worth showing in the picker, best first.
    static func selectableVoices() -> [AVSpeechSynthesisVoice] {
        #if canImport(AVFoundation)
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") }
            .sorted { lhs, rhs in
                if lhs.quality != rhs.quality { return lhs.quality.rawValue > rhs.quality.rawValue }
                return lhs.name < rhs.name
            }
        #else
        return []
        #endif
    }
}
