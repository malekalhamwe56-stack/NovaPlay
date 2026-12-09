import AVFoundation

/// الدبلجة: ينطق الترجمة العربية بصوت طبيعي، ويخفض صوت اللعبة أثناء الكلام.
final class ArabicDubber: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var queued = 0
    var onSpeakingChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    /// الأصوات العربية المثبتة، الأعلى جودة أولًا.
    static var arabicVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("ar") }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    private var voice: AVSpeechSynthesisVoice? {
        let id = AppSettings.shared.current.dubVoiceID
        if !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) { return v }
        return Self.arabicVoices.first ?? AVSpeechSynthesisVoice(language: "ar-SA")
    }

    func speak(_ text: String) {
        // إذا تراكمت الجمل، نقفز لأحدث جملة حتى تبقى الدبلجة متزامنة مع اللعبة
        if queued >= 2 {
            synth.stopSpeaking(at: .word)
            queued = 0
        }
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        u.rate = Float(AppSettings.shared.current.dubRate)
        u.pitchMultiplier = 1.0
        u.preUtteranceDelay = 0
        u.postUtteranceDelay = 0.05
        queued += 1
        onSpeakingChanged?(true)
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        queued = 0
        onSpeakingChanged?(false)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { finished() }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { finished() }

    private func finished() {
        DispatchQueue.main.async {
            self.queued = max(0, self.queued - 1)
            if self.queued == 0 { self.onSpeakingChanged?(false) }
        }
    }
}
