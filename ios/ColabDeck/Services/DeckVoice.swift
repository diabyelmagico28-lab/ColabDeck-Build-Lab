import SwiftUI
import Speech
import AVFoundation

@MainActor
final class DeckVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var recording = false
    @Published private(set) var speaking = false
    @Published private(set) var authorizing = false
    @Published var notice: String?
    private let speaker = AVSpeechSynthesizer()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var resume: (() -> Void)?
    private var generation = UUID()
    private var utterance: AVSpeechUtterance?
    private var timeout: Task<Void, Never>?

    override init() {
        super.init()
        speaker.delegate = self
    }

    deinit {
        timeout?.cancel()
        task?.cancel()
    }

    func dictate(_ draft: Binding<String>, language: String, session: SessionManager) {
        stopAll()
        let ticket = generation
        authorizing = true
        Task { @MainActor in
            defer { if ticket == generation { authorizing = false } }
            let status: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard generation == ticket else { return }
            guard status == .authorized else { notice = "اسمح بالتعرّف على الكلام من إعدادات الخصوصية."; return }
            let permission: Bool = await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            }
            guard generation == ticket else { return }
            guard permission else { notice = "اسمح بالميكروفون من إعدادات التطبيق."; return }
            let chosen = SFSpeechRecognizer(locale: Locale(identifier: language))
            let fallback = language.hasPrefix("ar") ? SFSpeechRecognizer(locale: Locale(identifier: "ar-SA")) : nil
            guard let speech = chosen ?? fallback, speech.isAvailable else {
                notice = "الإملاء غير متاح الآن. جرّب لغة أخرى أو راجع الاتصال."
                return
            }
            recognizer = speech
            let audio = AVAudioSession.sharedInstance()
            let wasActive = session.backgroundService.isRunning
            if wasActive { session.backgroundService.stop() }
            var dictationStarted = false
            resume = { [weak session] in
                try? audio.setActive(false, options: .notifyOthersOnDeactivation)
                if wasActive, let session, session.keepAliveEnabled, dictationStarted {
                    session.backgroundService.start()
                }
            }
            do {
                try audio.setCategory(.record, mode: .measurement)
                try audio.setActive(true)
                let input = AVAudioEngine()
                let node = input.inputNode
                let format = node.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else {
                    if wasActive, session.keepAliveEnabled { dictationStarted = true }
                    stopAll()
                    notice = "تعذّر الوصول للميكروفون."
                    return
                }
                let buffer = SFSpeechAudioBufferRecognitionRequest()
                buffer.shouldReportPartialResults = true
                buffer.requiresOnDeviceRecognition = speech.supportsOnDeviceRecognition
                request = buffer
                let base = draft.wrappedValue
                node.installTap(onBus: 0, bufferSize: 1024, format: format) { sample, _ in
                    buffer.append(sample)
                }
                engine = input
                recording = true
                task = speech.recognitionTask(with: buffer) { [weak self] result, error in
                    let text = result?.bestTranscription.formattedString
                    let final = result?.isFinal == true
                    let failure = error?.localizedDescription
                    Task { @MainActor in
                        guard let self, self.generation == ticket else { return }
                        if let text, !text.isEmpty {
                            draft.wrappedValue = base + (base.isEmpty ? "" : " ") + text
                        }
                        if final || failure != nil {
                            self.stopAll()
                            if let failure, !final { self.notice = failure }
                        }
                    }
                }
                input.prepare()
                try input.start()
                dictationStarted = true
                timeout = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(55))
                    if !Task.isCancelled, self?.generation == ticket { self?.stopAll() }
                }
            } catch {
                // Only restart keep-alive if audio session can safely be deactivated without fighting a failed input route
                if (error as NSError).domain != AVFoundationErrorDomain {
                    dictationStarted = wasActive
                }
                stopAll()
                notice = error.localizedDescription
            }
        }
    }

    func speak(_ text: String, language: String, identifier: String, speed: Double) {
        stopAll()
        guard !text.isEmpty else { return }
        let line = AVSpeechUtterance(string: text)
        line.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate,
                        AVSpeechUtteranceDefaultSpeechRate * Float(speed)))
        let preferred = identifier.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: identifier)
        let matching = preferred?.language.prefix(2) == language.prefix(2) ? preferred : nil
        line.voice = matching ?? AVSpeechSynthesisVoice(language: language) ?? (language.hasPrefix("ar") ? AVSpeechSynthesisVoice(language: "ar-SA") : nil)
        speaker.delegate = self
        utterance = line
        speaking = true
        speaker.speak(line)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            if self?.utterance === utterance { self?.speaking = false; self?.utterance = nil }
        }
    }

    func stopAll() {
        generation = UUID()
        timeout?.cancel()
        timeout = nil
        authorizing = false
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
        recording = false
        resume?()
        resume = nil
        if speaking { speaker.stopSpeaking(at: .immediate) }
        speaking = false
        utterance = nil
    }
}
