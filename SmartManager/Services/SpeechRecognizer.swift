import AVFoundation
import Foundation
import Observation
import Speech

/// Живе розпізнавання мови з мікрофона. Автоматично зупиняється після паузи.
@MainActor
@Observable
final class SpeechRecognizer {
    var transcript = ""
    var isRecording = false
    var errorMessage: String?
    /// Рівень гучності 0...1 для анімації кнопки.
    var level: Float = 0

    /// Викликається, коли запис завершився (вручну або після паузи).
    @ObservationIgnored var onFinish: ((String) -> Void)?

    /// Через скільки секунд тиші зупиняти запис.
    var silenceTimeout: TimeInterval = 2.0

    private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var finished = false

    // MARK: - Permissions

    func requestAuthorization() async -> Bool {
        let speechStatus = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard speechStatus == .authorized else {
            errorMessage = "Немає доступу до розпізнавання мови. Увімкніть його в Параметрах."
            return false
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        if !mic {
            errorMessage = "Немає доступу до мікрофона. Увімкніть його в Параметрах."
        }
        return mic
    }

    // MARK: - Recording

    func start(localeIdentifier: String) async {
        guard !isRecording else { return }
        errorMessage = nil
        transcript = ""
        finished = false

        guard await requestAuthorization() else { return }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
              recognizer.isAvailable else {
            errorMessage = "Розпізнавання для мови \(localeIdentifier) зараз недоступне."
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = false
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = false // хмара точніша; офлайн підхопиться сам
            }
            self.request = request

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format,
                             block: Self.makeTapBlock(request: request, recognizer: self))

            audioEngine.prepare()
            try audioEngine.start()

            task = recognizer.recognitionTask(with: request, resultHandler: Self.makeResultHandler(recognizer: self))
            isRecording = true
            restartSilenceTimer()
        } catch {
            errorMessage = "Не вдалося увімкнути мікрофон: \(error.localizedDescription)"
            cleanup()
        }
    }

    /// Зупинити запис і віддати результат.
    func stop() {
        guard isRecording else { return }
        request?.endAudio()
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        isRecording = false
        level = 0
        silenceTask?.cancel()
        // Даємо розпізнавачу трохи часу на фінальний результат.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self?.finish()
        }
    }

    func cancel() {
        onFinish = nil
        finished = true
        task?.cancel()
        cleanup()
    }

    // MARK: - Private

    private func handle(text: String?, isFinal: Bool, error: Error?) {
        if let text, !text.isEmpty {
            transcript = text
            restartSilenceTimer()
        }
        if isFinal {
            finish()
        } else if error != nil, isRecording {
            stop()
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        cleanup()
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        onFinish?(text)
    }

    private func cleanup() {
        silenceTask?.cancel()
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        task?.finish()
        task = nil
        request = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func restartSilenceTimer() {
        silenceTask?.cancel()
        let timeout = transcript.isEmpty ? silenceTimeout * 3 : silenceTimeout
        silenceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isRecording else { return }
            self.stop()
        }
    }

    // Замикання створюються поза MainActor: аудіо і розпізнавання викликають їх
    // на фонових потоках, тож усе, що стосується стану, перекидаємо на головний.

    private nonisolated static func makeTapBlock(request: SFSpeechAudioBufferRecognitionRequest,
                                                 recognizer: SpeechRecognizer) -> AVAudioNodeTapBlock {
        return { [weak recognizer] buffer, _ in
            request.append(buffer)
            guard let data = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var sum: Float = 0
            for i in 0..<count { sum += data[i] * data[i] }
            let rms = sqrt(sum / Float(count))
            let level = min(1, rms * 12)
            DispatchQueue.main.async { recognizer?.level = level }
        }
    }

    private nonisolated static func makeResultHandler(recognizer: SpeechRecognizer)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        return { [weak recognizer] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            DispatchQueue.main.async {
                recognizer?.handle(text: text, isFinal: isFinal, error: error)
            }
        }
    }
}
