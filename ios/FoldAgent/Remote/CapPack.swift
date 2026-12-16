import Foundation

/// 스킬·실행·MCP 도구 — 홈맥 `/api/phone/exec` 의 새 op(비서와 같은 주소·토큰). 계약 docs/server-contract/CONTRACT.md §1-2·§1-3, DELEGATION.md, INPUTS.md.
/// 안드로이드 CapTools.kt(스키마·op 검증·확인 문구·결과 글·첨부 받기) + Agent.capTool(실행 흐름).
///
/// **승인 판정은 서버가 한다**(§0-1): 첫 호출 → auto 면 그대로 결과
///   → need_confirm 이면 data.confirm 의 서버 문구를 그대로 ctx.confirm(90초 무응답 = 거부)
///     → 승인: 같은 args + confirmId(UUID, 거부 키마다 하나) + confirmToken 재전송 / 거부: 이번 실행 거부 목록(키 = 도구:대상:토큰 앞 16자)
///   → not_allowed(deny) 면 「차단된 동작 — 다시 시도하지 말 것」
/// run 결과가 job 이면 「맡김」 + JobStore 등록 — 모델은 기다리지 않고 finish. 실행 op 가 닿은 뒤 끊기면 「결과 불명 — 다시 보내지 말 것」.
final class CapPack: ToolPack {
    private static func fn(_ name: String, _ desc: String, _ props: JSON = [:], _ required: [String] = []) -> JSON { Schema.fn(name, desc, props, required) }
    private static func p(_ type: String, _ desc: String) -> JSON { Schema.p(type, desc) }

    /// 폰(iPad)에서 올린 파일(계약 INPUTS §3) — 서버가 작업 폴더 in/ 에 복사한다. 모델은 [받은 파일] 블록의 id 만 넘긴다
    private static let INPUTS_SCHEMA: JSON = ["type": "array", "items": ["type": "string"],
                                              "description": "[받은 파일] 의 파일 id(최대 5, 선택) — 작업 폴더의 in/ 에 들어간다"]

    static let TOOLS: [JSON] = [
        fn("skill_search", "사용자 홈맥에 있는 스킬(유튜브 분석·법령 검색·문서 변환·데이터 조회 등 준비된 작업 도구)을 찾는다. 전용 도구로 안 되는 일이면 먼저 이것으로 찾고, " +
           "고른 스킬은 skill_view 로 문서를 읽은 뒤 run 으로 실행한다", [
            "query": p("string", "무엇을 하려는지(예: 유튜브 요약, 법령 조문, pdf 변환)"), "n": p("integer", "몇 개(기본 8)")], ["query"]),
        fn("skill_view", "스킬 문서(SKILL.md 또는 스킬 안 참고 파일)를 읽는다. 끝에 이 스킬에서 자동 실행·승인·차단되는 명령 규칙이 붙는다. " +
           "run 에 넣을 명령은 반드시 여기서 읽은 문서에 적힌 것만 쓴다", [
            "name": p("string", "skill_search 결과의 스킬 이름"),
            "path": p("string", "스킬 안 참고 파일 경로(선택, 기본 SKILL.md)"),
            "offset": p("integer", "이어 읽을 위치(문서가 길면 결과 끝에 알려 준다)")], ["name"]),
        fn("run", "스킬 문서에 적힌 명령 하나를 홈맥에서 실행한다. 셸을 쓰지 않으므로 argv 배열로 준다(파이프·&&·;·리다이렉트 불가 — 나눠서 부른다). " +
           "읽기 명령은 바로 돌고, 파일 생성·외부 호출은 사용자 확인 창이, 유료 API 는 비용 확인 창이 뜬다. 발송·게시·삭제는 막혀 있다. " +
           "오래 걸리는 작업은 홈맥이 뒤에서 돌리고(「맡김」) 끝나면 알림이 온다 — 그때는 기다리지 말고 finish 로 맡겼다고 알린다", [
            "skill": p("string", "스킬 이름"),
            "argv": ["type": "array", "items": ["type": "string"],
                     "description": "명령과 인자를 하나씩(예: [\"python3\", \"scripts/search.py\", \"연차\"]). 스크립트 경로는 스킬 폴더 기준"] as JSON,
            "background": p("boolean", "오래 걸릴 게 분명하면 true — 뒤에서 돌리고 끝나면 알림"),
            "stdin": p("string", "표준 입력으로 넘길 글(선택, 20KB 이하)"),
            "then": p("string", "뒤에서 돌 때: 끝난 뒤 원래 요청을 마치려고 이어서 할 일(예: 「받은 영상에서 00:01·04:46 프레임을 뽑아 노트 「AI서대표 요약」에 추가」). " +
                      "적어 두면 결과가 오는 대로 앱이 자동으로 이어서 한다 — 남은 단계가 있으면 반드시 적는다"),
            "inputs": INPUTS_SCHEMA,
            "from_job": p("string", "앞선 run·code_run·claude_task 의 작업 id — 새 폴더 대신 그 작업 폴더에서 이어 실행한다(새로 생기거나 바뀐 파일만 결과에 붙는다)")],
           ["skill", "argv"]),
        fn("code_run", "파이썬 코드를 홈맥 격리 상자에서 실행한다(인터넷 없음·20초·메모리 256MB, numpy·matplotlib·ffmpeg·python-docx·openpyxl·pypdf·reportlab 있음 · 한글 글꼴 /usr/share/fonts/truetype/nanum/NanumGothic.ttf). 계산·표 정리·그래프(matplotlib 로 png 저장)·워드·엑셀·PDF 만들기(docx·xlsx·pdf 스킬 문서의 방법대로)·" +
           "영상 프레임 뽑기(subprocess 로 ffmpeg -ss 시각 -i /in/파일 -frames:v 1 -threads 1 out.jpg — 상자 안에선 -threads 1 이 없으면 PNG·화질 옵션 인코딩이 실패한다)에 쓴다. 작업 폴더(현재 폴더)에 저장한 파일은 채팅에 붙는다", [
            "code": p("string", "실행할 python 코드(결과는 print 로)"),
            "from_job": p("string", "앞선 run·code_run 의 작업 id — 그 작업 폴더를 /in 에 읽기 전용으로 붙인다(받은 영상·파일을 이어서 가공할 때. 채팅에 못 붙은 큰 파일도 여기 있다)"),
            "files": p("object", "작업 폴더에 미리 둘 작은 텍스트 파일 {이름: 내용}(선택)"),
            "inputs": INPUTS_SCHEMA], ["code"]),
        fn("mcp_tools", "홈맥에 연결된 MCP 서버와 그 도구 목록(이름·설명·인자)을 본다. mcp_call 전에 인자 모양을 여기서 확인한다", [
            "server": p("string", "서버 이름(선택, 없으면 전체)")]),
        fn("mcp_call", "홈맥 MCP 서버의 도구 하나를 부른다. 읽기가 아닌 동작은 확인 창이 뜨고, 발송·게시·삭제는 막혀 있다", [
            "server": p("string", "mcp_tools 의 서버 이름"), "tool": p("string", "도구 이름"),
            "args": p("object", "도구 인자(mcp_tools 에 나온 모양 그대로)")], ["server", "tool", "args"]),
        fn("claude_task", "홈맥의 Claude Code 에게 일을 통째로 맡긴다(스킬·코드 수정·파일 정리·긴 조사). 늘 뒤에서 돌고 끝나면 알림 — 결과·만든 파일은 이 방에 붙는다. " +
           "읽기는 알아서 하고, 파일 쓰기·명령 실행은 그때마다 사용자에게 확인을 묻는다. 발송·게시·삭제는 막혀 있다(초안까지)", [
            "task": p("string", "맡길 일 — 사용자 요청을 한국어 그대로, 필요한 맥락(대상·조건·원하는 산출물)을 붙여서"),
            "title": p("string", "알림에 보일 짧은 이름(선택)"),
            "then": p("string", "끝난 뒤 원래 요청을 마치려고 앱이 이어서 할 일(선택, 예: 「만든 초안을 mail_send 로 사용자에게」). run 의 then 과 같다"),
            "inputs": INPUTS_SCHEMA], ["task"]),
        fn("job_status", "홈맥에 맡긴 작업의 상태·결과를 본다(사용자가 물을 때만 — 끝나면 알림이 오므로 반복해서 확인하지 않는다)", [
            "jobId": p("string", "작업 id(없으면 최근 5개)")]),
        fn("job_cancel", "홈맥에 맡긴 작업을 취소한다", ["jobId": p("string", "작업 id")], ["jobId"]),
    ]
    static let NAMES: Set<String> = Schema.names(TOOLS)
    /// 조회만 — 같은 조회 반복 감시에 쓴다. 승인 판정과 무관하다(승인 판정은 늘 서버)
    static let READ_ONLY: Set<String> = ["skill_search", "skill_view", "mcp_tools", "job_status"]
    /// 홈맥에서 무언가를 실행하는 도구 — 닿은 뒤 끊기면 「결과 불명」(다시 보내지 말 것)
    static let EXEC: Set<String> = ["run", "code_run", "mcp_call", "job_cancel", "claude_task"]

    static let TIMEOUT: [String: TimeInterval] = [
        "skill_search": 25, "skill_view": 25, "run": 110, "code_run": 45,
        "mcp_tools": 30, "mcp_call": 100, "job_status": 25, "job_cancel": 25, "claude_task": 30,
    ]
    static let BACKGROUND_TIMEOUT: TimeInterval = 30   // background:true 는 job 만들고 바로 돌아온다

    static let PROMPT = """
    ## 끝까지 스스로(2026-09-27 사용자: 「알아서 쭉 할 수 있는 걸 중간에 멈추고 묻는다」)
    - 사용자에게 되묻는 건 요청이 정말 모호해 어느 쪽으로 해도 틀릴 때만. 스킬 문서가 모델·옵션·저장 위치를 「사용자에게 물어라」라고 해도 문서의 기본·권장값으로 진행하고, 답에 무엇으로 했는지 한 줄 밝힌다.
    - 승인이 필요한 명령도 「진행할까요?」로 먼저 묻지 않는다 — 바로 부르면 확인 창이 뜬다(그게 질문이다).
    - 「할 수 없다」로 끝내기 전에 다른 길(code_run·from_job·다른 스킬·web_search)을 한 번 더 찾는다. 막힌 이유만 말하고 멈추지 않는다.
    - 여러 단계 요청은 한 번에 끝까지 한다. 중간 보고로 finish 하지 않는다.

    ## 방법 고르기(choose_way — 도구 목록에 있을 때만, 2026-09-28 사용자)
    - 요청을 처리할 길이 실질적으로 다른 2~3개(iPad 앱 화면에서 직접 / 웹 검색 / 홈맥 Claude Code 위임 / 스킬 실행 등)이고 사용자가 방법을 정하지 않았으면 **첫 단계에서** choose_way 를 한 번 부른다 — 선택지마다 detail 에 걸리는 시간·화면 사용·비용 한 줄, 가장 나은 것을 recommended.
    - 앱 화면에서 바로 되는 일은 그 길을 선택지에 넣는다. 예: 유튜브 채널 영상 찾기 → 「유튜브 앱에서 직접」.
    - 길이 사실상 하나거나 단순한 요청(앱 열기·기기 설정·짧은 질문·메모 등)이면 쓰지 않는다. 고른 뒤엔 되묻지 않고 그 방법으로 끝까지 한다.
    - 카드엔 늘 「직접 답하기」가 붙는다 — 사용자가 직접 답하면 그 글이 방법·조건이다(선택지에 없어도 그대로 따른다).

    ## 홈맥 스킬·코드 실행·MCP(iPad 화면을 쓰지 않는다)
    - 전용 도구(홈 비서·기기 제어·web_search·image_gen 등)로 되는 일이면 그걸 먼저 쓴다.
    - 스킬이 필요해 보이면 skill_search → skill_view 로 문서를 읽고, 거기 적힌 명령을 argv 로 run 한다. 명령·옵션을 지어내지 않는다 — 문서에 없으면 --help 로 먼저 확인한다.
    - run 은 셸이 아니다. 파이프·&&·;·리다이렉트는 못 쓴다 — 나눠서 부르고, 파일은 작업 폴더(현재 폴더)에 쓰게 한다.
    - 발송·게시·삭제는 스킬로 하지 않는다(홈맥이 막는다). 메일은 mail_send·mail_reply 로만.
    - 계산·표·그래프·영상 프레임(ffmpeg)은 code_run(파이썬, 인터넷 없음). 앞 작업이 만든 파일(받은 영상 등)은 from_job 으로 /in 에서 읽는다 — 다시 받지 않는다.
    - 사용자의 모임·강의·세션 기록·업무 데이터처럼 웹에 없을 법한 것은 web_search 전에 skill_search 로 먼저 찾는다 — 결과에 MCP 서버(「mcp:」)도 나온다.
    - 확인 창에서 거부되면 같은 명령을 다시 부르지 말고 finish 로 알린다. 「차단된 동작」이면 다시 시도하지 않는다.
    - 「맡김」이 오면 홈맥이 뒤에서 돌리는 중이다 — 기다리거나 job_status 를 되풀이하지 말고 finish 로 「맡겼고 끝나면 알림이 온다」고 알린다.
      원래 요청에 남은 단계가 있으면 run 의 then 에 적어 둔다 — 결과가 오면 앱이 자동으로 이어서 한다(사용자가 다시 시킬 필요 없게).
    - 사용자가 보낸 파일은 [받은 파일] 의 파일 id 로만 쓴다 — code_run·claude_task·run 의 inputs 에 id 를 넣으면 작업 폴더의 in/ 에 들어간다
      (code_run 은 in/<이름>, run 은 argv 에 in/<이름>, claude_task 는 task 에 「in/ 의 파일」이라고 적는다). 기기 경로를 지어내지 않는다.
    - 앞선 작업 폴더에서 이어 실행하려면 run 에 from_job(작업 id) — 그 폴더가 현재 폴더가 된다.
    - 만든 파일·그림은 채팅에 자동으로 붙는다. 결과 글에 없는 파일 이름을 지어내지 않는다.
    - 여러 스킬을 엮어야 하거나, 코드를 고치거나, 30초 넘게 걸릴 조사·정리는 claude_task 로 통째로 맡긴다. 전용 도구·run·code_run 한두 번으로 되면 그걸 먼저.
      발송은 맡기지 않는다 — 초안까지 맡기고 보내기는 mail_send(then 에 적어 둔다). 맡긴 뒤엔 finish 로 「맡겼고 끝나면 알림, 중간 확인은 앱에 뜬다」고 알린다.
    """

    var names: Set<String> { Self.NAMES }
    var schemas: [JSON] { Self.TOOLS }
    /// 계약 ToolPack.summarize — 단계 줄 요약(안드로이드 summarize 그대로)
    func summarize(_ name: String, _ args: JSON, _ outcome: String) -> String? { Self.NAMES.contains(name) ? Self.summarize(name, args, outcome) : nil }
    var prompt: String { Self.PROMPT }

    // MARK: 실행

    func call(_ name: String, _ a: JSON, _ ctx: ToolContext) async -> String {
        let t0 = Date()
        var op = "?"
        var sent: JSON?
        var confirmId: String?
        var confirmClass: String?
        var reply: RemoteReply?
        var jobId: String?
        var cancelledOut = false
        let executes = Self.EXEC.contains(name)
        let memo = RemoteTools.memo(ctx.runId)

        var outcome: String = await { () async -> String in
            let token = RemoteTools.assistantToken()
            if token.isEmpty { return "실패: 홈 비서 연결이 설정되지 않았다(설정 › 홈 비서) — finish 로 알릴 것" }
            var args: JSON
            do { (op, args) = try Self.op(name, a) } catch let e as AssistantPack.ArgError { return "실패: 인자 오류 — \(e.message)" } catch { return "실패: 인자 오류" }
            // job 이 결과를 맡긴 방에 붙이도록(계약 §2) — 첫 요청부터 넣어 confirmToken 이 이것까지 덮는다(재전송도 같은 값)
            if name == "run" {
                args["sessionId"] = ctx.roomId; args["runId"] = ctx.runId
                args["title"] = RX.squash(ctx.request).xTake(60)
            }
            // claude_task 는 늘 job — 결과를 붙일 방·실행을 같이 보낸다(DELEGATION §3-1)
            if name == "claude_task" { args["sessionId"] = ctx.roomId; args["runId"] = ctx.runId }
            sent = args
            let timeout = name == "run" && JX.b(args, "background") ? Self.BACKGROUND_TIMEOUT : (Self.TIMEOUT[op] ?? 40)
            ctx.status(Self.status(name))
            var client = AssistantClient(token: token)
            var r = await client.exec(op, args, confirmId: nil, timeout: timeout, cancelled: { ctx.isCancelled })
            if !r.ok && r.code == "need_confirm" && !ctx.isCancelled {
                let d = r.data ?? [:]
                let conf = JX.obj(d, "confirm") ?? [:]
                let tok = JX.opt(d, "confirmToken")
                confirmClass = JX.s(conf, "class").xTrim.xOr("confirm")
                let text = Self.confirmText(name, args, conf)
                // 보여 줄 서버 문구나 토큰이 없으면 묻지 않는다 — 무엇이 실행될지 모르는 채로 승인받지 않는다(§0-2)
                guard let tok, !text.xTrim.isEmpty else {
                    return "실패: 홈맥이 확인을 요구했지만 확인 문구·토큰이 없어 묻지 않았다(실행 안 함) — 다시 시도하지 말고 finish 로 알릴 것"
                }
                let key = "\(name):\(Self.gateTarget(name, args)):\(tok.xTake(16))"
                let denied: Int? = memo.with { m in
                    guard m.declined.contains(key) else { return nil }
                    m.declinedRetries += 1; return m.declinedRetries
                }
                if let n = denied {
                    ctx.trace(["type": "guard", "data": ["kind": "declined_cap", "key": key.xTake(80), "count": n]])
                    return "실패: 이미 사용자가 거부함 — 다시 묻지 않았다. 실행하지 말고 finish 할 것"
                }
                let ok = await ctx.confirm(text, title: "홈맥에서 실행 전에 확인할게요")
                ctx.trace(["type": "confirm", "data": ["label": name, "what": "홈맥 \(op) (\(confirmClass!))", "ok": ok]])
                if ctx.isCancelled { cancelledOut = true; return "사용자가 멈춤" }
                if !ok {
                    memo.with { _ = $0.declined.insert(key) }
                    return "실패: 사용자가 거부함(또는 응답 없음) — 실행하지 않았다. 다시 묻지 말고 finish 할 것"
                }
                confirmId = memo.with { m in
                    if let c = m.confirmIds[key] { return c }
                    let c = UUID().uuidString; m.confirmIds[key] = c; return c
                }
                ctx.status(Self.status(name))
                // 새 클라이언트 — bodySent 를 이 요청으로만 재야 「결과 불명」 판정이 맞다
                client = AssistantClient(token: token)
                r = await client.exec(op, args, confirmId: confirmId, timeout: timeout, confirmToken: tok, cancelled: { ctx.isCancelled })
            }
            reply = r
            let unknown = executes && !r.ok && client.bodySent && RemoteTools.uncertain(r)
            if !r.ok && ctx.isCancelled {
                cancelledOut = true
                return unknown ? "사용자가 멈춤 — 단 요청이 이미 홈맥에 닿아 실행됐을 수 있다(결과 불명). 다시 보내기 전에 job_status 로 확인할 것" : "사용자가 멈춤"
            }
            if unknown {
                return "실패: 결과 불명 — \(Self.capFailText(r)). 요청이 홈맥에 닿아 이미 실행(또는 작업 등록)됐을 수 있다. " +
                    "같은 요청을 다시 보내지 말고 finish 로 사용자에게 알릴 것(맡긴 작업은 job_status 로 볼 수 있다)"
            }
            if r.code == "cancelled" { return "실패: 홈맥 쪽에서 요청이 끊김" + (r.message.map { " (\($0))" } ?? "") }
            // 승인 뒤 재전송에도 need_confirm — 서버가 본 요청이 달라졌다. 다시 묻지 않는다(무한 확인 방지)
            if r.code == "need_confirm" { return "실패: 승인 뒤에도 홈맥이 다시 확인을 요구함 — 실행 안 됨. 다시 시도하지 말고 finish 로 알릴 것" }
            if !r.ok { return "실패: " + Self.capFailText(r) }
            let data = r.data ?? [:]
            let jid = JX.opt(data, "jobId")
            let promoted = JX.b(data, "promoted")
            // 정책 long:true 로 서버가 만든 job 은 {mode:"job", jobId, promoted:false} 로 오고 state 가 없다 — mode 도 본다
            let handedOff = (name == "claude_task" && jid != nil) || (name == "run" && jid != nil &&
                (promoted || JX.b(args, "background") || JX.s(data, "mode") == "job" || ["queued", "running"].contains(JX.s(data, "state"))))
            if handedOff, let jid {
                jobId = jid
                let jobTitle = JX.s(args, "title").xTrim.isEmpty ? (name == "claude_task" ? RX.squash(JX.s(args, "task")).xTake(60) : "") : JX.s(args, "title")
                let jobSkill = name == "claude_task" ? "claude" : JX.s(args, "skill")
                // 사슬 깊이(계약 INPUTS §5): 사람이 시킨 실행 = 1, 자동 이어가기 실행 = 앞 깊이 + 1
                let depth = RemoteTools.chainDepth(ctx.roomId, request: ctx.request) + 1
                JobStore.shared.register(jobId: jid, sessionId: ctx.roomId, runId: ctx.runId, title: jobTitle, tool: name, skill: jobSkill,
                                         then: JX.s(a, "then").xTrim, depth: depth)
                JobWatcher.shared.kick()
                if name == "claude_task" { return Self.format(name, data) }
                return "맡김 — 작업 \(jid), 끝나면 알림" + (promoted ? " (90초를 넘겨 홈맥이 뒤로 돌렸다)" : "") +
                    "\n기다리거나 job_status 를 되풀이하지 말고 finish 로 사용자에게 「홈맥에 맡겼고 끝나면 알림이 온다」고 알릴 것"
            }
            let atts = ctx.isCancelled ? [] : await Self.attachments(client, name, data, cancelled: { ctx.isCancelled })
            atts.forEach { ctx.addAttachment($0) }
            if !atts.isEmpty { ctx.trace(["type": "attach", "data": ["count": atts.count, "titles": atts.map { $0.title.xTake(60) }]]) }
            let imgs = atts.filter { $0.kind == "image" }.map { $0.title }
            return Self.format(name, data) +
                (atts.isEmpty ? "" : "\n(첨부 \(atts.count)개를 채팅에 붙였다" + (imgs.isEmpty ? "" : " — 그림: \(imgs.joined(separator: ", "))") + ")") +
                (JX.b(data, "replay") ? "\n(같은 확인으로 이미 실행된 요청 — 홈맥이 다시 실행하지 않고 첫 결과를 돌려줬다)" : "")
        }()

        if Self.READ_ONLY.contains(name) && !cancelledOut && !outcome.hasPrefix("실패") {
            if let w = RemoteTools.repeatGuard(ctx, name, key: "\(name) \(jsonString(sent ?? a))", kind: "cap_repeat") { outcome += w }
        }
        // 코드·stdin 은 80자만. argv 는 그대로(명령 원문 — 키는 argv 가 아니라 서버가 env 로 넣는다)
        var traceArgs = a
        for k in ["code", "stdin", "task"] { if let v = a[k] as? String { traceArgs[k] = v.xTake(80) } }
        // 한 식으로 쓰면 Xcode 26.2 컴파일러가 타입 검사 시간 초과로 실패한다(홈맥 실측) → 나눠 채운다
        var d: JSON = ["tool": name, "op": op, "args": traceArgs]
        d["ms"] = Int(Date().timeIntervalSince(t0) * 1000)
        d["ok"] = reply?.ok == true && !outcome.hasPrefix("실패")
        d["code"] = (reply?.code).map { $0 as Any } ?? NSNull()
        d["class"] = confirmClass.map { $0 as Any } ?? NSNull()
        d["confirmId"] = confirmId.map { $0 as Any } ?? NSNull()
        d["jobId"] = jobId.map { $0 as Any } ?? NSNull()
        ctx.trace(["type": "cap", "data": d])
        return outcome
    }

    /// 스킬·실행 서버 실패 → 모델이 읽을 사유. deny 는 시험 제한이 아니라 정책 차단이다(계약 §1-2)
    static func capFailText(_ r: RemoteReply) -> String {
        switch r.code {
        case "not_allowed":
            let m = (r.message ?? "").xTrim
            return (m.isEmpty ? "차단된 동작" : (m.contains("차단") ? m : "차단된 동작: \(m)")) + " — 다시 시도하지 말고 finish 할 것"
        case "bad_op": return "홈맥이 아직 이 기능을 모른다(\(r.message?.xTake(80) ?? "bad_op")) — finish 로 알릴 것"
        default: return RemoteTools.failText(r)
        }
    }

    // MARK: op 조립·검증

    /// 셸이 해석하던 연산자 — argv 원소가 통째로 이것이면 모델이 셸 명령을 쪼개 넣은 것이다
    private static let SHELL_OPS: Set<String> = ["|", "||", "&&", "&", ";", ";;", ">", ">>", "<", "<<", "<<<", "2>", "2>>", "2>&1", "&>", ">&", "|&"]
    private static let SHELL_IN_STRING = "\\s(\\|\\|?|&&|;|>>?|<|2>&1)\\s|\\$\\(|`"
    private static let MAX_ARGV = 64, MAX_ARGV_CHARS = 16_000, MAX_STDIN_BYTES = 20 * 1024, MAX_CODE_CHARS = 40_000
    private static let MAX_FILE_BYTES = 20 * 1024, MAX_FILES = 10, MAX_TASK_CHARS = 8_000, MAX_TITLE_CHARS = 60, MAX_INPUTS = 5
    static let JOB_ID_RE = "[A-Za-z0-9_-]{6,64}"
    static let FILE_ID_RE = "[A-Za-z0-9_-]{8,80}"

    private typealias ArgError = AssistantPack.ArgError
    private static func require(_ ok: Bool, _ m: @autoclosure () -> String) throws { if !ok { throw ArgError(message: m()) } }
    private static func str(_ a: JSON, _ k: String) -> String { JX.s(a, k).xTrim }

    /// 정수 인자 — 숫자·숫자 글자 둘 다. 없으면 def, 형식이 틀리면 거절
    private static func int(_ a: JSON, _ k: String, _ def: Int, _ lo: Int, _ hi: Int) throws -> Int {
        guard let v = a[k], !(v is NSNull) else { return def }
        if let s = v as? String, s.xTrim.isEmpty { return def }
        let n: Double? = (v as? NSNumber).map { $0.doubleValue } ?? (v as? String).flatMap { Double($0.xTrim) }
        guard let n else { throw ArgError(message: "\(k) 는 정수여야 한다(받은 값: \("\(v)".xTake(20)))") }
        try require(n == n.rounded(.down), "\(k) 는 정수여야 한다")
        return min(hi, max(lo, Int(n)))
    }

    /// 참/거짓 인자 — true/false 와 "true"/"false" 만
    private static func bool(_ a: JSON, _ k: String) throws -> Bool {
        guard let v = a[k], !(v is NSNull) else { return false }
        if let n = v as? NSNumber, JX.isBool(n) { return n.boolValue }
        switch (v as? String)?.xTrim.lowercased() {
        case "", "false": return false
        case "true": return true
        default: throw ArgError(message: "\(k) 는 true 또는 false")
        }
    }

    /// 객체 인자 — 모델이 JSON 을 글자로 주는 일이 잦아 글자면 한 번 풀어 본다
    private static func obj(_ a: JSON, _ k: String) throws -> JSON? {
        guard let v = a[k], !(v is NSNull) else { return nil }
        if let o = v as? JSON { return o }
        if let s = v as? String {
            if s.xTrim.isEmpty { return nil }
            if let o = JX.parse(Data(s.utf8)) { return o }
        }
        throw ArgError(message: "\(k) 는 객체({…})여야 한다")
    }

    private static func need(_ a: JSON, _ k: String) throws -> String {
        let v = str(a, k); try require(!v.isEmpty, "\(k) 가 비었다"); return v
    }

    private static func fromJob(_ a: JSON, _ o: inout JSON) throws {
        let v = str(a, "from_job")
        if v.isEmpty { return }
        try require(RX.full(v, JOB_ID_RE), "from_job 형식이 틀렸다 — 앞선 결과의 「작업 id」를 그대로")
        o["from_job"] = v
    }

    /// inputs — 올린 파일 id 배열(계약 INPUTS §3). 글자 하나·JSON 글자도 받는다. 같은 id 는 한 번만. 비면 키를 넣지 않는다
    private static func inputs(_ a: JSON, _ o: inout JSON) throws {
        let raw = a["inputs"]
        let arr: [Any]
        switch raw {
        case nil, is NSNull: return
        case let x as [Any]: arr = x
        case let s as String:
            let t = s.xTrim
            if t.isEmpty { return }
            if t.hasPrefix("[") {
                guard let x = (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? [Any] else {
                    throw ArgError(message: "inputs 는 파일 id 배열이어야 한다(예: [\"up_abc123def456\"])")
                }
                arr = x
            } else { arr = [t] }
        default: throw ArgError(message: "inputs 는 파일 id 배열이어야 한다(예: [\"up_abc123def456\"])")
        }
        var ids: [String] = []
        for (i, v) in arr.enumerated() {
            guard let s = v as? String else { throw ArgError(message: "inputs[\(i)] 가 문자열이 아니다 — [받은 파일] 의 파일 id 를 그대로") }
            let id = s.xTrim
            try require(RX.full(id, FILE_ID_RE), "inputs[\(i)] 「\(id.xTake(40))」 는 파일 id 가 아니다 — 기기 경로·파일 이름이 아니라 [받은 파일] 의 「파일 id」(up_…)를 그대로")
            if !ids.contains(id) { ids.append(id) }
        }
        if ids.isEmpty { return }
        try require(ids.count <= MAX_INPUTS, "inputs 는 \(MAX_INPUTS)개까지")
        o["inputs"] = ids
    }

    /// run 의 argv — 문자열 배열 필수. 셸 명령 한 줄·셸 연산자는 거절하고 고칠 방법을 알려 준다
    private static func argv(_ a: JSON) throws -> [String] {
        let raw = a["argv"]
        if let s0 = raw as? String {
            let s = s0.xTrim
            // 배열을 JSON 글자로 준 경우만 풀어 준다. 명령 한 줄은 공백으로 쪼개 주지 않는다(셸 흉내 = 보여 준 것과 달라질 수 있다)
            if s.hasPrefix("["), let parsed = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [Any] { return try argvArray(parsed) }
            if RX.test(" \(s) ", SHELL_IN_STRING) {
                throw ArgError(message: "argv 는 문자열 배열이어야 하고 셸이 없다 — 파이프·&&·;·리다이렉트(>)는 못 쓴다. 명령을 하나씩 나눠 run 을 여러 번 부르고, 파일은 명령 자체의 출력 옵션으로 작업 폴더에 쓰게 할 것")
            }
            throw ArgError(message: "argv 는 문자열 배열이어야 한다 — 한 줄 명령이 아니라 [\"python3\", \"scripts/x.py\", \"인자\"] 처럼 인자마다 하나씩(따옴표로 묶던 인자는 원소 하나로)")
        }
        guard let arr = raw as? [Any] else { throw ArgError(message: "argv 는 문자열 배열이어야 한다(예: [\"python3\", \"scripts/search.py\", \"연차\"])") }
        return try argvArray(arr)
    }

    private static func argvArray(_ arr: [Any]) throws -> [String] {
        try require(!arr.isEmpty, "argv 가 비었다 — 첫 원소는 실행할 인터프리터·명령(예: python3)")
        try require(arr.count <= MAX_ARGV, "argv 원소가 너무 많다(\(arr.count)개, 최대 \(MAX_ARGV))")
        var out: [String] = []
        var total = 0
        for (i, v) in arr.enumerated() {
            guard let s = v as? String else {
                throw ArgError(message: "argv[\(i)] 가 문자열이 아니다(\(v is NSNull ? "null" : String(describing: type(of: v)))) — 숫자도 \"3\" 처럼 글자로")
            }
            if SHELL_OPS.contains(s.xTrim) {
                throw ArgError(message: "argv[\(i)] 「\(s.xTrim)」 는 셸 연산자다 — run 은 셸이 아니라 파이프·&&·;·리다이렉트를 못 쓴다. 명령을 나눠 run 을 따로 부르고, 파일은 명령의 출력 옵션으로 작업 폴더에 쓰게 할 것")
            }
            if s.contains("\u{0}") { throw ArgError(message: "argv[\(i)] 에 NUL 글자가 있다") }
            total += s.count
            out.append(s)
        }
        try require(total <= MAX_ARGV_CHARS, "argv 가 너무 길다(\(total)자, 최대 \(MAX_ARGV_CHARS)) — 긴 글은 stdin 으로")
        let a0 = out[0]
        if a0.xTrim.isEmpty || a0.contains(where: { $0.isWhitespace }) {
            throw ArgError(message: "argv[0] 「\(a0.xTake(40))」 는 명령 이름 하나여야 한다 — 공백으로 이어 쓴 명령은 원소마다 나눌 것(예: [\"python3\", \"scripts/x.py\"])")
        }
        return out
    }

    /// 도구 인자 → (op, 서버로 보낼 args). 계약 §1-2 인자만 골라 담는다 — 이 결과가 「같은 요청」의 기준이다(need_confirm 뒤 재전송은 이 args 그대로)
    static func op(_ name: String, _ args: JSON) throws -> (String, JSON) {
        try require(NAMES.contains(name), "모르는 도구 \(name)")
        var o: JSON = [:]
        switch name {
        case "skill_search":
            o["query"] = try need(args, "query").xTake(200); o["n"] = try int(args, "n", 8, 1, 20)
        case "skill_view":
            o["name"] = try need(args, "name")
            let path = str(args, "path").xOr("SKILL.md")
            try require(!path.hasPrefix("/") && !path.hasPrefix("~") && !path.components(separatedBy: CharacterSet(charactersIn: "/\\")).contains(".."),
                        "path 는 스킬 폴더 안 상대 경로만(예: references/usage.md) — /·~·.. 는 못 쓴다")
            o["path"] = path; o["offset"] = try int(args, "offset", 0, 0, Int(Int32.max))
        case "run":
            o["skill"] = try need(args, "skill"); o["argv"] = try argv(args); o["background"] = try bool(args, "background")
            let stdin: String = (args["stdin"] is NSNull || args["stdin"] == nil) ? "" : JX.s(args, "stdin")
            if !stdin.isEmpty {
                try require(stdin.xBytes <= MAX_STDIN_BYTES, "stdin 이 너무 길다(\(stdin.xBytes / 1024)KB, 최대 20KB)")
                o["stdin"] = stdin
            }
            try fromJob(args, &o); try inputs(args, &o)
        case "code_run":
            let code = JX.s(args, "code")
            try require(!code.xTrim.isEmpty, "code 가 비었다")
            try require(code.count <= MAX_CODE_CHARS, "code 가 너무 길다(\(code.count)자, 최대 \(MAX_CODE_CHARS))")
            o["code"] = code
            let files = try obj(args, "files") ?? [:]
            try require(files.count <= MAX_FILES, "files 는 \(MAX_FILES)개까지")
            var clean: JSON = [:]
            var total = 0
            for fname in files.keys.sorted() {
                try require(!fname.xTrim.isEmpty && !fname.contains("/") && !fname.contains("\\") && fname != "." && fname != ".." && !fname.hasPrefix("."),
                            "files 의 이름 「\(fname.xTake(40))」 은 폴더 없는 파일 이름만(예: data.csv)")
                guard let v = files[fname] as? String else { throw ArgError(message: "files[\(fname)] 는 글(문자열)이어야 한다 — 표는 csv 글로") }
                try require(v.xBytes <= MAX_FILE_BYTES, "files[\(fname)] 가 너무 크다(\(v.xBytes / 1024)KB, 파일 하나 최대 20KB)")
                total += v.xBytes
                clean[fname] = v
            }
            try require(total <= 2 * MAX_FILE_BYTES, "files 합계가 너무 크다(\(total / 1024)KB, 최대 40KB)")
            o["files"] = clean
            try fromJob(args, &o); try inputs(args, &o)
        case "mcp_tools":
            let s = str(args, "server"); if !s.isEmpty { o["server"] = s }
        case "mcp_call":
            o["server"] = try need(args, "server"); o["tool"] = try need(args, "tool"); o["args"] = try obj(args, "args") ?? [:]
        case "claude_task":
            // then 은 앱만 쓴다(서버로 안 보낸다 — 모델 원 인자에서 읽어 JobStore 에 기억)
            let task = JX.s(args, "task").xTrim
            try require(!task.isEmpty, "task 가 비었다 — 맡길 일을 적을 것")
            try require(task.count <= MAX_TASK_CHARS, "task 가 너무 길다(\(task.count)자, 최대 \(MAX_TASK_CHARS))")
            o["task"] = task
            let title = RX.replace(str(args, "title"), "\\s+", " ").xTake(MAX_TITLE_CHARS)
            if !title.isEmpty { o["title"] = title }
            try inputs(args, &o)
        case "job_status":
            let v = str(args, "jobId")
            if !v.isEmpty { try require(RX.full(v, JOB_ID_RE), "jobId 형식이 틀렸다 — 「맡김 — 작업 <id>」의 id 를 그대로"); o["jobId"] = v }
        case "job_cancel":
            let v = try need(args, "jobId")
            try require(RX.full(v, JOB_ID_RE), "jobId 형식이 틀렸다 — 「맡김 — 작업 <id>」의 id 를 그대로")
            o["jobId"] = v
        default: break
        }
        return (name, o)
    }

    /// 거부 키의 대상 — run = 스킬, mcp_call = 서버/도구
    static func gateTarget(_ name: String, _ args: JSON) -> String {
        switch name {
        case "run": return JX.s(args, "skill")
        case "mcp_call": return JX.s(args, "server") + "/" + JX.s(args, "tool")
        default: return name
        }
    }

    /// need_confirm 의 data.confirm `{text, class, cost?}` → 확인 창 글. 서버 문구(text)를 **그대로** 싣는다(보여 준 것 = 실행하는 것).
    /// 머리 한 줄·유료 비용 줄만 앞에 붙인다. text 가 비면 "" — 그때는 묻지도 실행하지도 않는다
    static func confirmText(_ name: String, _ args: JSON, _ confirm: JSON) -> String {
        let text = JX.s(confirm, "text").xTrim
        if text.isEmpty || text == "null" { return "" }
        let paid = JX.s(confirm, "class") == "paid"
        let head: String
        switch name {
        case "run": head = "🖥 홈맥에서 실행할까요? · 스킬 \(gateTarget(name, args))" + (JX.b(args, "background") ? " (뒤에서)" : "")
        case "mcp_call": head = "🔌 홈맥 MCP 도구를 부를까요? · \(gateTarget(name, args))"
        case "code_run": head = "🧮 홈맥 격리 상자에서 코드를 실행할까요?"
        case "job_cancel": head = "⏹ 홈맥 작업을 취소할까요? · \(JX.s(args, "jobId"))"
        case "claude_task": head = "🤖 홈맥 Claude Code 에 맡길까요?"
        default: head = "🖥 홈맥에서 실행할까요? · \(name)"
        }
        var b = head + "\n"
        // 서버 문구에 비용 줄이 이미 있으면 머리에 다시 쓰지 않는다(2026-09-27 실기 T7)
        if paid && !text.contains("유료 API") { b += "💳 유료 API · 예상 비용: " + (JX.opt(confirm, "cost") ?? "(서버가 알리지 않음)") + "\n" }
        return b + text
    }

    // MARK: 결과 글

    private static let MAX_OUT = 14_000, MAX_STDOUT = 8_000, MAX_STDERR = 2_000

    /// 서버 키 이름이 계약 요약과 types.ts 사이에 조금 다르다(exit↔exitCode, name↔server, policy↔rules) — 둘 다 읽는다. 객체·배열 값은 건너뛴다
    private static func s(_ o: JSON?, _ keys: String...) -> String {
        guard let o else { return "" }
        for k in keys {
            guard let v = o[k], !(v is NSNull), !(v is JSON), !(v is [Any]) else { continue }
            let t = (v as? String ?? (v as? NSNumber).map { JX.isBool($0) ? ($0.boolValue ? "true" : "false") : $0.stringValue } ?? "\(v)").xTrim
            if !t.isEmpty { return t }
        }
        return ""
    }

    private static func exitOf(_ d: JSON) -> Int? {
        for k in ["exit", "exitCode", "code"] {
            if let n = d[k] as? NSNumber, !JX.isBool(n) { return n.intValue }
            if let t = d[k] as? String, let n = Int(t.xTrim) { return n }
        }
        return nil
    }

    private static func streamText(_ label: String, _ text: String, _ max: Int, _ cut: Bool) -> String {
        let t = text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        if t.isEmpty { return "" }
        if t.count > max { return "\n\(label):\n" + t.xTake(max) + "\n…(\(max)자에서 자름)" }
        return "\n\(label):\n" + t + (cut ? "\n…(홈맥이 잘랐다)" : "")
    }

    /// 서버 첨부 이름 목록 한 줄 — 이름은 서버가 준 것만(지어내지 않는다)
    private static func filesLine(_ d: JSON) -> String {
        let a = JX.objs(d, "attachments")
        if a.isEmpty { return "" }
        return "\n만든 파일 \(a.count)개: " + a.prefix(10).map { s($0, "name", "fileId").xTake(60) }.joined(separator: ", ") + (a.count > 10 ? " 외 \(a.count - 10)개" : "")
    }

    private static func truncated(_ d: JSON, _ k: String) -> Bool { JX.b(JX.obj(d, "truncated"), k) }

    static func jobState(_ st: String) -> String {
        switch st {
        case "queued": return "대기"; case "running": return "실행 중"; case "waiting": return "확인 대기"
        case "done": return "끝남"; case "failed": return "실패"; case "cancelled": return "취소됨"
        default: return st.xOr("?")
        }
    }

    private static func hhmm(_ ms: Int64) -> String {
        if ms <= 0 { return "" }
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.timeZone = KST.tz; f.dateFormat = "M/d HH:mm"
        return f.string(from: JX.date(ms))
    }

    /// skill_view 끝에 붙는 실행 규칙 — 서버가 글(rules)로 주면 그대로, 객체(policy)로 주면 줄로 편다
    private static func policyText(_ d: JSON) -> String {
        let r = s(d, "rules"); if !r.isEmpty { return r }
        guard let p = JX.obj(d, "policy") ?? JX.obj(d, "rules") else { return "" }
        var out = ""
        for k in p.keys.sorted() {
            let label: String
            switch k {
            case "interpreters": label = "인터프리터"; case "bins": label = "실행 파일"; case "auto": label = "자동 실행"
            case "confirm": label = "확인 후 실행"; case "paid": label = "유료(비용 확인)"; case "deny": label = "차단"
            case "default": label = "그 밖의 명령"; case "long": label = "오래 걸림(뒤에서)"; case "runtime": label = "실행 위치"
            case "env": continue   // 키 이름도 모델에게 줄 필요 없다
            default: label = k
            }
            let v = p[k]
            let text: String
            if let a = v as? [Any] {
                text = a.map { e -> String in
                    if let o = e as? JSON { return [s(o, "class"), s(o, "match"), s(o, "cost")].filter { !$0.isEmpty }.joined(separator: " ") }
                    return e as? String ?? "\(e)"
                }.joined(separator: " · ")
            } else if v == nil || v is NSNull { text = "" } else { text = v as? String ?? ((v as? JSON).map { jsonString($0) } ?? "\(v!)") }
            if !text.xTrim.isEmpty { out += "- \(label): \(text.xTake(600))\n" }
        }
        return out.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
    }

    /// 성공 data → 모델이 읽을 결과 글(계약 §1-2 결과 열). 실패로 봐야 하는 결과(종료코드≠0·MCP 오류·시간 초과)는 「실패: 」로 시작한다
    static func format(_ name: String, _ data: JSON) -> String {
        var out: String
        switch name {
        case "skill_search":
            let hits = JX.objs(data, "skills").isEmpty ? JX.objs(data, "items") : JX.objs(data, "skills")
            if hits.isEmpty { out = "맞는 스킬 없음 — 다른 말로 한 번 더 찾거나, 전용 도구로 하거나, 할 수 없다고 finish 로 알릴 것" }
            else {
                out = "스킬 \(hits.count)개:"
                for h in hits {
                    out += "\n- " + s(h, "name") + " — " + (s(h, "summary", "description").components(separatedBy: "\n").first ?? "").xTake(160)
                    let tags = [JX.b(h, "paid") ? "[유료]" : nil, JX.b(h, "long") ? "[오래 걸림]" : nil].compactMap { $0 }
                    if !tags.isEmpty { out += " " + tags.joined(separator: "·") }
                }
                let total = JX.int(data, "total", -1)
                if total > hits.count { out += "\n(허용된 스킬 전체 \(total)개 중)" }
                out += "\n고른 스킬은 skill_view 로 문서를 먼저 읽을 것"
            }
        case "skill_view":
            let path = s(data, "path").xOr("SKILL.md")
            out = "📖 " + s(data, "name") + "/" + path
            let off = JX.int(data, "offset", 0), len = JX.int(data, "length", -1)
            if off > 0 || len > 0 { out += " (\(off)자부터" + (len > 0 ? " / 전체 \(len)자" : "") + ")" }
            out += "\n\n" + s(data, "text").xOr("(빈 문서)").xTake(12_000)
            let next = (data["nextOffset"] as? NSNumber)?.intValue ?? (data["nextOffset"] as? String).flatMap { Int($0) }
            if let next, next > off { out += "\n…(offset=\(next) 으로 이어 읽기)" }
            out += "\n\n── 이 스킬의 실행 규칙(홈맥 정책) ──\n" + policyText(data).xOr("(규칙 요약 없음 — 명령마다 홈맥이 판정한다)")
            out += "\nrun 의 argv 는 위 문서에 적힌 명령만. 스크립트 경로는 스킬 폴더 기준(예: scripts/x.py)"
        case "run", "code_run":
            let jid = s(data, "jobId")
            if name == "run" && !jid.isEmpty && (s(data, "mode") == "job" || data["stdout"] == nil) {
                out = "맡김 — 작업 \(jid), 끝나면 알림" + (JX.b(data, "promoted") ? " (90초를 넘겨 홈맥이 뒤로 돌렸다)" : "") +
                    "\n기다리거나 job_status 를 되풀이하지 말고 finish 로 사용자에게 「홈맥에 맡겼고 끝나면 알림이 온다」고 알릴 것"
            } else {
                let exit = exitOf(data)
                if JX.b(data, "timedOut") { out = "실패: 시간 제한(\(name == "code_run" ? "20초" : "홈맥 한도"))에 걸려 멈춤 — 더 가벼운 계산으로 나누거나 finish" }
                else if exit == nil { out = "종료코드 ?(홈맥이 알리지 않음)" }
                else if exit != 0 { out = "실패: 종료코드 \(exit!) — 명령이 오류로 끝났다. 아래 stderr 를 보고 인자를 고치거나(문서·--help 확인) finish" }
                else { out = "종료코드 0" }
                out += streamText("stdout", JobSummary.tidy(s(data, "stdout")), MAX_STDOUT, truncated(data, "stdout"))
                out += streamText("stderr", JobSummary.tidy(s(data, "stderr")), MAX_STDERR, truncated(data, "stderr"))
                if s(data, "stdout").isEmpty && s(data, "stderr").isEmpty { out += "\n(출력 없음)" }
                out += filesLine(data)
                let w = s(data, "workId")
                if !w.isEmpty { out += "\n작업 id \(w) — 이 작업 폴더의 파일은 다음 code_run 에 from_job 으로 넘겨 /in 에서 읽을 수 있다" }
            }
        case "mcp_tools":
            let servers = JX.objs(data, "servers")
            if servers.isEmpty { out = "쓸 수 있는 MCP 서버 없음(허용 목록이 비었거나 그 이름의 서버가 없다)" }
            else {
                out = ""
                for sv in servers {
                    if !out.isEmpty { out += "\n\n" }
                    out += "■ " + s(sv, "server", "name")
                    let sm = s(sv, "summary", "description"); if !sm.isEmpty { out += " — " + sm.xTake(120) }
                    let tools = JX.objs(sv, "tools")
                    if tools.isEmpty { out += "\n  (도구 없음)" }
                    for t in tools {
                        out += "\n- " + s(t, "name")
                        let sig = s(t, "args").xOr(((JX.obj(JX.obj(t, "inputSchema"), "properties")).map { Array($0.keys).sorted().joined(separator: " · ") }) ?? "")
                        out += "(" + sig.xTake(200) + ")"
                        switch s(t, "class") { case "confirm": out += " [확인]"; case "paid": out += " [유료]"; case "deny": out += " [차단]"; default: break }
                        let d = s(t, "description").components(separatedBy: "\n").first ?? ""
                        if !d.xTrim.isEmpty { out += " — " + d.xTake(160) }
                    }
                }
                out += "\n\n[차단] 도구는 부르지 말 것. [확인]·[유료]는 사용자 확인 창이 뜬다"
            }
        case "mcp_call":
            let text = s(data, "text").xOr("(결과 글 없음)")
            out = (JX.b(data, "isError") ? "실패: MCP 도구가 오류를 돌려줌 — " : "") + (text.count > MAX_STDOUT ? text.xTake(MAX_STDOUT) + "\n…(\(MAX_STDOUT)자에서 자름)" : text)
            out += filesLine(data)
        case "job_status":
            var jobs = JX.objs(data, "jobs")
            if jobs.isEmpty && JX.has(data, "state") { jobs = [data] }   // 한 건 모양 {jobId, state, …} 도 받는다
            if jobs.isEmpty { out = "맡긴 작업 없음" }
            else {
                out = "작업 \(jobs.count)개:"
                for j in jobs {
                    out += "\n- " + s(j, "jobId") + " [" + jobState(s(j, "state")) + "] " + s(j, "title").xTake(60).xOr("(제목 없음)")
                    let h = hhmm(JX.i64(j, "updatedAt")); if !h.isEmpty { out += " · " + h }
                    let pr = s(j, "progress"); if !pr.isEmpty { out += "\n  진행: " + pr.xTake(200) }
                    if let q = JX.obj(j, "ask") { out += "\n  확인을 기다림: " + s(q, "tool") + " — " + RX.squash(s(q, "text")).xTake(80) }
                    let res = s(j, "result").xOr(JX.obj(j, "result").map { JX.firstOf($0, ["text", "summary", "message", "stdout"]) } ?? "")
                    if !res.isEmpty { out += "\n  결과: " + res.xTake(1500) }
                    let a = JX.objs(j, "attachments")
                    if !a.isEmpty { out += "\n  파일 \(a.count)개: " + a.prefix(5).map { s($0, "name").xTake(40) }.joined(separator: ", ") }
                }
                if jobs.contains(where: { ["queued", "running", "waiting"].contains(s($0, "state")) }) {
                    out += "\n(아직 도는 작업은 끝나면 알림이 온다 — 되풀이해서 확인하지 말 것)"
                }
            }
        case "claude_task":
            let jid = s(data, "jobId")
            out = jid.isEmpty ? "결과 불명 — 홈맥이 작업 id 를 알리지 않았다. 다시 맡기지 말고 job_status 로 확인할 것"
                : "맡김 — 작업 \(jid), 끝나면 알림\n홈맥 Claude Code 가 뒤에서 한다. 기다리거나 job_status 를 되풀이하지 말고 finish 로 「맡겼고 끝나면 알림이 온다(중간 확인은 앱에 뜬다)」고 알릴 것"
        case "job_cancel":
            let jid = s(data, "jobId").xOr("?"), st = s(data, "state")
            if JX.b(data, "cancelled") { out = "✅ 작업 \(jid) 취소함" }
            else if !st.isEmpty { out = "작업 \(jid) 은 이미 「\(jobState(st))」 — 취소할 것이 없었다" }
            else { out = "작업 \(jid) 취소 결과 불명(홈맥이 상태를 알리지 않음) — job_status 로 확인할 수 있다" }
        default: out = jsonString(data).xTake(3000)
        }
        return out.count <= MAX_OUT ? out : out.xTake(MAX_OUT) + "\n…(\(MAX_OUT)자에서 자름)"
    }

    // MARK: 첨부 받기(계약 §1-3)

    static let MAX_FILE_DOWNLOAD: Int64 = 20 * 1024 * 1024
    static let MAX_TOTAL_DOWNLOAD: Int64 = 60 * 1024 * 1024
    static let MAX_ATTACH_PER_CALL = 10

    /// 사람이 볼 이름에서 경로·위험 글자를 뺀다(폴더 탈출·숨김 파일 방지)
    static func safeName(_ n: String) -> String {
        let base = n.xAfterLast("/").xAfterLast("\\")
        let t = RX.replace(base, "[^0-9A-Za-z가-힣._ -]+", "_").xTrim.xTrimStart(".").xTake(80)
        return t.isEmpty ? "file" : t
    }

    /// 성공 data 의 서버 파일(`attachments[{fileId,name,mime,size}]`)을 받아 저장하고 첨부 목록을 돌려준다.
    ///   이미지(png·jpg·webp·gif) → images/FoldAgent_cap_<시각>_<이름>.<확장자>(title = 그 이름 — 다음 image_gen from 에 쓴다)
    ///   그 밖 → attach/<시각>_<fileId8>__<이름>
    /// 한 호출 10개·파일 하나 20MB·합계 60MB. 하나가 실패해도 나머지는 받는다. 정지면 지금까지 받은 것만
    static func attachments(_ client: AssistantClient, _ name: String, _ data: JSON, cancelled: @escaping () -> Bool) async -> [Attachment] {
        guard ["run", "code_run", "mcp_call"].contains(name) else { return [] }
        let list = JX.objs(data, "attachments")
        var out: [Attachment] = []
        var seen = Set<String>()
        var total: Int64 = 0
        for a in list {
            if out.count >= MAX_ATTACH_PER_CALL || cancelled() { break }
            let fileId = s(a, "fileId")
            guard RX.full(fileId, FILE_ID_RE), seen.insert(fileId).inserted else { continue }
            let declared = JX.i64(a, "size", -1)
            if declared > MAX_FILE_DOWNLOAD || (declared > 0 && total + declared > MAX_TOTAL_DOWNLOAD) { NSLog("FoldAgent cap attach: 너무 큼 %@", fileId); continue }
            let title = safeName(s(a, "name").xOr(fileId))
            do {
                let got = try await JobFiles.fetch(client, fileId: fileId, title: title, declaredMime: s(a, "mime").lowercased(), prefix: "FoldAgent_cap",
                                                   tag: title.xBeforeLast(".").replacingOccurrences(of: " ", with: "_").xTake(30),
                                                   fileStem: "\(AttachmentRules.stamp())_\(fileId.xTake(8))", max: min(MAX_FILE_DOWNLOAD, MAX_TOTAL_DOWNLOAD - total),
                                                   jobId: nil, cancelled: cancelled)
                total += Int64(got.size ?? 0)
                out.append(got)
            } catch {
                NSLog("FoldAgent cap attach: %@ 실패 %@", fileId, String(describing: type(of: error)))
            }
        }
        return out
    }

    // MARK: 기록·상태

    static func summarize(_ name: String, _ args: JSON, _ outcome: String) -> String {
        let argv = (args["argv"] as? [Any])?.map { $0 as? String ?? "\($0)" }.joined(separator: " ") ?? JX.s(args, "argv")
        let head: String
        switch name {
        case "skill_search": head = "「\(JX.s(args, "query").xTake(40))」"
        case "skill_view": let pth = JX.s(args, "path"); head = JX.s(args, "name") + (pth.xTrim.isEmpty || pth == "SKILL.md" ? "" : "/\(pth)")
        case "run": head = JX.s(args, "skill") + " $ " + argv.xTake(50) + (JX.b(args, "background") ? " (뒤에서)" : "")
        case "code_run": head = "python \(JX.s(args, "code").components(separatedBy: "\n").count)줄"
        case "mcp_tools": head = JX.s(args, "server").xTrim.xOr("전체")
        case "mcp_call": head = JX.s(args, "server") + "/" + JX.s(args, "tool")
        case "job_status": head = JX.s(args, "jobId").xTrim.xOr("최근")
        case "job_cancel": head = JX.s(args, "jobId")
        case "claude_task": head = "🤖 " + RX.replace(JX.s(args, "title").xTrim.xOr(JX.s(args, "task")), "\\s+", " ").xTake(50)
        default: head = jsonString(args).xTake(40)
        }
        let first = outcome.components(separatedBy: "\n").first ?? ""
        let tail: String
        if outcome.hasPrefix("맡김") { tail = " → 맡김" }
        else if outcome.hasPrefix("사용자가 멈춤") { tail = " ⏹" }
        else if outcome.hasPrefix("실패") && first.contains("거부") { tail = " ✗거부" }
        else if outcome.hasPrefix("실패") && first.contains("차단") { tail = " ✗차단" }
        else if outcome.hasPrefix("실패") { tail = " ✗" }
        else { tail = "" }
        return head + tail
    }

    static func status(_ name: String) -> String {
        switch name {
        case "skill_search": return "🧰 스킬 찾는 중…"
        case "skill_view": return "📖 스킬 문서 읽는 중…"
        case "run": return "🖥 홈맥에서 실행 중…"
        case "code_run": return "🧮 코드 실행 중…(20초 이내)"
        case "mcp_tools": return "🔌 MCP 도구 확인 중…"
        case "mcp_call": return "🔌 MCP 호출 중…"
        case "job_status": return "📋 맡긴 작업 확인 중…"
        case "job_cancel": return "⏹ 작업 취소 중…"
        case "claude_task": return "🤖 Claude Code 에 맡기는 중…"
        default: return "⏳ \(name)…"
        }
    }
}
