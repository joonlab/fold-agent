import Foundation
import UIKit

/// 원격 확인 — 홈맥에 맡긴 일(claude_task)이 승인을 기다린다(계약 cc-capabilities/DELEGATION.md §2-2·§3·§3-1). 안드로이드 jobs/RemoteAsk.kt.
///
/// JobWatcher 가 서버 job 객체를 받을 때마다 onJob 을 부른다. `state:"waiting"` + `ask{reqId,tool,text,confirmToken,askedAt,expiresAt}` 면:
///   - 앱이 앞에 있으면 바로 확인 카드(RunState.confirm), 아니면 로컬 알림 「맡긴 일이 확인을 기다려요」.
///     **알림에는 승인·거부 버튼을 두지 않는다**(잘린 글로 승인하지 않게) — 누르면 앱이 열리고 open 이 전문 카드를 띄운다.
///   - 카드 시한 = expiresAt 까지 남은 시간(서버가 10분에 자동 거부). 실행/거부 → op `job_answer {jobId, reqId, allow, confirmToken}`.
///   - 같은 reqId 로 알림·카드를 두 번 띄우지 않는다. 상태가 waiting 에서 벗어나면 알림을 지우고 떠 있는 카드를 치운다.
/// 기억은 메모리에만 — 다시 뜨면 JobWatcher 가 waiting 작업을 job_status 로 한 번 물어 다시 받는다.
///
/// ⚠️ 계약의 ConfirmRequest.resolve 는 참/거짓뿐이라 「거부」와 「답 없이 닫힘·시한 만료」를 가를 수 없다.
///    시한이 아직 남았는데 false 가 오면 거부로 보낸다(안전한 쪽 — 실행되지 않는다). 시한이 지났으면 보내지 않는다(서버가 이미 자동 거부).
final class RemoteAsk {
    static let shared = RemoteAsk()
    /// 남은 시간이 이보다 짧으면 띄우지 않는다(누르는 사이 서버가 먼저 거부한다)
    private static let MIN_LEFT: TimeInterval = 5
    private static let ANSWER_TIMEOUT: TimeInterval = 20
    private static let ANSWER_TRIES = 3

    struct Ask: Hashable {
        var jobId: String, reqId: String, tool: String, text: String, confirmToken: String, askedAt: Int64, expiresAt: Int64
        var key: String { "\(jobId):\(reqId)" }
        var left: TimeInterval { Double(expiresAt - JX.nowMs()) / 1000 }
    }

    private let lock = NSLock()
    /// jobId → 지금 기다리는 확인(서버 기준)
    private var current: [String: Ask] = [:]
    /// 알림을 올렸거나 카드를 띄운 key
    private var notified = Set<String>()
    /// 카드가 떠 있는 key → 카드 id
    private var showing: [String: UUID] = [:]
    /// 끝난 key(답 보냄·시한 만료) — 다시 띄우지 않는다
    private var done: [String] = []

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    /// 이 작업의 확인 요청을 아직 모른다(다시 뜬 뒤 state 만 waiting 으로 남은 경우)
    func unknown(_ jobId: String) -> Bool { locked { current[jobId] == nil } }

    private func parse(_ jobId: String, _ o: JSON?) -> Ask? {
        guard let o, let reqId = JX.opt(o, "reqId"), let tok = JX.opt(o, "confirmToken") else { return nil }
        let text = JX.s(o, "text")
        if text.xTrim.isEmpty { return nil }   // 무엇을 승인하는지 모르는 채로 묻지 않는다
        let asked = JX.has(o, "askedAt") ? JX.i64(o, "askedAt") : JX.nowMs()
        let exp = JX.has(o, "expiresAt") ? JX.i64(o, "expiresAt") : asked + 10 * 60_000
        return Ask(jobId: jobId, reqId: reqId, tool: JX.opt(o, "tool") ?? "?", text: text, confirmToken: tok, askedAt: asked, expiresAt: exp)
    }

    /// 서버 job 객체 하나 반영(우리가 맡긴 작업만)
    func onJob(_ j: JobInfo, _ o: JSON) async {
        let ask = JX.s(o, "state") == "waiting" ? parse(j.jobId, JX.obj(o, "ask")) : nil
        let (gone, fresh): (Ask?, Bool) = locked {
            let prev = current[j.jobId]
            guard let ask else { current.removeValue(forKey: j.jobId); return (prev, false) }
            current[j.jobId] = ask
            return (prev?.reqId != ask.reqId ? prev : nil, !notified.contains(ask.key) && !done.contains(ask.key))
        }
        if let gone { await clear(gone) }
        if ask == nil && JX.s(o, "state") == "waiting" { NSLog("FoldAgent remote_ask: waiting 인데 ask 가 비었거나 형식이 틀림 %@", j.jobId) }
        if let ask, fresh { await announce(j, ask) }
        // 카드가 떠 있었는데 다른 확인(에이전트 확인 등)에 밀렸으면 알림으로 다시 올린다
        if let ask, !fresh { await recheckShowing(ask, j) }
    }

    /// 끝난 작업(결과 붙임) — 남은 알림·카드를 치운다
    func forget(_ jobId: String) async {
        guard let prev = locked({ current.removeValue(forKey: jobId) }) else { return }
        await clear(prev)
    }

    private func clear(_ a: Ask) async {
        JobNotify.cancelAsk(a.jobId)
        let cardId = locked { () -> UUID? in notified.remove(a.key); return showing.removeValue(forKey: a.key) }
        if let cardId {
            await MainActor.run {
                if let c = RunState.shared.confirm, c.id == cardId { RunState.shared.confirm = nil; c.resolve(false) }
            }
        }
        NSLog("FoldAgent remote_ask: 풀림 %@", a.key)
    }

    /// 새 확인 요청 — 앱이 앞이면 바로 카드, 아니면 알림
    private func announce(_ j: JobInfo, _ a: Ask) async {
        _ = locked { notified.insert(a.key) }
        NSLog("FoldAgent remote_ask: 새 확인 %@ tool=%@ 남은 %d초", a.key, a.tool, Int(a.left))
        if a.left < Self.MIN_LEFT { return }
        let front = await MainActor.run { AppFront.isActive }
        if front { await show(a, title: j.title) } else { JobNotify.postAsk(jobId: a.jobId, room: j.sessionId, tool: a.tool, text: a.text) }
    }

    /// 앱이 앞으로 왔다 — 기다리는 확인이 있으면 띄운다. 헤즈업 알림이 사라진 뒤 앱을 직접 열면 확인이 어디에도 안 보였다(2026-09-27 실기 cc-phone-1)
    @MainActor func resumePending() {
        let pending = locked { current.values.filter { !done.contains($0.key) && showing[$0.key] == nil } }
        for a in pending {
            NSLog("FoldAgent remote_ask: 앱 열림 — 기다리는 확인 띄움 %@", a.key)
            let title = JobStore.shared.get(a.jobId)?.title ?? ""
            Task { await self.show(a, title: title) }
        }
    }

    /// 알림을 눌렀다 — 그 작업의 지금 확인을 띄운다. 이미 풀렸으면 아무것도 안 한다
    @MainActor func open(_ jobId: String) {
        guard let a = locked({ current[jobId] }) else { NSLog("FoldAgent remote_ask: 누른 알림의 확인이 이미 풀림 %@", jobId); return }
        let title = JobStore.shared.get(jobId)?.title ?? ""
        Task { await self.show(a, title: title) }
    }

    static func confirmText(_ a: Ask, _ title: String) -> String {
        var b = "🤖 맡긴 일이 확인을 기다려요 · \(a.tool)\n"
        if !title.xTrim.isEmpty { b += "작업: \(title.xTake(60))\n" }
        return b + a.text   // 서버 문구(실행할 원문)를 그대로 — 보여 준 것 = 실행하는 것
    }

    private func show(_ a: Ask, title: String) async {
        if a.left < Self.MIN_LEFT { NSLog("FoldAgent remote_ask: 시한이 거의 지남 — 안 띄움 %@", a.key); return }
        let ok = locked { () -> Bool in
            if done.contains(a.key) || showing[a.key] != nil || current[a.jobId]?.reqId != a.reqId { return false }
            return true
        }
        guard ok else { return }
        JobNotify.cancelAsk(a.jobId)   // 카드를 띄우면 알림은 치운다(답이 안 나면 다시 올린다)
        let placed: UUID? = await MainActor.run {
            // 다른 확인 카드가 떠 있으면 밀어내지 않는다 — 알림으로 남겨 둔다
            guard RunState.shared.confirm == nil else { return nil }
            var once = false
            let req = ConfirmRequest(title: "🤖 맡긴 일" + (title.xTrim.isEmpty ? "" : ": \(title.xTake(40))"),
                                     question: Self.confirmText(a, title),
                                     deadline: Date().addingTimeInterval(a.left),
                                     resolve: { allow in
                                         guard !once else { return }
                                         once = true
                                         Task.detached { await RemoteAsk.shared.answered(a, allow: allow) }
                                     })
            RunState.shared.confirm = req
            return req.id
        }
        if let placed { _ = locked { showing[a.key] = placed } }
        else { await repost(a) }
    }

    /// 카드의 답 — 시한이 남았는데 false 면 거부로 보낸다(위 ⚠️). 시한이 지났으면 보내지 않는다
    private func answered(_ a: Ask, allow: Bool) async {
        let cardId = locked { showing.removeValue(forKey: a.key) }
        await MainActor.run { if let c = RunState.shared.confirm, c.id == cardId { RunState.shared.confirm = nil } }
        if !allow && a.left <= 1 {
            locked { done.append(a.key); trimDone() }
            NSLog("FoldAgent remote_ask: 답 안 함(시한 지남) %@", a.key)
            return
        }
        await answer(a, allow: allow)
    }

    /// 카드가 다른 확인에 밀렸는지 — 밀렸으면 알림으로 다시
    private func recheckShowing(_ a: Ask, _ j: JobInfo) async {
        guard let id = locked({ showing[a.key] }) else { return }
        let still = await MainActor.run { RunState.shared.confirm?.id == id }
        if !still { _ = locked { showing.removeValue(forKey: a.key) }; await repost(a) }
    }

    private func repost(_ a: Ask) async {
        let still = locked { current[a.jobId]?.reqId == a.reqId && !done.contains(a.key) }
        guard still, let j = JobStore.shared.get(a.jobId) else { return }
        JobNotify.postAsk(jobId: a.jobId, room: j.sessionId, tool: a.tool, text: a.text)
    }

    /// 답 보내기 — reqId 멱등(서버가 두 번째 답은 무시)이라 끊기면 다시 보낸다
    private func answer(_ a: Ask, allow: Bool) async {
        let token = RemoteTools.assistantToken()
        let args: JSON = ["jobId": a.jobId, "reqId": a.reqId, "allow": allow, "confirmToken": a.confirmToken]
        var last = "토큰 없음"
        if !token.isEmpty {
            for k in 1...Self.ANSWER_TRIES {
                let r = await AssistantClient(token: token).exec("job_answer", args, confirmId: nil, timeout: Self.ANSWER_TIMEOUT, cancelled: { false })
                if r.ok {
                    locked { done.append(a.key); trimDone() }
                    NSLog("FoldAgent remote_ask: 답 보냄 %@ allow=%@ → %@%@", a.key, allow ? "1" : "0", JX.s(r.data, "decision"), JX.b(r.data, "replay") ? "(이미 답함)" : "")
                    JobWatcher.shared.kick()
                    return
                }
                last = r.code ?? "예외"
                if ["bad_args", "not_found"].contains(last) { break }   // 토큰 불일치·없는 작업은 다시 보내도 같다
                if k < Self.ANSWER_TRIES { try? await Task.sleep(nanoseconds: UInt64(2_000_000_000 * k)) }
            }
        }
        NSLog("FoldAgent remote_ask: 답 보내기 실패 %@ (%@)", a.key, last)
        if ["bad_args", "not_found"].contains(last) { locked { done.append(a.key); trimDone() }; return }
        await repost(a)   // 못 보냈다 — 아직 기다리는 중이면 알림을 다시 올려 한 번 더 답할 수 있게
    }

    private func trimDone() { if done.count > 200 { done.removeFirst(done.count - 200) } }
}

/// 앱이 지금 앞에 있나
enum AppFront {
    @MainActor static var isActive: Bool { UIApplication.shared.applicationState == .active }
}
