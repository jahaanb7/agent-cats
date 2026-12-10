import AVFoundation
import Foundation
import Speech

/// Push-to-talk dictation with Apple's Speech framework. Uses on-device recognition when the Mac
/// supports it for the language, so audio stays local.
final class Dictation: ObservableObject {
    enum State: Equatable { case idle, listening, denied(String) }
    @Published private(set) var state: State = .idle

    /// Live partial text while listening.
    var onText: ((String) -> Void)?
    /// Final text when listening ends.
    var onFinish: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var gen = 0

    var isListening: Bool { state == .listening }

    func toggle() { isListening ? stop() : start() }

    func start() {
        guard !isListening else { return }
        SFSpeechRecognizer.requestAuthorization { [weak self] speech in
            DispatchQueue.main.async {
                guard let self else { return }
                guard speech == .authorized else {
                    self.state = .denied("Allow Agent Cats under System Settings › Privacy & Security › Speech Recognition."); return
                }
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        guard granted else {
                            self.state = .denied("Allow Agent Cats under System Settings › Privacy & Security › Microphone."); return
                        }
                        self.begin()
                    }
                }
            }
        }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else { state = .denied("Speech recognition isn't available right now."); return }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        // Agent Cats promises no network calls, so never fall back to Apple's servers.
        guard recognizer.supportsOnDeviceRecognition else {
            state = .denied("On-device speech isn't available for this language on this Mac, so voice is off. Turn on Dictation in System Settings › Keyboard.")
            return
        }
        req.requiresOnDeviceRecognition = true
        gen += 1; let mine = gen
        latest = ""
        request = req
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { state = .denied("No microphone found."); return }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buf, _ in req?.append(buf) }
        do { engine.prepare(); try engine.start() } catch {
            input.removeTap(onBus: 0); state = .denied("Couldn't start the microphone."); return
        }
        state = .listening
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, mine == self.gen else { return }
                if let result {
                    self.latest = result.bestTranscription.formattedString
                    self.onText?(self.latest)
                    if result.isFinal { self.finish() }
                } else if error != nil { self.finish() }
            }
        }
        // Safety stop: never leave the mic open for more than a minute.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            if self?.gen == mine, self?.isListening == true { self?.stop() }
        }
    }

    /// Ends the recording; the recognizer then delivers the final text.
    func stop() {
        guard isListening else { return }
        let mine = gen
        engine.stop(); engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        // If the recognizer never reports a final result, finish with what we have.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.gen == mine, self?.isListening == true { self?.finish() }
        }
    }

    private func finish() {
        guard isListening else { return }
        gen += 1
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        task?.cancel(); task = nil; request = nil
        state = .idle
        onFinish?(latest)
    }

    /// Drop everything without delivering text (bubble closed, cat changed).
    func cancel() {
        guard isListening else { state = .idle; return }
        gen += 1
        if engine.isRunning { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio(); task?.cancel(); task = nil; request = nil
        state = .idle
    }
}
