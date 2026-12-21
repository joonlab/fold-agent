import Foundation
import UIKit
import BackgroundTasks

/// 맡긴 작업 감시(계약 cc-capabilities §2 `GET /api/phone/jobs?since=<cursor>&wait=<초≤25>`) — 안드로이드 jobs/JobWatcher.kt 의 iPad 판.
///
/// 안드로이드는 상주 서비스가 늘 long-poll 했지만 iPad 앱은 뒤로 가면 곧 멈춘다. 그래서:
///   ① 앱이 앞에 있거나 실행 중(무음 오디오로 깨어 있음)이면 long-poll 한다 — 결과를 안 붙인 작업이 있을 때만.
///   ② 뒤로 가면 BGAppRefreshTask(`kr.joonlab.foldagent.jobs`)를 예약해 짧게 확인한다(시스템이 정한 때 · 30초 안).
///   ③ 앱이 다시 앞으로 오면(appBecameActive) 곧바로 확인하고 기다리는 원격 확인을 띄운다.
/// 끝난 작업: 첨부 받기 → 맡긴 방에 턴(source=job, run = "job-<jobId>", 이미 있으면 다시 안 붙임) → 로컬 알림(누르면 그 방) → delivered.
/// 붙이기 실패(결과 조회·첨부 받기·저장)는 30초·1분·2분…(최대 10분) 뒤 다시, 4번 넘으면 받은 것만으로 붙이고 못 받은 것을 밝힌다.
/// 맡긴 방이 휴지통에 있으면 「<방 id>-job」 방에 붙인다. state:"waiting" 은 끝나지 않은 상태로 두고 RemoteAsk 가 알림·확인 카드를 맡는다.
/// 등록 전에 먼저 도착한 상태(빠른 작업)는 early 에 잠깐 두었다 등록되면 반영한다 — cursor 가 이미 지나가 영영 못 받는 일을 막는다.
/// 토큰은 로그·기록에 남기지 않는다.
final class JobWatcher {
    static let shared = JobWatcher()
    static let BG_ID = "kr.joonlab.foldagent.jobs"
    /// 자동 이어가기 사슬 상한(계약 INPUTS §5)
    static let MAX_AUTO_CHAIN = 3
    private static let WAIT_SEC = 25
    private static let AUTH_BACKOFF: TimeInterval = 300
    private static let MAX_BACKOFF: TimeInterval = 60
    private static let STALE_MS: Int64 = 5 * 60_000
    private static let MAX_FILE: Int64 = 20 * 1024 * 1024
    private static let MAX_TRIES = 4
    private static let RETRY_BASE: TimeInterval = 30
    private static let RETRY_MAX: TimeInterval = 600

    private let lock = NSRecursiveLock()
    private var loop: Task<Void, Never>?
    private var kickGen = 0
    private var foreground = true
    private var started = false
    private var observers: [NSObjectProtocol] = []
    /// 붙이기 재시도 상태(jobId → …) — 메모리에만(재시작하면 처음부터)
    private final class Retry { var n = 0; var nextAt = Date.distantPast; var src: JSON?; var got: [(String, Attachment)] = []; var waitingRun = false }
    private var retries: [String: Retry] = [:]
    private var early: [(String, JSON)] = []
    private var askProbed = Set<String>()
    private let deliverGate = AsyncGate()

    /// 앱 시작 때 한 번(FoldAgentApp.init). BG 작업 등록은 앱이 시작을 마치기 전에 해야 한다
    func start() {
        lock.lock(); defer { lock.unlock() }
        if started { return }
        started = true
        JobStore.shared.load()
        JobNotify.install()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.BG_ID, using: nil) { [weak self] task in
            guard let self, let t = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            self.handleBackground(t)
        }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setForeground(false); self?.scheduleBackground()
        })
        observers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.setForeground(true)
        })
        // 실행이 끝나면 미뤄 둔 결과 붙이기를 깨운다(맡긴 방의 실행이 도는 동안은 미룬다)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.runSub = RunState.shared.$phase.sink { p in if p == .idle || p == .done { JobWatcher.shared.kick() } }
            }
        }
        kick()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-qaRemoteSelfTest") {
            Task.detached { await RemoteSelfTest.run() }
        }
        #endif
    }
    private var runSub: Any?

    /// 앱이 앞으로 왔다(FoldAgentApp scenePhase .active)
    func appBecameActive() {
        setForeground(true)
        kick()
        DispatchQueue.main.async { MainActor.assumeIsolated { RemoteAsk.shared.resumePending() } }
    }

    private func setForeground(_ on: Bool) { lock.lock(); foreground = on; lock.unlock(); if on { kick() } }
    private var isForeground: Bool { lock.lock(); defer { lock.unlock() }; return foreground }

    /// 새 작업이 등록됐다·상태가 바뀌었다 — 자던 감시를 깨운다(없으면 시작)
    func kick() {
        lock.lock(); defer { lock.unlock() }
        kickGen += 1
        if loop == nil { loop = Task.detached(priority: .utility) { [weak self] in await self?.run() } }
    }

    private var gen: Int { lock.lock(); defer { lock.unlock() }; return kickGen }

    /// seconds 동안 쉬되 kick 이 오면 바로 깬다
    private func nap(_ seconds: TimeInterval) async {
        let g = gen
        let until = Date().addingTimeInterval(seconds)
        while Date() < until && gen == g && !Task.isCancelled { try? await Task.sleep(nanoseconds: 400_000_000) }
    }

    private func canPoll() async -> Bool {
        if isForeground { return true }
        return await MainActor.run { RunState.shared.busy }
    }

    // MARK: 감시 고리

    private func run() async {
        var backoff: TimeInterval = 0
        while !Task.isCancelled {
            await tick(longPoll: true, backoff: &backoff)
        }
        lock.lock(); loop = nil; lock.unlock()
    }

    /// 한 바퀴. longPoll=false 면 BG 확인용(wait=0, 쉬지 않음). 다음 바퀴 전에 쉴 시간은 안에서 쉰다
    private func tick(longPoll: Bool, backoff: inout TimeInterval) async {
        let store = JobStore.shared
        // 등록 전에 먼저 와 있던 상태 반영
        for p in store.pending {
            let o: JSON? = { lock.lock(); defer { lock.unlock() }; if let i = early.firstIndex(where: { $0.0 == p.jobId }) { return early.remove(at: i).1 }; return nil }()
            if let o { await apply(o) }
        }
        // 이미 끝났는데 못 붙인 것 먼저 — 재시도 간격은 deliver 가 본다
        for j in store.pending where j.terminal { await deliver(j, nil) }
        let waiting = store.pending.filter { !$0.terminal }
        if waiting.isEmpty {
            if longPoll { await nap(max(5, min(600, nextRetryIn() ?? 600))) }
            return
        }
        if longPoll, !(await canPoll()) { await nap(60); return }   // 뒤에 있고 실행도 없다 — 곧 멈춘다. BG 확인에 맡긴다

        let token = RemoteTools.assistantToken()
        if token.isEmpty { NSLog("FoldAgent jobs: 비서 토큰 없음 — 감시 쉼"); if longPoll { await nap(Self.AUTH_BACKOFF) }; return }
        let client = AssistantClient(token: token)

        // 오래 소식 없는 작업은 직접 물어본다. 확인 요청 내용을 모르는 waiting(재시작 뒤)도 한 번
        let now = JX.nowMs()
        for j in waiting {
            let probe: Bool = {
                lock.lock(); defer { lock.unlock() }
                return j.state == "waiting" && RemoteAsk.shared.unknown(j.jobId) && askProbed.insert(j.jobId).inserted
            }()
            guard now - j.lastPollAt > Self.STALE_MS || probe else { continue }
            store.touchPoll(j.jobId)
            switch await statusOf(client, j.jobId) {
            case .found(let o): await apply(o)
            case .notFound: await apply(lostJob(j.jobId, "failed"))   // 서버에 기록이 없다 — 실패로 붙이고 끝낸다
            case .failed: break
            }
        }

        let since = store.getCursor()
        let wait = longPoll ? Self.WAIT_SEC : 0
        var path = "/jobs?wait=\(wait)"
        if !since.isEmpty { path += "&since=" + (since.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? since) }
        let g = gen
        let (r, http) = await client.getWhole(path, timeout: TimeInterval(wait + 15), cancelled: { Task.isCancelled })
        if r.ok, let j = r.data {
            backoff = 0
            let d = JX.obj(j, "data") ?? j   // {ok,data:{jobs,cursor}} 과 {jobs,cursor} 둘 다 받는다
            for o in JX.objs(d, "jobs") { await apply(o) }
            let c = JX.s(d, "cursor"); if !c.isEmpty { store.setCursor(c) }
        } else {
            let auth = [401, 403, 503].contains(http) || ["auth", "not_configured"].contains(r.code ?? "")
            backoff = auth ? Self.AUTH_BACKOFF : min(Self.MAX_BACKOFF, backoff == 0 ? 2 : backoff * 2)
            NSLog("FoldAgent jobs: 감시 실패 %@ — %d초 뒤 다시", r.code ?? "HTTP \(http)", Int(backoff))
            if longPoll && gen == g { await nap(backoff) }
        }
    }

    private enum St { case found(JSON), notFound, failed }

    /// job_status(읽기 op) — 모양이 {state…} · {jobs:[…]} · {items:[…]} 어느 쪽이든 첫 job 객체
    private func statusOf(_ client: AssistantClient, _ jobId: String) async -> St {
        let r = await client.exec("job_status", ["jobId": jobId], confirmId: nil, timeout: 20, cancelled: { Task.isCancelled })
        if !r.ok { return r.code == "not_found" ? .notFound : .failed }
        guard let d = r.data else { return .failed }
        var o: JSON?
        if d["state"] != nil { o = d } else { o = JX.objs(d, "jobs").first ?? JX.objs(d, "items").first }
        guard var x = o else { return .failed }
        if x["jobId"] == nil { x["jobId"] = jobId }
        return JX.s(x, "jobId") == jobId ? .found(x) : .failed
    }

    /// 서버에 기록이 없는 작업(7일 정리·기록 손실)의 대신 객체
    private func lostJob(_ jobId: String, _ state: String) -> JSON {
        ["jobId": jobId, "state": state, "result": "홈맥에 이 작업 기록이 없어요(7일 정리 또는 서버 기록 손실) — 결과 글·첨부를 받을 수 없어요. 필요하면 다시 맡겨 주세요."]
    }

    /// 서버 job 객체 하나 반영. 우리가 맡긴 게 아니면 early 에 잠깐 둔다(최근 50개)
    private func apply(_ o: JSON) async {
        guard let id = JX.opt(o, "jobId") else { return }
        guard let known = JobStore.shared.get(id) else {
            lock.lock(); early.removeAll { $0.0 == id }; early.append((id, o)); if early.count > 50 { early.removeFirst(early.count - 50) }; lock.unlock()
            return
        }
        if known.delivered { return }
        guard let j = JobStore.shared.update(id, state: JX.s(o, "state"), progress: progressOf(o)) else { return }
        await RemoteAsk.shared.onJob(j, o)
        if j.state != "waiting" { lock.lock(); askProbed.remove(id); lock.unlock() }
        if j.terminal { await deliver(j, o) }
    }

    private func progressOf(_ o: JSON) -> String {
        guard let p = o["progress"], !(p is NSNull) else { return "" }
        if let n = p as? NSNumber { return "\(n)%" }
        return p as? String ?? "\(p)"
    }

    private func nextRetryIn() -> TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        return retries.filter { JobStore.shared.get($0.key)?.delivered == false }.map { $0.value.nextAt.timeIntervalSince(now) }.min()
    }

    private func later(_ rt: Retry, _ jobId: String, _ why: String) {
        rt.n += 1
        rt.nextAt = Date().addingTimeInterval(min(Self.RETRY_MAX, Self.RETRY_BASE * pow(2, Double(min(5, max(0, rt.n - 1))))))
        NSLog("FoldAgent jobs: 결과 붙이기 미룸 %@ — %@ (%d/%d)", jobId, why, rt.n, Self.MAX_TRIES)
    }

    // MARK: 결과 붙이기

    private func deliver(_ j: JobInfo, _ o: JSON?) async {
        await deliverGate.run { await self.deliverLocked(j, o) }
    }

    private func deliverLocked(_ j: JobInfo, _ o: JSON?) async {
        guard let cur = JobStore.shared.get(j.jobId) else { return }
        if cur.delivered { lock.lock(); retries.removeValue(forKey: j.jobId); lock.unlock(); return }
        let rt: Retry = { lock.lock(); defer { lock.unlock() }; if let r = retries[j.jobId] { return r }; let r = Retry(); retries[j.jobId] = r; return r }()
        if let o { rt.src = o } else if Date() < rt.nextAt { return }
        // 맡긴 방의 실행이 아직 돌고 있으면(결과가 모델의 마지막 답보다 먼저 옴) 끝날 때까지 미룬다 — 먼저 붙이면 결과가 요청 위로 가고
        // then 이어가기도 「작업 중」으로 못 했다(실기 2026-09-28 01:53). 횟수에 세지 않는다 — 실행 끝에 kick 이 깨운다
        if await MainActor.run(body: { RemoteTools.isRunning(room: j.sessionId) }) {
            if !rt.waitingRun { NSLog("FoldAgent jobs: 결과 붙이기 미룸 %@ — 맡긴 방의 실행이 아직 도는 중", j.jobId) }
            rt.waitingRun = true
            rt.nextAt = Date().addingTimeInterval(1.5)
            return
        }
        let run = "job-\(j.jobId)"
        let store = Records.store as? FileRecordStore
        // 맡긴 방이 휴지통에 있으면 되살리지 않고 옆 방에 붙인다
        let target = store?.isTrashed(j.sessionId) == true ? "\(j.sessionId)-job" : j.sessionId
        let already = JX.objs(store?.raw(target), "turns").contains { JX.s($0, "run") == run }
        if !already {
            let token = RemoteTools.assistantToken()
            let client = AssistantClient(token: token)
            // 서버 객체가 없으면(재시작 뒤 붙이기 재시도) job_status 로 결과를 다시 받는다
            var src = rt.src
            if src == nil {
                switch token.isEmpty ? .failed : await statusOf(client, j.jobId) {
                case .found(let x): src = x; rt.src = x
                case .notFound: src = lostJob(j.jobId, cur.state)
                case .failed:
                    if rt.n < Self.MAX_TRIES { later(rt, j.jobId, "결과 조회 실패"); return }
                    src = ["jobId": j.jobId, "state": cur.state, "result": "결과 글을 다시 받지 못했어요(홈맥 연결 실패) — job_status 로 확인해 주세요."]
                }
            }
            let missed = token.isEmpty ? JX.objs(src, "attachments").count : await downloadAll(client, j, src!, rt)
            if missed > 0 && rt.n < Self.MAX_TRIES { later(rt, j.jobId, "첨부 \(missed)개 받기 실패"); return }
            let atts = rt.got.map { $0.1 }
            let status: String
            switch cur.state { case "done": status = "ok"; case "cancelled": status = "cancel"; default: status = "failed" }
            let request = "↳ 맡긴 일: \(j.title.xOr(j.skill.xOr(j.tool)))"
            // 원문(종료코드·stdout)은 다음 턴 맥락에만 — 답은 정리·요약한 글
            let raw = JobSummary.tidy(finalText(cur, src!)).xTake(20_000)
            let summed = cur.state == "cancelled" ? nil : await JobSummary.answer(request: j.title, raw: raw, attachNames: atts.map { $0.title })
            var final = (summed ?? raw).xTake(6000)
            if missed > 0 { final = (final + "\n\n(첨부 \(missed)개를 받지 못했어요 — 홈맥 작업 폴더에는 남아 있어요)").xTake(6000) }
            let context = summed == nil ? final.xTake(3000) : "\(final.xTake(2000))\n\n[홈맥 출력 원문 일부]\n\(raw.xTake(1500))"
            var turn: JSON = [
                "run": run, "request": request, "final": final, "status": status, "steps": [Any](), "t": JX.nowMs(),
                "ms": max(0, JX.nowMs() - j.registeredAt), "source": "job",
                // 다음 요청의 맥락: 맡긴 일과 그 결과(요약) — 도구 호출이 없으니 user·assistant 한 짝으로
                "messages": [["role": "user", "content": "\(request) (작업 \(j.jobId) — 홈맥에서 끝나 결과가 도착함)"] as JSON,
                             ["role": "assistant", "content": context] as JSON],
            ]
            if !atts.isEmpty { turn["attachments"] = atts.map(AttachmentRules.toJson) }
            Records.store.appendTurn(target, turn: turn, source: "job")
            let saved = JX.objs(store?.raw(target), "turns").contains { JX.s($0, "run") == run }
            if !saved { later(rt, j.jobId, "결과 턴 저장 실패"); return }   // 받은 첨부는 rt.got 에 — 다시 받지 않는다
            var notified = j; notified.sessionId = target
            JobNotify.post(notified, final: final, status: status)
            DispatchQueue.main.async { NotificationCenter.default.post(name: .jobLanded, object: nil, userInfo: ["room": target, "job": j.jobId]) }
            if status == "ok" && !cur.then.xTrim.isEmpty { await continueAfter(cur, target) }
        }
        JobStore.shared.markDelivered(j.jobId)
        lock.lock(); retries.removeValue(forKey: j.jobId); lock.unlock()
        await RemoteAsk.shared.forget(j.jobId)
        NSLog("FoldAgent jobs: 결과 붙임 %@ state=%@%@", j.jobId, cur.state, already ? "(이미 있음)" : "")
    }

    /// 맡긴 일이 끝났고 모델이 「끝나면 이어서 할 일(then)」을 남겼다 — 그 방에서 화면을 쓰지 않는 실행으로 바로 잇는다(사용자 결정 2026-09-27:
    /// 화면 안 쓰면 바로, 쓰면 알림 눌러 시작). 다른 작업이 돌고 있으면 「이어서 하기」 알림만. 사슬은 MAX_AUTO_CHAIN 번까지 자동
    private func continueAfter(_ j: JobInfo, _ room: String) async {
        if j.depth > Self.MAX_AUTO_CHAIN {
            NSLog("FoldAgent jobs: 이어가기 %@ 사슬 깊이 %d — 자동 안 함 → 알림", j.jobId, j.depth)
            JobNotify.postContinue(room: room, task: j.then, final: "자동으로 \(Self.MAX_AUTO_CHAIN)번 이어서 했어요. 계속하려면 눌러 주세요.")
            return
        }
        let task = "↳ 이어서: \(j.then) (맡긴 일 \(j.jobId) 이 끝났다 — 결과는 바로 앞 턴. 그 작업 폴더 파일은 code_run from_job=\(j.jobId) 로 /in 에서 읽는다)"
        let started: Bool = await MainActor.run {
            guard let ctl = Agents.control, !RunState.shared.busy else { return false }
            var m = TaskMeta(); m.source = "job"; m.roomId = room; m.noScreen = true
            RemoteTools.setChainDepth(room, j.depth)   // 이 실행이 또 맡기면 depth + 1
            return ctl.start(task, meta: m)
        }
        NSLog("FoldAgent jobs: 이어가기 %@ %@", j.jobId, started ? "시작" : "못 함(작업 중) → 알림")
        if !started { JobNotify.postContinue(room: room, task: j.then, final: "맡긴 일이 끝났어요. 눌러서 이어서 할 일을 시작해요.") }
    }

    private func finalText(_ j: JobInfo, _ o: JSON) -> String {
        let res = resultText(o["result"]).xTrim
        switch j.state {
        case "done": return res.xOr("끝났어요.").xTake(200_000)
        case "cancelled": return ("취소된 작업이에요." + (res.isEmpty ? "" : "\n\n\(res)")).xTake(200_000)
        default:
            let why = res.xOr(j.progress)
            return ("작업이 실패했어요." + (why.xTrim.isEmpty ? "" : "\n\n\(why)")).xTake(200_000)   // 자르기는 정리 뒤에 — \r 진행률 한 줄이 앞을 다 먹었다
        }
    }

    /// result 는 글이거나 객체({text|summary|message|stdout…}) — 사람이 읽을 글로
    private func resultText(_ r: Any?) -> String {
        switch r {
        case nil, is NSNull: return ""
        case let s as String: return s
        case let o as JSON:
            guard let t = ["text", "summary", "message", "output", "stdout"].lazy.compactMap({ JX.opt(o, $0) }).first else { return jsonString(o).xTake(3000) }
            let exit = o["exitCode"] != nil ? "종료코드 \(JX.int(o, "exitCode"))\n" : (o["exit"] != nil ? "종료코드 \(JX.int(o, "exit"))\n" : "")
            let err = JX.opt(o, "stderr").map { "\n[stderr]\n\($0.xTake(2000))" } ?? ""
            return exit + t + err
        case let x?: return "\(x)"
        }
    }

    /// 첨부 받기 — 이미 받은 것(rt.got)은 건너뛴다. 돌려주는 값 = 이번에 못 받은 개수(일시 실패). 20MB 넘는 것은 세지 않는다
    private func downloadAll(_ client: AssistantClient, _ j: JobInfo, _ o: JSON, _ rt: Retry) async -> Int {
        let arr = JX.objs(o, "attachments").prefix(AttachmentRules.MAX)
        var missed = 0
        for (i, a) in arr.enumerated() {
            guard let fileId = JX.opt(a, "fileId"), !rt.got.contains(where: { $0.0 == fileId }) else { continue }
            if JX.i64(a, "size", -1) > Self.MAX_FILE { NSLog("FoldAgent jobs: 첨부가 너무 큼(건너뜀) %@", j.jobId); continue }
            let name = JX.opt(a, "name") ?? fileId
            let mime = JX.opt(a, "mime") ?? AttachmentRules.mimeOfName(name) ?? "application/octet-stream"
            let jtag = RX.replace(j.jobId, "[^0-9A-Za-z]", "").xLast(6) + (i > 0 ? "_\(i)" : "")
            do {
                let got = try await JobFiles.fetch(client, fileId: fileId, title: name.xAfterLast("/").xTake(120), declaredMime: mime, prefix: "FoldAgent_job",
                                                   tag: jtag, fileStem: j.jobId, max: Self.MAX_FILE, jobId: j.jobId, cancelled: { false })
                rt.got.append((fileId, got))
            } catch {
                missed += 1
                NSLog("FoldAgent jobs: 첨부 받기 실패 %@#%d %@", j.jobId, i, String(describing: type(of: error)))
            }
        }
        return missed
    }

    // MARK: 뒤에 있을 때(BGAppRefreshTask)

    /// 결과를 안 붙인 작업이 있으면 짧은 확인을 예약한다(시스템이 정한 때 — 보통 15분 이상 뒤)
    func scheduleBackground() {
        guard !JobStore.shared.pending.isEmpty else { return }
        let r = BGAppRefreshTaskRequest(identifier: Self.BG_ID)
        r.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        do { try BGTaskScheduler.shared.submit(r) } catch { NSLog("FoldAgent jobs: BG 예약 실패 %@", "\(error)") }
    }

    private func handleBackground(_ task: BGAppRefreshTask) {
        let work = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            var b: TimeInterval = 0
            await self.tick(longPoll: false, backoff: &b)
            self.scheduleBackground()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel(); task.setTaskCompleted(success: false) }
    }

    #if DEBUG
    /// 자기 시험용 — 한 바퀴만(wait=0)
    func tickOnceForTest() async { var b: TimeInterval = 0; await tick(longPoll: false, backoff: &b) }
    #endif
}

/// 비동기 일을 한 번에 하나씩 — 결과 붙이기가 겹치지 않게(안드로이드 deliverLock)
final class AsyncGate {
    private let lock = NSLock()
    private var busy = false
    func run(_ f: @escaping () async -> Void) async {
        while true {
            lock.lock()
            if !busy { busy = true; lock.unlock(); break }
            lock.unlock()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await f()
        lock.lock(); busy = false; lock.unlock()
    }
}
