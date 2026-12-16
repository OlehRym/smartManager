import AVFoundation
import Foundation
import Observation
import Speech

/// Живе розпізнавання мови з мікрофона.
/// Запис триває, доки користувач не натисне «Готово» (`stop()`).
/// Apple обмежує одну сесію розпізнавання (~1 хв або довга тиша) — тоді непомітно
/// починаємо нову сесію і дописуємо текст до вже розпізнаного.
@MainActor
@Observable
final class SpeechRecognizer {
    var transcript = ""
    var isRecording = false
    var errorMessage: String?
    /// Рівень гучності 0...1 для анімації.
    var level: Float = 0

    /// Викликається, коли запис завершився.
    @ObservationIgnored var onFinish: ((String) -> Void)?

    /// Автоматично зупиняти після паузи (за замовчуванням вимкнено — чекаємо кнопку «Готово»).
    @ObservationIgnored var autoStopOnSilence = false
    @ObservationIgnored var silenceTimeout: TimeInterval = 2.5

    private let audioEngine = AVAudioEngine()
    @ObservationIgnored private let requestBox = RequestBox()
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var finishTask: Task<Void, Never>?

    /// Текст із попередніх (уже завершених) сесій.
    @ObservationIgnored private var committedText = ""
    /// Текст поточної сесії.
    @ObservationIgnored private var segmentText = ""
    @ObservationIgnored private var segmentId = 0
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var finished = true
    @ObservationIgnored private var failedRestarts = 0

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
        committedText = ""
        segmentText = ""
        stopRequested = false
        finished = false
        failedRestarts = 0
        finishTask?.cancel()

        guard await requestAuthorization() else { finished = true; return }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
              recognizer.isAvailable else {
            errorMessage = "Розпізнавання для мови \(localeIdentifier) зараз недоступне."
            finished = true
            return
        }
        self.recognizer = recognizer

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format,
                             block: Self.makeTapBlock(box: requestBox, recognizer: self))

            beginSegment()
            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true
            restartSilenceTimer()
        } catch {
            errorMessage = "Не вдалося увімкнути мікрофон: \(error.localizedDescription)"
            cleanup()
            finished = true
        }
    }

    /// Кнопка «Готово»: зупинити запис і віддати результат.
    func stop() {
        guard isRecording else { return }
        stopRequested = true
        requestBox.request?.endAudio()
        stopEngine()
        isRecording = false
        level = 0
        silenceTask?.cancel()
        // Чекаємо фінальний результат від розпізнавача, але не довше 1.5 с.
        finishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.finish()
        }
    }

    /// Скасувати без результату.
    func cancel() {
        onFinish = nil
        stopRequested = true
        finished = true
        finishTask?.cancel()
        task?.cancel()
        cleanup()
    }

    // MARK: - Segments

    /// Нова сесія розпізнавання на тому ж мікрофоні.
    private func beginSegment() {
        guard let recognizer else { return }
        task?.cancel()
        segmentId += 1
        segmentText = ""

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = false
        request.taskHint = .dictation
        // Підказуємо розпізнавачу фрази про час — менше плутанини на кшталт «пів на» → «півна».
        request.contextualStrings = Self.contextualStrings
        requestBox.request = request

        task = recognizer.recognitionTask(
            with: request,
            resultHandler: Self.makeResultHandler(recognizer: self, segment: segmentId)
        )
    }

    private static let contextualStrings = [
        "нагадай", "будильник", "о пів на", "без чверті", "чверть на", "о годині",
        "ранку", "вечора", "дня", "ночі", "завтра", "післязавтра", "щодня", "по буднях",
        "напомни", "в половине", "без четверти", "утра", "вечера", "послезавтра",
    ]

    private func handle(segment: Int, text: String?, isFinal: Bool, error: Error?) {
        guard segment == segmentId, !finished else { return } // результат старої сесії

        if let text, !text.isEmpty {
            segmentText = text
            transcript = [committedText, segmentText].filter { !$0.isEmpty }.joined(separator: " ")
            failedRestarts = 0
            restartSilenceTimer()
        }

        guard isFinal || error != nil else { return }

        if stopRequested || !isRecording {
            finish()
            return
        }

        // Сесію завершив сам розпізнавач (ліміт часу / тиша) — продовжуємо запис.
        committedText = transcript
        segmentText = ""
        if text?.isEmpty ?? true, error != nil {
            failedRestarts += 1
        }
        if failedRestarts > 20 {
            errorMessage = "Розпізнавання мови недоступне. Перевірте інтернет."
            stop()
            return
        }
        beginSegment()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        finishTask?.cancel()
        cleanup()
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        onFinish?(text)
    }

    private func stopEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
    }

    private func cleanup() {
        silenceTask?.cancel()
        stopEngine()
        task?.finish()
        task = nil
        requestBox.request = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func restartSilenceTimer() {
        silenceTask?.cancel()
        guard autoStopOnSilence else { return }
        let timeout = transcript.isEmpty ? silenceTimeout * 3 : silenceTimeout
        silenceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isRecording else { return }
            self.stop()
        }
    }

    // MARK: - Background callbacks
    // Аудіо і розпізнавання викликають ці замикання на фонових потоках,
    // тому вони створюються поза MainActor і передають усе на головний потік.

    private nonisolated static func makeTapBlock(box: RequestBox, recognizer: SpeechRecognizer) -> AVAudioNodeTapBlock {
        return { [weak recognizer] buffer, _ in
            box.request?.append(buffer)
            guard let data = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var sum: Float = 0
            for i in 0..<count { sum += data[i] * data[i] }
            let level = min(1, sqrt(sum / Float(count)) * 12)
            DispatchQueue.main.async { recognizer?.level = level }
        }
    }

    private nonisolated static func makeResultHandler(recognizer: SpeechRecognizer, segment: Int)
        -> (SFSpeechRecognitionResult?, Error?) -> Void {
        return { [weak recognizer] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            DispatchQueue.main.async {
                recognizer?.handle(segment: segment, text: text, isFinal: isFinal, error: error)
            }
        }
    }
}

/// Потокобезпечне посилання на поточний запит: аудіо-потік пише в нього буфери,
/// а при зміні сесії ми підміняємо запит, не перевстановлюючи мікрофон.
final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _request: SFSpeechAudioBufferRecognitionRequest?

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.lock(); defer { lock.unlock() }; return _request }
        set { lock.lock(); _request = newValue; lock.unlock() }
    }
}
