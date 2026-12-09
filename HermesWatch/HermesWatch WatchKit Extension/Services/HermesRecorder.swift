// HermesRecorder.swift
//
// "Tap, talk, send." watchOS has no Speech framework, so the watch records a
// short clip with AVAudioRecorder and posts it to the local STT bridge
// (bridge/stt_server.py), which transcribes it with faster-whisper on the Mac.
//
// Nothing goes to a third party: watch → your Mac → Whisper (local) → text.

import Foundation
import Combine
#if canImport(AVFoundation)
import AVFoundation
#endif

@MainActor
final class HermesRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var isTranscribing = false
    @Published private(set) var lastError: String?

    /// Final transcript, ready to send to Hermes.
    var onTranscript: ((String) -> Void)?

    #if canImport(AVFoundation)
    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var watchdog: Timer?
    private var watchdogTask: Task<Void, Never>?
    private var recordedSeconds: TimeInterval = 0
    private var lastVoiceAt: Date?

    /// AVAudioSession exists on watchOS/iOS but not macOS, so the session dance is
    /// isolated here — it also keeps the macOS typecheck green.
    private func configureRecordSession() throws {
        #if os(watchOS) || os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        do {
            try session.setCategory(.record, mode: .default, options: [.duckOthers])
            try session.setActive(true, options: [])
        } catch {
            // One retry after a full teardown — this fixes "worked once, then mic
            // unavailable", caused by the playback session still being active.
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers])
            try session.setActive(true, options: [])
        }
        #endif
    }

    private func releaseSession() {
        #if os(watchOS) || os(iOS)
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
    #endif

    var isBusy: Bool { isRecording || isTranscribing }

    func toggle() {
        if isRecording {
            stopAndTranscribe()
        } else {
            start()
        }
    }

    func cancel() {
        #if canImport(AVFoundation)
        recorder?.stop()
        recorder = nil
        #endif
        isRecording = false
    }

    // MARK: - Record

    private func start() {
        #if canImport(AVFoundation)
        lastError = nil

        // A previous playback (spoken reply) or recording can leave the audio
        // session active; switching straight to `.record` then fails with
        // "microphone unavailable". Tear it down first, then configure.
        do {
            try configureRecordSession()
        } catch {
            lastError = "Microphone unavailable: \(error.localizedDescription)"
            print("[HermesRecorder] session error: \(error)")
            return
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("utterance-\(Int(Date().timeIntervalSince1970)).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]

        guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else {
            lastError = "Couldn't start recording"
            return
        }
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            lastError = "Couldn't start recording"
            return
        }

        self.recorder = recorder
        self.fileURL = url
        isRecording = true
        recordedSeconds = 0
        startWatchdogs()
        HermesHapticService.shared.play(.notification)
        print("[HermesRecorder] recording → \(url.lastPathComponent)")
        #else
        lastError = "Audio recording isn't available on this platform"
        #endif
    }

    /// Auto-stop after a pause or after the maximum length, so a voice note can be
    /// a single tap ("talk, then stop talking").
    private func startWatchdogs() {
        watchdog?.invalidate()
        watchdog = nil
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let recorder = self.recorder, recorder.isRecording else { return }

                self.recordedSeconds += 0.2
                recorder.updateMeters()
                let power = recorder.averagePower(forChannel: 0)      // dBFS, -160…0
                let spoke = power > -35

                if spoke { self.lastVoiceAt = Date() }
                let silence = Date().timeIntervalSince(self.lastVoiceAt ?? Date())

                // Stop when: they've said something and then paused, or hit the cap.
                let paused = self.recordedSeconds > 1.0 && silence > 1.6
                let tooLong = self.recordedSeconds >= 45
                if paused || tooLong {
                    print("[HermesRecorder] auto-stop after \(Int(self.recordedSeconds))s (silence \(String(format: "%.1f", silence)))")
                    self.stopAndTranscribe()
                    return
                }
            }
        }
    }

    // MARK: - Transcribe

    private func stopAndTranscribe() {
        #if canImport(AVFoundation)
        watchdog?.invalidate()
        watchdog = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        // Hand the audio session back so playback (and the next recording) works.
        releaseSession()
        HermesHapticService.shared.play(.approval)

        guard let fileURL, let audio = try? Data(contentsOf: fileURL) else {
            lastError = "Recording was empty"
            return
        }
        guard !audio.isEmpty else {
            lastError = "Recording was empty"
            return
        }

        isTranscribing = true
        print("[HermesRecorder] uploading \(audio.count) bytes to \(Config.sttURL.absoluteString)")

        Task { [weak self] in
            guard let self else { return }
            var request = URLRequest(url: Config.sttURL)
            request.httpMethod = "POST"
            request.setValue("audio/m4a", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(Config.apiKey)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 60

            do {
                let (data, response) = try await URLSession.shared.upload(for: request, from: audio)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                guard http.statusCode == 200 else {
                    let body = String(data: data, encoding: .utf8) ?? ""
                    throw NSError(domain: "HermesRecorder", code: http.statusCode,
                                  userInfo: [NSLocalizedDescriptionKey: "STT \(http.statusCode): \(body.prefix(120))"])
                }
                struct Transcript: Decodable { let text: String }
                let transcript = try JSONDecoder().decode(Transcript.self, from: data)
                let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.isTranscribing = false
                guard !text.isEmpty else {
                    self.lastError = "Didn't catch that"
                    return
                }
                self.onTranscript?(text)
            } catch {
                self.isTranscribing = false
                self.lastError = "Transcription failed: \(error.localizedDescription)"
                print("[HermesRecorder] failed: \(error)")
            }
            try? FileManager.default.removeItem(at: fileURL)
        }
        #endif
    }
}
