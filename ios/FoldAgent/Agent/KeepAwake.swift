import Foundation
import AVFoundation

/// 실행 중에만 무음 오디오로 앱을 깨워 둔다(안드로이드 KeepAwake 자리).
/// 실측(ios/Probe/RESULTS.md, 2026-11-08): 뒤로 가면 아무것도 안 할 때 17~30초에 멈췄고, 무음 오디오(.playback + mixWithOthers)면 3분 내내 살아 있었다.
/// 통화·일부 동영상 앱이 오디오를 독점하면 끊길 수 있다 → interruptionNotification 에서 다시 켜고 기록에 남긴다.
final class KeepAwake {
    static let shared = KeepAwake()

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var observer: NSObjectProtocol?
    private var on = false
    private let lock = NSLock()
    /// 끊김·다시 켬을 실행 기록에 남기는 곳(실행마다 Agent 가 바꿔 끼운다)
    var onEvent: ((String, JSON) -> Void)?

    func start() {
        lock.lock(); defer { lock.unlock() }
        if on { return }
        on = true
        startEngine()
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let self else { return }
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) ?? .began
            self.onEvent?("audio_interrupt", ["phase": type == .began ? "began" : "ended"])
            faLog.info("audio interrupt \(type == .began ? "began" : "ended", privacy: .public)")
            if type == .ended {
                self.lock.lock(); let still = self.on; self.lock.unlock()
                if still { self.restart() }
            }
        }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        if !on { return }
        on = false
        if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        player?.stop(); engine?.stop()
        player = nil; engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func restart() {
        lock.lock(); defer { lock.unlock() }
        player?.stop(); engine?.stop(); player = nil; engine = nil
        startEngine()
        onEvent?("audio_interrupt", ["phase": "restarted", "ok": engine != nil])
    }

    private func startEngine() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, options: [.mixWithOthers])
            try s.setActive(true)
            let e = AVAudioEngine()
            let p = AVAudioPlayerNode()
            e.attach(p)
            let fmt = e.mainMixerNode.outputFormat(forBus: 0)
            e.connect(p, to: e.mainMixerNode, format: fmt)
            guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(max(1, fmt.sampleRate))) else { return }
            buf.frameLength = buf.frameCapacity   // 0 으로 채워진 1초 = 무음
            try e.start()
            p.scheduleBuffer(buf, at: nil, options: .loops)
            p.play()
            engine = e; player = p
        } catch {
            faLog.error("audio start: \(error.localizedDescription, privacy: .public)")
            onEvent?("error", ["where": "keep_awake", "message": error.localizedDescription])
        }
    }
}
