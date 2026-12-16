import Foundation
import UIKit

/// 에이전트 갈래의 진입점 — 안드로이드 AgentService(startTask·cancelTask·confirm·choose·pauseTask·resumeTask·status) 자리.
/// UI·Intents·JobWatcher 가 메인 스레드에서 부른다. 루프는 Task 하나(메인 밖)에서 돌고 RunState 는 메인에서만 바꾼다.
@MainActor
final class AgentHost: AgentControl {
    static let shared = AgentHost()

    private var agent: Agent?
    private var runTask: Task<Void, Never>?
    /// 지금 떠 있는 확인·선택 카드를 푸는 함수 — 정지하면 거부·그만으로 즉시 푼다(시한까지 루프가 묶여 있지 않게)
    private var pendingConfirm: ((Bool) -> Void)?
    private var pendingChoice: ((ChoiceAnswer) -> Void)?
    private var lastAgents: [String: Agent] = [:]   // runId → 끝난 실행(👍/👎 를 그 실행 기록에 남기려고, 최근 몇 개만)

    private var rs: RunState { RunState.shared }

    // MARK: AgentControl

    @discardableResult
    func start(_ task: String, meta: TaskMeta) -> Bool {
        let t = task.trimmed
        if t.isEmpty || agent != nil || rs.busy { return false }
        rs.phase = .running
        rs.request = t
        rs.status = "🎙 「\(t.take(40))」"
        rs.steps = []
        rs.startedAt = Date()
        rs.targetApp = nil
        rs.longWriting = nil
        rs.confirm = nil
        rs.choice = nil
        runTask = Task.detached(priority: .userInitiated) { [weak self] in
            let room = AgentHost.chooseRoom(meta)
            let a = await MainActor.run { () -> Agent? in
                guard let self else { return nil }
                let a = Agent(task: t, meta: meta, roomId: room, host: self)
                self.agent = a
                self.rs.roomId = room
                self.rs.runId = a.runId
                return a
            }
            guard let a else { return }
            await MainActor.run { KeepAwake.shared.start() }
            let (status, final) = await a.run()
            await MainActor.run { self?.finished(a, status: status, final: final) }
        }
        return true
    }

    /// 이번 요청을 넣을 방 — 정한 방이 있으면 그 방, 시험 요청은 늘 새 방(사용자 대화에 시험 턴이 섞이지 않게),
    /// 아니면 「이어 가기 시간」(Prefs.continueWindowSec) 안에 갱신된 지금 방에 이어서, 지났으면 새 대화(안드로이드 RoomChoice)
    nonisolated static func chooseRoom(_ meta: TaskMeta) -> String {
        let store = Records.store!
        if let r = meta.roomId, !r.isEmpty {
            if store.currentId() != r { try? store.select(r) }
            return r
        }
        if meta.test { return store.startNew() }
        let cur = store.currentId()
        let window = Prefs.continueWindowSec
        if window > 0, let s = store.list(RecordFilter(includeTests: true)).first(where: { $0.id == cur }), s.turns > 0,
           Date().timeIntervalSince(s.updated) < Double(window) {
            return cur
        }
        if let s = store.list(RecordFilter(includeTests: true)).first(where: { $0.id == cur }), s.turns == 0 { return cur }
        return store.startNew()
    }

    private func finished(_ a: Agent, status: String, final: String) {
        KeepAwake.shared.stop()
        KeepAwake.shared.onEvent = nil
        pendingConfirm = nil; pendingChoice = nil
        rs.confirm = nil; rs.choice = nil
        rs.longWriting = nil
        rs.lastResult = RunResult(runId: a.runId, roomId: a.roomId, final: final, status: status, at: Date())
        rs.status = (status == "ok" ? "✅ " : "⚠️ ") + final
        rs.phase = .done
        lastAgents[a.runId] = a
        if lastAgents.count > 5, let oldest = lastAgents.keys.sorted().first { lastAgents.removeValue(forKey: oldest) }
        agent = nil
        runTask = nil
        Records.post(.changed(a.roomId))
        // 잠시 뒤 쉬는 상태로(다음 실행이 이미 시작했으면 건드리지 않는다)
        let run = a.runId
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self.rs.phase == .done && self.rs.lastResult?.runId == run { self.rs.phase = .idle }
        }
    }

    func cancel() {
        guard let a = agent else { return }
        // 작업의 정지 표지를 먼저 세운다 — 카드를 먼저 풀면 깨어난 루프가 「사용자가 거부함」으로 기록·거부 키 등록까지 했다(안드로이드 리뷰 runtime#5)
        a.cancel()
        pendingConfirm?(false)
        pendingChoice?(.stop)
    }

    func pause() -> Bool {
        guard let a = agent, rs.confirm == nil, rs.choice == nil else { return false }
        return a.requestPause()
    }

    func resume(note: String?) {
        agent?.resume(note: note)
    }

    func rate(runId: String, good: Bool) {
        if let a = lastAgents[runId] ?? (agent?.runId == runId ? agent : nil) {
            a.feedback(good: good)
        } else {
            // 앱을 다시 켠 뒤의 평가 — 그 실행 기록 파일에 직접 한 줄
            if !good { Knowledge.shared.markBad(runId) }
            let url = Paths.files.appendingPathComponent("runs/\(runId.prefix(8))/\(runId).jsonl")
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(Data((jsonString(["t": epochMs(), "run": runId, "type": "feedback", "data": ["good": good]]) + "\n").utf8))
                try? h.close()
            }
        }
        Records.store.rate(runId, good: good)
    }

    func checkServer() async {
        let p = await Iosctl.shared.ping()
        if !p.ok { rs.server = .down(p.error.map { $0.take(60) } ?? "연결 안 됨"); return }
        guard let t = Secrets.get(.iosctlToken), !t.isEmpty else { rs.server = .noToken; return }
        let r = await Iosctl.shared.cmd("status", [:], timeout: 8)
        if r.status == 401 { rs.server = .unauthorized; return }
        rs.server = r.ok ? .ok(version: r.json.s("version").ifBlank(p.version)) : .down(r.error?.take(60) ?? "?")
    }

    /// foldagent://pair?t=… — 키체인에 넣고 바로 확인. 토큰은 로그·화면에 끝 4자만
    func handlePair(token: String) {
        Secrets.set(.iosctlToken, token)
        faLog.info("iosctl 토큰 받음 …\(String(token.suffix(4)), privacy: .public)")
        Task { await self.checkServer() }
    }

    // MARK: 루프가 부르는 카드

    /// 확인 게이트 카드(90초 · 무응답·정지·화면 닫힘 = 거부). 앱이 앞이 아니면 조작 서버로 우리 앱을 불러 묻고, 답을 받으면 대상 앱으로 돌아간다
    func confirm(question: String, title: String, agent a: Agent) async -> Bool {
        if a.isCancelled { return false }
        var brought = false
        if UIApplication.shared.applicationState != .active {
            let r = await Iosctl.shared.cmd("open", ["bundle": OWN_BUNDLE], timeout: 15)
            brought = r.ok
            a.trace.event("confirm_bring_app", ["ok": r.ok])
        }
        let prevPhase = rs.phase
        rs.phase = .confirming
        faLog.info("confirm_ask「\(question.firstLine.take(60), privacy: .private)」(\(question.count)자)")
        let t0 = Date()
        let ok: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            var done = false
            let resolve: (Bool) -> Void = { [weak self] v in
                // 한 번만 — 정지로 거부된 뒤 늦게 누른 「실행」이 뒤집지 못하게
                if done { return }
                done = true
                self?.pendingConfirm = nil
                if self?.rs.confirm != nil { self?.rs.confirm = nil }
                cont.resume(returning: v)
            }
            pendingConfirm = resolve
            rs.confirm = ConfirmRequest(title: title, question: question, deadline: Date().addingTimeInterval(90), resolve: { v in
                Task { @MainActor in resolve(v) }
            })
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                resolve(false)
            }
        }
        let how = ok ? "ok" : (Date().timeIntervalSince(t0) >= 89 ? "timeout" : (a.isCancelled ? "cancel" : "denied"))
        a.trace.event("confirm_answer", ["how": how, "sec": Int(Date().timeIntervalSince(t0))])
        if rs.phase == .confirming { rs.phase = prevPhase == .confirming ? .running : prevPhase }
        if brought, let t = rs.targetApp, t != OWN_BUNDLE, !a.isCancelled {
            _ = await Iosctl.shared.cmd("open", ["bundle": t], timeout: 15)
        }
        return ok && !a.isCancelled
    }

    /// 방법 고르기 카드 — 시한(Prefs.chooseWaitSec) 지나면 추천안. 확인 카드가 떠 있으면 띄우지 않고 곧바로 추천안(busy)
    func choose(question: String, options: [(String, String)], recommended: Int, agent a: Agent) async -> (ChoiceAnswer, String) {
        if a.isCancelled { return (.stop, "cancel") }
        if rs.confirm != nil || rs.choice != nil { return (.timeout, "busy") }
        let prevPhase = rs.phase
        rs.phase = .choosing
        let wait = Prefs.chooseWaitSec
        let ans: ChoiceAnswer = await withCheckedContinuation { (cont: CheckedContinuation<ChoiceAnswer, Never>) in
            var done = false
            let resolve: (ChoiceAnswer) -> Void = { [weak self] v in
                if done { return }
                done = true
                self?.pendingChoice = nil
                if self?.rs.choice != nil { self?.rs.choice = nil }
                cont.resume(returning: v)
            }
            pendingChoice = resolve
            // 시한은 고칠 수 있게 — 「✎ 직접 답하기」를 열면 60초로 늘린다(안드로이드 REPLY_WAIT)
            var deadline = Date().addingTimeInterval(TimeInterval(wait))
            var req = ChoiceRequest(question: question, options: options.map { (title: $0.0, detail: $0.1) }, recommended: recommended,
                                    deadline: deadline, resolve: { v in Task { @MainActor in resolve(v) } })
            req.extendForReply = { Task { @MainActor [weak self] in
                guard !done else { return }
                deadline = Date().addingTimeInterval(60)
                self?.rs.choice?.deadline = deadline
            } }
            rs.choice = req
            Task { @MainActor in
                while !done && Date() < deadline { try? await Task.sleep(nanoseconds: 300_000_000) }
                resolve(.timeout)
            }
        }
        if rs.phase == .choosing { rs.phase = prevPhase == .choosing ? .running : prevPhase }
        if a.isCancelled { return (.stop, "cancel") }
        switch ans {
        case .timeout: return (.timeout, "timeout")
        case .stop: return (.stop, "stop")
        default: return (ans, "tap")
        }
    }
}
