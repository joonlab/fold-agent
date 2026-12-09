import Foundation
import UIKit
import CoreLocation
import AVFoundation

/// 요청 하나를 끝까지 수행하는 루프 — 안드로이드 Agent.kt 를 최대한 그대로 옮겼다.
///   화면 읽기 → 모델이 도구 하나 고름 → 실행 → 바뀐 화면을 결과로 돌려줌 → 반복
/// 매번 더 잘하게 만드는 장치: 지식 노트 + 스스로 배운 별칭 + 과거 성공 경로(참고) + 앱 요령 + 본 화면 기억 + 막히면 재계획.
/// 확인 게이트는 모델의 판단(irreversible)과 코드 규칙(isRiskyAction — 탭 직전 그 좌표 요소 이름까지) 두 겹이다.
/// iPad 차이: 다른 앱은 같은 기기의 iosctl 조작 서버로 읽고 누른다. 앱 코드의 게이트가 유일한 차단이다(서버에는 차단이 없다).
final class Agent: ToolContext {
    static let HARD_CAP = 150
    static let FAIL_STREAK_STOP = 4
    static let WARN_REPEATS = 3
    static let STOP_REPEATS = 5
    static let SCREEN_MARK = "[현재 화면]"
    static let MAX_ATTACHMENTS = 30

    let task: String
    var meta: TaskMeta
    let roomId: String
    let trace = TraceLog()
    var runId: String { trace.runId }
    var request: String { task }
    var userFiles: [UserFile] { meta.userFiles }
    private weak var host: AgentHost?
    private let kb = Knowledge.shared
    private let io = Iosctl.shared

    // 정지·사람 개입 — 메인(AgentHost)과 루프 Task 가 같이 본다
    private let lock = NSLock()
    private var _cancelled = false
    private var _hitl: Hitl?
    private var thinking = false
    private var inflight: Task<JSON, Error>?
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    var hitl: Hitl? { lock.lock(); defer { lock.unlock() }; return _hitl }

    // 실행 상태(안드로이드 필드 그대로)
    private var snap: Snapshot?
    private var target: String?                      // 조작 대상 앱 번들
    private var messages: [JSON] = []
    private var savedAs: [Int: JSON] = [:]           // 세션에 대신 남길 사본(사람 개입 — 입력 글 없는 것)
    private var replanIdx = Set<Int>()               // 재계획 메시지(세션엔 머리 줄만)
    private var steps: [JSON] = []
    private var failedAppNames: [String] = []
    private var failedFromBundle: String?
    private var lastToolFailed = false
    private var notedBundles = Set<String>()
    private var memo: [String] = []
    private var actionHistory: [String] = []
    private var oscillating = false
    private var failStreak = 0
    private var history: [JSON] = []
    private var zeroStepChallenged = false
    private var listEndChallenged = false
    private var fallbackChallenged = false
    private var repeatKey = ""
    private var repeatCount = 0
    private var chosenWay: String?
    private var wayStopped = false
    private var wayNudged = false
    private var usedScreen = false
    private var lookShot: (w: Int, h: Int, k: CGFloat)?
    private var hitlTimedOut = false
    private var pausedFor: String?
    private var handedOffThen = false
    private var declined = Set<String>()
    private var declinedRetries = 0
    private var packCalls: [String] = []
    private var attachments: [Attachment] = []
    private var lastChanged: Bool?
    private var lastVisit: SeenScreens.Visit?
    private var lastGuard: String?
    private var lastUnchangedWarn = false
    private lazy var wayAllowed = Prefs.askWay && !meta.noScreen
    private lazy var tools: [JSON] = AgentTools.all(wayAllowed: wayAllowed)
    private lazy var noScreenTools: Set<String> = AgentTools.LOCAL_NO_SCREEN.union(AgentTools.remoteNames)
    private let seen = SeenScreens()
    private lazy var replanner = Replanner(trace: trace, seen: seen, tools: { [unowned self] in self.tools }, status: { [weak self] in self?.status($0) })

    init(task: String, meta: TaskMeta, roomId: String, host: AgentHost) {
        self.task = task; self.meta = meta; self.roomId = roomId; self.host = host
    }

    // MARK: 메인에서 부르는 것

    func cancel() {
        lock.lock(); _cancelled = true; let t = inflight; let h = _hitl; lock.unlock()
        t?.cancel()
        _ = h
        trace.event("cancel")
        status("⏹ 멈추는 중…")
    }

    /// ✋ — 모델 대기 중이면 곧바로 사람 차례(그 답은 버린다), 도구 중이면 그 동작만 마치고 루프 맨 위에서 선다
    func requestPause() -> Bool {
        lock.lock()
        if _cancelled || _hitl != nil { lock.unlock(); return false }
        let h = Hitl()
        _hitl = h
        let wasThinking = thinking
        let t = inflight
        lock.unlock()
        if wasThinking { ack(h); t?.cancel() }
        else { status("✋ 지금 동작을 마치고 넘겨드릴게요…") }
        return true
    }

    func resume(note: String?) {
        lock.lock(); let h = _hitl; lock.unlock()
        guard let h, h.acked, !h.resumed else { return }
        h.note = note; h.resumed = true
    }

    private func ack(_ h: Hitl) {
        lock.lock()
        if h.acked { lock.unlock(); return }
        h.acked = true; h.ackAt = nowMs()
        lock.unlock()
        runState { $0.phase = .paused; $0.status = "✋ 사용자가 넘겨받음 — 끝나면 ▶ 이어서" }
    }

    // MARK: ToolContext

    func confirm(_ question: String, title: String) async -> Bool {
        guard let host else { return false }
        let ok = await host.confirm(question: question, title: title, agent: self)
        return ok && !isCancelled
    }

    func addAttachment(_ a: Attachment) {
        guard ["image", "file", "link"].contains(a.kind) else { return }
        if a.kind == "link" && !(a.url ?? "").hasPrefix("http") { return }
        if a.kind != "link" && (a.localPath ?? "").isEmpty && (a.url ?? "").isEmpty { return }
        lock.lock()
        if attachments.count >= Self.MAX_ATTACHMENTS || attachments.contains(where: { ($0.localPath != nil && $0.localPath == a.localPath) || ($0.url != nil && $0.url == a.url) }) {
            lock.unlock(); return
        }
        attachments.append(a)
        lock.unlock()
        trace.event("attach", ["kind": a.kind, "title": a.title.take(60)])
    }

    func status(_ s: String) { runState { $0.status = s } }

    func trace(_ event: JSON) {
        // 모양: ["type": …, "data": {…}] (Remote 갈래 약속). data 없이 평평하게 와도 받는다
        let t = event.s("type", "pack")
        if let d = event["data"] as? JSON { trace.event(t, d); return }
        var d = event; d.removeValue(forKey: "type")
        trace.event(t, d)
    }

    // MARK: 실행

    /// @return (상태, 끝 말) — 상태 ok | failed | cancel | limit | stuck | error | paused
    func run() async -> (String, String) {
        let t0 = nowMs()
        status("🎙 「\(task.take(40))」")
        // 사용자가 보낸 파일 — 실행 전에 홈맥에 올려 fileId 를 채운다. 하나라도 실패하면 실행하지 않는다(계약 INPUTS §1)
        let pending = meta.userFiles.filter { $0.fileId == nil && $0.localPath != nil }
        if !pending.isEmpty {
            status("📎 파일 \(pending.count)개 올리는 중…")
            let urls = pending.map { Paths.files.appendingPathComponent($0.localPath!) }
            switch await Uploads.uploadAll(urls, cancelled: { [weak self] in self?.isCancelled ?? true }) {
            case .success(let ups):
                var k = 0
                meta.userFiles = meta.userFiles.map { u in
                    guard u.fileId == nil, u.localPath != nil, k < ups.count else { return u }
                    var n = u; n.fileId = ups[k].fileId; n.mime = ups[k].mime ?? u.mime; n.size = ups[k].size ?? u.size; k += 1
                    return n
                }
                trace.event("upload", ["ok": true, "count": ups.count])
            case .failure(let e):
                trace.event("upload", ["ok": false, "code": e.code, "index": e.index])
                let msg = "\(e.localizedDescription) — 실행하지 않았어요. 다시 보내 주세요."
                saveTurn(msg, "error", nowMs() - t0)
                return (msg, "error")
            }
        }
        KeepAwake.shared.onEvent = { [weak self] t, d in self?.trace.event(t, d) }
        // 첫 화면: 앞 앱이 폴드 에이전트면 조작 대상이 아니다 — 대화형 요청은 바로 답하고, 조작이 필요하면 open_app 등으로 앱을 연다
        let st = await ScreenReader.status()
        var first: Snapshot
        if !st.ok {
            first = Snapshot(text: "앱: ? (조작 서버에 닿지 않음 — \(st.error ?? "?"))\n(화면 도구는 지금 실패한다. 화면이 필요 없는 요청은 바로 답하고, 필요하면 finish 로 「맥에서 iosctl ipad serve 가 떠 있어야 한다」고 알린다)\n", bundle: "?")
            trace.event("server", ["ok": false, "error": jv(st.error)])
        } else if st.front == OWN_BUNDLE || st.front == "?" {
            first = Snapshot(text: ScreenReader.header(bundle: OWN_BUNDLE, st: st) +
                "(지금 앞 화면은 사용자와 대화 중인 폴드 에이전트 앱이다 — 조작 대상이 아니다. 질문·설명·계산처럼 화면이 필요 없는 요청은 도구 없이 바로 finish 로 답한다. " +
                "iPad 를 조작해야 하면 open_app·open_link·open_settings·global 등으로 앱을 먼저 연다)\n", bundle: OWN_BUNDLE, screen: st.screen)
        } else {
            target = st.front
            first = await ScreenReader.read(bundle: st.front, status: st)
        }
        snap = first
        runState { [target] in $0.targetApp = target }
        _ = recordSeen(0, "(시작)", first, true)
        let recipes = kb.similar(task)
        history = Records.store.historyMessages(roomId)
        trace.event("run_start", ["session": roomId, "history_msgs": history.count, "request": task, "model": Prefs.model, "base": Prefs.base,
                                  "source": meta.source, "test": meta.test, "noScreen": meta.noScreen, "knowledge": kb.version(),
                                  "foreground": first.bundle, "recipes": recipes.map { $0.s("run") }, "platform": "ipad",
                                  "build": (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?",
                                  "iosctl": Secrets.get(.iosctlToken) == nil ? "no_token" : "token…" + String((Secrets.get(.iosctlToken) ?? "").suffix(4))])

        add(["role": "system", "content": systemPrompt()])
        var hint = ""
        if !recipes.isEmpty {
            hint = "\n\n과거 성공 경로(참고):\n" + recipes.map { "- 「\($0.s("request"))」: \(Knowledge.steps($0.arr("steps") ?? []))" }.joined(separator: "\n")
            if wayAllowed && !AgentTools.remoteNames.isEmpty && !recipes.contains(where: { jsonString(["s": $0.arr("steps") ?? []]).contains("choose_way") }) {
                hint += "\n(참고 경로는 지난번 한 가지 방법일 뿐이다 — 이번 요청도 길이 여럿이면 참고 경로보다 먼저 choose_way 로 고르게 한다)"
            }
        }
        // 요청에 나온 앱의 요령도 처음부터 — 요령을 보려고 딥링크 앞에 open_app 을 먼저 부르던 것을 없앤다
        let mentioned = kb.mentionedBundles(task).filter { $0 != first.bundle }
        if !mentioned.isEmpty { trace.event("mentioned_apps", ["pkgs": mentioned]) }
        let ub = Uploads.block(meta.userFiles)
        let upBlock = ub.isEmpty ? "" : "\n\n" + ub
        add(["role": "user", "content": "요청: \(task)\(upBlock)\(hint)\(appTips(first.bundle))\(mentioned.map { appTips($0) }.joined())\n\n\(Self.SCREEN_MARK)\n\(first.text)"])

        var final: String?
        var status = "ok"
        var step = 0
        var forcedReplan: String?
        loop: while true {
            step += 1
            if hitl != nil && !isCancelled { await humanTurn(step) }
            if isCancelled { final = hitlTimedOut ? "10분 동안 「이어서」가 없어 작업을 멈췄어요." : "작업을 멈췄습니다."; status = "cancel"; break }
            if step > Self.HARD_CAP { final = "비상 상한(\(Self.HARD_CAP)단계)에 닿아 멈췄습니다 — 감시가 못 잡은 폭주일 수 있습니다."; status = "limit"; break }
            lastChanged = nil; lastVisit = nil; lastGuard = nil; lastUnchangedWarn = false
            self.status("🤔 생각 중… (\(step))")
            runState { $0.phase = .thinking }
            let ts = nowMs()
            let stepNow = step
            let reqMsgs = requestMessages()
            let callTools = tools
            let t = Task<JSON, Error> {
                try await LlmClient.shared.chat(messages: reqMsgs, tools: callTools, onProgress: { [weak self] chars in
                    if chars >= 300 { self?.status("✍️ 긴 글을 쓰는 중… \(chars)자 (\(stepNow))"); runState { $0.longWriting = chars } }
                }, onRetry: { [weak self] m in self?.status("⏳ \(m)"); self?.trace.event("llm_retry", ["msg": m]) })
            }
            let h0 = lock.withLock { () -> Hitl? in inflight = t; thinking = true; return _hitl }
            if let h0 { ack(h0); t.cancel() }
            let resp: JSON
            do {
                resp = try await t.value
            } catch {
                lock.withLock { inflight = nil; thinking = false }
                runState { $0.longWriting = nil }
                // 기다리는 사이 사용자가 넘겨받았다 — 이 답은 멈추기 전 화면 기준이라 버리고, 이어서 때 새 화면으로 다시 묻는다
                if hitl != nil && !isCancelled { trace.event("hitl_discard", ["step": step, "ms": nowMs() - ts]); step -= 1; continue loop }
                if isCancelled { continue loop }
                trace.event("error", ["where": "llm", "message": "\(error)".take(400)])
                final = "오류로 멈췄습니다. \(error.localizedDescription.take(80))"; status = "error"
                break
            }
            lock.withLock { inflight = nil; thinking = false }
            runState { $0.longWriting = nil; if $0.phase == .thinking { $0.phase = .running } }
            if hitl != nil && !isCancelled {
                trace.event("hitl_discard", ["step": step, "ms": nowMs() - ts]); step -= 1; continue loop
            }
            let reply = ((resp["choices"] as? [JSON])?.first?["message"] as? JSON) ?? [:]
            let calls = (reply["tool_calls"] as? [JSON]) ?? []
            let content = reply["content"] as? String
            let ms = nowMs() - ts
            trace.event("llm", ["step": step, "ms": ms, "usage": resp["usage"] ?? NSNull()])
            faLog.info("step \(step) LLM \(ms)ms calls=\(calls.count)")

            var am: JSON = ["role": "assistant", "content": jv(content)]
            if !calls.isEmpty { am["tool_calls"] = calls }
            add(am)
            if calls.isEmpty {
                if needsZeroStepChallenge() { add(["role": "user", "content": AgentTools.ZERO_STEP_CHALLENGE]); continue }
                final = (content?.trimmed.isEmpty == false) ? content! : "완료했습니다."
                // 마지막 도구가 실패(게이트 거부 포함)인 채 글로 끝냈다 — 못 이룬 것이다(성공 경로에 실패한 길이 저장되지 않게)
                if lastToolFailed && !handedOffThen { status = "failed"; trace.event("text_end_after_fail", ["step": step]) }
                break
            }

            var done = false
            for (k, c) in calls.enumerated() {
                let f = c["function"] as? JSON ?? [:]
                let name = f.s("name")
                let args = (jsonParse(f.s("arguments", "{}")) as? JSON) ?? [:]
                var result: String
                if k > 0 { result = "실행 안 함: 한 번에 도구 하나만 호출할 것" }
                else if isCancelled { result = "사용자가 작업을 멈춤" }
                else if name == "finish" && args.b("success", true) && needsZeroStepChallenge() { result = AgentTools.ZERO_STEP_CHALLENGE }
                else if name == "finish" && !args.b("success", true) && !AgentTools.ASKS_USER.contains(args.s("message")) && needsFallbackChallenge() { result = AgentTools.FALLBACK_CHALLENGE }
                else if name == "finish" && needsListEndChallenge(args.s("message")) { result = AgentTools.LIST_END_CHALLENGE }
                else if name == "finish" {
                    final = args.s("message").ifBlank("완료했습니다.")
                    // 조건 체크리스트: 하나라도 met=false 면 모델이 success=true 라고 해도 실패로 기록한다
                    let conds = (args["conditions"] as? [JSON]) ?? []
                    let unmet = conds.filter { !$0.b("met") }
                    trace.event("conditions", ["conditions": conds, "unmet": unmet.count])
                    if (!args.b("success", true) || !unmet.isEmpty) && !handedOffThen { status = "failed" }
                    if !unmet.isEmpty && args.b("success", true) && !handedOffThen {
                        final! += " (못 맞춘 조건: \(unmet.map { $0.s("condition") }.joined(separator: ", ")))"
                    }
                    done = true; result = "종료"
                } else {
                    let line = jsonString(args)
                    faLog.info("step \(step) → \(name, privacy: .public) \(line.count > 200 ? line.take(200) + "…(\(line.count)자)" : line, privacy: .private)")
                    let fs0 = failStreak
                    result = await execute(step, name, args)
                    lastToolFailed = result.hasPrefix("실패") || result.hasPrefix("막힘") || result.hasPrefix("사용자가 거부")
                    replanner.observe(step, name, args, result, lastChanged, lastVisit, lastUnchangedWarn, failStreak > fs0)
                }
                add(["role": "tool", "tool_call_id": c.s("id"), "content": result])
                if pausedFor != nil && !done {
                    final = "여기까지 이어서 했어요. 다음 단계는 iPad 화면이 필요해서 멈췄어요 — 「이어서 하기」를 누르면 계속해요."
                    status = "paused"; done = true
                }
                var stop: (String, String)?
                if !done {
                    if repeatCount >= Self.STOP_REPEATS || oscillating { stop = ("같은 동작이 계속 효과가 없어 멈췄습니다.", "중단 직전: 같은 동작이 계속 효과 없음(무효 반복·왕복)") }
                    else if failStreak >= Self.FAIL_STREAK_STOP { stop = ("도구 실패가 \(failStreak)번 이어져 멈췄습니다.", "중단 직전: 도구 실패 \(failStreak)번 연속") }
                }
                // 재계획이 남아 있으면 멈추기 전에 한 번 물러나 다시 생각한다 — 다 쓴 뒤 다시 걸리면 그때 stuck
                if let stop, replanner.canReplan { forcedReplan = stop.1 }
                else if let stop { final = replanner.giveUpMessage.isEmpty ? stop.0 : replanner.giveUpMessage; status = "stuck"; done = true }
            }
            if done { break }
            let why = forcedReplan ?? replanner.trigger(step, lastGuard, failStreak)
            forcedReplan = nil
            if let why, !isCancelled, hitl == nil {
                if replanner.canReplan { await replanNow(step, why) }
                else {
                    trace.event("replan_exhausted", ["step": step, "reason": why])
                    final = replanner.giveUpMessage.isEmpty ? "다른 방법을 두 번 찾아봤지만 여전히 진척이 없어 멈췄습니다." : replanner.giveUpMessage
                    status = "stuck"; break
                }
            }
        }
        if final == nil { final = "멈췄습니다."; status = "error" }
        if isCancelled && status == "ok" { status = "cancel" }
        if wayStopped && status != "error" { status = "cancel" }
        let totalMs = nowMs() - t0
        trace.event("run_end", ["status": status, "message": final!, "steps": steps.count, "ms": totalMs])
        if status == "ok" && !steps.isEmpty {
            kb.addRecipe(["run": runId, "request": task, "steps": steps, "ms": totalMs, "pkg": jv(snap?.bundle), "t": epochMs(), "platform": "ipad"])
        }
        saveTurn(final!, status, totalMs)
        faLog.info("finish[\(status, privacy: .public)]: \(Plain.logHead(final!), privacy: .private)")
        self.status((status == "ok" ? "✅ " : "⚠️ ") + final!)
        return (status, final!)
    }

    /// 대화 세션에 이번 턴을 남긴다(시스템 프롬프트 제외) — 다음 요청이 이어받는다.
    /// 저장은 화면 전문·앱 요령을 뺀 가벼운 형태(전문은 runs 기록에 있다). 재계획 본문은 그 실행에서만(금액·이름이 들어갈 수 있다)
    private func saveTurn(_ final: String, _ status: String, _ ms: Int64) {
        var saved: [JSON] = []
        for (i, m) in messages.enumerated() where i > 0 {
            var x = savedAs[i] ?? m
            if replanIdx.contains(i) { x["content"] = x.s("content").substringBefore("]") + "] (재계획 내용은 그 실행에서만)" }
            saved.append(Self.slim(x))
        }
        lock.lock(); let atts = attachments; lock.unlock()
        var turn: JSON = ["run": runId, "request": task, "final": final, "status": status, "steps": steps, "messages": saved,
                          "t": epochMs(), "ms": ms, "source": meta.source]
        let attJ = atts.compactMap { a -> JSON? in (try? JSONEncoder().encode(a)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON } }
        if !attJ.isEmpty { turn["attachments"] = attJ }
        let ufJ = Uploads.turnRecord(meta.userFiles)   // 이름·mime·크기·fileId 만(localPath 는 남기지 않는다)
        if !ufJ.isEmpty { turn["userFiles"] = ufJ }
        Records.store.appendTurn(roomId, turn: turn, source: meta.source)
    }

    /// 저장용으로 가볍게: 화면 전문과 앱 요령은 뺀다(안드로이드 Session.slim)
    static func slim(_ m: JSON) -> JSON {
        guard let c = m["content"] as? String else { return m }
        let cuts = [c.range(of: "\n\n[앱 요령"), c.range(of: SCREEN_MARK)].compactMap { $0?.lowerBound }
        guard let at = cuts.min() else { return m }
        var x = m; x["content"] = String(c[..<at]).trimmingCharacters(in: .whitespacesAndNewlines) + " (화면 생략)"
        return x
    }

    func feedback(good: Bool) {
        trace.event("feedback", ["good": good])
        if !good { kb.markBad(runId) }
    }

    // MARK: 메시지

    private func add(_ m: JSON, traceAs: JSON? = nil) {
        messages.append(m)
        trace.event("msg", traceAs ?? m)
    }

    private func systemPrompt() -> String {
        var s = AgentTools.BASE_PROMPT
        for p in ToolPacks.all where !p.prompt.trimmed.isEmpty { s += "\n\n" + p.prompt }
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "yyyy-MM-dd (E) HH:mm"
        s += "\n\n## 지금\n\(f.string(from: Date())) (한국 시간)"
        s += "\n\n## 이 iPad 에 대해 아는 것\n" + kb.notes().trimmed
        let learned = kb.learnedSummary()
        if !learned.isEmpty { s += "\n\n## 스스로 배운 것\n" + learned.trimmed }
        s += "\n\n## 설치된 앱\n" + AppCatalog.installedLine()
        return s
    }

    /// 시스템 + 이전 대화 + 이번 턴. 이번 턴은 최신 화면만 남기고 이전 화면은 잘라 토큰을 아낀다(기록에는 전문이 남아 있다)
    private func requestMessages() -> [JSON] {
        let lastScreen = messages.lastIndex { ($0["content"] as? String)?.contains(Self.SCREEN_MARK) == true } ?? -1
        var arr: [JSON] = []
        for (i, m) in messages.enumerated() {
            if i == 1 { arr.append(contentsOf: history) }
            let c = m["content"] as? String ?? ""
            if i != lastScreen && c.contains(Self.SCREEN_MARK) {
                var x = m; x["content"] = c.substringBefore(Self.SCREEN_MARK) + "(이전 화면 생략)"; arr.append(x)
            } else if i == lastScreen && (!memo.isEmpty || seen.nonEmpty) {
                // 본 화면 블록은 요청마다 새로 만들어 여기에만 붙인다 — messages 에 저장하지 않아 세션·다음 턴에 안 남는다
                var pre = ""
                if seen.nonEmpty { pre += seen.block() + "\n\n" }
                if !memo.isEmpty { pre += "[메모 — 지금까지 모은 것]\n" + memo.joined(separator: "\n") + "\n\n" }
                var x = m; x["content"] = c.replacingOccurrences(of: Self.SCREEN_MARK, with: pre + Self.SCREEN_MARK); arr.append(x)
            } else { arr.append(m) }
        }
        if messages.count == 1 { arr.append(contentsOf: history) }
        return arr
    }

    /// 이번 실행에서 처음 들어온 앱이면 그 앱의 요령을 한 번 붙인다
    private func appTips(_ bundle: String) -> String {
        guard notedBundles.insert(bundle).inserted, let n = kb.appNotes(bundle) else { return "" }
        trace.event("app_notes", ["pkg": bundle, "chars": n.count])
        return "\n\n[앱 요령: \(AppCatalog.label(bundle)) (\(bundle))]\n\(n)"
    }

    private func recordSeen(_ step: Int, _ tool: String, _ s: Snapshot, _ changed: Bool) -> SeenScreens.Visit? {
        guard let v = seen.record(step, tool, s, changed) else { return nil }
        trace.event("seen", ["step": step, "sig": v.sig, "pkg": v.bundle, "revisit": v.revisit, "visits": v.visits])
        return v
    }

    private func replanNow(_ step: Int, _ reason: String) async {
        let prev = (Records.store.get(roomId) ?? []).suffix(3).map { ["request": $0.request, "status": $0.status, "final": $0.final] as JSON }
        let msg = await replanner.replan(step, reason, task: task, history: Array(prev), memo: memo, bundle: snap?.bundle ?? "?",
                                         screen: snap?.text ?? "", isCancelled: { [weak self] in self?.isCancelled ?? true })
        add(["role": "user", "content": msg])
        replanIdx.insert(messages.count - 1)
        actionHistory.removeAll(); packCalls.removeAll(); repeatKey = ""; repeatCount = 0; oscillating = false; failStreak = 0
        replanner.resetAfter(step)
    }

    // MARK: 사람 개입

    /// 에이전트는 여기서 도구도 모델도 부르지 않고 「▶ 이어서」·정지·10분 시한을 기다린다.
    /// 이어서면 멈춘 화면과 지금 화면을 비교한 요약 + 사용자가 한 말을 user 메시지로 넣고 **그 지점부터** 잇는다.
    /// 감시 카운터는 비우고 재계획 횟수·단계 한도는 그대로(사용자 결정). 🔒 한 말은 이번 실행 모델에게만 — trace·세션엔 「n자」
    private func humanTurn(_ step: Int) async {
        guard let h = hitl else { return }
        let before = snap
        ack(h)
        trace.event("hitl_pause", ["step": step, "pkg": before?.bundle ?? "?"])
        appendStep("hitl", "✋ 사용자가 넘겨받음")
        var timedOut = false
        while !isCancelled && !h.resumed {
            if nowMs() - h.ackAt > Hitl.MAX_MS { timedOut = true; break }
            await sleepMs(250)
        }
        let sec = h.seconds
        lock.withLock { _hitl = nil }
        if isCancelled || timedOut {
            trace.event("hitl_end", ["step": step, "how": timedOut ? "timeout" : "cancel", "sec": sec])
            if timedOut { hitlTimedOut = true; lock.withLock { _cancelled = true } }
            return
        }
        runState { $0.phase = .running }
        status("▶ 이어서 — 바뀐 화면 읽는 중…")
        // ▶ 는 폴드 에이전트 안에서 누른다 — 우리 앱이 앞이면 대상 앱이 뒤에 있어 화면이 「항목 0개」로 읽혔다(2026-11-08 실기) → 먼저 앞으로
        let st0 = await ScreenReader.status()
        if st0.ok, st0.front == OWN_BUNDLE, let t = target, t != SPRINGBOARD, !st0.active.contains(t) {
            _ = await io.cmd("open", ["bundle": t], timeout: 20)
            trace.event("yield_app", ["step": step, "tool": "hitl_resume", "ok": true])
            await sleepMs(800)
        }
        let s = await readScreen(afterTool: "hitl")
        snap = s
        let tips = appTips(s.bundle)
        let full = h.summary(task: task, before: before, after: s, typed: true)
        let cut = h.summary(task: task, before: before, after: s, typed: false)
        let msg: JSON = ["role": "user", "content": "\(full)\(tips)\n\n\(Self.SCREEN_MARK)\n\(s.text)"]
        let saved: JSON = ["role": "user", "content": "\(cut)\(tips)\n\n\(Self.SCREEN_MARK)\n\(s.text)"]
        add(msg, traceAs: saved)
        savedAs[messages.count - 1] = saved
        actionHistory.removeAll(); packCalls.removeAll(); repeatKey = ""; repeatCount = 0; oscillating = false; failStreak = 0
        replanner.resetAfter(step)
        _ = recordSeen(step, "(사람)", s, before == nil || before!.text != s.text)
        usedScreen = true
        let line = h.shortLine(before: before, after: s)
        steps.append(["tool": "hitl", "summary": line])
        trace.event("hitl_resume", ["step": step, "sec": sec, "said": h.note?.trimmed.isEmpty == false ? 1 : 0, "pkg": s.bundle, "summary": cut.take(1500)])
        runState { $0.steps.append(StepLine(tool: "hitl", summary: line)) }
    }

    // MARK: 화면 읽기·대상 앱

    /// 동작 뒤 화면을 다시 읽는다. 조작 서버는 «앱이 잠잠해질 때까지» 대기를 끄고 돌므로(카톡 86초 실측) 잠깐 쉬고 읽는다
    private func readScreen(afterTool: String, alerts: [String] = []) async -> Snapshot {
        await sleepMs(afterTool == "wait" ? 0 : 600)
        let st = await ScreenReader.status()
        guard st.ok else { return Snapshot(text: "(화면을 읽을 수 없음 — \(st.error ?? "?"))\n", bundle: "?") }
        let b = decideTarget(st)
        // 시스템 알림창이 떠 있으면 그 창은 홈 화면(SpringBoard) 쪽에 있다 — 그쪽 목록을 보여 준다(대상 앱은 그대로)
        if !alerts.isEmpty {
            let s = await ScreenReader.read(bundle: SPRINGBOARD, status: st)
            return Snapshot(text: "⚠️ 시스템 알림창 떠 있음: " + alerts.map { "「\($0)」" }.joined(separator: " ") + " — 아래는 알림창이 있는 시스템 화면 목록\n" + s.text,
                            nodes: s.nodes, all: s.all, bundle: SPRINGBOARD, title: s.title, listSpan: s.listSpan, scrollMore: s.scrollMore,
                            heavy: s.heavy, screen: s.screen, keyboard: s.keyboard)
        }
        if b == OWN_BUNDLE {
            return Snapshot(text: ScreenReader.header(bundle: OWN_BUNDLE, st: st) + "(앞 화면이 폴드 에이전트다 — 조작할 앱을 open_app 등으로 열 것)\n", bundle: OWN_BUNDLE, screen: st.screen)
        }
        return await ScreenReader.read(bundle: b, status: st)
    }

    /// 지금 조작할 앱 — 마지막으로 연 앱이 아직 떠 있으면 그것, 다른 앱이 앞으로 왔으면(링크로 다른 앱이 열림 등) 그 앱.
    /// 폴드 에이전트(옆 창·확인 카드)는 대상이 아니다
    private func decideTarget(_ st: ServerStatus) -> String {
        let f = st.front
        var b: String
        if let t = target {
            if f == t || f == OWN_BUNDLE || f == "?" { b = t }
            else if t == SPRINGBOARD { b = f }
            else if f == SPRINGBOARD { b = st.active.contains(t) ? t : SPRINGBOARD }
            else { b = st.active.contains(t) ? t : f }
        } else {
            b = f == "?" ? OWN_BUNDLE : f
        }
        if b != OWN_BUNDLE && b != target { setTarget(b) }
        return b
    }

    private func setTarget(_ b: String?) {
        target = b
        runState { $0.targetApp = b }
    }

    /// 화면 도구 직전: 폴드 에이전트가 앞에 와 있으면(확인 카드·사용자가 앱을 엶) 대상 앱을 다시 앞으로 부른다.
    /// 번호·좌표로 고르는 도구는 옛 화면 번호라 실행하지 않고 새 화면을 돌려줘 다시 고르게 한다. nil = 그대로 진행
    private func ensureTarget(_ step: Int, _ name: String, _ a: JSON) async -> String? {
        let picks = ["tap", "long_press", "type_text", "scroll", "capture"].contains(name) || (name == "swipe" && a.i("index") >= 0)
        let st = await ScreenReader.status()
        guard st.ok else { return "실패: \(st.error ?? "조작 서버 오류")" }
        guard let t = target else {
            if st.front == OWN_BUNDLE && picks {
                return "실패: 아직 조작할 앱이 없다 — 지금 앞 화면은 폴드 에이전트다. open_app·open_link·open_settings 로 먼저 앱을 열 것"
            }
            if picks && snap?.bundle != st.front && st.front != "?" {
                setTarget(st.front)
                snap = await ScreenReader.read(bundle: st.front, status: st)
                lastChanged = true; lastVisit = recordSeen(step, name, snap!, true)
                return "조작할 앱을 정했다 — 아래가 지금 화면이다. 번호를 이 화면에서 다시 골라 부를 것.\n\n\(Self.SCREEN_MARK)\n\(snap!.text)"
            }
            return nil
        }
        if st.front == OWN_BUNDLE && !st.active.contains(t) && t != SPRINGBOARD {
            // 사용자가 실행 중에 폴드 에이전트를 열어 보고 있다 — 바로 대상 앱을 다시 부르면 ✋·대화방을 볼 틈이 없다(2026-11-08 실기).
            // 안드로이드 「방 보기 — 화면 도구 기다림」과 같게: 앱을 나가거나 ✋ 를 누를 때까지 최대 2분 기다린다
            let waited = await waitWhileOwnAppViewed(step, t)
            if hitl != nil { return "멈춤: 사용자가 ✋ 로 넘겨받았다 — 이 동작은 하지 않았다. 이어서 받을 때 화면을 다시 보고 고를 것" }
            if isCancelled { return "사용자가 멈춤" }
            if waited > 0 { trace.event("yield_app_after_wait", ["step": step, "sec": waited]) }
            let r = await io.cmd("open", ["bundle": t], timeout: 20)
            trace.event("yield_app", ["step": step, "tool": name, "ok": r.ok])
            if picks {
                snap = await readScreen(afterTool: "open_app")
                lastChanged = true; lastVisit = recordSeen(step, name, snap!, true)
                return "폴드 에이전트가 앞에 와 있어 \(AppCatalog.label(t)) 를 다시 앞으로 불렀다 — 아래가 이제 조작할 화면이다. 번호를 이 화면에서 다시 골라 부를 것.\n\n\(Self.SCREEN_MARK)\n\(snap!.text)"
            }
        }
        return nil
    }

    /// 폴드 에이전트가 앞이고 대상 앱이 화면에 없는 동안 기다린다(최대 120초). 기다린 초를 돌려준다
    private func waitWhileOwnAppViewed(_ step: Int, _ t: String) async -> Int {
        let t0 = Date()
        var said = false
        while Date().timeIntervalSince(t0) < 120 && !isCancelled && hitl == nil {
            let st = await ScreenReader.status()
            guard st.ok, st.front == OWN_BUNDLE, !st.active.contains(t) else { break }
            if !said {
                said = true
                status("📱 폴드 에이전트 화면을 보는 동안 기다려요 — 나가면 이어서 해요(최대 2분)")
                trace.event("room_wait", ["step": step, "target": t])
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        let sec = Int(Date().timeIntervalSince(t0))
        if said { trace.event("room_wait_end", ["step": step, "sec": sec, "hitl": hitl != nil, "cancel": isCancelled]) }
        return said ? sec : 0
    }

    // MARK: 도구 실행

    private func appendStep(_ tool: String, _ summary: String) {
        runState { $0.steps.append(StepLine(tool: tool, summary: summary)) }
    }

    private func execute(_ step: Int, _ name: String, _ a: JSON) async -> String {
        lastChanged = nil; lastVisit = nil; lastGuard = nil; lastUnchangedWarn = false
        runState { $0.phase = .running }
        // 선택 카드에서 「그만」 뒤엔 아무 도구도 실행하지 않는다 — finish 만
        if wayStopped {
            failStreak += 1
            trace.event("tool", ["step": step, "name": name, "args": a, "outcome": "막힘: 그만둠"])
            return "실행 안 함: 사용자가 그만뒀다 — 다른 도구를 부르지 말고 finish 로 끝낼 것"
        }
        if name == "choose_way" { return await chooseWay(step, a) }
        // 첫 도구가 웹 검색·스킬 찾기·위임이면 한 번 멈춰 choose_way 를 먼저 생각하게 한다(프롬프트 규칙만으론 늘 skill_search 부터 했다)
        if wayAllowed && chosenWay == nil && !wayNudged && AgentTools.WAY_GATE_TOOLS.contains(name) && steps.isEmpty && meta.userFiles.isEmpty {
            wayNudged = true
            trace.event("way_nudge", ["step": step, "tool": name])
            return "실행 안 함(한 번만 묻는다): 이 요청을 처리할 길이 여럿이면(iPad 앱 화면에서 직접·웹 검색·홈맥 Claude Code 위임·스킬 실행 등) " +
                "먼저 choose_way 로 사용자에게 고르게 할 것. 사용자가 방법을 이미 정했거나 길이 사실상 하나면 방금 도구를 그대로 다시 부르면 실행된다"
        }
        // 원격 도구(비서·웹·스킬 — Remote 갈래) — 화면을 안 쓴다
        if let pack = ToolPacks.all.first(where: { $0.names.contains(name) }), !AgentTools.LOCAL_TOOLS.contains(where: { ($0["function"] as? JSON)?.s("name") == name }) {
            return await packTool(step, name, a, pack)
        }
        // 받은 이미지 보기(look files=…)는 화면을 쓰지 않는다 — 대상 앱을 부르거나 기다리지 않는다
        if name == "look", let fl = a["files"] as? [Any], !fl.isEmpty { return await look(step, a) }
        let screenless = noScreenTools.contains(name)
        if meta.noScreen && !screenless {
            pausedFor = name
            trace.event("paused_for_screen", ["step": step, "tool": name])
            return "멈춤: 자동 이어가기는 iPad 화면을 쓰지 않는다 — 이 단계부터는 사용자가 「이어서 하기」를 누르면 계속한다"
        }
        let t0 = nowMs()
        if !screenless {
            usedScreen = true
            if let early = await ensureTarget(step, name, a) {
                if early.hasPrefix("실패") { failStreak += 1 }
                trace.event("tool", ["step": step, "name": name, "args": a, "outcome": early.firstLine.take(300), "ms": nowMs() - t0])
                return early
            }
        }
        // 화면을 다시 읽지 않는 도구
        switch name {
        case "look": return await look(step, a)
        case "note":
            let t = a.s("text").trimmed
            if !t.isEmpty { memo.append(t) }
            steps.append(["tool": "note", "summary": t.take(40)]); appendStep("note", t.take(40))
            trace.event("tool", ["step": step, "name": name, "args": a, "outcome": "메모 \(memo.count)개"])
            return "메모함 (\(memo.count)개)"
        case "list_apps":
            let r = listApps(a.s("query"))
            trace.event("tool", ["step": step, "name": name, "args": a, "outcome": r.take(300)])
            return r
        case "geocode":
            let r = await geocode(a.s("query"))
            steps.append(["tool": "geocode", "summary": a.s("query")]); appendStep("geocode", a.s("query"))
            trace.event("tool", ["step": step, "name": "geocode", "args": a, "outcome": r])
            return r
        case "save_to_downloads", "volume", "brightness", "clipboard":
            let r: String
            switch name {
            case "save_to_downloads": r = await saveToDownloads(a.s("file"), a.s("name"))
            case "volume": r = await volume(a.s("action"), a.i("percent", -1))
            case "brightness": r = await brightness(a.s("action"), a.i("percent", -1))
            default: r = await clipboard(a.s("action"), a.s("text"))
            }
            failStreak = r.hasPrefix("실패") ? failStreak + 1 : 0
            let sm = summarize(name, a, r)
            steps.append(["tool": name, "summary": sm]); appendStep(name, sm)
            trace.event("tool", ["step": step, "name": name, "args": a, "outcome": r, "ms": nowMs() - t0])
            return r
        default: break
        }
        let before = snap
        var alerts: [String] = []
        var outcome: String
        switch name {
        case "open_app": (outcome, alerts) = await openApp(a.s("name"))
        case "tap": (outcome, alerts) = await tap(a.i("index"), a.b("irreversible"), long: false)
        case "long_press": (outcome, alerts) = await tap(a.i("index"), false, long: true)
        case "type_text": (outcome, alerts) = await typeText(a.i("index"), a.s("text"), a.b("submit"), a.b("irreversible"))
        case "scroll": (outcome, alerts) = await scroll(a.i("index"), a.s("direction", "down"))
        case "swipe": (outcome, alerts) = await swipe(a.s("direction"), a.i("index"), a.b("from_edge"))
        case "global": (outcome, alerts) = await global(a.s("action"))
        case "open_link": (outcome, alerts) = await openLink(a.s("uri"))
        case "open_settings": (outcome, alerts) = await openSettings(a.s("page"))
        case "open_screen": (outcome, alerts) = await openScreen(a.s("name"))
        case "capture": outcome = await capture(a.i("from_index"), a.i("to_index"), a.s("name"), a.strings("include"))
        case "share_images": outcome = await shareImages(a.strings("files"))
        case "tap_point": (outcome, alerts) = await tapPoint(a.i("x"), a.i("y"), a.s("label").trimmed)
        case "wait":
            await sleepMs(Int(min(5, max(0.5, a.dbl("seconds", 1))) * 1000)); outcome = "기다림"
        default: outcome = "알 수 없는 도구: \(name) — 도구 목록에 있는 것만 부를 것"
        }
        failStreak = (outcome.hasPrefix("실패") || outcome.contains(" 실패") || outcome.hasPrefix("없는 ") || outcome.contains("못 찾음") || outcome.hasPrefix("사용자가 거부")) ? failStreak + 1 : 0
        status("▶ \(outcome.firstLine.take(60))")
        var s = await readScreen(afterTool: name, alerts: alerts)
        // 거의 빈 화면(항목 2개 이하)은 로딩으로 본다 — 넘기기 전에 최대 3초 더 기다렸다 다시 읽는다(토스 「이동했어요」 오판 실측)
        var waited = 0
        while waited < 3 && !s.heavy && s.nodes.count <= 2 && ["tap", "open_link", "open_app", "open_settings"].contains(name) && s.bundle != OWN_BUNDLE {
            await sleepMs(1000); waited += 1
            s = await readScreen(afterTool: "wait")
        }
        if waited > 0 { trace.event("webview_wait", ["step": step, "sec": waited, "nodes": s.nodes.count]) }
        snap = s
        let changed = before == nil || before!.text != s.text
        learnAlias(s.bundle)

        // 진척 감시: 화면을 못 바꾼 같은 동작이 반복되면 경고 → 중단
        let key = "\(name) \(Replanner.keyOf(name, a))"
        let typedVerified = name == "type_text" && (outcome.contains("(입력 확인됨") || outcome.contains("화면 키보드 키로"))
        if !changed && typedVerified {
            outcome += "\n(입력은 확인됨 — 화면 목록은 늦게 갱신될 수 있으니 다시 넣지 말 것)"
        } else if !changed && !AgentTools.NO_CHANGE_OK.contains(name) && !s.heavy {
            repeatCount = key == repeatKey ? repeatCount + 1 : 1
            repeatKey = key
            outcome += "\n⚠️ 화면 변화 없음"
            lastUnchangedWarn = true
            if repeatCount >= Self.WARN_REPEATS {
                lastGuard = "\(name) 이 \(repeatCount)번째 화면 변화 없음"
                outcome += " — 같은 동작이 \(repeatCount)번째 효과가 없다. 반드시 다른 방법을 쓰거나 finish 할 것."
                trace.event("guard", ["step": step, "key": key, "count": repeatCount])
            }
        } else if changed {
            repeatKey = ""; repeatCount = 0
        }
        // 화면이 바뀌어도(목록↔상세 왕복) 같은 동작이 「같은 결과 화면」으로 돌아오면 헛도는 것 — 최근 10단계에서 센다
        if name != "wait" {
            let hk = "\(key)#\(stableHash(s.text))"
            actionHistory.append(hk)
            let n = actionHistory.suffix(10).filter { $0 == hk }.count
            if n >= 3 {
                lastGuard = "\(name) 을 같은 결과 화면으로 최근 \(n)번(화면을 오가며 헛돎)"
                outcome += "\n⚠️ 같은 동작을 최근 \(n)번 했다(화면을 오가며 헛돌고 있음). 이미 본 내용은 note 에 적고, 다른 항목을 고르거나 finish 할 것."
                trace.event("guard", ["step": step, "key": key, "count": n, "kind": "oscillation"])
            }
            if n >= 5 { oscillating = true }
        }
        lastChanged = changed
        lastVisit = recordSeen(step, name, s, changed)
        if let v = lastVisit, v.revisit { outcome += "\n⟲ 이미 본 화면(\(SeenScreens.stepsText(v.prevSteps))단계와 같음)" }
        let sm = summarize(name, a, outcome)
        steps.append(["tool": name, "summary": sm]); appendStep(name, sm)
        trace.event("tool", ["step": step, "name": name, "args": a, "outcome": outcome, "changed": changed, "pkg": s.bundle, "ms": nowMs() - t0])
        return "\(outcome)\(appTips(s.bundle))\n\n\(Self.SCREEN_MARK)\n\(s.text)"
    }

    private func summarize(_ name: String, _ a: JSON, _ outcome: String) -> String {
        switch name {
        case "open_app": return outcome.substringAfter("앱 열기: ", a.s("name")).substringBefore(" (")
        case "tap", "long_press": return "「" + outcome.substringAfter(": ").firstLine.take(30) + "」"
        case "type_text": return "「\(a.s("text").take(40))」" + (a.b("submit") ? " 완료키" : "")
        case "scroll": return a.s("direction")
        case "global": return a.s("action")
        case "open_link": return a.s("uri").take(60)
        case "open_settings": return a.s("page").ifBlank("설정")
        case "open_screen": return a.s("name")
        case "volume": return a.s("action") + (a.has("percent") ? " \(a.i("percent"))%" : "")
        case "brightness": return a.s("action") + (a.has("percent") ? " \(a.i("percent"))%" : "")
        case "share_images": return "\(a.strings("files").count)장 → 공유 창"
        case "capture": return (a.has("from_index") ? "[\(a.i("from_index"))~\(a.i("to_index", a.i("from_index")))] " : "전체 ") + a.s("name")
        case "tap_point": return "「\(a.s("label"))」 (\(a.i("x")),\(a.i("y")))"
        case "clipboard": return a.s("action") + (a.s("text").isEmpty ? "" : " 「\(a.s("text").take(30))」")
        case "swipe": return a.s("direction") + (a.has("index") ? " [\(a.i("index"))]" : "") + (a.b("from_edge") ? " 가장자리" : "")
        case "geocode": return a.s("query")
        case "save_to_downloads": return a.s("file").take(40) + " → " + (outcome.hasPrefix("실패") ? "실패" : outcome.substringBefore(" 에 저장"))
        default: return jsonString(a).take(40)
        }
    }

    /// open_app 이 실패한 이름이 있는데 결국 어떤 앱에 도착했다면, 그 이름을 그 앱의 별칭으로 배운다
    private func learnAlias(_ bundle: String) {
        if failedAppNames.isEmpty || bundle == "?" || bundle == SPRINGBOARD || bundle == OWN_BUNDLE || bundle == failedFromBundle { return }
        for n in failedAppNames {
            kb.addAlias(n, bundle)
            trace.event("learn", ["kind": "alias", "name": n, "pkg": bundle])
        }
        failedAppNames.removeAll()
    }

    // MARK: 되돌리기(challenge)

    private func needsFallbackChallenge() -> Bool {
        if fallbackChallenged || usedScreen || meta.noScreen || wayStopped || handedOffThen || steps.isEmpty { return false }
        fallbackChallenged = true
        trace.event("fallback_challenge", ["steps": steps.count])
        return true
    }

    /// 목록이 아래로 더 있는데(스크롤 가능) 한 번도 안 내리고 「없다·모두 꺼짐」으로 끝내려 한다 — 한 번 되돌린다
    private func needsListEndChallenge(_ message: String) -> Bool {
        if listEndChallenged || isCancelled { return false }
        guard let s = snap, s.scrollMore?.forward == true else { return false }
        if !AgentTools.NEGATIVE_ANSWER.contains(message) { return false }
        if steps.contains(where: { ["scroll", "capture"].contains($0.s("tool")) }) { return false }
        listEndChallenged = true
        trace.event("list_end_challenge", ["pkg": s.bundle])
        return true
    }

    private func needsZeroStepChallenge() -> Bool {
        if zeroStepChallenged || !steps.isEmpty || !AgentTools.ACTION_REQ.contains(task) { return false }
        zeroStepChallenged = true
        trace.event("zero_step_challenge", ["request": task])
        return true
    }

    // MARK: 확인 게이트

    private func gate(_ label: String, _ what: String, key: String) async -> Bool? {
        if declined.contains(key) {
            declinedRetries += 1
            trace.event("guard", ["kind": "declined_screen", "key": key.take(80), "count": declinedRetries])
            if declinedRetries >= 2 { oscillating = true }
            return nil
        }
        // 버튼 이름만으론 무엇을 지우는지·보내는지 모른다(2026-11-08 실기: 「「삭제」 눌러도 할까요?」) → 앱·직전 동작·요청을 함께 보인다
        var ctxLines: [String] = []
        if let b = snap?.bundle, b != "?", b != OWN_BUNDLE { ctxLines.append("앱: \(AppCatalog.label(b))") }
        let recent = steps.suffix(2).compactMap { st -> String? in
            let sm = st.s("summary"); return sm.isEmpty ? nil : "\(st.s("tool")) \(sm)" }
        if !recent.isEmpty { ctxLines.append("직전 동작: " + recent.joined(separator: " → ").take(160)) }
        ctxLines.append("요청: \(task.take(120))")
        let ok = await confirm("「\(label)」 \(what) 할까요?\n\n" + ctxLines.joined(separator: "\n"), title: "실행하기 전에 확인할게요")
        trace.event("confirm", ["label": label.take(80), "what": what, "ok": ok])
        if !ok { declined.insert(key) }
        return ok
    }

    private static let ALLOW_LIKE = Rx("^(허용|Allow|OK|확인|켜기|변경|동의|Agree|승인|앱을 사용하는 동안 허용|한 번 허용|Allow Once|Allow While Using App|항상 허용|Always Allow|설정)", ignoreCase: true)
    private static let DENY_LIKE = Rx("(안 함|Don.t|취소|Cancel|닫기|Close|나중에|Not Now|Later|거부)", ignoreCase: true)

    // MARK: 화면 도구

    private func node(_ i: Int) throws -> UINode {
        guard let s = snap, i >= 0, i < s.nodes.count else { throw ToolErr("[\(i)] 번 항목 없음 — 가장 최근 화면의 번호를 쓸 것") }
        return s.nodes[i]
    }
    struct ToolErr: Error { let m: String; init(_ m: String) { self.m = m } }

    private func tap(_ i: Int, _ irreversible: Bool, long: Bool) async -> (String, [String]) {
        guard let s = snap else { return ("실패: 화면을 아직 못 읽었다", []) }
        if s.heavy { return ("실패: 화면이 무거워 번호가 없다 — look 으로 보고 tap_point 로 누를 것", []) }
        let n: UINode
        do { n = try node(i) } catch { return ("실패: \((error as? ToolErr)?.m ?? "\(error)")", []) }
        // 검색칸 지우기 버튼은 이름이 「지우기」다 — 확인 게이트가 오탐하고, 모델이 「삭제했다」고 거짓 보고했다(안드로이드 2026-09-26)
        let parentType = n.parent >= 0 && n.parent < s.all.count ? s.all[n.parent].type : ""
        let searchClear = n.type == "Button" && ["SearchField", "TextField"].contains(parentType)
        let label = searchClear ? "검색어 지우기(입력칸 비움 — 삭제 아님)" : ScreenReader.labelOf(n, s.all)
        if n.zeroSize { return ("실패: [\(i)] 「\(label.take(20))」은 지금 안 보인다(크기 0). 목록을 펼치거나 스크롤해 보이게 한 뒤 새 화면 번호로 누를 것", []) }
        let p = ScreenReader.tapPoint(n, s)
        // 탭 직전 그 좌표에 실제로 있는 요소 이름도 본다 — 떠 있는 버튼이 덮고 있으면 그게 눌린다
        let hit = ScreenReader.nodeAt(p, s)
        let hitLabel = hit.map { ScreenReader.labelOf($0, s.all) } ?? ""
        let alertBtn = ScreenReader.inAlert(n, s.all) && AgentTools.risky(label) == false && Self.ALLOW_LIKE.contains(label) && !Self.DENY_LIKE.contains(label)
        let gated = !long && !searchClear && (irreversible || AgentTools.risky(label) || (hit != nil && hit!.raw != n.raw && AgentTools.risky(hitLabel)) || alertBtn)
        if gated {
            let shown = (hit != nil && hit!.raw != n.raw && AgentTools.risky(hitLabel)) ? "\(label) (그 자리: \(hitLabel))" : label
            let what = alertBtn ? "알림창에서 눌러도" : "눌러도"
            guard let ok = await gate(shown, what, key: "tap:\(s.bundle):\(label)") else {
                return ("실패: 이미 사용자가 거부함 — 다시 묻지 않았다. 이 동작은 하지 말고 finish 할 것", [])
            }
            if !ok { return ("사용자가 거부함 — 이 동작은 하지 말 것", []) }
        }
        var args: JSON = ["x": Double(p.x), "y": Double(p.y)]
        if long { args["duration"] = 1.0 }
        let r = await io.cmd("tap", args, timeout: 20)
        let word = long ? "길게 누름" : "탭"
        if !r.ok { return ("실패: \(word) 안 됨 — \(r.error ?? "?")", r.alerts) }
        return ("\(word): \(label)", r.alerts)
    }

    private func typeText(_ i: Int, _ text: String, _ submit: Bool, _ irreversible: Bool) async -> (String, [String]) {
        let bundle = target ?? snap?.bundle ?? ""
        var alerts: [String] = []
        var how = ""
        if i < 0 {
            // 커서 자리에 이어 쓰기 — 입력칸을 누르면 커서가 누른 자리로 옮겨진다
            if submit { return ("실패: 이어 쓰기(index 생략)는 submit 없이만 — 보내기는 입력칸 번호를 주고 할 것", []) }
            let r = await io.cmd("type", ["value": text, "bundle": bundle], timeout: 60)
            alerts = r.alerts
            if r.ok { return ("이어 쓰기: \(text.take(40))", alerts) }
            if (r.error ?? "").lowercased().contains("focus") { return await typeByKeys(text, bundle, prefix: "이어 쓰기") }
            return ("실패: 지금 입력 중인 칸이 없음(\(r.error?.take(80) ?? "?")) — 입력칸 번호를 주고 type_text 할 것", alerts)
        }
        guard let s = snap else { return ("실패: 화면을 아직 못 읽었다", []) }
        let n: UINode
        do { n = try node(i) } catch { return ("실패: \((error as? ToolErr)?.m ?? "\(error)")", []) }
        if n.type == "SecureTextField" { return ("거부: 비밀번호 칸이다 — 입력하지 말고 finish 로 사용자에게 넘길 것", []) }
        let p = ScreenReader.tapPoint(n, s)
        let t1 = await io.cmd("tap", ["x": Double(p.x), "y": Double(p.y)], timeout: 20)
        if !t1.ok { return ("실패: 입력칸을 못 누름 — \(t1.error ?? "?")", t1.alerts) }
        await sleepMs(450)
        // 기존 내용을 바꾼다 — 전체 선택(⌘A) 뒤 입력하면 덮어쓴다
        if n.isInput && !n.value.isEmpty && n.value != n.ph {
            let sel = await io.cmd("key", ["key": "a", "mods": ["cmd"], "bundle": bundle], timeout: 15)
            if sel.ok { how = "(기존 내용 덮어씀)" }
        }
        let r = await io.cmd("type", ["value": text, "bundle": bundle], timeout: 60)
        alerts = r.alerts
        if !r.ok {
            if (r.error ?? "").lowercased().contains("focus") {
                let (o, al) = await typeByKeys(text, bundle, prefix: "입력")
                if o.hasPrefix("실패") || !submit { return (o, al) }
                how = "(화면 키보드 키로)"
            } else {
                return ("실패: 입력 안 됨 — \(r.error?.take(120) ?? "?")", alerts)
            }
        }
        // 들어갔는지 — 입력칸 값에 글이 보이면 확인됨(늦게 갱신될 수 있어 못 봐도 실패로 치지 않는다)
        let check = await ScreenReader.read(bundle: bundle)
        let norm: (String) -> String = { $0.components(separatedBy: .whitespacesAndNewlines).joined() }
        if check.all.contains(where: { ($0.isInput || $0.focus) && norm($0.value).contains(norm(text).take(20)) }) { how += "(입력 확인됨)" }
        if !submit { return ("입력\(how): \(text)", alerts) }
        if irreversible {
            guard let ok = await gate(text.take(60), "보내도", key: "send:\(bundle):\(text.take(40))") else {
                return ("입력은 했지만 이미 사용자가 전송을 거부함 — 다시 묻지 않았다. 보내지 말고 finish 할 것", alerts)
            }
            if !ok { return ("입력은 했지만 사용자가 전송을 거부함", alerts) }
        }
        let k = await io.cmd("key", ["key": "return", "bundle": bundle], timeout: 15)
        return (k.ok ? "입력 후 완료키\(how): \(text)" : "입력\(how): \(text) (완료키 실패 — 화면의 버튼을 눌러야 함)", alerts + k.alerts)
    }

    // 화면 키보드 키 누르기 — 포커스를 접근성에 알리지 않는 글 상자용(iosctl keys 와 같은 두벌식 분해). 키당 약 2초라 30키까지만
    private static let CHO = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ").map(String.init)
    private static let JUNG = ["ㅏ","ㅐ","ㅑ","ㅒ","ㅓ","ㅔ","ㅕ","ㅖ","ㅗ","ㅗㅏ","ㅗㅐ","ㅗㅣ","ㅛ","ㅜ","ㅜㅓ","ㅜㅔ","ㅜㅣ","ㅠ","ㅡ","ㅡㅣ","ㅣ"]
    private static let JONG = ["","ㄱ","ㄲ","ㄱㅅ","ㄴ","ㄴㅈ","ㄴㅎ","ㄷ","ㄹ","ㄹㄱ","ㄹㅁ","ㄹㅂ","ㄹㅅ","ㄹㅌ","ㄹㅍ","ㄹㅎ","ㅁ","ㅂ","ㅂㅅ","ㅅ","ㅆ","ㅇ","ㅈ","ㅊ","ㅋ","ㅌ","ㅍ","ㅎ"]
    private static let SHIFTED: [String: String] = ["ㄲ": "ㄱ", "ㄸ": "ㄷ", "ㅃ": "ㅂ", "ㅆ": "ㅅ", "ㅉ": "ㅈ", "ㅒ": "ㅐ", "ㅖ": "ㅔ"]

    static func jamoKeys(_ text: String) -> [(String, Bool)] {
        var out: [(String, Bool)] = []
        for u in text.unicodeScalars {
            let c = Int(u.value)
            var seq: [String]
            if c >= 0xAC00 && c <= 0xD7A3 {
                let i = c - 0xAC00
                seq = (CHO[i / 588] + JUNG[(i % 588) / 28] + JONG[i % 28]).map(String.init)
            } else { seq = [String(u)] }
            for j in seq { if let base = SHIFTED[j] { out.append((base, true)) } else { out.append((j, false)) } }
        }
        return out
    }

    private func typeByKeys(_ text: String, _ bundle: String, prefix: String) async -> (String, [String]) {
        let keys = Self.jamoKeys(text)
        if keys.count > 30 { return ("실패: 이 입력칸은 포커스를 알리지 않아 화면 키보드 키로만 넣을 수 있는데 글이 길다(키 \(keys.count)개) — 짧게 나누거나 finish 로 알릴 것", []) }
        trace.event("type_keys", ["keys": keys.count])
        for (k, shift) in keys {
            if isCancelled { return ("사용자가 작업을 멈춤", []) }
            if shift { _ = await io.cmd("tap", ["id": "shift", "index": 0, "bundle": bundle], timeout: 10) }
            let r = await io.cmd("tap", ["type": "Key", "text": k, "exact": true, "bundle": bundle], timeout: 10)
            if !r.ok { return ("실패: 화면 키보드에 「\(k)」 키가 없다(지금 배열에 없는 글자) — 한글·공백·보이는 기호만 된다", []) }
        }
        return ("\(prefix)(포커스가 없어 화면 키보드 키로 \(keys.count)번 누름): \(text)", [])
    }

    private func scroll(_ i: Int, _ dir: String) async -> (String, [String]) {
        guard let s = snap else { return ("실패: 화면을 아직 못 읽었다", []) }
        let screen = CGRect(origin: .zero, size: s.screen)
        var area = screen
        if i >= 0 {
            guard let n = try? node(i) else { return ("실패: [\(i)] 번 항목 없음 — 가장 최근 화면의 번호를 쓸 것", []) }
            area = n.frame.intersection(screen)
        } else if let big = s.all.filter({ $0.isScroll && ScreenReader.visible($0, screen) }).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            area = big.frame.intersection(screen)
        }
        if area.isEmpty || area.width < 20 || area.height < 20 { area = screen }
        let cx = area.midX, cy = area.midY, h = area.height * 0.3, w = area.width * 0.3
        // 내용이 아래로(다음) = 손가락은 위로
        let (x1, y1, x2, y2): (CGFloat, CGFloat, CGFloat, CGFloat) = {
            switch dir {
            case "up": return (cx, cy - h, cx, cy + h)
            case "left": return (cx - w, cy, cx + w, cy)
            case "right": return (cx + w, cy, cx - w, cy)
            default: return (cx, cy + h, cx, cy - h)
            }
        }()
        let r = await io.cmd("swipe", ["x1": Double(x1), "y1": Double(y1), "x2": Double(x2), "y2": Double(y2), "press": 0.05, "velocity": 1200], timeout: 20)
        return (r.ok ? "스크롤 \(dir)" : "실패: 스크롤 안 됨 — \(r.error ?? "?")", r.alerts)
    }

    private func swipe(_ dir: String, _ index: Int, _ fromEdge: Bool) async -> (String, [String]) {
        guard let s = snap else { return ("실패: 화면을 아직 못 읽었다", []) }
        let W = s.screen.width, H = s.screen.height
        var r = CGRect(x: 0, y: 0, width: W, height: H)
        var what = ""
        if index >= 0 {
            guard let n = try? node(index) else { return ("실패: [\(index)] 번 항목 없음", []) }
            r = n.frame; what = "[\(index)] \(ScreenReader.labelOf(n, s.all).take(20)) "
        }
        let cx = r.midX, cy = r.midY
        let pts: (CGFloat, CGFloat, CGFloat, CGFloat)
        switch dir {
        case "left": pts = (fromEdge ? W - 2 : r.minX + r.width * 0.8, cy, r.minX + r.width * 0.2, cy)
        case "right": pts = (fromEdge ? 2 : r.minX + r.width * 0.2, cy, r.minX + r.width * 0.8, cy)
        case "up": pts = (cx, fromEdge ? H - 2 : r.minY + r.height * 0.8, cx, r.minY + r.height * 0.2)
        case "down": pts = (cx, fromEdge ? 2 : r.minY + r.height * 0.2, cx, r.minY + r.height * 0.8)
        default: return ("실패: 알 수 없는 방향 \(dir)", [])
        }
        let res = await io.cmd("swipe", ["x1": Double(pts.0), "y1": Double(pts.1), "x2": Double(pts.2), "y2": Double(pts.3), "press": 0.05], timeout: 20)
        return (res.ok ? "밀기 \(dir): \(what)".trimmed : "실패: 밀기 안 됨 — \(res.error ?? "?")", res.alerts)
    }

    private func global(_ action: String) async -> (String, [String]) {
        let W = snap?.screen.width ?? 1366, H = snap?.screen.height ?? 1024
        switch action {
        case "home":
            let r = await io.cmd("home", [:], timeout: 15)
            setTarget(SPRINGBOARD)
            return (r.ok ? "시스템: 홈 화면" : "실패: 홈 안 됨 — \(r.error ?? "?")", r.alerts)
        case "notifications", "control_center":
            let x = action == "notifications" ? W * 0.15 : W * 0.92
            let r = await io.cmd("swipe", ["x1": Double(x), "y1": 2.0, "x2": Double(x), "y2": Double(H * 0.6), "press": 0.05, "velocity": 1500], timeout: 15)
            setTarget(SPRINGBOARD)
            return (r.ok ? "시스템: \(action == "notifications" ? "알림 센터" : "제어 센터") 열기" : "실패: \(r.error ?? "?")", r.alerts)
        case "back":
            if let s = snap {
                let screen = CGRect(origin: .zero, size: s.screen)
                let navs = Set(s.all.filter { $0.type == "NavigationBar" && ScreenReader.visible($0, screen) }.map(\.raw))
                let cand = s.all.first { n in n.type == "Button" && ScreenReader.visible(n, screen) && (n.id == "BackButton" || ScreenReader.NAV_UP.contains(n.label)) }
                    ?? s.all.filter { n in n.type == "Button" && ScreenReader.visible(n, screen) && navs.contains(where: { ScreenReader.isAncestor($0, of: n.raw, s.all) }) }
                        .min(by: { $0.frame.minX < $1.frame.minX }).flatMap { $0.frame.minX < screen.width * 0.25 ? $0 : nil }
                if let b = cand {
                    let p = ScreenReader.tapPoint(b, s)
                    let r = await io.cmd("tap", ["x": Double(p.x), "y": Double(p.y)], timeout: 15)
                    return (r.ok ? "뒤로: 「\(ScreenReader.labelOf(b, s.all).take(20))」" : "실패: 뒤로 안 됨 — \(r.error ?? "?")", r.alerts)
                }
            }
            let r = await io.cmd("swipe", ["x1": 2.0, "y1": Double(H / 2), "x2": Double(W * 0.6), "y2": Double(H / 2), "press": 0.05], timeout: 15)
            return (r.ok ? "뒤로: 왼쪽 가장자리에서 밀기(뒤로 버튼을 못 찾음)" : "실패: 뒤로 안 됨 — \(r.error ?? "?")", r.alerts)
        case "dismiss_keyboard":
            let bundle = target ?? ""
            for name in ["Hide keyboard", "키보드 가리기", "키보드 숨기기", "dismiss"] {
                let r = await io.cmd("tap", ["text": name, "type": "Key", "bundle": bundle, "timeout": 0.5], timeout: 10)
                if r.ok { return ("시스템: 키보드 닫기", r.alerts) }
            }
            let r = await io.cmd("key", ["key": "escape", "bundle": bundle, "hw": true], timeout: 10)
            return (r.ok ? "시스템: 키보드 닫기(esc)" : "실패: 키보드 닫기 버튼을 못 찾음 — 화면의 완료·닫기 버튼을 누를 것", r.alerts)
        case "screenshot":
            return (await capture(-1, -1, "", []), [])
        default:
            return ("실패: 알 수 없는 시스템 동작 \(action)", [])
        }
    }

    private func openApp(_ name: String) async -> (String, [String]) {
        guard let app = AppCatalog.resolve(name, kb: kb) else {
            if failedAppNames.isEmpty { failedFromBundle = snap?.bundle }
            failedAppNames.append(name)
            return ("앱 '\(name)' 을 못 찾음 — 「설치된 앱」 목록의 표기로 다시 부르거나 list_apps 로 확인할 것", [])
        }
        if app.bundle == OWN_BUNDLE { return ("실패: 폴드 에이전트 자신은 조작 대상이 아니다", []) }
        let r = await io.cmd("open", ["bundle": app.bundle], timeout: 25)
        if !r.ok || r.json.s("state") != "foreground" {
            if failedAppNames.isEmpty { failedFromBundle = snap?.bundle }
            failedAppNames.append(name)
            let why = r.error ?? "state=\(r.json.s("state"))"
            return ("실패: 앱 열기 안 됨 '\(AppCatalog.label(app.bundle))' (\(app.bundle)) — \(why.take(120)). 설치돼 있지 않을 수 있다", r.alerts)
        }
        setTarget(app.bundle)
        return ("앱 열기: \(AppCatalog.label(app.bundle)) (\(app.bundle))", r.alerts)
    }

    private func listApps(_ query: String) -> String {
        let q = Knowledge.norm(query)
        var seen = Set<String>()
        let list = AppCatalog.apps().filter { q.isEmpty || Knowledge.norm($0.name).contains(q) || $0.bundle.lowercased().contains(q) }
            .filter { seen.insert($0.name + "|" + $0.bundle).inserted }
            .sorted { $0.name < $1.name }.prefix(150)
        if list.isEmpty { return "'\(query)' 에 맞는 앱 없음 — 한글/영문 표기를 바꿔 보거나 query 를 비워 전체를 볼 것" }
        return list.map { "\($0.name) (\($0.bundle))" }.joined(separator: "\n")
    }

    private func openLink(_ uri: String) async -> (String, [String]) {
        let u = uri.trimmed
        if u.isEmpty { return ("실패: uri 가 비었음", []) }
        guard let url = URL(string: u) ?? URL(string: u.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""), let scheme = url.scheme?.lowercased() else {
            return ("실패: uri 형식이 아님: \(u.take(80))", [])
        }
        if ["javascript", "data", "file"].contains(scheme) { return ("허용하지 않는 형식: \(scheme)", []) }
        if AgentTools.SENSITIVE_SCHEMES.contains(scheme) {
            guard let ok = await gate(u.take(40), "금융 앱으로 열어도", key: "link:\(scheme)") else { return ("실패: 이미 사용자가 거부함 — 다시 묻지 않았다", []) }
            if !ok { return ("사용자가 거부함", []) }
        }
        let r = await io.cmd("url", ["url": url.absoluteString], timeout: 20)
        if !r.ok { return ("실패: 링크 열기 안 됨 — \(r.error ?? "?")", r.alerts) }
        // 대상 앱이 앞에 뜰 때까지 잠깐(최대 3초) — 곧바로 돌려주면 모델이 wait 를 끼워 넣었다
        for _ in 0..<6 {
            await sleepMs(500)
            let st = await ScreenReader.status()
            if st.ok && st.front != OWN_BUNDLE && st.front != SPRINGBOARD && st.front != target { setTarget(st.front); break }
            if st.ok && st.front == target { break }
        }
        return ("링크 열기: \(url.absoluteString.take(120))", r.alerts)
    }

    private func openSettings(_ page: String) async -> (String, [String]) {
        let p = page.trimmed
        if !p.isEmpty {
            let r = await io.cmd("url", ["url": "App-prefs:\(p)"], timeout: 15)
            await sleepMs(1200)
            let st = await ScreenReader.status()
            if r.ok && st.front == "com.apple.Preferences" {
                setTarget("com.apple.Preferences")
                return ("설정 열기: \(p) — 그 화면이 맞는지 [현재 화면]으로 확인할 것", r.alerts)
            }
        }
        let r = await io.cmd("open", ["bundle": "com.apple.Preferences"], timeout: 20)
        if !r.ok { return ("실패: 설정 앱을 못 엶 — \(r.error ?? "?")", r.alerts) }
        setTarget("com.apple.Preferences")
        return (p.isEmpty ? "설정 열기" : "설정 열기: 「\(p)」 화면으로 바로 가지 못해 설정 앱을 열었다 — 왼쪽 목록·검색으로 찾아갈 것", r.alerts)
    }

    private func openScreen(_ name: String) async -> (String, [String]) {
        guard let names = AgentTools.CLOCK_TABS[name] else { return ("없는 화면: \(name) — open_app 후 화면 조작", []) }
        let clock = "com.apple.mobiletimer"
        let r = await io.cmd("open", ["bundle": clock], timeout: 20)
        if !r.ok { return ("실패: 시계 앱을 못 엶 — \(r.error ?? "?")", r.alerts) }
        setTarget(clock)
        for n in names {
            let t = await io.cmd("tap", ["text": n, "exact": true, "type": "Button", "bundle": clock, "timeout": 1.5], timeout: 15)
            if t.ok { return ("화면 열기: 시계 › \(names[0])", r.alerts + t.alerts) }
        }
        return ("시계 앱은 열었지만 「\(names[0])」 탭을 못 찾음 — 화면에서 고를 것", r.alerts)
    }

    private func tapPoint(_ x: Int, _ y: Int, _ label: String) async -> (String, [String]) {
        guard let shot = lookShot else { return ("실패: 이번 실행에서 화면 look 을 아직 안 했다 — 먼저 look 으로 그 자리의 사진 좌표를 받을 것", []) }
        if label.isEmpty { return ("실패: label(누르는 것의 이름)이 필요하다", []) }
        if x < 0 || x >= shot.w || y < 0 || y >= shot.h { return ("실패: 좌표가 사진(\(shot.w)x\(shot.h)) 밖이다", []) }
        let sx = CGFloat(x) / shot.k, sy = CGFloat(y) / shot.k
        // 번호가 없으니 이름으로 위험을 못 가린다 → 늘 확인 게이트
        let ok = await confirm("「\(label)」 — 화면 목록에 안 잡히는 곳을 좌표로 누를까요?\n\n위치: 화면 (\(Int(sx)), \(Int(sy))) · look 사진 (\(x), \(y))\n※ 좌표가 조금 어긋나면 옆 버튼이 눌릴 수 있어요", title: "좌표로 누르기 전에 확인할게요")
        trace.event("confirm", ["label": label.take(80), "what": "좌표 탭", "ok": ok])
        if !ok { return ("사용자가 거부함 — 이 동작은 하지 말 것", []) }
        let r = await io.cmd("tap", ["x": Double(sx), "y": Double(sy)], timeout: 15)
        return (r.ok ? "탭(좌표): 「\(label)」 화면 (\(Int(sx)), \(Int(sy)))" : "실패: 좌표 탭이 안 됐다 — \(r.error ?? "?")", r.alerts)
    }

    private func look(_ step: Int, _ a: JSON) async -> String {
        let q = a.s("question").ifBlank("이 화면에 무엇이 보이는지 설명해줘.")
        status("👀 화면 보는 중…")
        let t0 = nowMs()
        var r: String
        let fileIds = (a["files"] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
        if !fileIds.isEmpty {
            // 받은 이미지: 올릴 때 만든 기기 사본(inbox/<id>.jpg, 긴 변 1600)을 비전 모델에 보인다(안드로이드 8d92580)
            let known = Set(meta.userFiles.compactMap { $0.fileId })
            var jpegs: [String] = [], missing: [String] = []
            for id in fileIds.prefix(5) {
                if let u = Uploads.localImage(id), known.isEmpty || known.contains(id) || history.description.contains(id), let d = try? Data(contentsOf: u) {
                    jpegs.append(d.base64EncodedString())
                } else { missing.append(id) }
            }
            if jpegs.isEmpty {
                r = "실패: 받은 이미지를 기기에서 못 찾음(\(missing.joined(separator: ", "))) — 이미지가 아닌 파일이거나 7일이 지났다. [받은 파일] 의 id 를 그대로 쓸 것"
            } else {
                do {
                    let ans = try await LlmClient.shared.vision("너는 사용자가 보낸 사진을 대신 보는 눈이다. 사진 \(jpegs.count)장(보낸 순서). 한국어로 사실만, 보이는 것만 답한다. 질문: \(q)", jpegsBase64: jpegs)
                    r = "받은 이미지를 본 결과(\(jpegs.count)장): \(ans.isEmpty ? "(답 없음)" : ans)" + (missing.isEmpty ? "" : "\n(못 찾은 id: \(missing.joined(separator: ", ")))")
                } catch { r = "look 실패: \(error.localizedDescription.take(120))" }
            }
            steps.append(["tool": "look", "summary": "받은 사진 \(jpegs.count)장 · " + q.take(30)]); appendStep("look", "받은 사진 \(jpegs.count)장 · " + q.take(30))
            trace.event("tool", ["step": step, "name": "look", "args": a, "outcome": r, "ms": nowMs() - t0, "screenless": true])
            return r
        }
        if let jpeg = await io.shot(max: 1024, quality: 0.7), let img = UIImage(data: jpeg) {
            let w = Int(img.size.width * img.scale), h = Int(img.size.height * img.scale)
            let sw = snap?.screen.width ?? 0
            var sw2: CGFloat = sw
            if sw2 <= 0 { sw2 = await ScreenReader.status().screen.width }
            lookShot = (w, h, sw2 > 0 ? CGFloat(w) / sw2 : 1)
            do {
                let ans = try await LlmClient.shared.vision("너는 iPad 화면을 대신 보는 눈이다. 한국어로 사실만, 보이는 것만 답한다. 사진 크기는 \(w)x\(h) 픽셀이다 — 위치를 물으면 이 사진 기준 픽셀 좌표 (x, y) 로 답한다. 질문: \(q)",
                                                            jpegsBase64: [jpeg.base64EncodedString()])
                r = "눈으로 본 결과: \(ans.isEmpty ? "(답 없음)" : ans)"
            } catch { r = "look 실패: \(error.localizedDescription.take(120))" }
        } else {
            r = "look 실패: 스크린샷을 못 받음(조작 서버 연결을 확인)"
        }
        steps.append(["tool": "look", "summary": q.take(40)]); appendStep("look", q.take(40))
        trace.event("tool", ["step": step, "name": "look", "args": a, "outcome": r, "ms": nowMs() - t0])
        return r
    }

    /// 화면 캡처 — 세로만 항목으로 정하고 가로는 화면 전체(두 항목 상자를 그대로 쓰니 오른쪽이 잘렸다, 안드로이드 E4)
    private func capture(_ from: Int, _ to: Int, _ name: String, _ include: [String]) async -> String {
        var s0 = snap
        if s0 == nil { s0 = await readScreen(afterTool: "wait") }
        guard let s = s0 else { return "실패: 화면을 못 읽음" }
        var crop: CGRect?
        if from >= 0 {
            guard let a = try? node(from) else { return "실패: [\(from)] 번 항목 없음" }
            let b = to >= 0 ? (try? node(to)) ?? a : a
            var r = a.frame.union(b.frame)
            let norm: (String) -> String = { $0.components(separatedBy: .whitespacesAndNewlines).joined() }
            for t in include {
                let key = norm(t).take(20)
                guard !key.isEmpty else { continue }
                guard let hit = s.nodes.first(where: { norm(ScreenReader.labelOf($0, s.all)).contains(key) && !$0.zeroSize }) else {
                    trace.event("capture_check", ["ok": false, "missing": t.take(30)])
                    return "거부: 「\(t.take(15))」이 화면에 없음 — 찍지 않음. scroll 로 담을 것의 처음·끝이 다 보이게 한 뒤 새 화면 번호로 다시 capture"
                }
                r = r.union(hit.frame)
            }
            r.origin.x = 0; r.size.width = s.screen.width
            r = r.insetBy(dx: 0, dy: -12).intersection(CGRect(origin: .zero, size: s.screen))
            if r.width < 40 || r.height < 40 { return "실패: 영역이 너무 작음(\(Int(r.width))x\(Int(r.height))) — 더 큰 항목(묶음)의 번호를 쓸 것" }
            crop = r
        }
        guard let full = await io.shot(max: 0, quality: 0.9) else { return "실패: 캡처 안 됨(조작 서버 연결을 확인)" }
        guard let jpeg = Capture.crop(full, crop, screen: s.screen) else { return "실패: 자르기 안 됨" }
        let file = Capture.fileName(name)
        let local = Capture.dir.appendingPathComponent(file)
        try? jpeg.write(to: local)
        let photoErr = await Capture.saveToPhotos(jpeg)
        trace.event("capture_check", ["ok": true, "crop": crop.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "full", "photos": photoErr == nil])
        addAttachment(Attachment(kind: "image", title: file, url: nil, localPath: "captures/\(file)", mime: "image/jpeg", size: jpeg.count, jobId: nil))
        let size = crop.map { "\(Int($0.width))x\(Int($0.height)) 영역" } ?? "전체 화면"
        if let e = photoErr { return "캡처 저장: \(file) (\(size)) — 앱 안에만 저장됨, \(e)" }
        return "캡처 저장: \(file) (\(size)) — 사진 앱 맨 앞에 있다"
    }

    private func shareImages(_ keys: [String]) async -> String {
        if keys.isEmpty { return "실패: files 가 비었음" }
        let all = Capture.ownCaptures()
        func n(_ x: String) -> String { x.lowercased().replacingOccurrences(of: "[\\s_]+", with: "", options: .regularExpression).replacingOccurrences(of: "\\.(jpe?g|png|webp|gif)$", with: "", options: .regularExpression) }
        var picked: [URL] = [], missing: [String] = []
        for k in keys {
            let key = n((k as NSString).lastPathComponent)
            if let hit = all.first(where: { n($0.lastPathComponent) == key && !picked.contains($0) }) ?? all.first(where: { n($0.lastPathComponent).contains(key) && !picked.contains($0) }) {
                picked.append(hit)
            } else { missing.append(k) }
        }
        trace.event("share_images", ["keys": keys, "picked": picked.map(\.lastPathComponent), "missing": missing])
        if !missing.isEmpty {
            return "실패: 사진을 못 찾음 \(missing.map { "「\($0)」" }.joined(separator: ", ")) — 최근 capture 사진: " + all.prefix(12).map(\.lastPathComponent).joined(separator: " · ") + " (정확한 이름으로 다시)"
        }
        // 공유 창은 우리 앱이 띄운다 — 앱을 앞으로 불러야 보인다
        _ = await io.cmd("open", ["bundle": OWN_BUNDLE], timeout: 15)
        let shown: Bool = await MainActor.run {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                  var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene.windows.first?.rootViewController else { return false }
            while let p = top.presentedViewController { top = p }
            let vc = UIActivityViewController(activityItems: picked, applicationActivities: nil)
            vc.popoverPresentationController?.sourceView = top.view
            vc.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            top.present(vc, animated: true)
            return true
        }
        if !shown { return "실패: 공유 창을 못 띄움(폴드 에이전트 화면이 없다)" }
        setTarget(OWN_BUNDLE)
        await sleepMs(1200)
        return "공유 창 열림: 사진 \(picked.count)장(\(picked.map(\.lastPathComponent).joined(separator: ", "))). 이제 받을 앱·사람을 화면에서 고른다(전송 버튼은 사용자 확인)"
    }

    private func volume(_ action: String, _ percent: Int) async -> String {
        func cur() -> Int { Int((AVAudioSession.sharedInstance().outputVolume * 100).rounded()) }
        if action == "get" { return "음량 \(cur())%" }
        var presses: [String] = []
        switch action {
        case "up": presses = ["volup"]
        case "down": presses = ["voldown"]
        case "mute": presses = Array(repeating: "voldown", count: 16)
        case "set":
            guard (0...100).contains(percent) else { return "실패: percent 는 0-100" }
            let diff = Double(percent - cur()) / 6.25
            let n = min(16, Int(abs(diff).rounded()))
            presses = Array(repeating: diff > 0 ? "volup" : "voldown", count: n)
        default: return "실패: 알 수 없는 action \(action)"
        }
        let before = cur()
        for b in presses {
            let r = await io.cmd("button", ["name": b], timeout: 10)
            if !r.ok { return "실패: 음량 버튼을 못 누름 — \(r.error?.take(80) ?? "?")(시뮬레이터엔 음량 버튼이 없다)" }
        }
        await sleepMs(400)
        return "음량 \(before)% → \(cur())%" + (action == "set" ? " (요청 \(percent)% — 칸 단위라 가장 가까운 값)" : "")
    }

    private func brightness(_ action: String, _ percent: Int) async -> String {
        await MainActor.run {
            let s = UIScreen.main
            let before = Int((s.brightness * 100).rounded())
            switch action {
            case "get": return "밝기 \(before)%"
            case "up": s.brightness = min(1, s.brightness + 0.1)
            case "down": s.brightness = max(0, s.brightness - 0.1)
            case "set":
                guard (0...100).contains(percent) else { return "실패: percent 는 0-100" }
                s.brightness = CGFloat(percent) / 100
            default: return "실패: 알 수 없는 action \(action)"
            }
            return "밝기 \(before)% → \(Int((s.brightness * 100).rounded()))%"
        }
    }

    private func clipboard(_ action: String, _ text: String) async -> String {
        if action != "set" { return "실패: 클립보드 읽기는 iPad 판에서 할 수 없다(맥의 유니버설 클립보드가 붙는다)" }
        if text.isEmpty { return "실패: text 가 비었음" }
        await MainActor.run { UIPasteboard.general.string = text }
        return "클립보드에 넣음(\(text.count)자)"
    }

    private func geocode(_ q: String) async -> String {
        if q.trimmed.isEmpty { return "실패: query 가 비었음" }
        do {
            let marks = try await CLGeocoder().geocodeAddressString(q, in: nil, preferredLocale: Locale(identifier: "ko_KR"))
            if marks.isEmpty { return "'\(q)' 좌표를 못 찾음 — 주소로 다시 시도하거나 화면 조작으로 할 것" }
            return "좌표 후보(첫 번째가 가장 유력, 주소로 맞는지 확인):\n" + marks.prefix(5).enumerated().map { i, m in
                let addr = [m.name, m.locality, m.subLocality, m.thoroughfare, m.subThoroughfare].compactMap { $0 }.joined(separator: " ")
                let c = m.location?.coordinate
                return "\(i + 1)) \(addr) — 위도(y)=\(String(format: "%.6f", c?.latitude ?? 0)) 경도(x)=\(String(format: "%.6f", c?.longitude ?? 0))"
            }.joined(separator: "\n")
        } catch {
            return "실패: 좌표를 못 찾음(\(error.localizedDescription.take(80))) — 주소로 다시 시도하거나 화면 조작으로 할 것"
        }
    }

    /// 이번 대화에서 받은 첨부(새것부터) — 이번 실행 것 + 저장된 턴들. save_to_downloads 가 여기서만 고른다
    private func knownAttachments() -> [Attachment] {
        lock.lock(); var out = Array(attachments.reversed()); lock.unlock()
        for t in (Records.store.get(roomId) ?? []).reversed() { out += t.attachments.reversed() }
        return out
    }

    private func saveToDownloads(_ file: String, _ name: String) async -> String {
        let key = file.trimmed.lowercased()
        if key.isEmpty { return "실패: file 이 비었음" }
        let cands = knownAttachments().filter { $0.kind != "link" }
        guard let a = cands.first(where: { $0.title.lowercased() == key || (($0.localPath ?? "") as NSString).lastPathComponent.lowercased() == key })
            ?? cands.first(where: { $0.title.lowercased().contains(key) }) else {
            return "실패: 그런 첨부가 없다 — 이 대화의 첨부: " + (cands.prefix(10).map { $0.title }.joined(separator: " · ").ifBlank("(없음)"))
        }
        let dir = Paths.documents.appendingPathComponent("다운로드", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var base = name.trimmed.isEmpty ? a.title : name.trimmed
        base = base.replacingOccurrences(of: "/", with: "_")
        var dest = dir.appendingPathComponent(base)
        var k = 2
        let stem = (base as NSString).deletingPathExtension, ext = (base as NSString).pathExtension
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(k))" : "\(stem) (\(k)).\(ext)"); k += 1
        }
        do {
            if let lp = a.localPath, !lp.isEmpty {
                try FileManager.default.copyItem(at: Paths.files.appendingPathComponent(lp), to: dest)
            } else if let u = a.url, let url = URL(string: u) {
                let (tmp, resp) = try await URLSession.shared.download(from: url)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if !(200..<300).contains(code) { return "실패: 받기 안 됨(HTTP \(code))" }
                try FileManager.default.moveItem(at: tmp, to: dest)
            } else { return "실패: 이 첨부는 파일 위치가 없다" }
        } catch { return "실패: 저장 안 됨 — \(error.localizedDescription.take(80))" }
        return "\(dest.lastPathComponent) 에 저장 — 파일 앱 › 나의 iPad › 폴드 에이전트 › 다운로드"
    }

    // MARK: 방법 고르기

    /// 선택 카드를 띄우고 고른 방법을 돌려준다. 한 실행 한 번 · 시한 지나면 추천안 · 확인 창과 겹치면 곧바로 추천안
    private func chooseWay(_ step: Int, _ a: JSON) async -> String {
        let t0 = nowMs()
        if let c = chosenWay { return "이미 골랐다: \(c) — 그대로 진행" }
        let question = a.s("question").trimmed
        let raw = (a["options"] as? [Any]) ?? []
        let opts = raw.compactMap { $0 as? JSON }.map { ($0.s("label").trimmed, $0.s("detail").trimmed) }
        let rec = a.has("recommended") ? a.i("recommended", -1) : -1
        var bad: String?
        if question.isEmpty { bad = "question 이 비었다" }
        else if question.count > 60 { bad = "question 이 \(question.count)자 — 60자 이하로" }
        else if !(2...3).contains(raw.count) || opts.count != raw.count { bad = "options 는 {label, detail} 2~3개" }
        else if opts.contains(where: { $0.0.isEmpty }) { bad = "label 이 빈 선택지가 있다" }
        else if opts.contains(where: { $0.0.count > 24 }) { bad = "label 은 24자 이하" }
        else if opts.contains(where: { $0.1.count > 60 }) { bad = "detail 은 60자 이하" }
        else if !(0..<opts.count).contains(rec) { bad = "recommended 는 0~\(opts.count - 1)" }
        if let bad {
            failStreak += 1
            trace.event("tool", ["step": step, "name": "choose_way", "args": a, "outcome": "실패: \(bad)"])
            return "실패: choose_way 인자 오류 — \(bad). 고쳐서 다시 부르거나 추천안으로 바로 진행할 것"
        }
        failStreak = 0
        var picked = rec, how = "off", reply: String?
        var stopped = false
        if wayAllowed, let host {
            status("🤔 방법 고르는 중…")
            let ans = await host.choose(question: question, options: opts, recommended: rec, agent: self)
            switch ans.0 {
            case .pick(let i): picked = (0..<opts.count).contains(i) ? i : rec; how = "tap"
            case .stop: stopped = true; how = "stop"
            case .reply(let s): reply = s; how = "reply"
            case .timeout: how = ans.1
            }
        }
        let result: String
        if isCancelled { result = "사용자가 작업을 멈춤" }
        else if stopped { wayStopped = true; result = "사용자가 그만둠 — finish 로 끝낼 것" }
        else if let r = reply { result = "사용자가 직접 답함: \(r) — 이 지시대로 되묻지 말고 끝까지 할 것" }
        else if how == "tap" { result = "사용자가 고름: \(opts[picked].0) — 이 방법으로 되묻지 말고 끝까지 할 것" }
        else if how == "timeout" { result = "시간 안에 안 골라 추천안으로: \(opts[picked].0) — 되묻지 말고 끝까지 할 것" }
        else { result = "추천안으로(카드를 띄우지 않음: \(how)): \(opts[picked].0) — 되묻지 말고 끝까지 할 것" }
        if !stopped { chosenWay = reply.map { "직접 답함: \($0.take(80))" } ?? opts[picked].0 }
        let sm = "\(chosenWay ?? "그만") (\(how))"
        steps.append(["tool": "choose_way", "summary": sm]); appendStep("choose_way", sm)
        var ev: JSON = ["step": step, "question": question, "labels": opts.map { $0.0 }, "recommended": rec,
                        "picked": stopped ? "그만" : (reply != nil ? -1 : opts[picked].0) as Any, "how": how, "ms": nowMs() - t0]
        if let r = reply { ev["reply"] = r.take(200) }
        trace.event("choice", ev)
        trace.event("tool", ["step": step, "name": "choose_way", "args": a, "outcome": result])
        return result
    }

    // MARK: 원격 도구(Remote 갈래의 ToolPack)

    private func packTool(_ step: Int, _ name: String, _ a: JSON, _ pack: ToolPack) async -> String {
        let t0 = nowMs()
        let task = Task { await pack.call(name, a, self) }
        let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        let cancelledOut = isCancelled || outcome.hasPrefix("사용자가 멈춤")
        var out = outcome
        // 같은 인자로 같은 원격 도구를 되풀이하면 화면 감시를 안 타 HARD_CAP 까지 갔다(안드로이드 리뷰 runtime#6) — 여기서 센다
        if !cancelledOut && !outcome.hasPrefix("실패") {
            let rk = Replanner.keyOf(name, a)
            packCalls.append(rk)
            let n = packCalls.suffix(10).filter { $0 == rk }.count
            if n >= 3 {
                lastGuard = "\(name) 을 같은 인자로 최근 \(n)번 호출"
                out += "\n⚠️ 같은 호출을 최근 \(n)번 했다 — 결과는 위와 같다. 다시 부르지 말고 그 결과로 답하거나 finish 할 것."
                trace.event("guard", ["step": step, "key": rk.take(80), "count": n, "kind": "assistant_repeat"])
            }
            if n >= 5 { oscillating = true }
        }
        // 맡긴 일(뒤로 돌린 run·claude_task) — 결과가 나중에 오니 이번 턴의 못 맞춘 조건은 실패가 아니다(규약: 결과 첫머리 「맡김」)
        if outcome.hasPrefix("맡김") || (name == "claude_task" && !outcome.hasPrefix("실패")) { handedOffThen = true }
        if !cancelledOut { failStreak = outcome.hasPrefix("실패") ? failStreak + 1 : 0 }
        let sm = pack.summarize(name, a, outcome) ?? RemoteTools.summarize(name, a, outcome: outcome) ?? "\(outcome.firstLine.take(50))"
        steps.append(["tool": name, "summary": sm]); appendStep(name, sm)
        var traceArgs = a
        for k in ["body", "prompt", "text", "code"] where traceArgs[k] is String { traceArgs[k] = (traceArgs[k] as! String).take(80) }
        trace.event("assistant", ["step": step, "tool": name, "ms": nowMs() - t0, "ok": !outcome.hasPrefix("실패") && !cancelledOut,
                                  "args": traceArgs, "outcome": outcome.take(300)])
        return out
    }
}
