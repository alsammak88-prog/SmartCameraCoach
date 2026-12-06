import AVFoundation
import Combine
import Foundation
import Speech

/// Spoken guidance, and a shutter that listens for "صوّر" / "shoot".
/// Both are off until turned on in Settings.
final class VoiceCoach: NSObject, ObservableObject {

    @Published private(set) var listening = false
    /// Called on the main queue when the shutter word is heard.
    var onShutter: (() -> Void)?

    private let synth = AVSpeechSynthesizer()
    private var lastSpoken = ""
    private var lastSpokenAt = Date.distantPast

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var lastShutter = Date.distantPast
    private var restartWork: DispatchWorkItem?
    /// Each recognition gets a number, so late callbacks from a stopped one are ignored.
    private var generation = 0

    private static let shutterWords = ["صور", "صوّر", "سور", "صوري", "cheese", "shoot", "capture", "snap", "photo"]

    // MARK: - Speaking

    /// Says a line, unless the same line was said in the last few seconds.
    func say(_ text: String, english: Bool = false) {
        guard UserDefaults.standard.bool(forKey: "voiceGuide") else { return }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if line == lastSpoken && Date().timeIntervalSince(lastSpokenAt) < 8 { return }
        lastSpoken = line
        lastSpokenAt = Date()
        prepareAudio()
        let utterance = AVSpeechUtterance(string: line)
        let arabic = !english && UserDefaults.standard.string(forKey: "language") == "ar"
        utterance.voice = AVSpeechSynthesisVoice(language: arabic ? "ar-SA" : "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }
        synth.speak(utterance)
    }

    // MARK: - Voice shutter

    func startListening() {
        guard UserDefaults.standard.bool(forKey: "voiceShutter"), !listening else { return }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            guard status == .authorized else { return }
            AVAudioApplication.requestRecordPermission { granted in
                guard granted else { return }
                DispatchQueue.main.async { self?.beginRecognition() }
            }
        }
    }

    func stopListening() {
        generation += 1
        restartWork?.cancel()
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        listening = false
    }

    private func beginRecognition() {
        stopListening()
        let arabic = UserDefaults.standard.string(forKey: "language") == "ar"
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: arabic ? "ar-SA" : "en-US"))
            ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else { return }
        self.recognizer = recognizer

        prepareAudio()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); return }
        listening = true
        let gen = generation

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString.lowercased()
            let finished = error != nil || result?.isFinal == true
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if let text, let last = text.split(separator: " ").last.map(String.init),
                   Self.shutterWords.contains(where: { last.contains($0) }) {
                    self.heard()
                } else if finished {
                    self.scheduleRestart(after: 1)
                }
            }
        }
        // Recognition stops by itself after about a minute: start a fresh one before.
        scheduleRestart(after: 50)
    }

    private func heard() {
        guard Date().timeIntervalSince(lastShutter) > 2 else { return }
        lastShutter = Date()
        onShutter?()
        // Start over so the same word is not counted twice.
        scheduleRestart(after: 0.3)
    }

    private func scheduleRestart(after seconds: Double) {
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, UserDefaults.standard.bool(forKey: "voiceShutter") else {
                self?.stopListening()
                return
            }
            self.beginRecognition()
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Play and record together, mixed with other audio, through the speaker.
    private func prepareAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default,
                                 options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try? session.setActive(true, options: [])
    }
}
