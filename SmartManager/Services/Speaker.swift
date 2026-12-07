import AVFoundation

/// Голосове підтвердження («Додано: подзвонити мамі, завтра о 15:30»).
@MainActor
final class Speaker {
    static let shared = Speaker()
    private let synth = AVSpeechSynthesizer()

    func say(_ text: String, localeIdentifier: String) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: localeIdentifier)
            ?? AVSpeechSynthesisVoice(language: "ru-RU")
        synth.stopSpeaking(at: .immediate)
        synth.speak(utterance)
    }
}
