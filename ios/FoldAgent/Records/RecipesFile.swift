import Foundation

/// recipes.jsonl — 성공한 실행의 경로(비슷한 요청 참고용). 기록 영구 삭제가 통째로 다시 쓰므로 파일 단위 전역 락 하나를 같이 쓴다.
/// 안드로이드 Knowledge.addRecipe·markBad·removeRecipeRuns 의 파일 부분. Agent 갈래의 학습 코드도 이 함수로 쓰면 락이 맞는다.
enum RecipesFile {
    static let lock = NSLock()
    static var url: URL { Paths.files.appendingPathComponent("recipes.jsonl") }

    static func append(_ r: JSON) {
        lock.lock(); defer { lock.unlock() }
        guard let d = JX.data(r), let s = String(data: d, encoding: .utf8) else { return }
        try? AtomicFile.append(s + "\n", to: url)
    }

    static func markBad(_ runId: String) { append(["run": runId, "bad": true]) }

    /// 모든 줄(파싱한 것만). 읽기 전용
    static func rows() -> [JSON] {
        lock.lock(); defer { lock.unlock() }
        guard let t = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return t.split(separator: "\n").compactMap { JX.parse(Data($0.utf8)) }
    }

    /// 영구 삭제한 기록의 run 줄(성공·bad 모두)을 빼고 다시 쓴다. 뺀 줄 수.
    /// bad 줄을 덧붙이는 방식은 쓰지 않는다 — 요청 문구(개인 내용)가 파일에 그대로 남는다(research_records §3.3).
    static func removeRuns(_ runs: Set<String>) -> Int {
        if runs.isEmpty { return 0 }
        lock.lock(); defer { lock.unlock() }
        for _ in 0..<3 {
            guard let before = try? Data(contentsOf: url), let text = String(data: before, encoding: .utf8) else { return 0 }
            let lines = text.components(separatedBy: "\n")
            let kept = withoutRuns(lines, runs)
            let removed = lines.filter { !$0.xTrim.isEmpty }.count - kept.count
            if removed == 0 { return 0 }
            // 맥에서 덧붙이는 것과는 파일 잠금이 없다 → 쓰기 직전 크기가 읽을 때와 다르면 처음부터 다시
            if AtomicFile.size(url) != Int64(before.count) { Thread.sleep(forTimeInterval: 0.2); continue }
            do { try AtomicFile.write(Data(kept.map { $0 + "\n" }.joined().utf8), to: url) } catch { return 0 }
            return removed
        }
        return 0
    }

    /// 순수 함수 — run 이 runs 에 든 줄을 뺀다. 빈 줄은 버리고, 파싱 못 하는 줄은 그대로 둔다(남의 형식을 지우지 않게)
    static func withoutRuns(_ lines: [String], _ runs: Set<String>) -> [String] {
        lines.filter { line in
            if line.xTrim.isEmpty { return false }
            guard let o = JX.parse(Data(line.utf8)) else { return true }
            return !runs.contains(JX.s(o, "run"))
        }
    }
}

/// 영구 삭제의 파일 쪽 일(FileRecordStore.purge 가 전역 락 안에서 부른다) — 안드로이드 records/Purge.kt
enum PurgeFiles {
    static let DAY_MS: Int64 = 24 * 3600 * 1000

    /// 휴지통에 days 일 넘게 있었나(trashedAt 0 = 휴지통 아님)
    static func expired(_ trashedAt: Int64, now: Int64, days: Int) -> Bool { trashedAt > 0 && now - trashedAt >= Int64(days) * DAY_MS }

    /// runs/<날짜>/<runId>.jsonl 들을 지우고, 날짜 폴더가 비면 폴더도. 지운 파일 수
    static func deleteRuns(_ runsDir: URL, _ runs: [String]) -> Int {
        var n = 0
        let fm = FileManager.default
        for run in runs {
            if run.count < 8 || run.contains("/") || run.contains("..") { continue }   // 이상한 id 로 다른 파일을 지우지 않게
            let dir = runsDir.appendingPathComponent(run.xTake(8), isDirectory: true)
            let rf = dir.appendingPathComponent("\(run).jsonl")
            if fm.fileExists(atPath: rf.path), (try? fm.removeItem(at: rf)) != nil { n += 1 }
            if let left = try? fm.contentsOfDirectory(atPath: dir.path), left.isEmpty { try? fm.removeItem(at: dir) }
        }
        return n
    }

    /// 원장 줄들 — run 마다 {run, session, t}, 턴이 없던 방은 {session, t} 한 줄
    static func ledgerLines(_ session: String, _ runs: [String], now: Int64) -> String {
        if runs.isEmpty { return jsonString(["session": session, "t": now]) + "\n" }
        return runs.map { jsonString(["run": $0, "session": session, "t": now]) + "\n" }.joined()
    }
}
