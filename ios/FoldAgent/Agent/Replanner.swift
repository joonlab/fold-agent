import Foundation

/// 막히면 재계획 — 매 턴 도구 하나씩 누르다 헛돌 때, 행동 대신 한 번 물러나 「본 것 요약 → 가설 → 다음 전략」을 받는다(안드로이드 Replanner.kt 그대로).
/// 메인 대화와 따로, 도구 없이 JSON 만 받는다. 결과는 user 메시지로 넣어 메인 모델이 따른다 — finish 는 메인 모델이 해 조건 체크·확인 게이트를 그대로 거친다.
/// 트리거(cases.md 조합 C′ — 헤맴 19/25 탐지, 깨끗한 ok 188건 오탐 0): 반복 감시 경고 · 무진척 ≥4 · 화면 변화 없음 ≥3 연속 ·
/// 도구 실패 ≥2 연속 · 같은 화면이 최근 10단계 중 4회 · 15단계째까지 재계획이 없었으면 점검 1회. 쿨다운 4단계, 한 실행 최대 2회.
final class Replanner {
    static let MAX = 2
    static let COOLDOWN = 4
    static let NO_PROGRESS = 4
    static let UNCHANGED = 3
    static let FAILS = 2
    static let SAME_SCREEN = 4
    static let SAME_SCREEN_WINDOW = 10
    static let CHECKPOINT_STEP = 15
    static let TIMEOUT: TimeInterval = 30
    static let SCREEN_MARK = "[현재 화면]"

    /// 무진척에서 빼는 도구 — 화면을 조작하지 않는다. 원격 도구(비서·웹·스킬)도 화면을 안 읽는다
    static var NEUTRAL: Set<String> {
        Set(["note", "look", "capture", "list_apps", "clipboard", "wait", "geocode", "volume", "brightness", "finish", "choose_way", "save_to_downloads"])
            .union(ToolPacks.all.reduce(Set<String>()) { $0.union($1.names) })
    }
    static let PROGRESS_TOOLS: Set<String> = ["note", "capture"]

    static let DEFAULT_ADVICE = "같은 방법을 멈추고 다른 경로·전용 도구를 쓰거나, 없으면 finish(success=false)로 무엇을 확인했고 왜 못 하는지 정직하게 말할 것."

    static let SYSTEM = """
    너는 iPad 조작 에이전트의 「재계획자」다. 실행자는 매 턴 도구 하나씩 누르다가 막혔다. 너는 도구를 누르지 않는다 — 한 발 물러나 지금까지의 기록을 읽고, 무엇을 알게 됐는지 정리하고, 가설을 세워, 실행자가 따를 다음 전략 하나를 정한다.
    개발자가 로그를 보고 추론하듯 한다:
    1. 관찰: 어느 화면에서 무엇을 확인했고, 무엇이 「없었는지」를 사실로 적는다. 이미 본 화면·이미 해 본 동작을 빠짐없이 센다.
    2. 막힌 이유: 같은 동작·같은 화면을 반복하는 이유를 한 줄로.
    3. 가설 2~3개: 서로 다른 설명(예: 항목이 아직 안 본 곳에 있다 / 이 기기엔 그 항목이 없다 / 동작은 됐는데 화면 목록이 늦게 갱신된다 / 누른 요소가 틀렸다). 각 가설마다 그것을 「한두 동작으로」 확인하거나 반증할 방법(도구 이름과 인자)을 적는다. 이미 해 본 확인은 다시 제안하지 않는다.
    4. 다음 전략 하나: 같은 경로를 되풀이하지 말고 다른 경로·다른 도구(전용 도구·설정 검색·딥링크·look 으로 눈으로 확인 등)를 쓴다. 전용 도구가 있으면 화면 조작보다 우선한다. 첫 행동은 도구 목록에 있는 것만.
    5. 포기 판단: 남은 방법이 없거나, 확인 결과 기기에 그 기능이 없거나, 되돌릴 수 없는 동작·비밀번호가 필요하면 give_up=true 로 하고 사용자에게 할 말(무엇을 확인했고 왜 못 하는지, 대안)을 적는다. 거짓 성공은 금지다.
    규칙: 되돌릴 수 없는 동작(발송·결제·삭제)을 새로 제안하지 않는다(요청에 이미 있던 것은 예외이되 실행자가 확인 게이트를 거친다). 요청 범위를 넓히지 않는다.
    입력의 「이미 실패한 동작」은 첫 행동으로도, 가설 확인 방법으로도 다시 제안하지 않는다.
    입력에 「이전 재계획」이 있으면 그와 같은 전략을 다시 내지 않는다 — 그 뒤 결과를 보고 다른 길을 고르거나, 남은 길이 없으면 give_up.
    반드시 JSON 객체 하나로만 답한다(설명 문장·코드펜스 금지):
    {"observed":"2~4문장","stuck_reason":"한 줄","hypotheses":[{"claim":"…","check":"확인 방법(도구+인자)","likelihood":"high|mid|low"}],"strategy":{"summary":"한 줄","first_action":{"tool":"도구 이름","args":{}},"avoid":["다시 하지 말 것"]},"give_up":false,"user_message":""}
    """

    /// 도구 목록을 그대로 — 이름·설명·인자 설명 전부(자르면 인자를 지어냈다)
    static func describeTools(_ tools: [JSON]) -> String {
        tools.compactMap { $0["function"] as? JSON }.map { f in
            let params = f["parameters"] as? JSON
            let req = Set((params?["required"] as? [String]) ?? [])
            let props = params?["properties"] as? JSON ?? [:]
            let args = props.keys.sorted().map { k in describeParam(k, props[k] as? JSON ?? [:], req.contains(k)) }
            return "- \(f.s("name")): \(f.s("description"))" + (args.isEmpty ? "" : " [인자 \(args.joined(separator: "; "))]")
        }.joined(separator: "\n")
    }

    private static func describeParam(_ name: String, _ p: JSON, _ required: Bool) -> String {
        var sb = "\(name)(\(p.s("type"))"
        if required { sb += ", 필수" }
        sb += ")"
        if let e = p["enum"] as? [Any] { sb += " = " + e.map { "\($0)" }.joined(separator: "|") }
        let d = p.s("description"); if !d.isEmpty { sb += ": \(d)" }
        if let ip = (p["items"] as? JSON)?["properties"] as? JSON {
            sb += " {항목: " + ip.keys.sorted().map { "\($0): \((ip[$0] as? JSON)?.s("description") ?? "")" }.joined(separator: ", ") + "}"
        }
        return sb
    }

    /// 동작 비교용 키 — 인자 순서·표기 차이를 없애고 irreversible 은 뺀다(표시용이면 keep=true 로 남긴다)
    static func keyOf(_ tool: String, _ args: JSON?, keepIrreversible: Bool = false) -> String {
        let a = args ?? [:]
        let parts = a.keys.filter { keepIrreversible || $0 != "irreversible" }.sorted().map { k -> String in
            let v = a[k]
            if let s = v as? String { return "\(k)=\(s)" }
            if let n = v as? NSNumber { return "\(k)=\(n)" }
            return "\(k)=\(jsonString(["v": v ?? NSNull()]).dropFirst(5).dropLast())"
        }
        return "\(tool)(\(parts.joined(separator: ",")))"
    }

    private static func usable(_ j: JSON?) -> Bool { j != nil && (j!["strategy"] != nil || j!["give_up"] != nil) }
    private static func clean(_ s: String) -> String { s.replacingOccurrences(of: SCREEN_MARK, with: "현재 화면").replacingOccurrences(of: "[앱 요령", with: "(앱 요령").trimmed }

    private struct Act { let step: Int; let tool: String; let key: String; let fromSig: String?; let argsText: String; let first: String
        let changed: Bool?; let unchangedWarn: Bool; let screen: String; let failed: Bool; let revisit: Bool }
    private struct Failed { let key: String; let fromSig: String?; let why: String }
    private struct Past { let step: Int; let reason: String; let summary: String; let firstAction: String }

    private let trace: TraceLog
    private let seen: SeenScreens
    private let tools: () -> [JSON]
    private let status: (String) -> Void
    private var acts: [Act] = []
    private var past: [Past] = []
    private(set) var used = 0
    private var lastStep = -100
    private var noProgress = 0
    private var unchangedStreak = 0
    private var windowFrom = 1
    private var checked = false
    private var lastSig: String?
    private var lastTextKey: String?
    /// 재계획이 give_up 으로 낸 사용자 안내 — 결국 멈추게 되면 이 말로 끝낸다
    private(set) var giveUpMessage = ""
    var canReplan: Bool { used < Self.MAX }

    init(trace: TraceLog, seen: SeenScreens, tools: @escaping () -> [JSON], status: @escaping (String) -> Void) {
        self.trace = trace; self.seen = seen; self.tools = tools; self.status = status
    }

    /// 도구 하나를 실행한 뒤 부른다. changed: 화면을 다시 읽은 도구만 true/false(읽지 않았으면 nil)
    func observe(_ step: Int, _ tool: String, _ args: JSON, _ outcome: String, _ changed: Bool?, _ visit: SeenScreens.Visit?, _ unchangedWarn: Bool, _ failed: Bool) {
        let fromSig = lastSig
        if let v = visit { lastSig = v.sig; lastTextKey = v.textKey }
        let screen: String
        if changed == nil { screen = "(화면 안 읽음)" }
        else if visit == nil { screen = "(같은 화면)" }
        else if visit!.revisit { screen = "⟲ \(SeenScreens.stepsText(visit!.prevSteps))단계와 같은 화면(다시 봄)" }
        else { screen = seen.describe(visit!.sig) }
        var a = args; if !a.b("irreversible") { a.removeValue(forKey: "irreversible") }
        acts.append(Act(step: step, tool: tool, key: Self.keyOf(tool, args), fromSig: fromSig, argsText: jsonString(a).take(140),
                        first: Self.clean(outcome.firstLine).take(120), changed: changed, unchangedWarn: unchangedWarn, screen: screen, failed: failed,
                        revisit: visit?.revisit == true))
        if !Self.NEUTRAL.contains(tool) { noProgress = visit?.fresh == true ? 0 : noProgress + 1 }
        if Self.PROGRESS_TOOLS.contains(tool) && !failed { noProgress = 0; windowFrom = step + 1 }
        if changed != nil { unchangedStreak = unchangedWarn ? unchangedStreak + 1 : (changed! ? 0 : unchangedStreak) }
    }

    /// 이번 단계 뒤에 재계획할 이유(쿨다운 적용). 다 쓴 뒤에도 이유를 돌려준다 — 부르는 쪽이 canReplan 을 보고 stuck 으로 멈춘다
    func trigger(_ step: Int, _ guardText: String?, _ failStreak: Int) -> String? {
        if step - lastStep < Self.COOLDOWN { return nil }
        let same = lastTextKey.map { seen.textVisitsSince($0, max(windowFrom, step - Self.SAME_SCREEN_WINDOW + 1)) } ?? 0
        if let g = guardText { return "반복 감시: \(g)" }
        if noProgress >= Self.NO_PROGRESS { return "무진척: 화면을 조작한 도구가 \(noProgress)번 연속 새 화면을 못 만듦" }
        if unchangedStreak >= Self.UNCHANGED { return "화면 변화 없음 \(unchangedStreak)번 연속" }
        if failStreak >= Self.FAILS { return "도구 실패 \(failStreak)번 연속" }
        if same >= Self.SAME_SCREEN { return "같은 화면을 최근 \(Self.SAME_SCREEN_WINDOW)단계 중 \(same)번 봄(목록↔같은 상세 왕복 등)" }
        if step >= Self.CHECKPOINT_STEP && used == 0 && !checked { checked = true; return "점검: \(step)단계째 — 진척을 한 번 점검" }
        return nil
    }

    private func failedActions() -> [Failed] {
        var groups: [String: [Act]] = [:]; var order: [String] = []
        for a in acts {
            let k = a.key + "\u{1}" + (a.fromSig ?? "")
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(a)
        }
        return order.compactMap { k in
            let list = groups[k]!
            let nc = list.filter { $0.unchangedWarn }.count, rv = list.filter { $0.revisit }.count, fl = list.filter { $0.failed }.count
            var why: [String] = []
            if nc >= 2 { why.append("변화 없음 \(nc)회") }
            if rv >= 2 { why.append("이미 본 화면으로 \(rv)회") }
            if fl >= 2 { why.append("실패 \(fl)회") }
            return why.isEmpty ? nil : Failed(key: list[0].key, fromSig: list[0].fromSig, why: why.joined(separator: " · "))
        }
    }

    private func failedText(_ f: Failed) -> String { "\(f.key) — " + (f.fromSig.map { "[\(seen.describe($0))] 에서 " } ?? "") + f.why }

    private func buildInput(_ reason: String, _ task: String, _ history: [JSON], _ memo: [String], _ bundle: String, _ screen: String) -> String {
        let prev = history.suffix(3).map { "- 「\($0.s("request").take(120))」 → \($0.s("status")): \($0.s("final").take(200))" }.joined(separator: "\n")
        let log = acts.map { a in
            "\(a.step). \(a.tool)(\(a.argsText)) → \(a.first)" + (a.changed == true ? " [변화]" : a.changed == false ? " [변화 없음]" : "") + " · 결과: \(a.screen)"
        }.joined(separator: "\n")
        let failed = failedActions()
        let pastText = past.map { p -> String in
            let after = acts.filter { $0.step > p.step }
            let fresh = after.filter { $0.changed == true && !$0.revisit && !$0.screen.hasPrefix("(") }.count
            return "- \(p.step)단계 (\(p.reason)): \(p.summary) / 첫 행동 \(p.firstAction) → 그 뒤 \(after.count)단계, 새 화면 \(fresh)개"
                + (after.last.map { ", 마지막: \($0.tool) → \($0.first.take(60))" } ?? "")
        }.joined(separator: "\n")
        let tips = Knowledge.shared.appNotes(bundle)
        var s = "요청: \(task)\n"
        if !prev.isEmpty { s += "이전 대화(같은 세션, 최근 것):\n\(prev)\n" }
        s += "\n재계획을 부른 이유: \(reason)\n"
        s += "\n실행자가 쓸 수 있는 도구:\n\(Self.describeTools(tools()))\n"
        s += "\n지금까지 한 일(단계. 도구(인자) → 결과 첫 줄 [화면 변화] · 결과 화면 한 줄 요약, ⟲ = 이미 본 화면):\n0. (시작)\n\(log)\n"
        s += "\n이미 실패한 동작(다시 제안 금지):\n" + (failed.isEmpty ? "(없음)" : failed.map { "- \(failedText($0))" }.joined(separator: "\n")) + "\n"
        if !pastText.isEmpty { s += "\n이전 재계획(같은 전략 금지):\n\(pastText)\n" }
        if seen.nonEmpty { s += "\n\(seen.block())\n" }
        s += "\n[메모]\n" + (memo.isEmpty ? "(없음)" : memo.joined(separator: "\n")) + "\n"
        if let t = tips, !t.isEmpty { s += "\n[앱 요령: \(bundle)]\n\(t)\n" }
        s += "\n\(Self.SCREEN_MARK)\n\(screen.trimmed)"
        return s
    }

    /// 재계획 한 번 — 메인 모델에게 넣을 user 메시지(SCREEN_MARK 없음 → 이전 화면 자르기에서 살아남아 기억이 된다).
    /// 모델 = Prefs.replanModel, 30초 안에 안 오거나 JSON 이 아니면 Prefs.replanFallback 으로 한 번 더, 그것도 안 되면 코드가 만든 기본 안내
    func replan(_ step: Int, _ reason: String, task: String, history: [JSON], memo: [String], bundle: String, screen: String,
                isCancelled: () -> Bool) async -> String {
        used += 1; lastStep = step
        status("🧭 다시 생각하는 중…")
        let input = buildInput(reason, task, history, memo, bundle, screen)
        let msgs: [JSON] = [["role": "system", "content": Self.SYSTEM], ["role": "user", "content": input]]
        let t0 = nowMs()
        var reply: LlmClient.JsonReply?
        var model = ""
        var fallback: String?
        var errors: [String] = []
        var models: [String] = []
        for m in [Prefs.replanModel, Prefs.replanFallback] where !models.contains(m) { models.append(m) }
        for (k, m) in models.enumerated() {
            if k > 0 && isCancelled() { errors.append("사용자 멈춤 — 대체 모델 생략"); break }
            if k > 0 { fallback = "model" }
            do {
                let r = try await LlmClient.shared.chatJson(messages: msgs, model: m, timeout: Self.TIMEOUT)
                if Self.usable(r.parsed) { reply = r; model = m; break }
                errors.append("\(m): 재계획 JSON 아님 \(r.raw.take(120))")
            } catch {
                errors.append("\(m): \(error.localizedDescription.take(120))")
            }
        }
        let ms = nowMs() - t0
        let j = reply?.parsed
        if j == nil { fallback = "default" }

        // 첫 행동 검증: 도구 목록에 없거나 이미 실패한 동작이면 버린다
        let strategy = j?["strategy"] as? JSON
        let fa = strategy?["first_action"] as? JSON
        let faTool = fa?.s("tool") ?? ""
        let faArgs = fa?["args"] as? JSON ?? [:]
        let toolNames = Set(tools().compactMap { ($0["function"] as? JSON)?.s("name") })
        let failedHere = Set(failedActions().filter { $0.fromSig == lastSig }.map { $0.key })
        var rejected: String?
        if fa != nil && !faTool.isEmpty {
            if !toolNames.contains(faTool) { rejected = "없는 도구 \(faTool)" }
            else if failedHere.contains(Self.keyOf(faTool, faArgs)) { rejected = "이미 실패한 동작 \(Self.keyOf(faTool, faArgs))" }
        }
        if let rj = rejected { trace.event("first_action_rejected", ["step": step, "why": rj, "first_action": fa ?? [:]]) }
        // 실행자에게 보이는 문구는 irreversible 을 남긴다 — 빼면 확정 버튼이 확인 없이 눌릴 수 있다
        let faText = (fa != nil && !faTool.isEmpty && rejected == nil) ? Self.keyOf(faTool, faArgs, keepIrreversible: true) : ""

        trace.event("replan", ["step": step, "k": used, "reason": reason, "model": model.isEmpty ? NSNull() : model, "ms": ms,
                               "usage": reply?.usage ?? NSNull(), "parsed": j != nil, "rejected": jv(rejected), "fallback": jv(fallback),
                               "errors": errors, "input_chars": input.count, "answer": jv(j)])
        faLog.info("replan \(self.used)/\(Self.MAX) step \(step) model=\(model, privacy: .public) \(ms)ms parsed=\(j != nil)")

        let head = "[재계획 \(used)/\(Self.MAX) — 이유: \(reason)]"
        guard let j else {
            let f = failedActions()
            past.append(Past(step: step, reason: reason, summary: "(재계획 모델 응답 없음 — 기본 안내)", firstAction: "-"))
            return "\(head)\n\(Self.DEFAULT_ADVICE)" + (f.isEmpty ? "" : "\n하지 말 것: " + f.map { failedText($0) }.joined(separator: " · "))
        }
        let observed = Self.clean(j.s("observed"))
        let summary = Self.clean(strategy?.s("summary") ?? "")
        past.append(Past(step: step, reason: reason, summary: summary.isEmpty ? "(전략 없음)" : summary.take(160), firstAction: faText.isEmpty ? "-" : faText))
        if j.b("give_up") {
            let um = Self.clean(j.s("user_message"))
            giveUpMessage = um
            return "\(head) 남은 방법이 없다 — finish(success=false)로 이 취지로 말할 것: \(um.isEmpty ? "무엇을 확인했고 왜 못 하는지, 대안" : um)"
                + (observed.isEmpty ? "" : "\n지금까지: \(observed)")
        }
        var s = head
        if !observed.isEmpty { s += "\n지금까지: \(observed)" }
        let sr = j.s("stuck_reason"); if !sr.trimmed.isEmpty { s += "\n막힌 이유: \(Self.clean(sr))" }
        if let hy = j["hypotheses"] as? [JSON], !hy.isEmpty {
            s += "\n가설:"
            let marks = ["①", "②", "③"]
            for (i, h) in hy.prefix(3).enumerated() {
                s += " \(marks[i]) \(Self.clean(h.s("claim")))"
                let c = h.s("check"); if !c.trimmed.isEmpty { s += " → 확인: \(Self.clean(c))" }
            }
        }
        s += "\n다음 전략: \(summary.isEmpty ? Self.DEFAULT_ADVICE : summary)"
        if !faText.isEmpty { s += "\n첫 행동 제안(참고 — 인자는 지금 화면과 도구 설명대로): \(faText)" }
        let avoid = ((strategy?["avoid"] as? [Any]) ?? []).compactMap { $0 as? String }.map(Self.clean).filter { !$0.isEmpty }
        if !avoid.isEmpty { s += "\n하지 말 것: " + avoid.prefix(4).joined(separator: " · ") }
        return s
    }

    /// 재계획 직후 — 감시가 곧바로 다시 걸리지 않게 이 쪽 카운터를 비운다
    func resetAfter(_ step: Int) { noProgress = 0; unchangedStreak = 0; windowFrom = step + 1 }
}
