import Foundation
import Combine

/// 기록 저장소 오류 — select 가 던진다(작업 중 방 바꾸기)
enum RecordError: LocalizedError {
    case busy(String)
    var errorDescription: String? { if case .busy(let m) = self { return m }; return nil }
}

/// 작업 기록 저장소 — 안드로이드 records/FileRecordStore.kt 와 **같은 디스크 형식**. 세션 파일이 정본, 인덱스는 언제든 다시 만드는 캐시.
///
///   files/sessions/<id>.json          세션(대화방) 하나 — 스키마 v2(옛 v1 은 기본값으로 읽고, 쓸 때 v2 로)
///   files/sessions/.trash/<id>.json   휴지통(trashedAt>0). 점 폴더라 sessions 의 *.json 목록에 안 걸린다
///   files/sessions/.corrupt/          파싱 못 한 파일을 치워 두는 곳(지우지 않는다)
///   files/records/index.json          목록 캐시 {v:2, sessions:{<key>:{…}}}
///   files/records/purged.jsonl        영구 삭제 원장 {run, session, t}
///
/// 모든 쓰기 = 전역 락 안에서 「디스크에서 다시 읽기 → 바꾸기 → 임시 파일 + rename」.
/// 예전 Session.save 는 실행 시작 때 잡은 메모리 사본 전체를 끝에 덮어써서, 실행 도중 UI 에서 바꾼 제목·고정이 지워졌고,
/// 쓰는 도중 죽으면 파일이 깨진 채 다음 턴이 빈 세션으로 옛 턴을 전부 덮어썼다(research_records §3.5) — 둘 다 여기서 막는다.
/// 모든 메서드는 동기·스레드 안전. 무거우니 메인 밖에서 부를 것.
final class FileRecordStore: RecordStore {

    private let base = Paths.files
    private var sessDir: URL { base.appendingPathComponent("sessions", isDirectory: true) }
    private var trashDir: URL { sessDir.appendingPathComponent(".trash", isDirectory: true) }
    private var corruptDir: URL { sessDir.appendingPathComponent(".corrupt", isDirectory: true) }
    private var recDir: URL { base.appendingPathComponent("records", isDirectory: true) }
    private var indexFile: URL { recDir.appendingPathComponent("index.json") }
    private var purgedFile: URL { recDir.appendingPathComponent("purged.jsonl") }
    private var runsDir: URL { base.appendingPathComponent("runs", isDirectory: true) }

    /// 인덱스 항목 — 키는 활성이면 id, 휴지통이면 ".trash/<id>". LOCK 안에서만 만진다
    private var idx: [String: JSON] = [:]
    private var idxLoaded = false

    private static let LOCK = NSRecursiveLock()
    private static let INDEX_V = 2           // 2: v1 세션의 규칙 제목·결과 요약 채움(재구축 유도)
    private static let FULL_TURNS = 3
    private static let TRASH_KEY = ".trash/"
    private static let LLM_TIMEOUT: TimeInterval = 8
    /// 사용자 세션 id 는 yyyyMMdd-HHmmss. 그 밖(adb-test·qa10 처럼 이름을 준 세션)은 전부 시험이었다(안드로이드 실측 68/68)
    private static let USER_ID = "\\d{8}-\\d{6}"
    /// 시간 초과 추정 — 확인 게이트 90초(사용자 2026-10-01). trace confirm 엔 ok 만 있어 앞 이벤트와 89초 넘게 벌어진 거부를 「시간 초과」로 본다(표시용)
    private static let CONFIRM_TIMEOUT_GUESS_MS: Int64 = 89_000
    /// 시험 세션 출처
    static let TEST_SOURCES: Set<String> = ["adb", "test"]

    // ── 실행 중 방(RunState 를 메인에서 따라 적는다 — 저장소는 메인 밖에서 불려 RunState 를 직접 못 읽는다)
    private static let runLock = NSLock()
    private static var _busy = false
    private static var _runningRoom: String?
    private var subs = Set<AnyCancellable>()
    static var busyNow: Bool { runLock.lock(); defer { runLock.unlock() }; return _busy }
    static var runningRoom: String? { runLock.lock(); defer { runLock.unlock() }; return _busy ? _runningRoom : nil }

    init() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                let rs = RunState.shared
                rs.$phase.combineLatest(rs.$roomId).sink { phase, room in
                    FileRecordStore.runLock.lock()
                    FileRecordStore._busy = phase != .idle && phase != .done
                    FileRecordStore._runningRoom = room
                    FileRecordStore.runLock.unlock()
                }.store(in: &self.subs)
            }
        }
        // 인덱스 적재(없거나 깨졌으면 재구성) + 휴지통 기한 지난 것 영구 삭제 — 시작 때 한 번, 메인 밖에서(안드로이드 Records.init)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            self.warmUp()
            self.purge(nil, olderThanDays: Prefs.trashDays)
        }
    }

    private func locked<T>(_ f: () throws -> T) rethrows -> T { Self.LOCK.lock(); defer { Self.LOCK.unlock() }; return try f() }

    // ================================================================ 파일

    private func activeFile(_ id: String) -> URL { sessDir.appendingPathComponent("\(id).json") }
    private func trashFile(_ id: String) -> URL { trashDir.appendingPathComponent("\(id).json") }
    private func isTrashURL(_ f: URL) -> Bool { f.deletingLastPathComponent().standardizedFileURL.path == trashDir.standardizedFileURL.path }
    private func idOf(_ f: URL) -> String { f.deletingPathExtension().lastPathComponent }
    private func keyOf(_ f: URL) -> String { isTrashURL(f) ? Self.TRASH_KEY + idOf(f) : idOf(f) }
    private func exists(_ f: URL) -> Bool { FileManager.default.fileExists(atPath: f.path) }

    private func jsonFiles(_ d: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []
        return names.filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.map { d.appendingPathComponent($0) }
            .filter { var isDir: ObjCBool = false; return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && !isDir.boolValue }
    }

    /// 파싱 실패는 .corrupt 로 치우고 nil. 읽기 자체의 오류는 던진다 — nil 로 삼키면 다음 쓰기가 옛 턴을 덮어쓴다
    private func read(_ f: URL) throws -> JSON? {
        if !exists(f) { return nil }
        let d = try Data(contentsOf: f)
        if let j = JX.parse(d) { return j }
        quarantine(f); return nil
    }

    private func quarantine(_ f: URL) {
        try? FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        let dst = corruptDir.appendingPathComponent("\(idOf(f))-\(JX.nowMs()).json")
        NSLog("FoldAgent records: 깨진 세션 파일 %@ → .corrupt/%@", f.lastPathComponent, dst.lastPathComponent)
        try? FileManager.default.moveItem(at: f, to: dst)
        idx.removeValue(forKey: keyOf(f))
    }

    private func writeSession(_ f: URL, _ j: JSON) throws {
        guard let d = JX.data(j) else { throw NSError(domain: "records", code: 1, userInfo: [NSLocalizedDescriptionKey: "JSON 만들기 실패"]) }
        try AtomicFile.write(d, to: f)
        idx[keyOf(f)] = entryOf(j, f)
        saveIndex()
    }

    // ================================================================ 스키마

    /// 옛 파일(v1)을 v2 모양으로(메모리에서만 — 저장은 쓰기 때). 이미 있는 필드와 모르는 필드는 그대로 둔다
    private func normalize(_ j0: JSON, _ id: String) -> JSON {
        var j = j0
        // v1 파일은 제목 = 요청 앞 40자, 설명 없음 — 규칙 제목·마지막 결과 요약으로 채운다(사용자가 고친 제목은 v1 에 없다)
        if j["v"] == nil {
            let turns = JX.objs(j, "turns")
            let firstReq = JX.s(turns.first, "request")
            if !firstReq.isEmpty && JX.s(j, "title") == firstReq.xTake(40) { j["title"] = TitleMaker.rule(firstReq) }
            let lastFinal = JX.s(turns.last, "final")
            if JX.s(j, "summary").isEmpty && !lastFinal.xTrim.isEmpty { j["summary"] = TitleMaker.summary(lastFinal) }
        }
        j["v"] = 2; j["id"] = id
        if JX.s(j, "titleSource").isEmpty { j["titleSource"] = "rule" }
        if j["summary"] == nil { j["summary"] = "" }
        if JX.s(j, "source").isEmpty { j["source"] = inferSource(id, j) }
        if j["pinned"] == nil { j["pinned"] = false }
        if j["archived"] == nil { j["archived"] = false }
        if j["trashedAt"] == nil { j["trashedAt"] = Int64(0) }
        if j["turns"] == nil { j["turns"] = [Any]() }
        if j["created"] == nil { j["created"] = JX.nowMs() }
        if j["updated"] == nil { j["updated"] = JX.i64(j, "created") }
        return j
    }

    /// v1 파일엔 source 가 없다 — 이름 id 는 adb, 타임스탬프 id 는 첫 턴 run 의 run_start.source(없으면 voice)
    private func inferSource(_ id: String, _ j: JSON) -> String {
        if !RX.full(id, Self.USER_ID) { return "adb" }
        guard let first = JX.objs(j, "turns").first, let f = runFile(JX.s(first, "run")),
              let h = try? FileHandle(forReadingFrom: f) else { return "voice" }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 64 * 1024)) ?? Data()
        guard let line = String(data: head, encoding: .utf8)?.split(separator: "\n").first,
              let o = JX.parse(Data(line.utf8)), JX.s(o, "type") == "run_start" else { return "voice" }
        return JX.s(JX.obj(o, "data"), "source").xOr("voice")
    }

    private func entryOf(_ j: JSON, _ f: URL) -> JSON {
        let turns = JX.objs(j, "turns")
        let last = turns.last ?? [:]
        let steps = JX.objs(last, "steps")
        let trashed = isTrashURL(f)
        let id = idOf(f)
        var trashedAt: Int64 = 0
        if trashed { let t = JX.i64(j, "trashedAt"); trashedAt = t > 0 ? t : AtomicFile.mtimeMs(f) }   // 휴지통 폴더에 있는데 trashedAt 이 없으면 파일 시각
        return [
            "id": id,
            "title": JX.s(j, "title").xOr(TitleMaker.rule(JX.s(turns.first, "request"))),
            "titleSource": JX.s(j, "titleSource").xOr("rule"),
            "summary": JX.s(j, "summary"),
            "source": JX.s(j, "source").xOr(inferSource(id, j)),
            "test": JX.b(j, "test"),
            "pinned": JX.b(j, "pinned"),
            "archived": JX.b(j, "archived"),
            "trashedAt": trashedAt,
            "created": JX.i64(j, "created"),
            "updated": JX.i64(j, "updated"),
            "turns": turns.count,
            "lastStatus": JX.s(last, "status"),
            "lastRequest": JX.s(last, "request"),
            "lastTool": JX.s(steps.last, "tool"),
            "runs": turns.map { JX.s($0, "run") }.filter { !$0.isEmpty },
            "mtime": AtomicFile.mtimeMs(f),
            "size": AtomicFile.size(f),
        ]
    }

    private func summaryOf(_ e: JSON) -> RecordSummary {
        let ta = JX.i64(e, "trashedAt")
        return RecordSummary(id: JX.s(e, "id"), title: JX.s(e, "title"), titleSource: JX.s(e, "titleSource"), summary: JX.s(e, "summary"),
                             source: JX.s(e, "source"), pinned: JX.b(e, "pinned"), archived: JX.b(e, "archived"),
                             trashedAt: ta > 0 ? JX.date(ta) : nil, created: JX.date(JX.i64(e, "created")), updated: JX.date(JX.i64(e, "updated")),
                             turns: JX.int(e, "turns"), lastStatus: JX.s(e, "lastStatus"), lastRequest: JX.s(e, "lastRequest"), lastTool: JX.s(e, "lastTool"))
    }

    // ================================================================ 인덱스

    private func ensureIndex() {
        if idxLoaded { return }
        var ok = false
        if let d = try? Data(contentsOf: indexFile), let j = JX.parse(d), JX.int(j, "v") == Self.INDEX_V, let s = j["sessions"] as? JSON {
            for (k, v) in s { if let e = v as? JSON { idx[k] = e } }
            ok = true
        }
        idxLoaded = true
        if !ok { idx.removeAll(); rebuildLocked() } else { reconcile() }
    }

    /// 파일 목록·mtime·크기를 인덱스와 대조해 어긋난 것만 다시 읽는다(맥에서 고친 파일·옛 빌드가 쓴 파일)
    private func reconcile() {
        var changed = false
        var seen = Set<String>()
        for f in jsonFiles(sessDir) + jsonFiles(trashDir) {
            let key = keyOf(f)
            seen.insert(key)
            if let e = idx[key], JX.i64(e, "mtime") == AtomicFile.mtimeMs(f), JX.i64(e, "size") == AtomicFile.size(f) { continue }
            guard let j = (try? read(f)) ?? nil else { continue }
            idx[key] = entryOf(normalize(j, idOf(f)), f)
            changed = true
        }
        let before = idx.count
        idx = idx.filter { seen.contains($0.key) }
        if idx.count != before { changed = true }
        if changed { saveIndex() }
    }

    private func rebuildLocked() {
        idx.removeAll()
        for f in jsonFiles(sessDir) + jsonFiles(trashDir) {
            guard let j = (try? read(f)) ?? nil else { continue }
            idx[keyOf(f)] = entryOf(normalize(j, idOf(f)), f)
        }
        saveIndex()
    }

    private func saveIndex() {
        guard let d = JX.data(["v": Self.INDEX_V, "sessions": idx] as JSON) else { return }
        do { try AtomicFile.write(d, to: indexFile) } catch { NSLog("FoldAgent records: 인덱스 저장 실패 %@", "\(error)") }
    }

    func rebuildIndex() {
        locked { idxLoaded = true; rebuildLocked() }
        Records.post(.rebuilt)
    }

    /// 시작 때 백그라운드에서 — 첫 목록이 인덱스 구축을 기다리지 않게
    func warmUp() { locked { ensureIndex() } }

    // ================================================================ 읽기

    func list(_ filter: RecordFilter) -> [RecordSummary] {
        let entries: [JSON] = locked { ensureIndex(); reconcile(); return Array(idx.values) }
        let q = filter.query.xTrim
        let sinceMs = filter.since.map { JX.ms($0) } ?? 0
        let showTests = filter.includeTests || Prefs.showTests
        var out: [RecordSummary] = []
        for e in entries {
            if !showTests && (Self.TEST_SOURCES.contains(JX.s(e, "source")) || JX.b(e, "test")) { continue }
            let s = summaryOf(e)
            let shelfOK: Bool
            switch filter.shelf {
            case .active: shelfOK = s.trashedAt == nil && !s.archived
            case .archived: shelfOK = s.trashedAt == nil && s.archived
            case .trash: shelfOK = s.trashedAt != nil
            }
            if !shelfOK || s.turns <= 0 { continue }
            if let st = filter.status, s.lastStatus != st { continue }
            if filter.pinnedOnly && !s.pinned { continue }
            if JX.ms(s.updated) < sinceMs { continue }
            if !q.isEmpty && !matches(s, q) { continue }
            out.append(s)
        }
        out.sort { a, b in a.pinned != b.pinned ? a.pinned : a.updated > b.updated }
        return out
    }

    /// 검색: 목록 값(제목·설명·마지막 요청)에서 먼저, 없으면 파일을 열어 모든 턴의 요청·결과·턴 제목에서
    private func matches(_ s: RecordSummary, _ q: String) -> Bool {
        func has(_ t: String) -> Bool { t.range(of: q, options: [.caseInsensitive]) != nil }
        if has(s.title) || has(s.summary) || has(s.lastRequest) { return true }
        let f = s.trashedAt != nil ? trashFile(s.id) : activeFile(s.id)
        guard let d = try? Data(contentsOf: f), let j = JX.parse(d) else { return false }
        return JX.objs(j, "turns").contains { has(JX.s($0, "request")) || has(JX.s($0, "final")) || has(JX.s($0, "title")) }
    }

    /// 세션 원본(활성 파일만, 없으면 nil) — 계약 밖 내부 함수(맡긴 일 붙이기·Agent 의 첨부 찾기)
    func raw(_ id: String) -> JSON? {
        let j: JSON? = locked { (try? read(activeFile(id))) ?? nil }
        return j.map { normalize($0, id) }
    }

    /// 활성 방은 없고 휴지통에만 있나 — 맡긴 일 결과가 휴지통 방을 같은 id 의 활성 방으로 되살리지 않게 본다
    func isTrashed(_ id: String) -> Bool { locked { !exists(activeFile(id)) && exists(trashFile(id)) } }

    func get(_ id: String) -> [TurnCard]? {
        let j: JSON? = locked {
            let f = exists(activeFile(id)) ? activeFile(id) : (exists(trashFile(id)) ? trashFile(id) : nil)
            return f.flatMap { (try? read($0)) ?? nil }
        }
        guard let j else { return id == Prefs.sessionId ? [] : nil }
        let sessionSource = JX.s(j, "source").xOr(inferSource(id, j))
        return JX.objs(j, "turns").map { t in
            let run = JX.s(t, "run")
            let rating: Bool? = JX.has(t, "rating") ? JX.b(t, "rating") : nil
            let confirms: [ConfirmMark]
            if let c = t["confirms"] as? [Any] { confirms = parseConfirms(c) } else { confirms = readConfirms(run) }
            return TurnCard(run: run, title: JX.s(t, "title").xOr(TitleMaker.rule(JX.s(t, "request"))),
                            request: JX.s(t, "request"), final: JX.s(t, "final"), status: JX.s(t, "status"),
                            t: JX.date(JX.i64(t, "t")), ms: JX.int(t, "ms"), source: JX.s(t, "source").xOr(sessionSource), rating: rating,
                            steps: JX.objs(t, "steps").map { StepLine(tool: JX.s($0, "tool"), summary: JX.s($0, "summary")) },
                            confirms: confirms, attachments: AttachmentRules.parse(t["attachments"] as? [Any]), userFiles: userFilesOf(t))
        }
    }

    private func userFilesOf(_ t: JSON) -> [UserFile] {
        JX.objs(t, "userFiles").compactMap { o -> UserFile? in
            guard let title = JX.opt(o, "title") else { return nil }
            let size = JX.has(o, "size") ? JX.i64(o, "size", -1) : -1
            return UserFile(title: title, mime: JX.opt(o, "mime"), size: size >= 0 ? Int(size) : nil, fileId: JX.opt(o, "fileId"))
        }.prefix(5).map { $0 }
    }

    private func runFile(_ runId: String) -> URL? {
        if runId.count < 8 || runId.contains("/") || runId.contains("..") { return nil }
        let f = runsDir.appendingPathComponent(runId.xTake(8), isDirectory: true).appendingPathComponent("\(runId).jsonl")
        return exists(f) ? f : nil
    }

    func trace(_ runId: String) -> URL? { runFile(runId) }

    private func parseConfirms(_ a: [Any]) -> [ConfirmMark] {
        a.compactMap { $0 as? JSON }.map { ConfirmMark(question: JX.s($0, "question"), result: JX.s($0, "result"), t: JX.date(JX.i64($0, "t"))) }
    }

    /// runs jsonl 의 confirm 이벤트({label, what, ok}) → ConfirmMark. 줄마다 화면 전문이 든 큰 이벤트가 섞여 있어 문자열로 먼저 거른다
    private func readConfirms(_ runId: String) -> [ConfirmMark] {
        guard let f = runFile(runId), let text = try? String(contentsOf: f, encoding: .utf8) else { return [] }
        var out: [ConfirmMark] = []
        var prevT: Int64 = 0
        for line in text.split(separator: "\n") {
            let s = String(line)
            let t = RX.groups(s, "^\\{\"t\":(\\d+)").flatMap { Int64($0[1]) } ?? prevT
            if s.contains("\"type\":\"confirm\""), let o = JX.parse(Data(s.utf8)), let d = JX.obj(o, "data") {
                let ok = JX.b(d, "ok")
                let tt = t > 0 ? t : JX.i64(o, "t")
                let result = ok ? "ok" : (prevT > 0 && tt - prevT >= Self.CONFIRM_TIMEOUT_GUESS_MS ? "timeout" : "denied")
                out.append(ConfirmMark(question: "「\(JX.s(d, "label"))」 \(JX.s(d, "what")) 할까요?", result: result, t: JX.date(tt)))
            }
            prevT = t
        }
        return out
    }

    func historyMessages(_ id: String) -> [JSON] {
        let j: JSON? = locked { (try? read(activeFile(id))) ?? nil }
        guard let j else { return [] }
        return historyOf(JX.objs(j, "turns"))
    }

    /// 이번 요청 앞에 붙일 이전 대화. 최근 3턴은 도구 내역까지 그대로, 그 앞은 「요청 → 결과」 요약. 도구 호출·응답 짝이 깨지지 않게 턴 단위로
    private func historyOf(_ turns: [JSON]) -> [JSON] {
        var out: [JSON] = []
        let n = turns.count
        let cut = max(0, n - Self.FULL_TURNS)
        if cut > 0 {
            var sb = "(이 대화의 앞부분 요약)\n"
            for t in turns[0..<cut] {
                sb += "- 요청: " + JX.s(t, "request").xTake(120) + " → 결과(" + JX.s(t, "status") + "): " + JX.s(t, "final").xTake(200)
                let att = AttachmentRules.summary(AttachmentRules.parse(t["attachments"] as? [Any]))
                if !att.isEmpty { sb += " [첨부 \(att)]" }
                let fs = userFilesOf(t)
                if !fs.isEmpty { sb += " [보낸 파일 " + fs.map { $0.title.xTake(40) + ($0.fileId.map { " id \($0)" } ?? "") }.joined(separator: ", ") + "]" }
                sb += "\n"
            }
            out.append(["role": "user", "content": sb.xTrim])
            out.append(["role": "assistant", "content": "앞부분 대화를 기억하고 이어 갑니다."])
        }
        for t in turns[cut..<n] {
            out.append(contentsOf: JX.objs(t, "messages"))
            // 첨부는 요약 한 줄만(계약 §1-3) — 턴 메시지는 도구 호출·응답 짝이 닫힌 채 끝나므로 뒤에 붙여도 짝이 안 깨진다
            let att = AttachmentRules.summary(AttachmentRules.parse(t["attachments"] as? [Any]))
            if !att.isEmpty { out.append(["role": "assistant", "content": "(이 턴에 채팅에 붙은 첨부 — \(att))"]) }
        }
        return out
    }

    // ================================================================ 이어 갈 방

    static func newId() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    func currentId() -> String {
        if let s = Prefs.sessionId, !s.isEmpty { return s }
        let id = Self.newId(); Prefs.setSessionId(id); return id
    }

    func select(_ id: String) throws {
        if Self.busyNow { throw RecordError.busy("작업 중에는 대화를 바꿀 수 없어요") }
        Prefs.setSessionId(id)
        Records.post(.changed(id))
    }

    func startNew() -> String {
        var id = Self.newId()
        // 같은 초에 두 번 새로 만들면 id 가 겹친다 — 이미 파일이 있으면 뒤에 붙인다
        var k = 1
        while locked({ exists(activeFile(id)) || exists(trashFile(id)) }) { id = Self.newId() + "-\(k)"; k += 1 }
        Prefs.setSessionId(id)   // 파일은 첫 턴에 생긴다(빈 방은 목록에 안 나온다)
        Records.post(.changed(id))
        return id
    }

    // ================================================================ 에이전트 쪽 쓰기

    /// 저장용으로 가볍게: 화면 전문과 앱 요령은 뺀다(모델이 다음 턴에 다시 볼 필요 없음) — 안드로이드 Session.slim
    private static func slim(_ m: JSON) -> JSON {
        guard let c = m["content"] as? String else { return m }
        var t = c
        let cuts = [t.range(of: "\n\n[앱 요령"), t.range(of: "[현재 화면]")].compactMap { $0?.lowerBound }
        if let at = cuts.min(), !c.hasSuffix(" (화면 생략)") {
            t = String(t[..<at]).trimmingCharacters(in: .whitespacesAndNewlines) + " (화면 생략)"
        }
        var o = m; o["content"] = t
        return o
    }

    /// 턴 하나 덧붙이기(실행 끝). turn = {run,request,final,status,steps,messages[,ms,t,attachments,userFiles,test]}.
    /// 디스크에서 다시 읽고 붙이므로 실행 도중 UI 에서 바꾼 제목·고정·보관이 살아남는다.
    func appendTurn(_ id: String, turn: JSON, source: String) {
        var llm = false
        var ok = false
        locked {
            ensureIndex()
            let f = activeFile(id)
            // 깨진 파일은 read 가 .corrupt 로 치운다 — 옛 턴은 거기 남고, 이 방은 이번 턴부터 새로 쌓인다
            var j: JSON
            do { j = (exists(f) ? try read(f) : nil) ?? ["created": JX.nowMs()] }
            catch { NSLog("FoldAgent records: 세션 읽기 실패 — 턴 저장 안 함 %@", id); return }
            if JX.s(j, "source").isEmpty && !source.isEmpty { j["source"] = source }
            if JX.b(turn, "test") { j["test"] = true }
            j = normalize(j, id)
            var t = turn
            let req = JX.s(t, "request")
            if JX.s(t, "title").isEmpty { t["title"] = TitleMaker.rule(req) }
            if JX.s(t, "source").isEmpty { t["source"] = source.xOr(JX.s(j, "source")) }
            if t["t"] == nil { t["t"] = JX.nowMs() }
            if t["ms"] == nil { t["ms"] = Int64(0) }
            if let ms = t["messages"] as? [Any] { t["messages"] = ms.compactMap { $0 as? JSON }.map(Self.slim) }
            if let a = t["attachments"] as? [Any] {
                let clean = AttachmentRules.sanitize(a)
                if clean.isEmpty { t.removeValue(forKey: "attachments") } else { t["attachments"] = clean }
            }
            if let u = t["userFiles"] as? [Any] {
                let clean = u.compactMap { $0 as? JSON }.compactMap { o -> JSON? in
                    guard let title = JX.opt(o, "title") ?? JX.opt(o, "name") else { return nil }
                    var x: JSON = ["kind": "file", "title": title.xTake(200)]
                    if let m = JX.opt(o, "mime") { x["mime"] = m }
                    if let fid = JX.opt(o, "fileId") { x["fileId"] = fid }
                    if JX.has(o, "size") { x["size"] = JX.i64(o, "size") }
                    return x
                }.prefix(5).map { $0 }
                if clean.isEmpty { t.removeValue(forKey: "userFiles") } else { t["userFiles"] = clean }
            }
            t["confirms"] = readConfirms(JX.s(t, "run")).map { ["question": $0.question, "result": $0.result, "t": JX.ms($0.t)] as JSON }
            var turns = (j["turns"] as? [Any]) ?? []
            turns.append(t)
            j["turns"] = turns
            let n = turns.count
            if JX.s(j, "title").isEmpty && JX.s(j, "titleSource") != "user" {
                j["title"] = TitleMaker.rule(JX.s((turns.first as? JSON), "request")); j["titleSource"] = "rule"
            }
            // LLM 이 쓴 설명은 다음 LLM 차례(3턴마다)까지 둔다. 그 밖엔 마지막 결과 첫 문장
            if JX.s(j, "summarySource") != "llm" { j["summary"] = TitleMaker.summary(JX.s(t, "final")) }
            j["updated"] = JX.nowMs()
            do { try writeSession(f, j); ok = true } catch { NSLog("FoldAgent records: 턴 저장 실패 %@ %@", id, "\(error)"); return }
            let testy = Self.TEST_SOURCES.contains(JX.s(j, "source")) || Self.TEST_SOURCES.contains(JX.s(t, "source")) || JX.b(j, "test")
            llm = Prefs.llmTitles && !testy && (n == 1 || n % 3 == 0)
        }
        guard ok else { return }
        Records.post(.changed(id))
        // 제목 다듬기는 따로 — 실행 끝 보고를 기다리게 하지 않는다. 반영은 applyGenerated(다시 읽고 메타만 바꿈)
        if llm {
            let run = JX.s(turn, "run")
            Task.detached(priority: .utility) { [weak self] in await self?.generate(id, run) }
        }
    }

    /// 실행 기록 파일에 feedback 줄이 없을 때만 덧붙인다(패널 경로가 먼저 썼으면 건너뜀 — 두 줄이면 👎 통계가 틀어진다)
    func rate(_ runId: String, good: Bool) {
        var id: String?
        locked {
            ensureIndex()
            guard let key = idx.first(where: { (_, e) in ((e["runs"] as? [Any]) ?? []).contains { ($0 as? String) == runId } })?.key else { return }
            let f = key.hasPrefix(Self.TRASH_KEY) ? trashFile(String(key.dropFirst(Self.TRASH_KEY.count))) : activeFile(key)
            guard var j = (try? read(f)) ?? nil, var turns = j["turns"] as? [Any] else { return }
            guard let i = turns.lastIndex(where: { JX.s($0 as? JSON, "run") == runId }), var t = turns[i] as? JSON else { return }
            t["rating"] = good
            turns[i] = t; j["turns"] = turns
            if (try? writeSession(f, j)) != nil { id = idOf(f) }
        }
        if let id { Records.post(.changed(id)) }
        guard let f = runFile(runId) else { return }
        if let text = try? String(contentsOf: f, encoding: .utf8), text.contains("\"type\":\"feedback\"") { return }
        let line = jsonString(["t": JX.nowMs(), "run": runId, "type": "feedback", "data": ["good": good, "from": "app"]] as JSON)
        try? AtomicFile.append(line + "\n", to: f)
        if !good { RecipesFile.markBad(runId) }
    }

    func applyGenerated(_ id: String, title: String?, summary: String?, turnRun: String?, turnTitle: String?) {
        let ok: Bool = locked {
            let f = exists(activeFile(id)) ? activeFile(id) : (exists(trashFile(id)) ? trashFile(id) : nil)
            guard let f, let j0 = (try? read(f)) ?? nil else { return false }
            var j = normalize(j0, id)
            // 사용자가 고친 제목은 절대 덮지 않는다
            if let t = title, !t.xTrim.isEmpty, JX.s(j, "titleSource") != "user" { j["title"] = t; j["titleSource"] = "llm" }
            if let s = summary, !s.xTrim.isEmpty { j["summary"] = s; j["summarySource"] = "llm" }
            if let r = turnRun, !r.isEmpty, let tt = turnTitle, !tt.xTrim.isEmpty, var turns = j["turns"] as? [Any],
               let i = turns.lastIndex(where: { JX.s($0 as? JSON, "run") == r }), var t = turns[i] as? JSON {
                t["title"] = tt; turns[i] = t; j["turns"] = turns
            }
            return (try? writeSession(f, j)) != nil   // updated 는 안 바꾼다 — 제목이 바뀌었다고 목록 순서가 뛰면 안 된다
        }
        if ok { Records.post(.changed(id)) }
    }

    /// LLM 으로 방 제목·설명·이번 턴 제목. 입력은 요청(각 120자)·결과(각 200자)만. 실패·시간 초과(8초)·빈 답이면 아무것도 안 한다 = 규칙값 유지
    private func generate(_ id: String, _ runId: String) async {
        let t0 = Date()
        guard let j = raw(id), let llm = LLMs.shared else { return }
        let turns = JX.objs(j, "turns")
        var sb = ""
        for (i, t) in turns.enumerated().suffix(6) {
            sb += "\(i + 1). 요청: " + JX.s(t, "request").xTake(120) + "\n"
            sb += "   결과(" + JX.s(t, "status") + "): " + JX.s(t, "final").xTake(200) + "\n"
        }
        let sys = "태블릿 에이전트에게 시킨 작업 기록의 이름을 짓는다. JSON 한 줄만 답한다: " +
            "{\"title\":\"대화 전체 제목, 20자 이내 명사형\",\"summary\":\"무엇을 했고 결과가 어땠는지 한 문장, 60자 이내\",\"turnTitle\":\"마지막 요청의 제목, 20자 이내 명사형\"}. " +
            "음성 인식 오기는 문맥으로 바로잡는다. 따옴표·이모지·마침표 없이."
        do {
            let content = try await llm.text(system: sys, user: sb.xTrim, model: nil, timeout: Self.LLM_TIMEOUT)
            if Date().timeIntervalSince(t0) > Self.LLM_TIMEOUT + 3 { return }   // 늦게 온 답은 버린다
            guard let a = content.firstIndex(of: "{"), let b = content.lastIndex(of: "}"), a < b,
                  let out = JX.parse(Data(content[a...b].utf8)) else { return }
            func clean(_ k: String, _ max: Int) -> String? {
                let s = RX.replace(JX.s(out, k), "[\"「」]", "").xTrim.xTrimEnd(".")
                return s.isEmpty ? nil : TitleMaker.clip(s, max)
            }
            applyGenerated(id, title: clean("title", TitleMaker.TITLE_MAX), summary: clean("summary", TitleMaker.SUMMARY_MAX),
                           turnRun: runId, turnTitle: clean("turnTitle", TitleMaker.TITLE_MAX))
        } catch {
            NSLog("FoldAgent records: LLM 제목 실패(규칙 제목 유지) %@", id)
        }
    }

    // ================================================================ 사용자 조작

    /// 실행 중인 방은 보관·휴지통 불가 — 끝에 appendTurn 이 활성 폴더에 다시 파일을 만들어 둘로 갈라진다.
    /// 계약의 archive·delete 는 던지지 않으므로, 막히면 아무것도 안 한다. 화면은 먼저 이 함수로 이유를 보고 알린다
    static func blockReason(_ id: String, _ what: String) -> String? {
        runningRoom == id ? "작업 중인 대화는 \(what) 수 없어요 — 끝난 뒤에" : nil
    }

    /// 활성(없으면 휴지통) 파일을 다시 읽고 바꿔 쓴다
    @discardableResult private func mutate(_ id: String, _ block: (inout JSON) -> Void) -> Bool {
        let ok: Bool = locked {
            ensureIndex()
            let f = exists(activeFile(id)) ? activeFile(id) : (exists(trashFile(id)) ? trashFile(id) : nil)
            guard let f, let j0 = (try? read(f)) ?? nil else { return false }
            var j = normalize(j0, id)
            block(&j)
            return (try? writeSession(f, j)) != nil
        }
        if ok { Records.post(.changed(id)) }
        return ok
    }

    func rename(_ id: String, title: String) {
        let t = RX.squash(title)
        if t.isEmpty { return }
        mutate(id) { $0["title"] = t.xTake(60); $0["titleSource"] = "user" }
    }

    func pin(_ id: String, _ on: Bool) { mutate(id) { $0["pinned"] = on } }

    func archive(_ id: String, _ on: Bool) {
        if let why = Self.blockReason(id, "보관할") { NSLog("FoldAgent records: %@", why); return }
        mutate(id) { $0["archived"] = on }
    }

    /// 휴지통으로. 이름이 겹치면(시험 세션 이름 재사용) 휴지통 쪽 id 를 <id>-d<n> 으로 — 휴지통 안에서는 id 가 파일 이름과 늘 같다
    func delete(_ id: String) {
        if let why = Self.blockReason(id, "휴지통으로 옮길") { NSLog("FoldAgent records: %@", why); return }
        let moved: Bool = locked {
            ensureIndex()
            let f = activeFile(id)
            guard let j0 = (exists(f) ? (try? read(f)) ?? nil : nil) else { return false }
            var j = normalize(j0, id)
            var tid = id, k = 1
            while exists(trashFile(tid)) { tid = "\(id)-d\(k)"; k += 1 }
            j["id"] = tid; j["trashedAt"] = JX.nowMs()
            guard (try? writeSession(trashFile(tid), j)) != nil else { return false }
            try? FileManager.default.removeItem(at: f)
            idx.removeValue(forKey: id)
            saveIndex()
            return true
        }
        // 지금 이어 가는 방을 지우면 새 방으로(파일은 첫 턴에 생긴다). 복원해도 자동으로 되돌리지 않는다
        if Prefs.sessionId == id { Prefs.setSessionId(Self.newId()) }
        if moved { Records.post(.removed(id, toTrash: true)) }
    }

    /// 휴지통에서 꺼낸다. 같은 id 의 활성 파일이 이미 있으면 <id>-r<n>. 실제 복원된 id 를 돌려준다
    func restore(_ id: String) -> String {
        let nid: String? = locked {
            ensureIndex()
            let f = trashFile(id)
            guard let j0 = (exists(f) ? (try? read(f)) ?? nil : nil) else { return nil }
            var j = j0
            var nid = id, k = 1
            while exists(activeFile(nid)) { nid = "\(id)-r\(k)"; k += 1 }
            j["id"] = nid; j["trashedAt"] = Int64(0)
            guard (try? writeSession(activeFile(nid), j)) != nil else { return nil }
            try? FileManager.default.removeItem(at: f)
            idx.removeValue(forKey: Self.TRASH_KEY + id)
            saveIndex()
            return nid
        }
        guard let nid else { return id }
        Records.post(.restored(nid))
        return nid
    }

    /// 영구 삭제 — 휴지통에 있는 것만. ids=nil 이면 휴지통에 olderThanDays 일 넘게 있던 것 전부.
    /// 방 파일 + 그 턴들의 runs/<날짜>/<runId>.jsonl + recipes.jsonl 의 그 run 줄(재작성) + purged.jsonl 원장.
    /// learned.json(앱 별칭 등)은 run 과 연결이 없고 개인 내용이 아니라 건드리지 않는다.
    @discardableResult func purge(_ ids: [String]?, olderThanDays: Int) -> Int {
        var purgedIds: [String] = []
        var runCount = 0
        locked {
            ensureIndex(); reconcile()
            let now = JX.nowMs()
            let targets = idx.filter { $0.key.hasPrefix(Self.TRASH_KEY) }
                .map { (String($0.key.dropFirst(Self.TRASH_KEY.count)), $0.value) }
                .filter { (tid, e) in ids.map { $0.contains(tid) } ?? PurgeFiles.expired(JX.i64(e, "trashedAt"), now: now, days: olderThanDays) }
                .map { $0.0 }
            if targets.isEmpty { return }
            var allRuns = Set<String>()
            var ledger = ""
            for tid in targets {
                let f = trashFile(tid)
                guard let j = (try? read(f)) ?? nil else { idx.removeValue(forKey: Self.TRASH_KEY + tid); continue }
                let runs = JX.objs(j, "turns").map { JX.s($0, "run") }.filter { !$0.isEmpty }
                runCount += PurgeFiles.deleteRuns(runsDir, runs)
                ledger += PurgeFiles.ledgerLines(tid, runs, now: now)
                allRuns.formUnion(runs)
                if (try? FileManager.default.removeItem(at: f)) != nil { purgedIds.append(tid) }
                idx.removeValue(forKey: Self.TRASH_KEY + tid)
            }
            try? AtomicFile.append(ledger, to: purgedFile)
            let lines = RecipesFile.removeRuns(allRuns)
            NSLog("FoldAgent records: 영구 삭제 방 %d · runs %d · recipes 줄 %d", purgedIds.count, runCount, lines)
            saveIndex()
        }
        if !purgedIds.isEmpty { Records.post(.purged(purgedIds, runs: runCount)) }
        return purgedIds.count
    }
}
