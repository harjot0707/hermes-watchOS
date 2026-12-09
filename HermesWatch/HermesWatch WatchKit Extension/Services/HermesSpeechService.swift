// HermesSpeechService.swift
//
// Speaking replies. Two engines, one interface:
//
//   • Mac  — POST /speak to the local bridge, which synthesises with Kokoro
//            (neural, offline on the Mac) and returns audio; the watch plays it.
//            Natural, but needs the Mac reachable.
//   • Watch — AVSpeechSynthesizer, on-device, instant, works anywhere.
//
// `say(_:source:macVoice:)` picks per AppSettings; on failure it falls back to
// the watch voice rather than going silent.

import Foundation
import Combine
#if canImport(AVFoundation)
import AVFoundation
#endif

@MainActor
final class HermesSpeechService: ObservableObject {
    @Published private(set) var isSpeaking = false
    @Published private(set) var lastSpoken: String?
    @Published private(set) var lastError: String?

    /// True while the Mac is synthesising (the wearer sees a "preparing" beat).
    @Published private(set) var isPreparingVoice = false

    /// Identifier from AppSettings; empty means "pick automatically".
    var preferredVoiceIdentifier: String = ""

    #if canImport(AVFoundation)
    private let synthesizer = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var speechDelegate: SpeechDelegateProxy?
    private var playerDelegate: PlayerDelegateProxy?
    private var playbackWatchdog: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    #endif

    init() {
        #if canImport(AVFoundation)
        let speech = SpeechDelegateProxy()
        speech.onFinish = { [weak self] in
            Task { @MainActor in self?.isSpeaking = false }
        }
        speechDelegate = speech
        synthesizer.delegate = speech

        let audio = PlayerDelegateProxy()
        audio.onFinish = { [weak self] in
            Task { @MainActor in
                self?.isSpeaking = false
                self?.player = nil
            }
        }
        playerDelegate = audio

        // A phone call, a Siri request or the wrist dropping silences playback
        // without telling AVAudioPlayer to finish. Without this, the UI sat on
        // "Speaking" forever — the "voice comes, then disappears" bug.
        #if os(watchOS) || os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    print("[HermesSpeech] interrupted — pausing")
                    self.player?.pause()
                case .ended:
                    print("[HermesSpeech] interruption ended — resuming")
                    if let player = self.player {
                        try? AVAudioSession.sharedInstance().setActive(true, options: [])
                        player.play()
                        self.isSpeaking = player.isPlaying
                    }
                @unknown default:
                    break
                }
            }
        }
        #endif
        #endif
    }

    // MARK: - Public API

    /// Speak according to the wearer's chosen source, with automatic fallback.
    func say(_ text: String, source: AppSettings.TTSSource, macVoice: String) async {
        let clean = Self.speakable(text)
        guard !clean.isEmpty else { return }

        guard source != .watch else {
            speak(clean)
            return
        }

        isPreparingVoice = true
        defer { isPreparingVoice = false }

        do {
            let audio = try await fetchAudio(clean, voice: macVoice)
            try play(audio)
            print("[HermesSpeech] played \(audio.count) bytes from Mac (\(macVoice))")
        } catch {
            print("[HermesSpeech] Mac voice failed (\(error)) — using watch voice")
            lastError = nil            // the fallback is not a user-facing error
            speak(clean)
        }
    }

    /// On-watch synthesis.
    func speak(_ text: String) {
        let clean = Self.speakable(text)
        guard !clean.isEmpty else { return }
        lastSpoken = clean

        #if canImport(AVFoundation)
        stop()

        #if os(watchOS) || os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true, options: [])
        } catch {
            print("[HermesSpeech] audio session failed: \(error)")
        }
        #endif

        let utterance = AVSpeechUtterance(string: clean)
        if !preferredVoiceIdentifier.isEmpty,
           let chosen = AVSpeechSynthesisVoice(identifier: preferredVoiceIdentifier) {
            utterance.voice = chosen
        } else if let best = AppSettings.bestAvailableVoiceIdentifier(),
                  let voice = AVSpeechSynthesisVoice(identifier: best) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        isSpeaking = true
        print("[HermesSpeech] speaking \(clean.count) chars with \(utterance.voice?.name ?? "default")")
        HermesHapticService.shared.play(.notification)
        synthesizer.speak(utterance)
        #endif
    }

    /// Watches playback and recovers from a silent stall: if the player stops
    /// before the end of the clip (the system can pause it when the wrist drops),
    /// resume from where it stopped; after three failures, stop claiming to speak.
    private func startPlaybackWatchdog() {
        playbackWatchdog?.cancel()
        playbackWatchdog = Task { @MainActor [weak self] in
            var resumes = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, let player = self.player else { return }

                if player.isPlaying { continue }

                let remaining = player.duration - player.currentTime
                if remaining > 0.4, resumes < 3 {
                    resumes += 1
                    print("[HermesSpeech] playback stalled at "
                          + "\(String(format: "%.2f", player.currentTime))s "
                          + "(\(String(format: "%.2f", remaining))s left) — resuming #\(resumes)")
                    try? AVAudioSession.sharedInstance().setActive(true, options: [])
                    player.play()
                } else {
                    print("[HermesSpeech] playback ended at "
                          + "\(String(format: "%.2f", player.currentTime))s")
                    self.isSpeaking = false
                    return
                }
            }
        }
    }

    func stop() {
        #if canImport(AVFoundation)
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        playbackWatchdog?.cancel()
        playbackWatchdog = nil
        player?.stop()
        player = nil
        #endif
        isSpeaking = false
    }

    // MARK: - Mac engine

    private func fetchAudio(_ text: String, voice: String) async throws -> Data {
        var request = URLRequest(url: Config.ttsURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(Config.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "voice": voice])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            throw NSError(domain: "HermesSpeech", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "voice bridge \(http.statusCode)"])
        }
        guard data.count > 500 else {
            throw NSError(domain: "HermesSpeech", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "voice bridge returned no audio"])
        }
        return data
    }

    private func play(_ data: Data) throws {
        #if canImport(AVFoundation)
        #if os(watchOS) || os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try session.setActive(true, options: [])
        #endif

        player?.stop()
        let player = try AVAudioPlayer(data: data)
        player.delegate = playerDelegate
        player.prepareToPlay()
        self.player = player
        isSpeaking = true
        HermesHapticService.shared.play(.notification)
        print("[HermesSpeech] playing \(String(format: "%.2f", player.duration))s of audio, \(data.count) bytes")
        player.play()
        startPlaybackWatchdog()
        #endif
    }

    /// Strip the Markdown that reads badly out loud.
    static func speakable(_ text: String) -> String {
        var output = text
        for token in ["```", "**", "__", "`", "###", "##", "#", "> ", "- "] {
            output = output.replacingOccurrences(of: token, with: "")
        }
        let collapsed = output
            .replacingOccurrences(of: "\n\n", with: ". ")
            .replacingOccurrences(of: "\n", with: ", ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed
    }
}

#if canImport(AVFoundation)
final class SpeechDelegateProxy: NSObject, AVSpeechSynthesizerDelegate {
    var onFinish: (() -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish?()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish?()
    }
}

final class PlayerDelegateProxy: NSObject, AVAudioPlayerDelegate {
    var onFinish: (() -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        onFinish?()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        onFinish?()
    }
}
#endif
