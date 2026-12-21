import Foundation
import Speech
import AVFoundation
import UIKit

/// 음성 입력 — 안드로이드 VoiceInput.kt 방식. 누르면 시작(start), 한 번 더 누르면 끝(finish).
/// 그 사이 인식이 침묵으로 끊겨도 들은 조각을 모아 두고 다시 듣는다.
/// 온디바이스 인식(requiresOnDeviceRecognition)만 쓴다 — 안 되면 그 사실을 알리고 서버 인식으로 내려가지 않는다(사용자 결정 7).
/// 모든 호출·콜백은 메인 스레드.
@MainActor
final class VoiceInput: ObservableObject {
    static let shared = VoiceInput()

    /// 듣기 세션이 진행 중인가(시작 ~ 제출/취소)
    @Published private(set) var active = false
    /// 엔진이 말을 받을 준비가 됐나(오디오 탭이 붙음)
    @Published private(set) var ready = false
    /// 「다 말했다」를 받고 마지막 결과를 기다리는 중
    @Published private(set) var finishing = false
    /// 지금까지 들은 글(모은 조각 + 듣는 중인 조각)
    @Published private(set) var transcript = ""
    /// 마지막 오류·안내 한 줄(화면에 보인다)
    @Published var notice: String?
    /// 지금 듣는 말이 어느 입력줄 것인가 — home · room · quick
    @Published private(set) var target = ""

    private var onFinal: ((String, JSON) -> Void)?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var segments: [String] = []
    private var partial = ""
    private var alts: [String] = []
    private var errors: [JSON] = []
    private var fallback: DispatchWorkItem?
    private var gen = 0                // 옛 인식 작업에서 늦게 온 결과를 거르는 세대 번호

    var onDeviceAvailable: Bool { recognizer?.supportsOnDeviceRecognition == true }

    private func setListening(_ on: Bool) { RunState.shared.listening = on }

    /// 듣기 세션 시작. 권한이 없으면 먼저 묻는다.
    func start(target: String, onFinal: @escaping (String, JSON) -> Void) {
        if active { return }
        notice = nil
        guard let r = recognizer else { notice = "한국어 음성 인식을 쓸 수 없어요 — 글로 써 주세요"; return }
        guard r.supportsOnDeviceRecognition else {
            notice = "이 기기에서 한국어 온디바이스 인식을 쓸 수 없어요(설정 › 일반 › 키보드 › 받아쓰기에서 한국어를 받아 두세요). 서버 인식은 쓰지 않아요 — 글로 써 주세요"
            return
        }
        Task { @MainActor in
            guard await self.permissions() else {
                self.notice = "마이크·음성 인식 권한이 없어 들을 수 없어요 — 설정 › 폴드 에이전트에서 켜 주세요"; return
            }
            self.target = target; self.onFinal = onFinal
            self.segments = []; self.partial = ""; self.alts = []; self.errors = []
            self.transcript = ""; self.active = true; self.finishing = false
            self.setListening(true)
            self.listen()
        }
    }

    private func permissions() async -> Bool {
        let speech: Bool = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    /// 한 번의 청취. 인식 작업이 침묵·시간 한도로 끝나면 조각을 모으고 다시 부른다.
    private func listen() {
        guard active, !finishing, let r = recognizer else { return }
        gen += 1; let myGen = gen
        ready = false
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        req.addsPunctuation = true
        // 지식 노트 「음성 인식 힌트」로 고유명사 쪽으로 기울인다(동네·가게 이름이 비슷한 일반어로 새는 것 방지)
        req.contextualStrings = VoiceInput.biasTerms()
        request = req
        do {
            let s = AVAudioSession.sharedInstance()
            // 실행 중 무음 오디오(Agent 갈래)를 끊지 않게 섞어 쓴다
            try s.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth])
            try s.setActive(true, options: [])
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            let fmt = input.outputFormat(forBus: 0)
            guard fmt.sampleRate > 0 else { fail("마이크를 열 수 없어요"); return }
            input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { buf, _ in req.append(buf) }
            engine.prepare()
            if !engine.isRunning { try engine.start() }
        } catch { fail("마이크를 열 수 없어요(\(error.localizedDescription))"); return }
        ready = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        task = r.recognitionTask(with: req) { [weak self] res, err in
            DispatchQueue.main.async { self?.handle(res, err, myGen) }
        }
    }

    private func handle(_ res: SFSpeechRecognitionResult?, _ err: Error?, _ g: Int) {
        guard g == gen, active else { return }
        if let res {
            partial = res.bestTranscription.formattedString
            if res.isFinal {
                if !partial.trimmingCharacters(in: .whitespaces).isEmpty {
                    segments.append(partial); alts = res.transcriptions.prefix(5).map(\.formattedString)
                }
                partial = ""
                transcript = joined()
                if finishing { submit() } else { relisten() }
                return
            }
            transcript = joined()
        }
        if let err {
            let code = (err as NSError).code
            errors.append(["code": code, "onDevice": true])
            if finishing { submit(); return }
            if !partial.isEmpty { segments.append(partial); partial = "" }
            // 침묵·끊김은 정상 — 계속 듣는다(같은 오류가 이어지면 그만)
            if errors.count > 8 { fail("음성 인식이 계속 실패해요(\(code)) — 다시 눌러 주세요"); return }
            relisten()
        }
    }

    private func relisten() {
        guard active, !finishing else { return }
        task?.cancel(); task = nil; request?.endAudio(); request = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.listen() }
    }

    private func joined() -> String { (segments + (partial.isEmpty ? [] : [partial])).joined(separator: " ").trimmingCharacters(in: .whitespaces) }

    /// 「다 말했다」 — 마지막 조각의 최종 결과를 받고 onFinal. 2.5초 안에 안 오면 모은 것으로.
    func finish() {
        guard active, !finishing else { return }
        finishing = true
        request?.endAudio()
        let w = DispatchWorkItem { [weak self] in self?.submit() }
        fallback = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: w)
    }

    func cancel() {
        guard active else { return }
        stopEngine()
        active = false; finishing = false; target = ""; onFinal = nil
        setListening(false)
    }

    private func submit() {
        guard active else { return }
        if !partial.isEmpty { segments.append(partial); partial = "" }
        let text = joined()
        let cb = onFinal
        let meta: JSON = ["onDevice": true, "segments": segments, "alternatives": alts, "errors": errors]
        stopEngine()
        active = false; finishing = false; target = ""; onFinal = nil
        setListening(false)
        if text.isEmpty { notice = "못 알아들었어요 — 다시 말하거나 글로 써 주세요" }
        cb?(text, meta)
    }

    private func fail(_ msg: String) {
        notice = msg
        stopEngine()
        active = false; finishing = false; target = ""; onFinal = nil
        setListening(false)
    }

    private func stopEngine() {
        fallback?.cancel(); fallback = nil
        gen += 1
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        ready = false
        // 세션은 끄지 않는다 — 실행 중 무음 오디오(Agent 갈래)가 같은 세션을 쓴다
    }

    /// knowledge.md 의 「## 음성 인식 힌트」 아래 「- 가, 나 · 다」 줄(안드로이드 Knowledge.biasTerms 와 같은 규칙, 100개까지)
    static func biasTerms() -> [String] {
        guard let s = try? String(contentsOf: Paths.files.appendingPathComponent("knowledge.md"), encoding: .utf8) else { return [] }
        let lines = s.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("## 음성 인식 힌트") }) else { return [] }
        var out: [String] = []
        for l in lines[(start + 1)...] {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("## ") { break }
            guard t.hasPrefix("-") else { continue }
            for p in t.dropFirst().split(whereSeparator: { $0 == "," || $0 == "·" }) {
                let w = p.trimmingCharacters(in: .whitespaces)
                if !w.isEmpty && !out.contains(w) { out.append(w) }
            }
        }
        return Array(out.prefix(100))
    }
}
