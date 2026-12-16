import Foundation

/// 홈 비서 도구 — 화면을 거치지 않고 홈맥 /api/phone 의 결정적 라우트를 부른다. 계약 docs/server-contract/CONTRACT.md §1·§3.
/// 안드로이드 AssistantTools.kt(스키마·op 조립·확인 창 문구·거부 키·결과 요약) + Agent.assistantTool(실행 흐름)을 합쳤다.
///
/// 실행 흐름: op 조립 → (쓰기면) 이번 실행 거부 대상인지 → 확인 게이트(ctx.confirm, 90초 무응답 = 거부) → confirmId(UUID)
///   → 상태 문구 → exec(정지하면 끊긴다) → 결과 글 규약 → trace「assistant」.
/// 게이트는 **도구 종류(GATED)만으로 무조건** 건다 — 모델이 건너뛸 인자는 없다. 쓰기는 재시도하지 않는다.
/// 확인 창 = 서버로 갈 정규화 인자로 만든다(보여 준 것 = 보내는 것). 토큰은 trace·결과 어디에도 넣지 않는다.
final class AssistantPack: ToolPack {

    /// 모델이 읽는 결과 글 상한(계약 §3-1)
    private static let MAX_OUT = 3000

    static let TIMEOUT: [String: TimeInterval] = [
        "agenda": 40, "brief_latest": 30, "mail_triage": 100, "mail_awaiting": 100, "mail_search": 40,
        "mail_read": 40, "memory_search": 25, "memory_get": 25, "memory_add": 25,
        "event_create": 40, "event_update": 40, "event_delete": 40, "mail_send": 40, "mail_reply": 70,
    ]

    private static func fn(_ name: String, _ desc: String, _ props: JSON = [:], _ required: [String] = []) -> JSON { Schema.fn(name, desc, props, required) }
    private static func p(_ type: String, _ desc: String) -> JSON { Schema.p(type, desc) }

    static let TOOLS: [JSON] = [
        fn("agenda", "사용자의 일정(홈 서버에 연결된 캘린더)을 조회한다. 일정 질문은 반드시 이것으로 — 기억으로 지어내거나 캘린더 앱을 열지 않는다. " +
           "결과 줄마다 id=·cal= 이 있어 event_update·event_delete 에 그대로 쓴다. 「이번 주」처럼 여러 날이면 from·to 로 한 번에 조회한다", [
            "from": p("string", "시작일 YYYY-MM-DD(한국 날짜, 생략하면 오늘)"),
            "to": p("string", "끝일 YYYY-MM-DD(그날 포함, 생략하면 from 과 같은 날 · 최대 62일)"),
            "query": p("string", "제목에 이 글이 든 일정만(선택)")]),
        fn("briefing", "홈 비서가 만든 최신 아침 브리핑(오늘 할 일·메일·일정 요약)을 가져온다. 「오늘 브리핑」 요청에 쓴다"),
        fn("mail_list", "사용자의 Gmail 메일 목록을 본다(Gmail 앱을 열지 않는다). 결과 줄의 id= 로 mail_read·mail_reply 를 부른다", [
            "kind": ["type": "string", "enum": ["unreplied", "awaiting", "search"],
                     "description": "unreplied = 답장이 필요한 메일 · awaiting = 내가 보내고 답을 기다리는 메일 · search = Gmail 검색식으로 찾기"] as JSON,
            "query": p("string", "kind=search 일 때 Gmail 검색식. 예: from:홍길동 newer_than:7d · subject:견적"),
            "n": p("integer", "몇 개(기본 10, 최대 20)")], ["kind"]),
        fn("mail_read", "메일 한 통의 본문을 읽는다(보낸 사람·받는 사람·제목·날짜·본문)", ["id": p("string", "mail_list 결과의 메일 id")], ["id"]),
        fn("memory_search", "사용자의 기억(홈 비서 기억 저장소)에서 찾는다 — 사람·고객사·프로젝트·예전 결정 같은 개인 맥락은 지어내지 말고 여기서 찾는다",
           ["query": p("string", "찾을 말(공백으로 여러 낱말)")], ["query"]),
        fn("memory_get", "기억 한 건을 전문으로 본다", ["ref": p("string", "memory_search 결과의 slug 또는 제목")], ["ref"]),
        fn("memory_add", "기억에 새 항목을 추가한다(같은 제목이 있으면 그 항목에 이어 붙는다). 사용자가 「기억해 둬」처럼 명시적으로 요청했을 때만 쓴다 — 대화에서 스스로 쌓지 않는다. " +
           "실행 전 사용자 확인 창이 뜬다", [
            "title": p("string", "제목(짧게)"), "body": p("string", "본문"), "tags": p("string", "태그(콤마로 여러 개, 선택)")], ["title", "body"]),
        fn("event_create", "사용자의 캘린더(홈 서버 연결)에 일정을 만든다. 실행 전 사용자 확인 창이 뜬다(캘린더 앱의 새 일정 화면을 열지 않는다)", [
            "title": p("string", "일정 제목"),
            "start": p("string", "시작. ISO 8601 한국 시간 예 2026-09-28T15:00:00+09:00 · 종일이면 YYYY-MM-DD"),
            "end": p("string", "끝. 같은 형식(말이 없으면 시작 1시간 뒤 · 종일이면 끝나는 날, 하루짜리는 start 와 같은 날)"),
            "all_day": p("boolean", "종일 일정이면 true"),
            "note": p("string", "메모(선택)")], ["title", "start", "end"]),
        fn("event_delete", "일정을 지운다. event_id·calendar_id 는 agenda 결과 줄의 id=·cal= 값 그대로(먼저 agenda 로 찾는다). 실행 전 사용자 확인 창이 뜬다", [
            "event_id": p("string", "agenda 결과의 id"), "calendar_id": p("string", "agenda 결과의 cal")], ["event_id", "calendar_id"]),
        fn("event_update", "기존 일정을 고친다(제목·시각·장소·메모·링크). 고칠 땐 이것 — 지우고 다시 만들지 않는다. event_id·calendar_id 는 agenda 결과 줄의 id=·cal= 그대로" +
           "(먼저 agenda 로 찾는다). 바꿀 칸만 넣는다. 실행 전 사용자 확인 창이 바뀌는 칸을 보여 준다", [
            "event_id": p("string", "agenda 결과의 id"), "calendar_id": p("string", "agenda 결과의 cal"),
            "title": p("string", "새 제목(바꿀 때만)"),
            "start": p("string", "새 시작(바꿀 때만) — event_create 와 같은 형식"),
            "end": p("string", "새 끝(바꿀 때만) — 시작을 바꾸면 끝도 함께"),
            "all_day": p("boolean", "종일로 바꿀 때 true"),
            "location": p("string", "장소(바꿀 때만)"),
            "url": p("string", "링크 http(s) 주소(바꿀 때만 — 지도·회의 링크 등)"),
            "note": p("string", "메모 — 통째로 바뀐다. 덧붙이려면 기존 메모 + 새 글을 모두 넣는다")], ["event_id", "calendar_id"]),
        fn("mail_send", "새 메일을 보낸다. 발신 주소는 홈 비서 서버에 설정된 주소이고 받는 사람의 답장은 사용자 메일함으로 온다. 본문은 네가 평문으로 직접 쓴다. " +
           "보내기 전 확인 창이 받는 사람·제목·본문을 사용자에게 보여 주므로 따로 초안 확인을 받지 않는다(받는 사람·내용이 애매할 때만 되묻는다)", [
            "to": p("string", "받는 사람 주소 1~5개(콤마)"),
            "subject": p("string", "제목(200자 이내)"),
            "body": p("string", "본문(평문)"),
            "cc": p("string", "참조 주소(콤마, 선택 · to 와 합쳐 5개까지)"),
            "attachments": ["type": "array",
                            "description": "글 파일 첨부(선택, 3개·합계 300KB) — 「문서로 정리해 보내 줘」면 문서 전체는 여기(.md), 본문엔 짧은 요약. 이름은 .md·.txt·.csv",
                            "items": ["type": "object",
                                      "properties": ["name": p("string", "파일 이름 예: seedance_조사_20260930.md"), "content": p("string", "파일 내용 전체")] as JSON,
                                      "required": ["name", "content"]] as JSON] as JSON], ["to", "subject", "body"]),
        fn("mail_reply", "받은 메일에 답장한다(원문 스레드로 이어진다 · 받는 사람과 제목은 원문에서 서버가 정한다 · 발신은 홈 비서 주소). 본문은 네가 평문으로 쓴다. " +
           "보내기 전 확인 창이 원문 보낸 사람·제목·답장 본문을 보여 준다", [
            "id": p("string", "mail_list·mail_read 의 메일 id"), "body": p("string", "답장 본문(평문)")], ["id", "body"]),
    ]

    static let NAMES: Set<String> = Schema.names(TOOLS)
    /// 조회만 하는 도구 — 게이트 없음
    static let READ_ONLY: Set<String> = ["agenda", "briefing", "mail_list", "mail_read", "memory_search", "memory_get"]
    /// 쓰기 도구 — 도구 종류만으로 무조건 확인 게이트(계약 §0-1)
    static let GATED: Set<String> = ["memory_add", "event_create", "event_update", "event_delete", "mail_send", "mail_reply"]

    /// 받는 사람 없이 「내 메일로 보내 줘」의 규칙. 본인 주소는 빌드 설정 FOLDAGENT_MAIL_SELF — 비면 주소를 되묻게 한다
    static var selfMailRule: String {
        Prefs.MAIL_SELF.isEmpty
            ? "받는 사람을 말하지 않은 「메일로 보내 줘」「내 메일로」는 본인 주소가 설정돼 있지 않으니 finish 로 받을 주소를 한 번 묻는다 — 주소를 지어내지 않는다."
            : "받는 사람을 말하지 않은 「메일로 보내 줘」「내 메일로」는 사용자 본인 주소 \(Prefs.MAIL_SELF) 으로 보낸다 — 주소를 되묻거나 기억에서 찾지 않는다."
    }

    static let PROMPT = """
    ## 홈 비서 도구(홈맥 연결 — iPad 화면을 쓰지 않는다)
    - 사용자의 일정·메일·기억·브리핑 같은 개인 정보는 반드시 agenda · mail_list · mail_read · memory_search · memory_get · briefing 으로 조회한다. 기억이나 이전 대화로 지어내지 않고, 캘린더·Gmail 앱 화면을 열어 찾지 않는다(질문형이어도 도구로 조회한 뒤 finish 로 답한다).
    - 일정 만들기·고치기·지우기는 event_create · event_update · event_delete, 메일 보내기·답장은 mail_send · mail_reply 로 한다. 시각은 한국 시간(+09:00)으로 쓴다. 「내일」「이번 주」는 오늘 날짜 기준으로 계산한다. 고치거나 지울 일정은 먼저 agenda 로 찾아 그 줄의 id=·cal= 을 쓴다. 일정의 제목·시각·장소·메모·링크를 바꿀 땐 event_update 하나로 — 지우고 다시 만들지 않는다.
    - \(selfMailRule)
    - 메일 본문은 네가 쓴다. 보내기 전 확인 창이 초안을 보여 주므로 finish 로 초안 확인을 따로 받지 않는다 — 받는 사람·내용이 애매할 때만 되묻는다. 발신은 홈 비서 서버에 설정된 주소이고, 답장은 mail_list·mail_read 의 id 로 원문 스레드에 이어진다.
    - memory_add 는 사용자가 「기억해 둬」처럼 명시적으로 요청했을 때만 쓴다. 대화에서 스스로 기억을 쌓지 않는다.
    - 쓰기 도구가 「사용자가 거부함」「시험 제한」을 돌려주면 같은 대상으로 다시 부르지 말고 finish 로 알린다. 결과 줄의 id= 같은 내부 값은 사용자에게 읽어 주지 않는다.
    """

    // ToolPack
    var names: Set<String> { Self.NAMES }
    var schemas: [JSON] { Self.TOOLS }
    /// 계약 ToolPack.summarize — 단계 줄 요약(안드로이드 summarize 그대로)
    func summarize(_ name: String, _ args: JSON, _ outcome: String) -> String? { Self.NAMES.contains(name) ? Self.summarize(name, args, outcome) : nil }
    /// 지금 시각 줄을 붙인다 — 모델은 오늘 날짜를 모른다(「오늘·내일·다음 주」 해석)
    var prompt: String { Self.PROMPT + "\n\n## 지금\n" + KST.nowLine() }

    struct ArgError: Error { let message: String }
    private static func require(_ ok: Bool, _ m: @autoclosure () -> String) throws { if !ok { throw ArgError(message: m()) } }

    // MARK: 실행

    func call(_ name: String, _ a: JSON, _ ctx: ToolContext) async -> String {
        let t0 = Date()
        let gated = Self.GATED.contains(name)
        var op = "?"
        var sent: JSON?
        var confirmId: String?
        var reply: RemoteReply?
        var cancelledOut = false
        let memo = RemoteTools.memo(ctx.runId)

        var outcome: String = await { () async -> String in
            let token = RemoteTools.assistantToken()
            if token.isEmpty { return "실패: 홈 비서 연결이 설정되지 않았다(설정 › 홈 비서) — finish 로 알릴 것" }
            var args: JSON
            do { (op, args) = try Self.op(name, a) } catch let e as ArgError { return "실패: 인자 오류 — \(e.message)" } catch { return "실패: 인자 오류" }
            if name == "memory_add" { args["runId"] = ctx.runId }   // 서버가 source=foldagent:<runId> 로 남긴다
            sent = args
            let client = AssistantClient(token: token)
            if gated {
                // 거부된 대상은 이번 실행에서 다시 묻지 않는다. 키·확인 창은 서버로 갈 정규화 인자로 — 보여 준 것 = 보내는 것
                let key = Self.gateKey(name, args)
                let denied: Int? = memo.with { m in
                    guard m.declined.contains(key) else { return nil }
                    m.declinedRetries += 1; return m.declinedRetries
                }
                if let n = denied {
                    ctx.trace(["type": "guard", "data": ["kind": "declined_assistant", "key": key.xTake(80), "count": n]])
                    return "실패: 이미 사용자가 거부함 — 다시 묻지 않았다. 실행하지 말고 finish 할 것"
                }
                // 확인 창에 넣을 맥락: 답장은 원문(보낸 사람·제목)을 먼저 읽고, 지우기·고치기는 이번 실행에서 agenda 로 본 일정
                var gctx: JSON?
                switch name {
                case "mail_reply":
                    ctx.status(Self.status("mail_read"))
                    let r = await client.exec("mail_read", ["id": JX.s(a, "id").xTrim], confirmId: nil, timeout: Self.TIMEOUT["mail_read"] ?? 40,
                                              cancelled: { ctx.isCancelled })
                    if !r.ok {
                        reply = r
                        if ctx.isCancelled { cancelledOut = true; return "사용자가 멈춤" }
                        return "실패: 답장할 원문을 못 읽음 — " + RemoteTools.failText(r)
                    }
                    gctx = JX.obj(r.data, "message") ?? r.data
                case "event_delete", "event_update":
                    // 이번 실행에서 agenda 로 본 일정만 — 새 턴에 기록의 id 로 바로 부르면 확인 창에 제목·시각이 빠졌다(리뷰 runtime#2)
                    guard let ev = memo.with({ $0.seenEvents[JX.s(args, "event_id").xTrim] }) else {
                        return "실패: 이번 실행에서 조회하지 않은 일정이라 확인 창에 제목·시각을 보여 줄 수 없다 — 먼저 agenda 로 그 일정을 찾은 뒤 그 줄의 id=·cal= 로 다시 부를 것"
                    }
                    // 메모는 통째로 바뀐다 — agenda 는 메모를 200자에서 자른다(사용자 2026-09-29)
                    if name == "event_update" && !JX.s(args, "note").xTrim.isEmpty && JX.s(ev, "note").count >= 190 {
                        return "실패: 이 일정의 기존 메모가 길어(조회 결과가 잘림) 메모를 통째로 바꾸면 뒷부분이 사라진다 — 메모는 건드리지 말고 링크는 url, 장소는 location 으로 넣을 것"
                    }
                    // 확인 창에 보이는 일정의 캘린더로 보낸다(리뷰 safety#8)
                    if let cal = JX.opt(ev, "calendarId") { args["calendar_id"] = cal; sent = args }
                    gctx = ev
                default: gctx = nil
                }
                if ctx.isCancelled { cancelledOut = true; return "사용자가 멈춤" }
                let ok = await ctx.confirm(Self.gateText(name, args, gctx), title: Self.confirmTitle(name))
                ctx.trace(["type": "confirm", "data": ["label": name, "what": "홈 비서 \(op)", "ok": ok]])
                if ctx.isCancelled { cancelledOut = true; return "사용자가 멈춤" }
                if !ok {
                    memo.with { _ = $0.declined.insert(key) }
                    return "실패: 사용자가 거부함(또는 응답 없음) — 실행하지 않았다. 다시 묻지 말고 finish 할 것"
                }
                confirmId = memo.with { m in
                    if let c = m.confirmIds[key] { return c }
                    let c = UUID().uuidString; m.confirmIds[key] = c; return c
                }
            }
            ctx.status(Self.status(name))
            // 답장은 원문 읽기에 이미 한 번 보냈다 — bodySent 가 그 요청으로 켜져 있으면 안 되니 본 요청은 새 클라이언트로
            let main = name == "mail_reply" ? AssistantClient(token: token) : client
            let r = await main.exec(op, args, confirmId: confirmId, timeout: Self.TIMEOUT[op] ?? 40, cancelled: { ctx.isCancelled })
            reply = r
            // 쓰기 요청이 홈맥에 닿은 뒤 끊김·시간 초과로 끝났으면 이미 실행됐을 수 있다 — 「안 됨」으로 알리면 다시 보내 이중 발송이 된다
            let unknown = gated && !r.ok && main.bodySent && RemoteTools.uncertain(r)
            if !r.ok && ctx.isCancelled {
                cancelledOut = true
                return unknown ? "사용자가 멈춤 — 단 요청이 이미 홈맥에 닿아 실행됐을 수 있다(결과 불명). 다시 보내기 전에 확인할 것" : "사용자가 멈춤"
            }
            if unknown {
                return "실패: 결과 불명 — \(RemoteTools.failText(r)). 요청이 홈맥에 닿아 이미 실행됐을 수 있다. " +
                    "같은 요청을 다시 보내지 말고 finish 로 사용자에게 확인을 부탁할 것(메일은 mail_list, 일정은 agenda 로 확인할 수 있다)"
            }
            // 사용자가 멈추지 않았는데 서버가 끊김(499)을 돌려준 경우 — 「멈춤」으로 보고하면 모델이 사용자가 멈춘 줄 안다
            if r.code == "cancelled" { return "실패: 홈맥 쪽에서 요청이 끊김" + (r.message.map { " (\($0))" } ?? "") }
            if !r.ok { return "실패: " + RemoteTools.failText(r) }
            var data = r.data ?? [:]
            if name == "agenda" {
                let evs = JX.objs(data, "events")
                memo.with { m in for e in evs { if let id = JX.opt(e, "id") { m.seenEvents[id] = e } } }
            }
            // 쓰기 도구 결과 줄엔 받는 사람·제목이 필요하다 → 실제로 보낸 정규화 인자를 request 로 넣어 준다. agenda 도 조회 기간 머리에
            if gated || name == "agenda" { data["request"] = args }
            return Self.format(name, data) +
                (gated && JX.b(data, "replay") ? "\n(같은 확인으로 이미 실행된 요청 — 홈맥이 다시 실행하지 않고 첫 결과를 돌려줬다)" : "")
        }()

        if Self.READ_ONLY.contains(name) && !cancelledOut && !outcome.hasPrefix("실패") {
            if let w = RemoteTools.repeatGuard(ctx, name, key: "\(name) \(jsonString(sent ?? a))", kind: "assistant_repeat") { outcome += w }
        }
        var traceArgs = a
        if let b = a["body"] as? String { traceArgs["body"] = b.xTake(80) }
        traceArgs.removeValue(forKey: "attachments")
        // 한 식으로 쓰면 Xcode 26.2 컴파일러가 타입 검사 시간 초과로 실패한다(홈맥 실측) → 나눠 채운다
        var d: JSON = ["tool": name, "op": op, "args": traceArgs, "gated": gated]
        d["ms"] = Int(Date().timeIntervalSince(t0) * 1000)
        d["ok"] = reply?.ok == true && !outcome.hasPrefix("실패")
        d["code"] = (reply?.code).map { $0 as Any } ?? NSNull()
        d["confirmId"] = confirmId.map { $0 as Any } ?? NSNull()
        d["sent_keys"] = sent.map { Array($0.keys).sorted() as Any } ?? NSNull()
        ctx.trace(["type": "assistant", "data": d])
        return outcome
    }

    static func confirmTitle(_ name: String) -> String {
        switch name {
        case "mail_send", "mail_reply": return "보내기 전에 확인할게요"
        case "memory_add": return "기억에 넣기 전에 확인할게요"
        default: return "일정 바꾸기 전에 확인할게요"
        }
    }

    // MARK: 인자 다듬기

    private static func str(_ o: JSON?, _ keys: String...) -> String { JX.firstOf(o, keys) }
    private static func bool(_ o: JSON?, _ k: String) -> Bool { JX.b(o, k) }
    private static func oneLine(_ s: String, _ max: Int) -> String { let t = RX.squash(s); return t.count <= max ? t : t.xTake(max) + "…" }
    private static func cut(_ s: String, _ max: Int) -> String { s.count <= max ? s : s.xTake(max) + "…(이하 \(s.count - max)자 생략)" }

    /// 줄 목록을 상한 안에서 잇고 넘치면 「…외 N건」(계약 §3-1)
    private static func capLines(_ head: String, _ lines: [String], _ max: Int = MAX_OUT) -> String {
        var sb = head
        for (i, line) in lines.enumerated() {
            let reserve = i < lines.count - 1 ? 16 : 0
            if sb.count + 1 + line.count > max - reserve { return sb + "\n…외 \(lines.count - i)건" }
            sb += "\n" + line
        }
        return sb
    }

    /// data 안의 첫 배열 — 서버가 {entries|items|results|events|data:[…]} 중 어느 키로 감싸도 읽는다
    private static func firstArray(_ o: JSON, _ prefer: String...) -> [JSON] {
        for k in prefer { if let a = o[k] as? [Any] { return a.compactMap { $0 as? JSON } } }
        for (_, v) in o { if let a = v as? [Any] { return a.compactMap { $0 as? JSON } } }
        return []
    }

    /// mail_send 첨부 — md·txt·csv, 3개·합계 300KB(서버와 같은 규칙)
    private static func attachmentsOf(_ args: JSON) throws -> [JSON] {
        guard let raw = args["attachments"] as? [Any] else { return [] }
        try require(raw.count <= 3, "첨부는 3개까지")
        var total = 0
        var out: [JSON] = []
        for (i, x) in raw.enumerated() {
            guard let o = x as? JSON else { throw ArgError(message: "첨부 \(i + 1) 은 {name, content}") }
            let name = JX.s(o, "name").xTrim, content = JX.s(o, "content")
            try require(!name.isEmpty && name.count <= 80 && RX.test(name, "\\.(md|txt|csv)$", .caseInsensitive) && !RX.test(name, "[\\\\/:*?\"<>|]"),
                        "첨부 \(i + 1) 이름은 .md·.txt·.csv, 80자 이내, 경로 문자 없이")
            try require(!content.xTrim.isEmpty, "첨부 \(i + 1) 내용이 비었다")
            total += content.xBytes
            try require(total <= 300_000, "첨부 합계 300KB 초과")
            out.append(["name": name, "content": content])
        }
        return out
    }

    // MARK: 시각

    private static func dayOf(_ raw: String) -> KST.Day? { KST.parseDate(raw) ?? KST.parseTime(raw).map(KST.day(of:)) }

    /// 시작~끝 한 줄(KST). human = 「9/28(월) 오후 3:00–4:00」(확인 창) · 아니면 「9/28(월) 15:00–16:00」(모델용 목록)
    private static func span(_ startRaw: String, _ endRaw: String, _ allDay: Bool, human: Bool) -> String {
        let sd = KST.parseDate(startRaw), ed = KST.parseDate(endRaw)
        let st = KST.parseTime(startRaw), et = KST.parseTime(endRaw)
        if allDay || (sd != nil && (ed != nil || endRaw.xTrim.isEmpty)) {
            guard let a = sd ?? st.map(KST.day(of:)) else { return "\(startRaw) ~ \(endRaw) 종일" }
            let b = ed ?? et.map(KST.day(of:)) ?? a
            return !(b > a) ? "\(KST.label(a)) 종일" : "\(KST.label(a))–\(KST.label(b)) 종일"
        }
        guard let st else { return endRaw.xTrim.isEmpty ? startRaw : "\(startRaw) ~ \(endRaw)" }
        let f: (Date) -> String = human ? KST.ampm : KST.hm24
        let head = "\(KST.label(KST.day(of: st))) \(f(st))"
        guard let et else { return endRaw.xTrim.isEmpty ? head : "\(head) ~ \(endRaw)" }
        if KST.day(of: et) == KST.day(of: st) {
            // 같은 날 · 같은 오전/오후면 「오후 3:00–4:00」처럼 뒤쪽 오전/오후를 뺀다
            let tail = human && (KST.hour(st) < 12) == (KST.hour(et) < 12) ? KST.ampm(et).xAfter(" ") : f(et)
            return "\(head)–\(tail)"
        }
        return "\(head) – \(KST.label(KST.day(of: et))) \(f(et))"
    }

    /// 모델이 준 시각 → 서버에 보낼 ISO KST(+09:00). 오프셋이 없으면 한국 시간. 날짜만이면 그대로
    private static func normTime(_ raw: String, _ what: String) throws -> String {
        let s = raw.xTrim
        if KST.parseDate(s) != nil { return s }
        guard let t = KST.parseTime(s) else {
            throw ArgError(message: "\(what) 시각을 읽지 못함: 「\(s.xTake(40))」 — 예 2026-09-28T15:00:00+09:00 또는 종일이면 2026-09-28")
        }
        return KST.isoOut(t)
    }

    /// event_create 의 종일 판정 — all_day 가 true 거나, 시작·끝이 둘 다 날짜만이면 종일
    private static func isAllDay(_ a: JSON) -> Bool {
        bool(a, "all_day") || (KST.parseDate(str(a, "start")) != nil && (str(a, "end").isEmpty || KST.parseDate(str(a, "end")) != nil))
    }

    // MARK: 메일 주소

    private static let EMAIL = "[^\\s@<>,;\"]+@[^\\s@<>,;\"]+\\.[^\\s@<>,;\"]+"
    private static let SERVER_EMAIL = "[^\\s@<>(),;:\"]+@[^\\s@<>(),;:\"]+\\.[^\\s@<>(),;:\"]+"

    /// 「홍길동 <a@example.com>, c@example.com; …」 → 주소 목록(보이는 그대로)
    private static func addrs(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",;\n")).map { $0.xTrim }.filter { !$0.isEmpty }.map { part in
            RX.groups(part, "<([^>]+)>")?[1].xTrim ?? part.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        }
    }

    /// 헤더의 첫 주소 — 서버 phoneOps addrOf 와 같은 규칙(첫 「<…>」, 없으면 첫 콤마 앞)·소문자. 주소 모양이 아니면 ""
    private static func firstAddr(_ header: String) -> String {
        let a = (RX.groups(header, "<([^>]+)>")?[1] ?? header.components(separatedBy: ",")[0]).xTrim.lowercased()
        return RX.full(a, SERVER_EMAIL) ? a : ""
    }

    /// 목록 줄용 보낸 사람 — 「홍길동 <a@example.com>」 → 「홍길동」, 이름이 없으면 주소
    private static func who(_ raw: String) -> String {
        let name = raw.xBefore("<").xTrim.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).xTrim
        if raw.contains("<") && !name.isEmpty { return name }
        var t = raw.xTrim
        if t.hasPrefix("<") { t.removeFirst() }
        if t.hasSuffix(">") { t.removeLast() }
        return t
    }

    // MARK: op 조립·인자 검증

    /// 도구 인자 → 서버 op 와 args. 서버는 허용 목록 op 만 받고 argv 를 스스로 조립한다(계약 §0-4) — 여기서는 키만 고르고 모양을 다듬는다
    static func op(_ name: String, _ args: JSON) throws -> (String, JSON) {
        func s(_ k: String) -> String { str(args, k) }
        func need(_ ks: String...) throws { for k in ks { try require(!s(k).isEmpty, "\(k) 가 비었다") } }
        switch name {
        case "agenda":
            let fromS = s("from"), toS = s("to")
            let from: KST.Day
            if fromS.isEmpty { from = KST.today() } else {
                guard let d = dayOf(fromS) else { throw ArgError(message: "from 은 YYYY-MM-DD: 「\(fromS.xTake(30))」") }
                from = d
            }
            let to: KST.Day
            if toS.isEmpty { to = from } else {
                guard let d = dayOf(toS) else { throw ArgError(message: "to 는 YYYY-MM-DD: 「\(toS.xTake(30))」") }
                to = d
            }
            try require(!(to < from), "to(\(to)) 가 from(\(from)) 보다 앞이다")
            try require(!(to > from.plus(62)), "한 번에 62일까지만 조회한다 — 기간을 나눠 부를 것")
            var o: JSON = ["from": from.description, "to": to.description]
            if !s("query").isEmpty { o["query"] = s("query") }
            return ("agenda", o)
        case "briefing": return ("brief_latest", [:])
        case "mail_list":
            let n = (args["n"] as? NSNumber)?.intValue ?? Int(s("n")) ?? 10
            let nn = min(20, max(1, n))
            switch s("kind") {
            case "unreplied": return ("mail_triage", ["n": nn])
            case "awaiting": return ("mail_awaiting", ["n": nn])
            case "search": try need("query"); return ("mail_search", ["query": s("query"), "n": nn])
            case "": throw ArgError(message: "kind 가 비었다 — unreplied · awaiting · search 중 하나")
            default: throw ArgError(message: "kind 는 unreplied · awaiting · search 중 하나(받은 값: \(s("kind").xTake(20)))")
            }
        case "mail_read": try need("id"); return ("mail_read", ["id": s("id")])
        case "memory_search": try need("query"); return ("memory_search", ["query": s("query")])
        case "memory_get": try need("ref"); return ("memory_get", ["ref": s("ref")])
        case "memory_add":
            try need("title", "body")
            try require(s("title").count <= 120, "title 은 120자 이내")
            let tags = addrs(s("tags")).joined(separator: ",")
            var o: JSON = ["title": s("title"), "body": s("body")]
            if !tags.isEmpty { o["tags"] = tags }
            return ("memory_add", o)
        case "event_create":
            try need("title", "start", "end")
            let allDay = isAllDay(args)
            var o: JSON = ["title": s("title"), "all_day": allDay]
            if allDay {
                guard let a = dayOf(s("start")) else { throw ArgError(message: "start 날짜를 읽지 못함: 「\(s("start").xTake(40))」") }
                guard let b = dayOf(s("end")) else { throw ArgError(message: "end 날짜를 읽지 못함: 「\(s("end").xTake(40))」") }
                try require(!(b < a), "끝 날짜가 시작보다 앞이다")
                o["start"] = a.description; o["end"] = b.description
            } else {
                let st = try normTime(s("start"), "start"), et = try normTime(s("end"), "end")
                try require(KST.parseDate(st) == nil && KST.parseDate(et) == nil, "시각 일정은 start·end 둘 다 시각이 있어야 한다(종일이면 all_day=true)")
                try require(KST.parseTime(et)! > KST.parseTime(st)!, "끝 시각이 시작보다 앞이거나 같다")
                o["start"] = st; o["end"] = et
            }
            if !s("note").isEmpty { o["note"] = s("note") }
            return ("event_create", o)
        case "event_update":
            try need("event_id", "calendar_id")
            var o: JSON = ["event_id": s("event_id"), "calendar_id": s("calendar_id")]
            let allDay = bool(args, "all_day") || KST.parseDate(s("start")) != nil
            if !s("start").isEmpty || !s("end").isEmpty {
                if allDay {
                    var a: KST.Day?, b: KST.Day?
                    if !s("start").isEmpty { guard let x = dayOf(s("start")) else { throw ArgError(message: "start 날짜를 읽지 못함: 「\(s("start").xTake(40))」") }; a = x }
                    if !s("end").isEmpty { guard let x = dayOf(s("end")) else { throw ArgError(message: "end 날짜를 읽지 못함: 「\(s("end").xTake(40))」") }; b = x }
                    if let a, let b { try require(!(b < a), "끝 날짜가 시작보다 앞이다") }
                    if let a { o["start"] = a.description }
                    if let b { o["end"] = b.description }
                    o["all_day"] = true
                } else {
                    let st = s("start").isEmpty ? nil : try normTime(s("start"), "start")
                    let et = s("end").isEmpty ? nil : try normTime(s("end"), "end")
                    if let st, let et { try require(KST.parseTime(et)! > KST.parseTime(st)!, "끝 시각이 시작보다 앞이거나 같다") }
                    if let st { o["start"] = st }
                    if let et { o["end"] = et }
                }
            }
            if !s("title").isEmpty { try require(s("title").count <= 200, "title 은 200자 이내"); o["title"] = s("title") }
            if !s("location").isEmpty { o["location"] = s("location") }
            if !s("note").isEmpty { o["note"] = s("note") }
            if !s("url").isEmpty { try require(RX.full(s("url"), "https?://\\S+"), "url 은 http(s) 주소"); o["url"] = s("url") }
            try require(o.count > 2, "바꿀 칸(title·start·end·location·note·url)이 하나도 없다")
            return ("event_update", o)
        case "event_delete":
            try need("event_id", "calendar_id")
            return ("event_delete", ["event_id": s("event_id"), "calendar_id": s("calendar_id")])
        case "mail_send":
            try need("to", "subject", "body")
            let to = addrs(s("to")), cc = addrs(s("cc"))
            try require(!to.isEmpty, "to 에 주소가 없다")
            if let bad = (to + cc).first(where: { !RX.full($0, EMAIL) }) { throw ArgError(message: "주소 형식이 아니다: 「\(bad.xTake(60))」") }
            try require(to.count + cc.count <= 5, "받는 사람·참조 합쳐 5개까지(지금 \(to.count + cc.count)개)")
            try require(s("subject").count <= 200, "제목은 200자 이내")
            try require(s("body").count <= 20_000, "본문은 20,000자 이내")
            let atts = try attachmentsOf(args)
            var o: JSON = ["to": to.joined(separator: ","), "subject": s("subject"), "body": s("body")]
            if !cc.isEmpty { o["cc"] = cc.joined(separator: ",") }
            if !atts.isEmpty { o["attachments"] = atts }
            return ("mail_send", o)
        case "mail_reply":
            try need("id", "body")
            try require(s("body").count <= 20_000, "본문은 20,000자 이내")
            return ("mail_reply", ["id": s("id"), "body": s("body")])
        default:
            throw ArgError(message: "홈 비서 도구가 아님: \(name)")
        }
    }

    // MARK: 확인 창

    /// 본문 앞 n자 — 줄바꿈은 살리고 넘치면 「…(총 N자)」
    private static func preview(_ s: String, _ n: Int) -> String { s.count <= n ? s : s.xTake(n).trimmingCharacters(in: .whitespacesAndNewlines) + "…(총 \(s.count)자)" }

    /// 확인 창 문구 — 사람이 판단할 모든 것(계약 §0-2). 시각은 KST 「9/28(월) 오후 3:00–4:00」
    /// - gctx: mail_reply 면 미리 읽은 원문 · event_delete·event_update 면 이번 실행 agenda 로 본 일정
    static func gateText(_ name: String, _ args: JSON, _ gctx: JSON? = nil) -> String {
        func s(_ k: String) -> String { str(args, k) }
        switch name {
        case "mail_send":
            let to = addrs(s("to")), cc = addrs(s("cc"))
            var b = "✉️ 메일을 보낼까요?\n\n"
            b += "받는 사람(\(to.count)): \(to.joined(separator: ", "))\n"
            if !cc.isEmpty { b += "참조(\(cc.count)): \(cc.joined(separator: ", "))\n" }
            b += "제목: \(s("subject"))\n"
            b += "보내는 주소: 홈 비서(\(Prefs.MAIL_FROM_LABEL.isEmpty ? "서버 설정 주소" : Prefs.MAIL_FROM_LABEL))\n\n"
            b += preview(s("body"), 300)
            // 첨부는 이름·크기·앞 줄 — 무엇이 나가는지 보이게
            for x in ((try? attachmentsOf(args)) ?? []) {
                let c = JX.s(x, "content")
                let lines = c.components(separatedBy: "\n")
                b += "\n\n📎 \(JX.s(x, "name")) (\(String(format: "%.1f", Double(c.xBytes) / 1024))KB · \(lines.count)줄)\n"
                b += preview(lines.filter { !$0.xTrim.isEmpty }.prefix(4).joined(separator: "\n"), 160)
            }
            return b
        case "mail_reply":
            let from = str(gctx, "from"), replyTo = str(gctx, "replyTo", "reply_to"), subj = str(gctx, "subject")
            let reSubj = subj.isEmpty ? "" : (subj.lowercased().hasPrefix("re:") ? subj : "Re: \(subj)")
            // 실제 받는 사람 = 서버와 같은 규칙(Reply-To 첫 주소 ?? From 첫 주소) — 원문 보낸 사람만 보여 주면 다른 주소로 나갔다(리뷰 safety#2)
            let fromAddr = firstAddr(from)
            let to = firstAddr(replyTo).xOr(fromAddr)
            var b = "↩️ 답장을 보낼까요?\n\n"
            b += "받는 사람: \(to.xOr("?(원문을 못 읽음)"))"
            if !to.isEmpty && to != fromAddr { b += " ⚠️ 원문 보낸 사람과 다름(원문의 Reply-To)" }
            b += "\n"
            // 보낼 본문을 원문 정보보다 먼저 — 뒤에 두면 확인 창 아래로 밀려 안 보였다(2026-09-27 실기 T9)
            if !reSubj.isEmpty { b += "답장 제목: \(reSubj)\n" }
            b += "보내는 주소: 홈 비서(\(Prefs.MAIL_FROM_LABEL.isEmpty ? "서버 설정 주소" : Prefs.MAIL_FROM_LABEL))\n\n"
            b += preview(s("body"), 300) + "\n\n"
            b += "원문: \(from.xOr("?(원문을 못 읽음)"))"
            let d = str(gctx, "date")
            if !d.isEmpty { b += " · " + (KST.parseTime(d).map { "\(KST.label(KST.day(of: $0))) \(KST.ampm($0))" } ?? d) }
            b += "\n원문 제목: \(subj.xOr("?"))"
            return b
        case "event_create":
            let allDay = isAllDay(args)
            var b = "📅 일정을 만들까요?\n\n"
            b += "제목: \(s("title"))\n"
            b += "시각: \(span(s("start"), s("end"), allDay, human: true))\n"
            if allDay { b += "종일: 예\n" }
            if !s("note").isEmpty { b += "메모: \(preview(s("note"), 200))\n" }
            return b.trimmingCharacters(in: .whitespacesAndNewlines)
        case "event_update":
            var b = "✏️ 일정을 고칠까요?\n\n"
            let title = str(gctx, "summary", "title")
            let ctxAllDay = bool(gctx, "allDay") || bool(gctx, "all_day")
            if gctx != nil && !title.isEmpty {
                b += "일정: \(title)\n"
                b += "시각: \(span(str(gctx, "start"), str(gctx, "end"), ctxAllDay, human: true))\n"
                let cal = str(gctx, "calendar"); if !cal.isEmpty { b += "캘린더: \(cal)\n" }
            } else { b += "⚠️ 이번 대화에서 조회하지 않은 일정이라 제목·시각을 모릅니다.\n" }
            b += "\n바뀌는 것:\n"
            if !s("title").isEmpty { b += "· 제목: \(title.xOr("?")) → \(s("title"))\n" }
            if !s("start").isEmpty || !s("end").isEmpty {
                let ns = s("start").xOr(str(gctx, "start")), ne = s("end").xOr(str(gctx, "end"))
                b += "· 시각: → \(span(ns, ne, bool(args, "all_day") || ctxAllDay, human: true))\n"
            }
            // agenda 는 장소·링크를 주지 않는다 — 모르는 전 값을 「없음」이라 하지 않는다
            if !s("location").isEmpty { b += "· 장소: → \(s("location"))\n" }
            if !s("url").isEmpty { b += "· 링크: → \(s("url"))\n" }
            if !s("note").isEmpty {
                let cur = str(gctx, "note"); if !cur.isEmpty { b += "· 지금 메모: \(preview(cur, 120))\n" }
                b += "· 새 메모(통째로 바뀜): \(preview(s("note"), 200))\n"
            }
            return b.trimmingCharacters(in: .whitespacesAndNewlines)
        case "event_delete":
            var b = "🗑️ 일정을 지울까요?\n\n"
            let title = str(gctx, "summary", "title")
            if gctx != nil && !title.isEmpty {
                b += "제목: \(title)\n"
                b += "시각: \(span(str(gctx, "start"), str(gctx, "end"), bool(gctx, "allDay") || bool(gctx, "all_day"), human: true))\n"
                let cal = str(gctx, "calendar"); if !cal.isEmpty { b += "캘린더: \(cal)\n" }
            } else { b += "⚠️ 이번 대화에서 조회하지 않은 일정이라 제목·시각을 모릅니다.\n" }
            b += "id: \(s("event_id"))"
            return b
        case "memory_add":
            var b = "🧠 기억에 추가할까요?\n\n"
            b += "제목: \(s("title"))\n"
            let tags = addrs(s("tags")); if !tags.isEmpty { b += "태그: \(tags.joined(separator: ", "))\n" }
            b += "\n" + preview(s("body"), 200)
            return b
        default:
            return "「\(name)」 실행할까요?"
        }
    }

    /// 거부 기억 키 = 도구명:대상(계약 §0-3). 같은 대상을 모양만 바꿔 다시 부르면 같은 키가 나오게 다듬는다
    static func gateKey(_ name: String, _ args: JSON) -> String {
        func s(_ k: String) -> String { str(args, k) }
        func norm(_ t: String) -> String { RX.squash(t).lowercased() }
        let target: String
        switch name {
        case "mail_send":
            target = addrs(s("to")).map { $0.lowercased() }.sorted().joined(separator: ",") + "|" + norm(s("subject")) +
                ((args["attachments"] as? [Any]).map { a in "|" + a.map { JX.s($0 as? JSON, "name") }.joined(separator: ",") } ?? "")
        case "mail_reply": target = s("id")
        case "event_create":
            let st = s("start")
            target = norm(s("title")) + "|" + (KST.parseDate(st)?.description ?? KST.parseTime(st).map(KST.isoOut) ?? st)
        case "event_delete": target = s("event_id")
        case "event_update": target = s("event_id") + "|" + ["title", "start", "end", "location", "url", "note"].map { norm(s($0)) }.joined(separator: "|")
        case "memory_add": target = norm(s("title"))
        default: target = jsonString(args)
        }
        return "\(name):\(target)"
    }

    // MARK: 결과 요약

    /// 성공 결과 → 모델이 읽을 글(계약 §3-1). 일정 줄엔 id·cal, 메일 줄엔 id 를 남긴다. 3,000자 상한 「…외 N건」
    static func format(_ name: String, _ data: JSON) -> String {
        let req = JX.obj(data, "request") ?? [:]
        let out: String
        switch name {
        case "agenda": out = fmtAgenda(data)
        case "briefing": out = fmtBrief(data)
        case "mail_list": out = fmtMailList(data)
        case "mail_read": out = fmtMailRead(data)
        case "memory_search": out = fmtMemSearch(data)
        case "memory_get": out = fmtMemGet(data)
        case "mail_send":
            let to = addrs(str(req, "to")), cc = addrs(str(req, "cc"))
            let id = str(data, "id")
            out = "✅ 메일 보냄 — to \(to.joined(separator: ", "))" + (cc.isEmpty ? "" : " · 참조 \(cc.joined(separator: ", "))") +
                " · 제목 「\(str(req, "subject"))」" + (id.isEmpty ? "" : " (id=\(id))")
        case "mail_reply":
            let id = str(data, "id")
            out = "✅ 답장 보냄 — to \(str(data, "to").xOr("?")) · 제목 「\(str(data, "subject").xOr("?"))」" + (id.isEmpty ? "" : " (id=\(id))") +
                // 원문에 Message-ID 가 없으면 서버가 스레드 헤더 없이 보낸다 — 사용자에게 알릴 것
                (JX.has(data, "threaded") && !bool(data, "threaded") ? " ⚠️ 원문 Message-ID 가 없어 스레드로 이어지지 않은 새 메일로 갔다" : "")
        case "event_create":
            out = "✅ 일정 만듦 — 「\(str(req, "title"))」 \(span(str(req, "start"), str(req, "end"), isAllDay(req), human: false))" +
                " (id=\(str(data, "id").xOr("?")) cal=\(str(data, "calendarId", "calendar_id").xOr("?")))"
        case "event_update":
            let changed = [("title", "제목"), ("start", "시작"), ("end", "끝"), ("location", "장소"), ("url", "링크"), ("note", "메모")]
                .filter { !str(req, $0.0).isEmpty }.map { $0.1 }.joined(separator: ", ")
            out = "✅ 일정 고침 — 바꾼 칸: \(changed)" + (str(req, "title").isEmpty ? "" : " · 새 제목 「\(str(req, "title"))」") +
                " (id=\(str(req, "event_id")) cal=\(str(req, "calendar_id")))"
        case "event_delete":
            out = JX.has(data, "deleted") && !bool(data, "deleted") ? "실패: 서버가 삭제되지 않았다고 답함 (id=\(str(req, "event_id")))"
                : "✅ 일정 삭제 — id=\(str(req, "event_id"))"
        case "memory_add":
            if JX.has(data, "ok") && !bool(data, "ok") { out = "실패: 기억 추가 안 됨 — \(str(data, "error", "message").xOr("사유 없음"))" }
            else {
                let slug = str(data, "slug")
                out = "✅ 기억에 추가 — 「\(str(req, "title"))」" + (str(data, "action") == "updated" ? " (같은 제목 항목에 이어 붙임)" : "") + (slug.isEmpty ? "" : " slug=\(slug)")
            }
        default: out = jsonString(data)
        }
        return out.count <= MAX_OUT ? out : out.xTake(MAX_OUT) + "\n…(3,000자에서 자름)"
    }

    private static func fmtAgenda(_ data: JSON) -> String {
        let ev = firstArray(data, "events", "items").filter { _ in true }
        let events = ev.filter { !$0.isEmpty }
        // 조회 기간을 결과 머리에 — 기간 없이 「일정 1건」만 주자 모델이 오늘을 잘못 알고 다시 조회했다(2026-09-27 실기 T1)
        var range = ""
        if let r = JX.obj(data, "request"), let f = KST.parseDate(str(r, "from")) {
            let t = KST.parseDate(str(r, "to")) ?? f
            range = t == f ? KST.label(f) : "\(KST.label(f))~\(KST.label(t))"
        }
        let head = range.isEmpty ? "" : "조회 기간 \(range) · "
        // request 키는 배열이 아니라 firstArray 에 안 걸린다
        if events.isEmpty { return "\(head)해당 기간 일정 없음" }
        let lines = events.map { e -> String in
            let allDay = bool(e, "allDay") || bool(e, "all_day")
            let cal = str(e, "calendar").xOr(str(e, "calendarId", "calendar_id"))
            var b = span(str(e, "start"), str(e, "end"), allDay, human: false)
            b += " " + str(e, "summary", "title").xOr("(제목 없음)")
            if !cal.isEmpty { b += " [\(cal)]" }
            let label = str(e, "labelName"); if !label.isEmpty { b += " #\(label)" }
            b += " (id=\(str(e, "id")) cal=\(str(e, "calendarId", "calendar_id")))"
            let note = str(e, "note"); if !note.isEmpty { b += " — 메모: \(oneLine(note, 80))" }
            return b
        }
        return capLines("\(head)일정 \(events.count)건:", lines)
    }

    private static func fmtBrief(_ data: JSON) -> String {
        // {brief:null} · {ok:false,error:no_briefing} · {ok:true,markdown} · {brief:{date,markdown}} 모두 받는다
        let b = JX.obj(data, "brief") ?? data
        let md = str(b, "markdown", "body", "content", "text")
        if md.isEmpty || (data.keys.contains("brief") && data["brief"] is NSNull) { return "아직 만들어진 브리핑이 없음" }
        let date = str(b, "date")
        // 결번 날엔 latest 가 며칠 전 것이다 — 오늘 것처럼 읽히지 않게 밝힌다(리뷰 server#6)
        let stale = KST.parseDate(date).map { $0 != KST.today() } ?? false
        let head = date.isEmpty ? "" : (stale ? "브리핑(\(date)) ⚠️ 오늘(\(KST.today())) 것이 아님 — 가장 최근 브리핑\n" : "브리핑(\(date))\n")
        return cut(head + md.xTrim, MAX_OUT - 40)
    }

    private static func mailWhen(_ raw: String) -> String { KST.parseTime(raw).map { "\(KST.label(KST.day(of: $0))) \(KST.hm24($0))" } ?? raw.xTake(25) }

    private static func fmtMailList(_ data: JSON) -> String {
        let items = firstArray(data, "items", "messages", "threads", "results")
        if items.isEmpty { return "해당 메일 없음" }
        let lines = items.map { m -> String in
            let id = str(m, "id", "messageId", "threadId")
            var b = "• " + mailWhen(str(m, "date"))
            b += " " + who(str(m, "from", "to")).xOr("?")
            b += " — 「" + oneLine(str(m, "subject"), 80).xOr("(제목 없음)") + "」"
            let kind = str(m, "kind"); if !kind.isEmpty { b += " [\(kind)]" }
            // awaiting 의 id 는 스레드 첫 메일(내가 보낸 것)이다 — 여기에 mail_reply 하면 나에게 간다(서버가 막는다, 리뷰 runtime#10)
            if kind == "awaiting" { b += " (내가 보낸 메일 — mail_reply 대상 아님)" }
            let snip = str(m, "snippet"); if !snip.isEmpty { b += "\n  " + oneLine(snip, 100) }
            b += " (id=\(id))"
            return b
        }
        let total = JX.int(data, "total", items.count)
        return capLines(total > items.count ? "메일 \(total)건 중 최근 \(items.count)건:" : "메일 \(items.count)건:", lines)
    }

    private static func fmtMailRead(_ data: JSON) -> String {
        let m = JX.obj(data, "message") ?? data
        var head = "보낸 사람: \(str(m, "from").xOr("?"))\n"
        let to = str(m, "to"); if !to.isEmpty { head += "받는 사람: \(to)\n" }
        let cc = str(m, "cc"); if !cc.isEmpty { head += "참조: \(cc)\n" }
        head += "제목: \(str(m, "subject").xOr("(제목 없음)"))\n"
        let d = str(m, "date"); if !d.isEmpty { head += "날짜: \(mailWhen(d))\n" }
        let th = str(m, "threadId")
        head += "(id=\(str(m, "id"))" + (th.isEmpty ? "" : " thread=\(th)") + ")\n\n"
        let body = str(m, "body", "text", "snippet").xOr("(본문 없음)")
        return head + cut(body.xTrim, max(200, MAX_OUT - head.count - 40))
    }

    private static func fmtMemSearch(_ data: JSON) -> String {
        let ent = firstArray(data, "entries", "results", "items")
        if ent.isEmpty { return "기억에서 찾지 못함" }
        let lines = ent.map { e -> String in
            var b = "• " + str(e, "title").xOr("(제목 없음)")
            let slug = str(e, "slug"); if !slug.isEmpty { b += " (slug=\(slug))" }
            let tags = str(e, "tags"); if !tags.isEmpty { b += " #" + tags.replacingOccurrences(of: ", ", with: " #") }
            let u = str(e, "updated"); if !u.isEmpty { b += " · 갱신 " + (KST.parseTime(u).map { KST.label(KST.day(of: $0)) } ?? u.xTake(10)) }
            let sm = str(e, "summary", "snippet"); if !sm.isEmpty { b += "\n  " + oneLine(sm, 140) }
            return b
        }
        return capLines("기억 \(ent.count)건:", lines)
    }

    private static func fmtMemGet(_ data: JSON) -> String {
        // 스크립트 {ok, meta, body} · 웹 {entry:{meta, body}} · 못 찾음 {ok:false, error:not_found}
        let e = JX.obj(data, "entry") ?? data
        if JX.has(data, "ok") && !bool(data, "ok") && !JX.has(e, "body") { return "기억 없음 — \(str(data, "ref").xOr(str(data, "error")))" }
        let meta = JX.obj(e, "meta") ?? e
        var head = "# \(str(meta, "title").xOr("(제목 없음)"))"
        let slug = str(meta, "slug"); if !slug.isEmpty { head += " (slug=\(slug))" }
        head += "\n"
        let tags = str(meta, "tags"); if !tags.isEmpty { head += "태그: \(tags)\n" }
        let up = str(meta, "updated"); if !up.isEmpty { head += "갱신: \(up.xTake(10))\n" }
        head += "\n"
        return head + cut(str(e, "body").xOr("(본문 없음)").xTrim, max(200, MAX_OUT - head.count - 40))
    }

    // MARK: 한 줄 요약·상태

    /// steps.summary 용 한 줄(예 `agenda 9/28~9/28`, `mail_send → minji@… 「제목」`)
    static func summarize(_ name: String, _ args: JSON, _ outcome: String) -> String {
        func s(_ k: String) -> String { str(args, k) }
        func d(_ raw: String) -> String { dayOf(raw).map { "\($0.m)/\($0.d)" } ?? raw.xTake(16) }
        var head: String
        switch name {
        case "agenda":
            let from = s("from").isEmpty ? d(KST.today().description) : d(s("from"))
            head = "agenda \(from)~\(s("to").isEmpty ? from : d(s("to")))" + (s("query").isEmpty ? "" : " 「\(s("query").xTake(20))」")
        case "briefing": head = "briefing"
        case "mail_list": head = "mail_list \(s("kind"))" + (s("query").isEmpty ? "" : " 「\(s("query").xTake(30))」")
        case "mail_read": head = "mail_read \(s("id").xTake(24))"
        case "memory_search": head = "memory_search 「\(s("query").xTake(30))」"
        case "memory_get": head = "memory_get \(s("ref").xTake(40))"
        case "memory_add": head = "memory_add 「\(s("title").xTake(30))」"
        case "event_create": head = "event_create 「\(s("title").xTake(30))」 " + span(s("start"), s("end"), isAllDay(args), human: false).xTake(40)
        case "event_delete": head = "event_delete \(s("event_id").xTake(24))"
        case "event_update": head = "event_update \(s("event_id").xTake(12)) " + ["title", "start", "end", "location", "url", "note"].filter { !s($0).isEmpty }.joined(separator: ",")
        case "mail_send":
            let to = addrs(s("to"))
            let first = to.first.map { a in a.contains("@") ? a.xBefore("@") + "@…" : a.xTake(20) } ?? "?"
            head = "mail_send → \(first)" + (to.count > 1 ? " 외 \(to.count - 1)" : "") + " 「\(s("subject").xTake(30))」"
        case "mail_reply": head = "mail_reply \(s("id").xTake(24))"
        default: head = name
        }
        if outcome.hasPrefix("사용자가 멈춤") { head += " ⏹" } else if outcome.hasPrefix("실패") { head += " ✗" }
        return head
    }

    /// 원격 호출 중 상태 문구
    static func status(_ name: String) -> String {
        switch name {
        case "agenda": return "📅 일정 확인 중…"
        case "briefing": return "📰 브리핑 가져오는 중…"
        case "mail_list": return "📬 메일 확인 중…"
        case "mail_read": return "📬 메일 읽는 중…"
        case "memory_search", "memory_get": return "🧠 기억 찾는 중…"
        case "memory_add": return "🧠 기억에 추가하는 중…"
        case "event_create": return "📅 일정 만드는 중…"
        case "event_delete": return "📅 일정 지우는 중…"
        case "event_update": return "📅 일정 고치는 중…"
        case "mail_send": return "✉️ 메일 보내는 중…"
        case "mail_reply": return "✉️ 답장 보내는 중…"
        default: return "⏳ 홈 비서 호출 중…"
        }
    }
}
