#if DEBUG
import Foundation
import UIKit

/// DEBUG 자기 시험 — `-qaRemoteSelfTest 1` 로 실행하면 Paths.files/selftest.json 에 결과를 쓰고 앱을 끝낸다.
///   ① 기록 저장소 — 방 만들기·턴 붙이기·이름 바꾸기·고정·보관·휴지통·복원·영구 삭제(runs·recipes 정리)·index 재구성·historyMessages 형식
///   ② 읽기 전용 원격 호출 — 비서 health·agenda(이번 주)·briefing·memory_search · skill_search("pdf")·skill_view · web_search 1회 · code_run(1+1)
///   ③ 맡긴 일 짧은 것 1개(job 상태 조회까지) — 서버가 확인을 요구하면 가짜 문맥이 거부하므로 실행되지 않는다
///   ④ 게이트 — 쓰기 도구는 가짜 문맥의 confirm 이 불리고(거부) 서버로 안 가는지
/// ⛔ 쓰기·발송 호출은 하지 않는다(실데이터). 가짜 문맥의 confirm 은 늘 false.
enum RemoteSelfTest {
    final class FakeCtx: ToolContext {
        let runId: String, roomId: String, request: String
        var isCancelled = false
        var userFiles: [UserFile] = []
        var confirms: [(String, String)] = []
        var atts: [Attachment] = []
        var traces: [JSON] = []
        var statuses: [String] = []
        let lock = NSLock()
        init(runId: String, roomId: String, request: String) { self.runId = runId; self.roomId = roomId; self.request = request }
        func confirm(_ question: String, title: String) async -> Bool { lock.lock(); confirms.append((title, question)); lock.unlock(); return false }
        func addAttachment(_ a: Attachment) { lock.lock(); atts.append(a); lock.unlock() }
        func status(_ s: String) { lock.lock(); statuses.append(s); lock.unlock() }
        func trace(_ event: JSON) { lock.lock(); traces.append(event); lock.unlock() }
        func lastTrace(_ type: String) -> JSON? { traces.last { JX.s($0, "type") == type }.flatMap { JX.obj($0, "data") } }
    }

    private static var rows: [JSON] = []
    private static func row(_ group: String, _ name: String, _ ok: Bool, _ detail: String, ms: Int = 0) {
        rows.append(["group": group, "name": name, "ok": ok, "detail": detail.xTake(400), "ms": ms])
        NSLog("FoldAgent selftest %@ %@ %@ — %@", ok ? "✅" : "❌", group, name, detail.xTake(200))
    }

    static func run() async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)   // 앱 시작(인덱스 적재)을 잠깐 기다린다
        let t0 = Date()
        records()
        await remote()
        await gates()
        await job()
        let tokenTail = RemoteTools.assistantToken().isEmpty ? "없음" : "있음"
        let out: JSON = ["at": ISO8601DateFormatter().string(from: Date()), "ms": Int(Date().timeIntervalSince(t0) * 1000),
                         "assistantBase": Prefs.assistantBase, "oaiToolBase": Prefs.oaiToolBase, "token": tokenTail,
                         "pass": rows.filter { JX.b($0, "ok") }.count, "fail": rows.filter { !JX.b($0, "ok") }.count, "rows": rows]
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .withoutEscapingSlashes]) {
            try? d.write(to: Paths.files.appendingPathComponent("selftest.json"))
        }
        NSLog("FoldAgent selftest 끝 — pass %d fail %d", JX.int(out, "pass"), JX.int(out, "fail"))
        if ProcessInfo.processInfo.arguments.contains("-qaKeepAlive") { return }
        await MainActor.run { exit(0) }
    }

    // MARK: ① 기록

    private static func records() {
        guard let st = Records.store as? FileRecordStore else { row("기록", "저장소", false, "FileRecordStore 아님"); return }
        let g = "기록"
        let stamp = AttachmentRules.stamp()
        let room = "qa-rec-\(stamp)"
        // runs 파일·recipes 줄을 미리 만들어 영구 삭제 때 지워지는지 본다
        let runs = (1...4).map { "\(stamp.xTake(8))-qa\($0)-\(stamp.xLast(6))" }
        for r in runs {
            let f = Paths.files.appendingPathComponent("runs/\(r.xTake(8))/\(r).jsonl")
            try? AtomicFile.append(jsonString(["t": JX.nowMs(), "run": r, "type": "run_start", "data": ["source": "test"]] as JSON) + "\n", to: f)
            try? AtomicFile.append(jsonString(["t": JX.nowMs() + 1, "run": r, "type": "confirm", "data": ["label": "mail_send", "what": "홈 비서 mail_send", "ok": false]] as JSON) + "\n", to: f)
            RecipesFile.append(["run": r, "request": "시험 요청 \(r)", "steps": []])
        }
        // 턴 4개(앞 1턴은 요약으로, 뒤 3턴은 도구 내역 그대로)
        for (i, r) in runs.enumerated() {
            var turn: JSON = ["run": r, "request": "음 시험 요청 \(i + 1) 좀 열어 줘", "final": "결과 \(i + 1). 둘째 문장", "status": "ok",
                              "steps": [["tool": "agenda", "summary": "agenda 11/8~11/8"]],
                              "messages": [["role": "user", "content": "요청 \(i + 1)\n\n[앱 요령] 길게…"] as JSON,
                                           ["role": "assistant", "content": "답 \(i + 1)"] as JSON], "test": true]
            if i == 0 { turn["attachments"] = [["kind": "link", "title": "예시", "url": "https://example.com"], ["kind": "image", "title": "bad", "localPath": "../x.png"]] }
            if i == 1 { turn["userFiles"] = [["title": "보고서.pdf", "mime": "application/pdf", "size": 1234, "fileId": "up_test1234"]] }
            st.appendTurn(room, turn: turn, source: "test")
        }
        let cards = st.get(room) ?? []
        row(g, "방 만들기·턴 붙이기", cards.count == 4 && cards[0].title == "시험 요청 1 열기",
            "턴 \(cards.count) · 첫 턴 제목 「\(cards.first?.title ?? "-")」 · 첨부 \(cards.first?.attachments.count ?? -1)(나쁜 경로 1개 걸러짐) · 보낸 파일 \(cards.count > 1 ? cards[1].userFiles.count : -1)")
        row(g, "확인 기록 칩(runs confirm 줄)", cards.first?.confirms.first?.result == "denied", "confirms \(cards.first?.confirms.map { $0.result } ?? [])")
        let hidden = !st.list(RecordFilter()).contains { $0.id == room } && st.list(RecordFilter(includeTests: true)).contains { $0.id == room }
        row(g, "시험 세션 숨김(source=test)", hidden || Prefs.showTests, "기본 목록에 없음·includeTests 에 있음")
        let h = st.historyMessages(room)
        let first = JX.s(h.first, "content")
        let okHist = h.count == 2 + 3 * 2 && first.hasPrefix("(이 대화의 앞부분 요약)") && first.contains("[첨부 링크: 예시]") &&
            JX.s(h[2], "content").hasSuffix("(화면 생략)")
        row(g, "historyMessages 형식", okHist, "메시지 \(h.count)개 · 첫 줄 「\(first.components(separatedBy: "\n").dropFirst().first ?? "")」 · 3번째 「\(JX.s(h.count > 2 ? h[2] : nil, "content"))」")
        st.rename(room, title: "  이름  바꾼  방 ")
        st.pin(room, true)
        var s = st.list(RecordFilter(includeTests: true)).first { $0.id == room }
        row(g, "이름 바꾸기·고정", s?.title == "이름 바꾼 방" && s?.titleSource == "user" && s?.pinned == true, "title=\(s?.title ?? "-") src=\(s?.titleSource ?? "-") pinned=\(s?.pinned ?? false)")
        st.archive(room, true)
        let arch = st.list(RecordFilter(shelf: .archived, includeTests: true)).contains { $0.id == room }
        st.archive(room, false)
        row(g, "보관·꺼내기", arch && st.list(RecordFilter(includeTests: true)).contains { $0.id == room }, "보관 칸에 보였다가 돌아옴")
        st.rate(runs[3], good: false)
        let rated = st.get(room)?.last?.rating == false
        let fb = (try? String(contentsOf: Paths.files.appendingPathComponent("runs/\(runs[3].xTake(8))/\(runs[3]).jsonl"), encoding: .utf8))?.contains("\"type\":\"feedback\"") ?? false
        let bad = RecipesFile.rows().contains { JX.s($0, "run") == runs[3] && JX.b($0, "bad") }
        row(g, "평가 👎(턴·runs feedback·recipes bad)", rated && fb && bad, "rating=\(rated) feedback줄=\(fb) recipes bad=\(bad)")
        st.delete(room)
        s = st.list(RecordFilter(shelf: .trash, includeTests: true)).first { $0.id == room }
        row(g, "휴지통으로", s?.trashedAt != nil && !st.list(RecordFilter(includeTests: true)).contains { $0.id == room }, "trashedAt=\(s?.trashedAt.map { "\($0)" } ?? "nil")")
        let rid = st.restore(room)
        row(g, "복원", rid == room && st.list(RecordFilter(includeTests: true)).contains { $0.id == room }, "복원 id \(rid)")
        st.delete(room)
        st.rebuildIndex()
        let afterRebuild = st.list(RecordFilter(shelf: .trash, includeTests: true)).contains { $0.id == room }
        row(g, "index 재구성", afterRebuild, "재구성 뒤에도 휴지통에 보임")
        let n = st.purge([room], olderThanDays: 30)
        let runsLeft = runs.filter { FileManager.default.fileExists(atPath: Paths.files.appendingPathComponent("runs/\($0.xTake(8))/\($0).jsonl").path) }.count
        let recLeft = RecipesFile.rows().filter { runs.contains(JX.s($0, "run")) }.count
        let ledger = (try? String(contentsOf: Paths.files.appendingPathComponent("records/purged.jsonl"), encoding: .utf8))?.contains(room) ?? false
        row(g, "영구 삭제(runs·recipes·원장)", n == 1 && runsLeft == 0 && recLeft == 0 && ledger && st.get(room) == nil,
            "방 \(n) · 남은 runs \(runsLeft) · 남은 recipes 줄 \(recLeft) · 원장 \(ledger)")
        // 디스크 형식(안드로이드와 같은 키)
        let idx = (try? Data(contentsOf: Paths.files.appendingPathComponent("records/index.json"))).flatMap(JX.parse)
        row(g, "index.json 형식(v2·sessions)", JX.int(idx, "v") == 2 && idx?["sessions"] is JSON, "v=\(JX.int(idx, "v"))")
        row(g, "TitleMaker 규칙", TitleMaker.rule("음, 날씨 알려 줘") == "날씨" && TitleMaker.rule("설정해 줘요") == "설정" && TitleMaker.rule("유튜브 열어 줘") == "유튜브 열기",
            "「날씨 알려 줘」→「\(TitleMaker.rule("음, 날씨 알려 줘"))」 · 「유튜브 열어 줘」→「\(TitleMaker.rule("유튜브 열어 줘"))」")
    }

    // MARK: ② 읽기 전용 원격

    private static func ctx(_ room: String, _ req: String) -> FakeCtx {
        FakeCtx(runId: "\(AttachmentRules.stamp().replacingOccurrences(of: "_", with: "-"))-\(Int.random(in: 100...999))", roomId: room, request: req)
    }

    private static func timed(_ f: () async -> String) async -> (String, Int) { let t = Date(); let r = await f(); return (r, Int(Date().timeIntervalSince(t) * 1000)) }

    private static func remote() async {
        let g = "원격(읽기)"
        let token = RemoteTools.assistantToken()
        let t = Date()
        let h = await AssistantClient(token: token).health()
        row(g, "비서 health", h.ok, h.ok ? "version=\(JX.s(h.data, "version")) ops \(JX.arr(h.data, "ops")?.count ?? 0)개 mailTestOnly=\(JX.s(h.data, "mailTestOnly"))" : "\(h.code ?? "-") \(h.message ?? "")",
            ms: Int(Date().timeIntervalSince(t) * 1000))
        let ap = AssistantPack()
        let c = ctx("qa-remote-selftest", "시험")
        let today = KST.today()
        let monday = today.plus(-((today.weekday + 5) % 7))
        var (r, ms) = await timed { await ap.call("agenda", ["from": monday.description, "to": monday.plus(6).description], c) }
        row(g, "agenda(이번 주)", !r.hasPrefix("실패") && r.contains("조회 기간"), r.components(separatedBy: "\n").first ?? "", ms: ms)
        (r, ms) = await timed { await ap.call("briefing", [:], c) }
        row(g, "briefing", !r.hasPrefix("실패"), r.components(separatedBy: "\n").first ?? "", ms: ms)
        (r, ms) = await timed { await ap.call("memory_search", ["query": "메모"], c) }
        row(g, "memory_search(메모)", !r.hasPrefix("실패"), r.components(separatedBy: "\n").first ?? "", ms: ms)
        let cp = CapPack()
        (r, ms) = await timed { await cp.call("skill_search", ["query": "pdf"], c) }
        row(g, "skill_search(pdf)", !r.hasPrefix("실패") && r.hasPrefix("스킬"), r.components(separatedBy: "\n").prefix(2).joined(separator: " / "), ms: ms)
        let first = r.components(separatedBy: "\n").first { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)).components(separatedBy: " — ")[0] } ?? "pdf"
        (r, ms) = await timed { await cp.call("skill_view", ["name": first], c) }
        row(g, "skill_view(\(first))", !r.hasPrefix("실패") && r.contains("실행 규칙"), "\(r.count)자 · " + (r.components(separatedBy: "\n").first ?? ""), ms: ms)
        let op = OaiPack()
        (r, ms) = await timed { await op.call("web_search", ["query": "오늘 서울 날씨"], c) }
        row(g, "web_search 1회", !r.hasPrefix("실패"), (r.components(separatedBy: "\n").first ?? "").xTake(120) + " · 링크 첨부 \(c.atts.filter { $0.kind == "link" }.count)", ms: ms)
        (r, ms) = await timed { await cp.call("code_run", ["code": "print(1+1)"], c) }
        let confirmed = c.confirms.contains { $0.1.contains("코드") }
        row(g, "code_run(1+1)", r.contains("종료코드 0") && r.contains("2") || confirmed,
            confirmed ? "서버가 확인을 요구 → 가짜 문맥이 거부(실행 안 함)" : r.replacingOccurrences(of: "\n", with: " ⏎ ").xTake(160), ms: ms)
        // 같은 조회 반복 감시
        for _ in 0..<2 { _ = await cp.call("skill_search", ["query": "pdf"], c) }
        let w = await cp.call("skill_search", ["query": "pdf"], c)
        row(g, "같은 조회 반복 경고", w.contains("같은 조회를 최근"), "4번째 결과 끝에 경고")
        row(g, "trace 이벤트", c.traces.contains { JX.s($0, "type") == "assistant" } && c.traces.contains { JX.s($0, "type") == "cap" } && c.traces.contains { JX.s($0, "type") == "oai" },
            "assistant·cap·oai 이벤트 \(c.traces.count)줄 · 토큰 문자열 없음=\(!jsonString(c.traces).contains(token.isEmpty ? "@@@" : token))")
        row(g, "단계 요약 창구", RemoteTools.summarize("agenda", ["from": "2026-11-08"], outcome: "ok") == "agenda 11/8~11/8", RemoteTools.summarize("agenda", ["from": "2026-11-08"], outcome: "ok") ?? "nil")
    }

    // MARK: ④ 게이트

    private static func gates() async {
        let g = "게이트"
        let ap = AssistantPack()
        let c = ctx("qa-remote-selftest", "시험")
        let r1 = await ap.call("mail_send", ["to": "me@example.com", "subject": "시험", "body": "보내지 않는 시험"], c)
        let t1 = c.lastTrace("assistant")
        row(g, "mail_send → confirm 불림·거부·서버 안 감", c.confirms.count == 1 && r1.contains("사용자가 거부함") && t1?["code"] is NSNull && t1?["confirmId"] is NSNull,
            "confirm \(c.confirms.count)번 「\(c.confirms.first?.1.components(separatedBy: "\n").first ?? "")」 · 결과 「\(r1.xTake(40))」")
        let r2 = await ap.call("mail_send", ["to": "ME@example.com", "subject": "  시험 ", "body": "다른 본문"], c)
        row(g, "같은 대상 다시 → 묻지 않음", c.confirms.count == 1 && r2.contains("이미 사용자가 거부함"), r2.xTake(60))
        let r3 = await ap.call("event_delete", ["event_id": "nope", "calendar_id": "x"], c)
        row(g, "event_delete(조회 안 한 일정) → 묻지도 않음", c.confirms.count == 1 && r3.contains("조회하지 않은 일정"), r3.xTake(60))
        let r4 = await ap.call("memory_add", ["title": "시험", "body": "넣지 않음"], c)
        let r5 = await ap.call("event_create", ["title": "시험", "start": "2026-11-09T15:00", "end": "2026-11-09T16:00"], c)
        let evQ = c.confirms.last?.1 ?? ""
        row(g, "memory_add·event_create → confirm·거부", c.confirms.count == 3 && r4.contains("거부") && r5.contains("거부") && evQ.contains("오후 3:00–4:00"),
            "확인 창 시각 「\(evQ.components(separatedBy: "\n").first { $0.hasPrefix("시각") } ?? "")」")
        let r6 = await ap.call("mail_send", ["to": "나쁜주소", "subject": "x", "body": "y"], c)
        row(g, "인자 오류는 묻기 전에 막음", c.confirms.count == 3 && r6.hasPrefix("실패: 인자 오류"), r6.xTake(60))
        let cp = CapPack()
        let r7 = await cp.call("run", ["skill": "x", "argv": "ls | head"], c)
        row(g, "run argv 셸 문자열 거절", r7.hasPrefix("실패: 인자 오류") && r7.contains("셸"), r7.xTake(60))
        // 원격 확인 문구(서버 없이)
        let ask = RemoteAsk.Ask(jobId: "j", reqId: "r", tool: "Bash", text: "rm -rf 없음 — 시험", confirmToken: "-", askedAt: 0, expiresAt: 0)
        row(g, "원격 확인 문구", RemoteAsk.confirmText(ask, "작업").hasPrefix("🤖 맡긴 일이 확인을 기다려요 · Bash"), RemoteAsk.confirmText(ask, "작업").components(separatedBy: "\n").first ?? "")
    }

    // MARK: ③ 맡긴 일

    private static func job() async {
        let g = "맡긴 일"
        let room = "qa-remote-selftest"
        // 시험 방을 source=test 로 먼저 만든다(결과 턴이 기본 목록에 안 보이게)
        Records.store.appendTurn(room, turn: ["run": "qa-job-seed-\(AttachmentRules.stamp())", "request": "맡긴 일 시험 방", "final": "-", "status": "ok", "steps": [], "messages": [], "test": true], source: "test")
        let cp = CapPack()
        let c = ctx(room, "맡긴 일 시험")
        // 읽기 전용 명령(korean-law 의 도움말 — 정책상 자동 실행)을 뒤에서(background) — 서버가 확인을 요구하면 가짜 문맥이 거부하므로 아무것도 실행되지 않는다
        let (r, ms) = await timed { await cp.call("run", ["skill": "korean-law", "argv": ["bash", "scripts/klaw.sh", "--help"], "background": true], c) }
        let jid = RX.groups(r, "작업 ([A-Za-z0-9_-]{6,64})")?[1]
        if c.confirms.count > 0 {
            row(g, "run(background) 맡기기", true, "서버가 확인을 요구 → 거부(실행 안 함): " + (c.confirms.first?.1.components(separatedBy: "\n").first ?? ""), ms: ms)
        } else {
            row(g, "run(background) 맡기기", jid != nil, r.replacingOccurrences(of: "\n", with: " ⏎ ").xTake(160), ms: ms)
        }
        guard let jid else {
            // 맡길 수 없었으면 최근 작업 상태만 본다
            let s = await cp.call("job_status", [:], c)
            row(g, "job_status(최근)", !s.hasPrefix("실패"), s.components(separatedBy: "\n").first ?? "")
            return
        }
        row(g, "JobStore 등록", JobStore.shared.get(jid) != nil, "pending \(JobStore.shared.pending.count)")
        var st = ""
        for _ in 0..<12 {
            st = await cp.call("job_status", ["jobId": jid], c)
            if st.contains("[끝남]") || st.contains("[실패]") || st.contains("[취소됨]") { break }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
        }
        row(g, "job_status(\(jid))", !st.hasPrefix("실패"), st.components(separatedBy: "\n").dropFirst().first ?? st)
        for _ in 0..<4 {
            await JobWatcher.shared.tickOnceForTest()
            if JobStore.shared.get(jid)?.delivered == true { break }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        let landed = Records.store.get(room)?.contains { $0.run == "job-\(jid)" } ?? false
        row(g, "결과 턴 붙임(source=job)", landed && JobStore.shared.get(jid)?.delivered == true,
            "delivered=\(JobStore.shared.get(jid)?.delivered == true) · 턴 「\(Records.store.get(room)?.last?.final.xTake(60) ?? "-")」")
    }
}
#endif
