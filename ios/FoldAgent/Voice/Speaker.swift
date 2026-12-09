import Foundation
import AVFoundation

/// 답 읽기(TTS) — RunState.lastResult 가 바뀌면 Prefs.speakAnswers 일 때 한국어로 읽는다.
/// 속도 = Prefs.ttsRate(배), 길이 = Prefs.ttsLength(all | first)
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    @Published private(set) var speaking = false
    private let synth = AVSpeechSynthesizer()

    override init() { super.init(); synth.delegate = self }

    func speak(_ text: String, force: Bool = false) {
        guard force || Prefs.speakAnswers else { return }
        var t = Speaker.clean(text)
        if Prefs.ttsLength == "first" { t = Speaker.firstSentence(t) }
        guard !t.isEmpty else { return }
        stop()
        let u = AVSpeechUtterance(string: t)
        u.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        // 1배 = 시스템 기본 빠르기. 범위를 넘지 않게 자른다
        let r = Float(Prefs.ttsRate) * AVSpeechUtteranceDefaultSpeechRate
        u.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, r))
        speaking = true
        synth.speak(u)
    }

    func stop() { if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }; speaking = false }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = self.synth.isSpeaking }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = self.synth.isSpeaking }
    }

    /// 마크다운 기호·주소를 걷어 읽기 좋게
    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "```[\\s\\S]*?```", with: " (코드) ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\((https?://[^)]+)\\)", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "https?://\\S+", with: " 링크 ", options: .regularExpression)
        t = t.replacingOccurrences(of: "[*`#>]", with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func firstSentence(_ s: String) -> String {
        if let r = s.range(of: "[.!?。]\\s|\\n", options: .regularExpression) { return String(s[..<r.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines) }
        return s
    }
}
