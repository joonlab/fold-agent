import Foundation

/// 실행 하나 = JSONL 파일 하나. 빠짐없이 남긴다 — 나중에 이걸로 지식을 만든다.
/// 위치: Paths.files/runs/<날짜>/<runId>.jsonl (시뮬레이터는 get_app_container … data 의 Library/Application Support/files/runs)
///
/// 이벤트 이름은 안드로이드와 같다: run_start · msg · llm · llm_retry · tool · assistant(원격 도구 = pack) · confirm · choice · learn · guard
///   · seen · replan · first_action_rejected · replan_exhausted · hitl_pause · hitl_resume · hitl_end · hitl_discard · way_nudge
///   · zero_step_challenge · fallback_challenge · list_end_challenge · conditions · text_end_after_fail · attach · app_notes
///   · mentioned_apps · audio_interrupt · server · yield_app · error · cancel · run_end · feedback
final class TraceLog {
    let runId: String
    let url: URL
    private let lock = NSLock()

    init() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        runId = f.string(from: Date())
        url = Paths.dir("runs/\(runId.prefix(8))").appendingPathComponent("\(runId).jsonl")
    }

    func event(_ type: String, _ data: JSON = [:]) {
        let line = jsonString(["t": epochMs(), "run": runId, "type": type, "data": data]) + "\n"
        lock.lock(); defer { lock.unlock() }
        guard let d = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(d); try? h.close()
        } else {
            try? d.write(to: url)
        }
    }
}
