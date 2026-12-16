import Foundation
import UserNotifications

// 홈맥에 맡긴 일(job) — 안드로이드 jobs/JobStore·JobFiles·JobSummary·JobNotify 자리.

/// 맡긴 작업 한 건(앱 쪽 기억). state 는 서버 값 그대로 — queued·running·waiting(확인 대기)·done·failed·cancelled. 모르는 값은 끝나지 않은 것으로
struct JobInfo: Hashable {
    var jobId: String, sessionId: String, runId: String, title: String, tool: String, skill: String
    var state: String, progress: String
    var registeredAt: Int64, updatedAt: Int64, lastPollAt: Int64
    var delivered: Bool
    /// 끝나면 이어서 할 일(모델이 run·claude_task 의 then 으로 남김) — 결과가 오면 앱이 이어서 시작한다(JobWatcher)
    var then: String = ""
    /// 이어가기 사슬 깊이(계약 INPUTS §5)
    var depth: Int = 1
    var terminal: Bool { JobInfo.TERMINAL.contains(state) }
    static let TERMINAL: Set<String> = ["done", "failed", "cancelled"]
}

/// 맡긴 작업 목록 — 파일 하나(files/jobs/jobs.json), 쓰기는 임시 파일 + rename. 안드로이드와 같은 모양:
/// `{v:1, cursor, jobs:{<jobId>:{jobId, sessionId, runId, title, tool, skill, state, progress, registeredAt, updatedAt, lastPollAt, delivered, then, depth}}}`
/// 결과를 방에 붙인 작업(delivered)은 7일 뒤 지운다(목록 100개 상한). 화면은 pending 만 읽는다(칩)
final class JobStore {
    static let shared = JobStore()
    private static let KEEP_MS: Int64 = 7 * 86_400_000
    private static let MAX = 100
    private let lock = NSRecursiveLock()
    private var loaded = false
    private var cursor = ""
    private var jobs: [String: JobInfo] = [:]
    private var _pending: [JobInfo] = []
    private var file: URL { Paths.dir("jobs").appendingPathComponent("jobs.json") }

    /// 아직 방에 결과를 안 붙인 작업(칩·감시용)
    var pending: [JobInfo] { load(); lock.lock(); defer { lock.unlock() }; return _pending }
    func pendingIn(_ room: String) -> Int { pending.filter { $0.sessionId == room }.count }

    func load() {
        lock.lock(); defer { lock.unlock() }
        if loaded { return }
        if let d = try? Data(contentsOf: file), let j = JX.parse(d) {
            cursor = JX.s(j, "cursor")
            for (_, v) in (j["jobs"] as? JSON) ?? [:] { if let o = v as? JSON, let ji = Self.fromJson(o) { jobs[ji.jobId] = ji } }
        }
        loaded = true
        refresh()
    }

    /// 새로 등록했으면 true(같은 jobId 두 번째부터는 false — 멱등)
    @discardableResult
    func register(jobId: String, sessionId: String, runId: String, title: String, tool: String, skill: String, then: String = "", depth: Int = 1) -> Bool {
        guard !jobId.xTrim.isEmpty, !sessionId.xTrim.isEmpty else { return false }
        load()
        lock.lock(); defer { lock.unlock() }
        if jobs[jobId] != nil { return false }
        let now = JX.nowMs()
        jobs[jobId] = JobInfo(jobId: jobId, sessionId: sessionId, runId: runId, title: title.xTake(80), tool: tool, skill: skill,
                              state: "queued", progress: "", registeredAt: now, updatedAt: now, lastPollAt: now, delivered: false,
                              then: then.xTake(1000), depth: max(1, depth))
        prune(now)
        save()
        NSLog("FoldAgent jobs: 등록 %@ tool=%@ depth=%d%@", jobId, tool, depth, then.isEmpty ? "" : " then")
        JobNotify.askPermission()
        return true
    }

    func get(_ jobId: String) -> JobInfo? { load(); lock.lock(); defer { lock.unlock() }; return jobs[jobId] }

    /// 서버 상태 반영. 모르는 jobId 면 nil(우리가 맡긴 게 아니다)
    func update(_ jobId: String, state: String, progress: String) -> JobInfo? {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[jobId] else { return nil }
        let now = JX.nowMs()
        if !state.xTrim.isEmpty { j.state = state }
        j.progress = progress.xTake(200); j.updatedAt = now; j.lastPollAt = now
        jobs[jobId] = j
        save()
        return j
    }

    /// job_status 로 따로 물어본 시각 — 파일엔 쓰지 않는다
    func touchPoll(_ jobId: String) {
        lock.lock(); defer { lock.unlock() }
        if var j = jobs[jobId] { j.lastPollAt = JX.nowMs(); jobs[jobId] = j; refresh() }
    }

    func markDelivered(_ jobId: String) {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[jobId] else { return }
        j.delivered = true; j.updatedAt = JX.nowMs()
        jobs[jobId] = j
        save()
    }

    func getCursor() -> String { lock.lock(); defer { lock.unlock() }; return cursor }
    func setCursor(_ c: String) { lock.lock(); defer { lock.unlock() }; if c != cursor { cursor = c; save() } }

    private func refresh() { _pending = jobs.values.filter { !$0.delivered }.sorted { $0.registeredAt < $1.registeredAt } }

    private func prune(_ now: Int64) {
        for j in jobs.values where j.delivered && now - j.updatedAt > Self.KEEP_MS { jobs.removeValue(forKey: j.jobId) }
        if jobs.count > Self.MAX {
            for j in jobs.values.filter({ $0.delivered }).sorted(by: { $0.updatedAt < $1.updatedAt }).prefix(jobs.count - Self.MAX) { jobs.removeValue(forKey: j.jobId) }
        }
    }

    /// lock 안에서만. 실패해도 메모리 사본은 살아 있다(다음 쓰기에 다시 시도)
    private func save() {
        refresh()
        var js: JSON = [:]
        for j in jobs.values { js[j.jobId] = Self.toJson(j) }
        guard let d = JX.data(["v": 1, "cursor": cursor, "jobs": js] as JSON) else { return }
        do { try AtomicFile.write(d, to: file) } catch { NSLog("FoldAgent jobs: 목록 저장 실패 %@", "\(error)") }
        let n = _pending.count
        DispatchQueue.main.async { NotificationCenter.default.post(name: JobStore.changed, object: n) }
    }

    /// 칩이 다시 읽을 때 — object = 아직 안 붙인 작업 수
    static let changed = Notification.Name("fa.jobs.changed")

    private static func toJson(_ j: JobInfo) -> JSON {
        ["jobId": j.jobId, "sessionId": j.sessionId, "runId": j.runId, "title": j.title, "tool": j.tool, "skill": j.skill, "state": j.state,
         "progress": j.progress, "registeredAt": j.registeredAt, "updatedAt": j.updatedAt, "lastPollAt": j.lastPollAt, "delivered": j.delivered,
         "then": j.then, "depth": j.depth]
    }

    private static func fromJson(_ o: JSON) -> JobInfo? {
        guard let id = JX.opt(o, "jobId"), let sid = JX.opt(o, "sessionId") else { return nil }
        return JobInfo(jobId: id, sessionId: sid, runId: JX.s(o, "runId"), title: JX.s(o, "title"), tool: JX.s(o, "tool"), skill: JX.s(o, "skill"),
                       state: JX.s(o, "state").xOr("queued"), progress: JX.s(o, "progress"), registeredAt: JX.i64(o, "registeredAt"),
                       updatedAt: JX.i64(o, "updatedAt"), lastPollAt: JX.i64(o, "lastPollAt"), delivered: JX.b(o, "delivered"),
                       then: JX.s(o, "then"), depth: max(1, JX.int(o, "depth", 1)))
    }
}

// MARK: - 서버 파일 받기

/// 서버 파일(`GET <base>/files/<fileId>`, Bearer)을 받아 앱 폴더에 둔다 — 맡긴 일 결과·run/code_run/mcp_call 결과가 같이 쓴다.
///   이미지(png·jpg·webp·gif) → images/<prefix>_<시각>_<tag>.<확장자>  (title = 그 이름)
///   그 밖(svg·heic 처럼 모르는 image 형식 포함) → attach/<fileStem>__<원래 이름>
enum JobFiles {
    static func fetch(_ client: AssistantClient, fileId: String, title: String, declaredMime: String, prefix: String, tag: String,
                      fileStem: String, max: Int64, jobId: String?, cancelled: @escaping () -> Bool) async throws -> Attachment {
        let (tmp, served) = try await client.download(fileId: fileId, maxBytes: max, cancelled: cancelled)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let mime = (served.flatMap { $0.isEmpty || $0 == "application/octet-stream" ? nil : $0 } ?? declaredMime)
            .xOr(AttachmentRules.mimeOfName(title) ?? "application/octet-stream")
        let size = Int(AtomicFile.size(tmp))
        let fm = FileManager.default
        if let ext = AttachmentRules.imageExt(mime) {
            let dir = Paths.dir(AttachmentRules.IMAGES)
            let stem = "\(prefix)_\(AttachmentRules.stamp())" + (tag.isEmpty ? "" : "_\(RX.replace(tag, "[^0-9A-Za-z가-힣_-]", "_"))")
            var name = "\(stem).\(ext)", k = 2
            while fm.fileExists(atPath: dir.appendingPathComponent(name).path) { name = "\(stem)_\(k).\(ext)"; k += 1 }
            try fm.moveItem(at: tmp, to: dir.appendingPathComponent(name))
            return Attachment(kind: "image", title: name, url: nil, localPath: "\(AttachmentRules.IMAGES)/\(name)", mime: mime, size: size, jobId: jobId)
        }
        let dir = Paths.dir(AttachmentRules.ATTACH)
        let clean = RX.replace(title, "[/\\\\:*?\"<>|\\x00-\\x1f]", "_").xTrimStart(".").xOr("file").xTake(100)
        let stem = RX.replace(fileStem, "[^0-9A-Za-z_-]", "_").xTake(40)
        var name = "\(stem)__\(clean)", k = 2
        while fm.fileExists(atPath: dir.appendingPathComponent(name).path) { name = "\(stem)_\(k)__\(clean)"; k += 1 }
        try fm.moveItem(at: tmp, to: dir.appendingPathComponent(name))
        return Attachment(kind: "file", title: clean, url: nil, localPath: "\(AttachmentRules.ATTACH)/\(name)", mime: mime, size: size, jobId: jobId)
    }
}

// MARK: - 결과 정리

/// 스크립트 출력 원문 → 사람에게 보일 답(안드로이드 jobs/JobSummary.kt).
/// - tidy: 결정적 정리. `\r` 로 덮어쓰는 진행률은 마지막 값만, 구분선은 지우고, 같은 머리말의 진행 줄이 이어지면 마지막 하나만.
/// - answer: 맡긴 일 결과 턴의 답. 대화 모델에 한 번 물어 요약한다. 모델이 실패하면 nil(정리한 원문을 쓴다).
///   (2026-09-27 사용자 실사용: 유튜브 요약 결과에 구분선·토큰 수·비용 원문이, 영상 받기 결과엔 진행률 수십 줄이 그대로 답으로 떴다)
enum JobSummary {
    private static let RULE = "^\\s*([=\\-─━_*#~]\\s*){8,}$"
    private static let PROGRESS = "^(\\[[^\\]]{1,20}\\])\\s.*(\\d+(\\.\\d+)?%|ETA|it/s|MiB/s|KiB/s)"

    static func tidy(_ raw: String) -> String {
        var out: [String] = []
        var lastProgKey: String?
        for line0 in raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            // \r 로 덮어쓴 줄은 마지막 조각만(빈 조각은 건너뜀)
            let line = (line0.components(separatedBy: "\r").last { !$0.xTrim.isEmpty } ?? "").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            if RX.test(line, RULE) { continue }
            let prog = RX.groups(line, PROGRESS)?[1]
            if let prog, prog == lastProgKey, !out.isEmpty { out[out.count - 1] = line; continue }
            lastProgKey = prog
            if line.xTrim.isEmpty && (out.isEmpty || out.last!.xTrim.isEmpty) { continue }
            out.append(line)
        }
        return out.joined(separator: "\n").xTrim
    }

    private static let SYS = """
    너는 태블릿 비서의 결과 정리 담당이다. 사용자가 홈맥에 맡긴 일이 끝났고, 아래는 그 명령의 출력 원문이다.
    사용자에게 보여 줄 답을 한국어 존댓말(~요)로 쓴다.
    - 사용자가 원한 결과(요약·본문·찾은 값)가 원문에 있으면 그 내용을 살려 쓴다. 마크다운 제목(##)·목록은 유지해도 된다.
    - 빼는 것: 진행률, 토큰 수, 구분선, 모델 이름·설정, 소요 시간, 내부 경로, 로그 머리말([youtube] 등).
    - 비용이 적혀 있으면 끝에 한 줄로만(예: 「비용 약 73원」).
    - 파일로 저장됐다면 「결과 파일은 첨부했어요」처럼 한 줄(첨부가 있을 때만). 파일을 만들었지만 첨부가 없다면 「파일은 홈맥 작업 폴더에 있어요」.
    - 실패(종료코드≠0·오류)면 무엇이 안 됐는지와 원문에 보이는 이유만 짧게.
    - 원문에 없는 내용은 지어내지 않는다. 답만 쓴다(머리말·인사 없이).
    """

    /// 끝난 job 의 답. 실패하면 nil — 부르는 쪽이 tidy 결과를 쓴다(40초 한도, 재시도 없음)
    static func answer(request: String, raw: String, attachNames: [String]) async -> String? {
        let clean = tidy(raw)
        if clean.count < 200 && !clean.contains("\n") { return nil }   // 이미 짧다
        guard let llm = LLMs.shared else { return nil }
        let user = "맡긴 일: \(request.xTake(300))\n" +
            "첨부: \(attachNames.isEmpty ? "없음" : attachNames.prefix(10).joined(separator: ", "))\n\n" +
            "출력 원문:\n\(clean.xTake(8000))"
        let t0 = Date()
        do {
            let r = try await llm.text(system: SYS, user: user, model: nil, timeout: 40).xTrim
            if r.isEmpty { return nil }
            NSLog("FoldAgent jobs: 결과 요약 %d→%d자 %dms", clean.count, r.count, Int(Date().timeIntervalSince(t0) * 1000))
            return r
        } catch {
            NSLog("FoldAgent jobs: 결과 요약 실패 %@", String(describing: type(of: error)))
            return nil
        }
    }
}

// MARK: - 알림

/// 맡긴 일 알림(UNUserNotificationCenter). 누르면 그 방이 열린다(userInfo["room"] → Notification "fa.openroom").
/// 종류: kind=job(끝남) · continue(이어서 하기 — 누르면 그 방에서 화면을 써도 되는 실행으로 시작) · ask(원격 확인 — 누르면 앱 안 확인 카드)
/// 알림 권한이 없으면 조용히 건너뛴다 — 결과 턴은 이미 방에 붙어 있다
final class JobNotify: NSObject, UNUserNotificationCenterDelegate {
    static let shared = JobNotify()
    static let CATEGORY = "fa.jobs"

    static func install() {
        UNUserNotificationCenter.current().delegate = shared
    }

    /// 맡긴 일이 처음 생겼을 때 한 번 묻는다(앱이 앞에 있을 때 등록되므로 시스템 창이 보인다)
    static func askPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            guard s.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
                NSLog("FoldAgent jobs: 알림 권한 %@", ok ? "허용" : "거부")
            }
        }
    }

    private static func post(id: String, title: String, body: String, info: [String: String], timeSensitive: Bool = false) {
        let c = UNMutableNotificationContent()
        c.title = title.xTake(80)
        c.body = RX.squash(body).xTake(300)
        c.sound = .default
        c.userInfo = info
        c.threadIdentifier = info["room"] ?? "jobs"
        if timeSensitive { c.interruptionLevel = .timeSensitive }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil)) { e in
            if let e { NSLog("FoldAgent jobs: 알림 실패 %@", "\(e)") }
        }
    }

    static func post(_ j: JobInfo, final: String, status: String) {
        let head: String
        switch status { case "ok": head = "✅ 맡긴 일 끝남"; case "cancel": head = "⏹ 맡긴 일 취소됨"; default: head = "⚠️ 맡긴 일 실패" }
        let name = j.title.xOr(j.skill.xOr(j.tool))
        post(id: "job:\(j.jobId)", title: "\(head) — \(name)", body: final, info: ["kind": "job", "room": j.sessionId, "job": j.jobId])
    }

    /// 자동 이어가기를 못 했다 — 누르면 그 방에서 task 를 이어서 한다(화면 사용 가능)
    static func postContinue(room: String, task: String, final: String) {
        post(id: "cont:\(room)", title: "▶ 이어서 하기 — \(RX.squash(task).xTake(50))", body: final,
             info: ["kind": "continue", "room": room, "task": task])
    }

    /// 원격 확인 — 알림에는 승인·거부 버튼을 두지 않는다(잘린 글로 승인하지 않게, DELEGATION §3). 누르면 앱에서 전문 확인 카드
    static func postAsk(jobId: String, room: String, tool: String, text: String) {
        post(id: "ask:\(jobId)", title: "맡긴 일이 확인을 기다려요", body: "\(tool): \(RX.squash(text).xTake(60))",
             info: ["kind": "ask", "room": room, "job": jobId], timeSensitive: true)
    }

    static func cancelAsk(_ jobId: String) {
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: ["ask:\(jobId)"])
        c.removeDeliveredNotifications(withIdentifiers: ["ask:\(jobId)"])
    }

    // 앱이 앞에 있어도 배너를 보인다(맡긴 일 끝남·이어서 하기). 원격 확인은 앞이면 카드로 바로 띄우므로 알림을 올리지 않는다
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let kind = info["kind"] as? String ?? ""
        let room = info["room"] as? String ?? ""
        let task = info["task"] as? String ?? ""
        let job = info["job"] as? String ?? ""
        DispatchQueue.main.async {
            if !room.isEmpty { NotificationCenter.default.post(name: Notification.Name("fa.openroom"), object: room) }
            MainActor.assumeIsolated {
                switch kind {
                case "continue":
                    guard !task.isEmpty, let ctl = Agents.control, !RunState.shared.busy else { return }
                    var m = TaskMeta(); m.source = "job"; m.roomId = room.isEmpty ? nil : room
                    // 사람이 누른 실행 = 사슬 깊이 1 부터
                    RemoteTools.setChainDepth(room, 0)
                    ctl.start("↳ 이어서: \(task)", meta: m)
                case "ask":
                    RemoteAsk.shared.open(job)
                default: break
                }
            }
            completionHandler()
        }
    }
}
