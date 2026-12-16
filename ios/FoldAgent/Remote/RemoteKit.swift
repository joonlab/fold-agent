import Foundation

// 원격 도구 공용 — 홈맥 /api/phone 클라이언트(안드로이드 AssistantClient.kt) · 한국 시간 도우미 · 실행별 기억 · 단계 요약 창구.

// MARK: - 응답

/// 서버 응답 한 건. 성공이면 data, 실패면 code(계약 §2-3 의 code 또는 cancelled·unreachable)·message
struct RemoteReply {
    var ok: Bool
    var data: JSON?
    var code: String?
    var message: String?
    static let cancelled = RemoteReply(ok: false, data: nil, code: "cancelled", message: "사용자가 멈춤")
}

/// 요청 하나의 본문 전송 감시 — 본문이 나갔는가(쓰기 op 의 「결과 불명」 판정) · 올리기 진행
private final class BodyWatch: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var _sent = false
    var onProgress: ((Int64) -> Void)?
    var sent: Bool { lock.lock(); defer { lock.unlock() }; return _sent }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock(); _sent = true; lock.unlock()
        onProgress?(totalBytesSent)
    }
}

/// 홈맥 홈 비서 폰 라우트(`<base>/exec`·`<base>/health`·`<base>/upload`·`<base>/files/<id>`·`<base>/jobs`) 클라이언트 — 계약 assistant/CONTRACT.md §2·§3.
///
/// - 헤더 `Authorization: Bearer <token>`. 토큰·요청 본문·응답 본문은 로그·오류 글에 넣지 않는다(로그는 op·HTTP 상태·ms·code 만).
/// - 5xx(서버 판정 실패·504 제외)·연결 오류 1회 재시도는 **읽기 op 만**. 쓰기 판정 = confirmId 가 있거나 op 가 WRITE_OPS·EXEC_OPS 안.
/// - 정지: cancelled() 를 요청 전·재시도 사이·요청 중(200ms 마다) 본다. true 거나 abort() 면 연결을 끊고 code="cancelled".
/// - 요청마다 새로 만든다 — bodySent 를 그 요청으로만 재야 「결과 불명」 판정이 맞다.
final class AssistantClient {
    static let CONNECT_TIMEOUT: TimeInterval = 10
    static let HEALTH_TIMEOUT: TimeInterval = 10
    static let RETRY_DELAY: TimeInterval = 0.8
    static let UPLOAD_TIMEOUT: TimeInterval = 60
    /// 파일 하나 상한(계약 INPUTS §1·§2)
    static let MAX_UPLOAD_BYTES: Int64 = 25 * 1024 * 1024
    /// 쓰기 op(계약 §2-4 ✍) — confirmId 가 없어도 이 이름이면 재시도하지 않는다(이중 안전)
    static let WRITE_OPS: Set<String> = ["memory_add", "event_create", "event_update", "event_delete", "mail_send", "mail_reply"]
    /// 홈맥에서 무언가를 실행하는 op — 두 번 보내면 두 번 돈다. 재시도 금지
    static let EXEC_OPS: Set<String> = ["run", "code_run", "mcp_call", "job_cancel", "claude_task", "job_answer"]
    /// 5xx 중 다시 보내 볼 만한 것
    static let TRANSIENT_CODES: Set<String> = ["unreachable", "server_error"]

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        c.timeoutIntervalForResource = 900
        c.httpMaximumConnectionsPerHost = 6
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    let base: String
    private let token: String
    private let lock = NSLock()
    private var aborted = false
    private var _bodySent = false

    /// 본문을 연결에 넘긴 적이 있나(= 서버에 닿았을 수 있다). 연결 전 실패면 false
    var bodySent: Bool { lock.lock(); defer { lock.unlock() }; return _bodySent }

    init(base: String = Prefs.assistantBase, token: String) {
        self.base = base.xTrim.xTrimEnd("/")
        self.token = token
    }

    /// 진행 중인 요청을 끊는다(정지 버튼). 요청이 없으면 이후 요청만 막는다
    func abort() { lock.lock(); aborted = true; lock.unlock() }
    private var isAborted: Bool { lock.lock(); defer { lock.unlock() }; return aborted }

    /// POST `<base>/exec` 본문 `{op, args, confirmId?, confirmToken?}`
    func exec(_ op: String, _ args: JSON, confirmId: String?, timeout: TimeInterval, confirmToken: String? = nil,
              cancelled: @escaping () -> Bool) async -> RemoteReply {
        var body: JSON = ["op": op, "args": args]
        if let c = confirmId { body["confirmId"] = c }
        if let t = confirmToken { body["confirmToken"] = t }
        let retryable = confirmId == nil && !Self.WRITE_OPS.contains(op) && !Self.EXEC_OPS.contains(op)
        return await call("exec:\(op)", "POST", "\(base)/exec", JX.data(body), timeout, retryable, cancelled, wrapWhole: false)
    }

    /// GET `<base>/health` → data = 응답 전체 `{ok, version, ops, mailTestOnly}`
    func health() async -> RemoteReply {
        await call("health", "GET", "\(base)/health", nil, Self.HEALTH_TIMEOUT, true, { false }, wrapWhole: true)
    }

    /// GET 한 번(맡긴 일 long-poll 등) — 재시도 없음. data = 응답 객체 전체
    func getWhole(_ path: String, timeout: TimeInterval, cancelled: @escaping () -> Bool) async -> (RemoteReply, Int) {
        let (r, _, http) = await once("GET", "\(base)\(path)", nil, timeout, { [weak self] in (self?.isAborted ?? true) || cancelled() }, wrapWhole: true)
        return (r, http)
    }

    /// 폰 파일 올리기 — `POST <base>/upload`(계약 INPUTS §2). 본문 = 파일 바이트 그대로(파일에서 흘려 보낸다), 헤더 Content-Type·X-File-Name(UTF-8 퍼센트 인코딩).
    /// 성공 data = `{fileId, name, mime, size}`. 재시도하지 않는다.
    func upload(file: URL, name: String, mime: String, progress: ((Int64) -> Void)? = nil, cancelled: @escaping () -> Bool = { false }) async -> RemoteReply {
        let stop = { [weak self] in (self?.isAborted ?? true) || cancelled() }
        if stop() { return .cancelled }
        let size = AtomicFile.size(file)
        if size > Self.MAX_UPLOAD_BYTES { return RemoteReply(ok: false, data: nil, code: "too_large", message: "너무 큼(25MB 초과)") }
        guard let url = URL(string: "\(base)/upload") else { return RemoteReply(ok: false, data: nil, code: "unreachable", message: "주소가 잘못됨") }
        var req = URLRequest(url: url, timeoutInterval: Self.UPLOAD_TIMEOUT)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(mime.xTrim.isEmpty ? "application/octet-stream" : mime, forHTTPHeaderField: "Content-Type")
        req.setValue(Self.percent(name), forHTTPHeaderField: "X-File-Name")
        let t0 = Date()
        let watch = BodyWatch()
        watch.onProgress = progress
        let work = Task { try await Self.session.upload(for: req, fromFile: file, delegate: watch) }
        let deadline = Date().addingTimeInterval(Self.UPLOAD_TIMEOUT * 3)
        let watcher = Task { await Self.watch(work, stop: stop, deadline: deadline) }
        defer { watcher.cancel() }
        let reply: RemoteReply
        do {
            let (d, resp) = try await work.value
            let http = (resp as? HTTPURLResponse)?.statusCode ?? 0
            reply = http == 413 ? RemoteReply(ok: false, data: nil, code: "too_large", message: "너무 큼(서버 거부)") : Self.parse(http, d)
        } catch {
            reply = stop() ? .cancelled : Self.ioFailure(error, sent: watch.sent, timedOut: Date() > deadline).0
        }
        NSLog("FoldAgent upload ok=%@ code=%@ bytes=%lld %dms", reply.ok ? "1" : "0", reply.code ?? "-", size, Int(Date().timeIntervalSince(t0) * 1000))
        return reply
    }

    /// GET `<base>/files/<fileId>` 를 임시 파일로 받는다(맡긴 일·실행 결과 첨부). (임시 파일, mime) — 한도를 넘거나 실패하면 throw
    func download(fileId: String, maxBytes: Int64, cancelled: @escaping () -> Bool) async throws -> (URL, String?) {
        let id = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(base)/files/\(id)") else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let work = Task { try await Self.session.download(for: req) }
        let watcher = Task { await Self.watch(work, stop: { [weak self] in (self?.isAborted ?? true) || cancelled() }, deadline: Date().addingTimeInterval(180)) }
        defer { watcher.cancel() }
        let (tmp, resp) = try await work.value
        let http = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(http) else { try? FileManager.default.removeItem(at: tmp); throw URLError(.badServerResponse) }
        let size = AtomicFile.size(tmp)
        if size > maxBytes || size == 0 { try? FileManager.default.removeItem(at: tmp); throw URLError(.dataLengthExceedsMaximum) }
        // 임시 파일은 곧 지워지므로 우리 쪽 임시 자리로 옮긴다
        let mine = FileManager.default.temporaryDirectory.appendingPathComponent("fa-dl-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: tmp, to: mine)
        let mime = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.xBefore(";").xTrim.lowercased()
        return (mine, mime)
    }

    // MARK: 내부

    private func call(_ tag: String, _ method: String, _ url: String, _ body: Data?, _ timeout: TimeInterval,
                      _ retryable: Bool, _ cancelled: @escaping () -> Bool, wrapWhole: Bool) async -> RemoteReply {
        let stop = { [weak self] in (self?.isAborted ?? true) || cancelled() }
        let attempts = retryable ? 2 : 1
        var last: RemoteReply?
        for attempt in 1...attempts {
            if stop() { return .cancelled }
            if attempt > 1 {
                // 재시도 전 잠깐 쉰다 — 쉬는 동안에도 정지를 본다
                let until = Date().addingTimeInterval(Self.RETRY_DELAY)
                while Date() < until {
                    if stop() { return .cancelled }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                NSLog("FoldAgent %@ 재시도 (%@)", tag, last?.code ?? "-")
            }
            let t0 = Date()
            let (reply, transient, _) = await once(method, url, body, timeout, stop, wrapWhole: wrapWhole)
            NSLog("FoldAgent %@ #%d ok=%@ code=%@ %dms", tag, attempt, reply.ok ? "1" : "0", reply.code ?? "-", Int(Date().timeIntervalSince(t0) * 1000))
            if reply.code == "cancelled" { return reply }
            if reply.ok || !transient { return reply }
            last = reply
        }
        return last ?? .cancelled
    }

    /// 한 번 보낸다. transient = 재시도할 만한 실패인가(5xx·연결 오류)
    private func once(_ method: String, _ urlS: String, _ body: Data?, _ timeout: TimeInterval, _ stop: @escaping () -> Bool,
                      wrapWhole: Bool) async -> (RemoteReply, Bool, Int) {
        guard let url = URL(string: urlS) else { return (RemoteReply(ok: false, data: nil, code: "unreachable", message: "주소가 잘못됨"), false, 0) }
        var req = URLRequest(url: url, timeoutInterval: max(1, timeout))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = body
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        let watch = BodyWatch()
        let work = Task { try await Self.session.data(for: req, delegate: watch) }
        // 전체 시한 = 연결 10초 + 읽기 시한(URLRequest 시한은 「쉬는 시간」이라 따로 잰다)
        let deadline = Date().addingTimeInterval(Self.CONNECT_TIMEOUT + max(1, timeout))
        let watcher = Task { await Self.watch(work, stop: stop, deadline: deadline) }
        defer { watcher.cancel() }
        do {
            let (d, resp) = try await work.value
            if body != nil { lock.lock(); _bodySent = true; lock.unlock() }
            let http = (resp as? HTTPURLResponse)?.statusCode ?? 0
            // 응답을 끝까지 받았으면 그 사이 정지가 눌렸어도 결과를 그대로 돌려준다 — 쓰기 op 가 서버에서 이미 실행됐는데
            // 「사용자가 멈춤」으로 덮으면 모델·사람이 안 보내진 줄 안다(안드로이드 통합 2026-09-27)
            let reply = Self.parse(http, d, wrapWhole: wrapWhole)
            return (reply, !reply.ok && http >= 500 && Self.TRANSIENT_CODES.contains(reply.code ?? ""), http)
        } catch {
            // 본문이 나갔는지 확실히 모를 때는 「나갔다」로 본다(결과 불명 쪽 — 쓰기를 두 번 보내지 않게).
            // 연결 전에 끝난 것이 분명한 오류(주소 못 찾음·연결 거부·TLS 실패)만 「안 나감」
            let sent = body != nil && (watch.sent || !Self.preConnect(error))
            if sent { lock.lock(); _bodySent = true; lock.unlock() }
            if stop() { return (.cancelled, false, 0) }
            let (r, t) = Self.ioFailure(error, sent: sent, timedOut: Date() >= deadline)
            return (r, t, 0)
        }
    }

    /// 정지·전체 시한 감시 — 걸리면 일을 취소한다(취소된 URLSession 요청은 URLError.cancelled 로 끝난다)
    static func watch<T>(_ work: Task<T, Error>, stop: @escaping () -> Bool, deadline: Date) async {
        while !Task.isCancelled {
            if stop() || Date() >= deadline { work.cancel(); return }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// 연결되기 전에 끝난 것이 분명한 오류
    static func preConnect(_ e: Error) -> Bool {
        guard let u = e as? URLError else { return false }
        return [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed,
                .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .badURL,
                .internationalRoamingOff, .dataNotAllowed].contains(u.code)
    }

    /// 연결 단계 오류 → 응답·재시도 여부. 글에 URL·토큰을 넣지 않는다(오류 이름만)
    static func ioFailure(_ e: Error, sent: Bool, timedOut: Bool) -> (RemoteReply, Bool) {
        let u = e as? URLError
        func r(_ c: String, _ m: String) -> RemoteReply { RemoteReply(ok: false, data: nil, code: c, message: m) }
        if timedOut || u?.code == .timedOut {
            // 본문이 나가기 전 = 홈맥에 닿지 못함 → 연결 오류로 보고 읽기 op 면 한 번 더.
            // 나간 뒤 = 서버가 일하는 중일 수 있다. 다시 보내면 op 시한만큼 또 기다리므로 재시도하지 않는다
            return sent ? (r("timeout", "홈맥 응답 없음(시간 초과)"), false)
                        : (r("unreachable", "홈맥에 연결 못 함(연결 시간 초과) — 네트워크·VPN 연결 확인"), true)
        }
        switch u?.code {
        case .cannotFindHost?, .cannotConnectToHost?, .dnsLookupFailed?, .notConnectedToInternet?, .networkConnectionLost?, .internationalRoamingOff?, .dataNotAllowed?:
            return (r("unreachable", "홈맥에 연결 못 함(\(u!.code.rawValue)) — 네트워크·VPN 연결 확인"), true)
        case .secureConnectionFailed?, .serverCertificateUntrusted?, .serverCertificateHasBadDate?, .serverCertificateNotYetValid?, .clientCertificateRejected?:
            return (r("unreachable", "HTTPS 연결 실패(\(u!.code.rawValue))"), true)
        case .cancelled?:
            return (r("cancelled", "요청이 끊김"), false)
        default:
            return (r("unreachable", "연결 오류(\(u.map { "\($0.code.rawValue)" } ?? String(describing: type(of: e))))"), true)
        }
    }

    /// 본문에서 서버 code 를 못 읽었을 때 HTTP 상태로 정한다(계약 §2-3)
    static func codeForHttp(_ http: Int) -> String {
        switch http {
        case 400, 413, 422: return "bad_args"
        case 401: return "auth"
        case 403: return "not_allowed"
        case 404: return "unreachable"          // 라우트가 없다 = 주소가 틀렸거나 서버가 아직 배포 전
        case 408, 504: return "timeout"
        case 502: return "unreachable"          // 역방향 프록시 뒤 서버가 꺼져 있으면 502 가 본문 없이 온다
        case 503: return "not_configured"
        default: return http >= 500 ? "server_error" : "exec_failed"
        }
    }

    /// HTTP 상태 + 본문 → 응답. 성공 `{ok:true, data}` → data(객체가 아니면 감싼다: 배열 = {items:[…]}, 그 밖 = {value:…}).
    /// `replay:true` 면 data 에 `replay:true`. wrapWhole(health) 면 응답 객체 전체가 data.
    /// 실패 `{ok:false, error:{code, message}}` → 그 code·message, data 는 그대로 넘긴다(need_confirm 은 data 에 확인 문구·confirmToken)
    static func parse(_ http: Int, _ body: Data, wrapWhole: Bool = false) -> RemoteReply {
        guard let json = JX.parse(body) else {
            let c = (200...299).contains(http) ? "exec_failed" : codeForHttp(http)
            return RemoteReply(ok: false, data: nil, code: c, message: "HTTP \(http) — 응답을 읽지 못함")
        }
        let ok = JX.b(json, "ok")
        if (200...299).contains(http) && ok {
            if wrapWhole { return RemoteReply(ok: true, data: json, code: nil, message: nil) }
            var data: JSON
            switch json["data"] {
            case let d as JSON: data = d
            case let a as [Any]: data = ["items": a]
            case nil, is NSNull: data = [:]
            case let v?: data = ["value": v]
            }
            if JX.b(json, "replay") { data["replay"] = true }
            return RemoteReply(ok: true, data: data, code: nil, message: nil)
        }
        let err = json["error"] as? JSON
        let code = JX.opt(err, "code") ?? JX.opt(json, "code") ?? ((200...299).contains(http) ? "exec_failed" : codeForHttp(http))
        let message = JX.opt(err, "message") ?? (json["error"] as? String).flatMap { $0.xTrim.isEmpty ? nil : $0 } ?? JX.opt(json, "message") ?? "HTTP \(http)"
        return RemoteReply(ok: false, data: json["data"] as? JSON, code: code, message: message)
    }

    /// X-File-Name — 영문·숫자·-._* 밖은 전부 %XX(자바 URLEncoder 와 같고 공백은 %20)
    static func percent(_ s: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._*")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file"
    }
}

// MARK: - 한국 시간

enum KST {
    static let tz = TimeZone(identifier: "Asia/Seoul")!
    static let cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = tz; c.locale = Locale(identifier: "ko_KR"); return c }()
    static let KDAYS = ["일", "월", "화", "수", "목", "금", "토"]

    /// 날짜만(한국 날짜)
    struct Day: Comparable, Hashable, CustomStringConvertible {
        var y: Int, m: Int, d: Int
        var date: Date { KST.cal.date(from: DateComponents(year: y, month: m, day: d))! }
        var description: String { String(format: "%04d-%02d-%02d", y, m, d) }
        var weekday: Int { KST.cal.component(.weekday, from: date) }   // 1 = 일요일
        func plus(_ n: Int) -> Day { KST.day(of: KST.cal.date(byAdding: .day, value: n, to: date)!) }
        static func < (a: Day, b: Day) -> Bool { (a.y, a.m, a.d) < (b.y, b.m, b.d) }
    }

    static func day(of t: Date) -> Day { let c = cal.dateComponents([.year, .month, .day], from: t); return Day(y: c.year!, m: c.month!, d: c.day!) }
    static func today() -> Day { day(of: Date()) }

    static func parseDate(_ raw: String) -> Day? {
        let s = raw.xTrim
        guard let g = RX.groups(s, "^(\\d{4})-(\\d{2})-(\\d{2})$"), let y = Int(g[1]), let m = Int(g[2]), let d = Int(g[3]) else { return nil }
        guard let dt = cal.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
        let back = day(of: dt)
        return back == Day(y: y, m: m, d: d) ? back : nil   // 2월 30일 같은 날짜는 거른다
    }

    private static func fmt(_ p: String, _ tz: TimeZone = KST.tz) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = p; return f
    }
    private static let isoFrac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
    private static let offsetFormats = ["yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"].map { fmt($0) }
    private static let localFormats = ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss.SSS"].map { fmt($0) }
    private static let rfcFormats = ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z"].map { fmt($0) }

    /// 시각 하나 — ISO(오프셋·Z·없음=KST)·epoch ms/초·메일 날짜(RFC 2822). 날짜만이면 nil(→ parseDate)
    static func parseTime(_ raw: String) -> Date? {
        let s = raw.xTrim
        if s.isEmpty || parseDate(s) != nil || RX.full(s, "\\d{4}-\\d{2}-\\d{2}") { return nil }
        if let n = Int64(s) { return Date(timeIntervalSince1970: n < 100_000_000_000 ? Double(n) : Double(n) / 1000) }
        if let d = isoFrac.date(from: s) ?? iso.date(from: s) { return d }
        for f in offsetFormats { if let d = f.date(from: s) { return d } }
        let local = s.replacingOccurrences(of: " ", with: "T")
        for f in localFormats { if let d = f.date(from: local) { return d } }
        let t = RX.replace(s, "\\s*\\([^)]*\\)\\s*$", "")
        for f in rfcFormats { if let d = f.date(from: t) { return d } }
        return nil
    }

    static func hm24(_ t: Date) -> String { let c = cal.dateComponents([.hour, .minute], from: t); return String(format: "%02d:%02d", c.hour!, c.minute!) }
    static func hour(_ t: Date) -> Int { cal.component(.hour, from: t) }
    /// 오후 3:00 — 확인 창용
    static func ampm(_ t: Date) -> String {
        let c = cal.dateComponents([.hour, .minute], from: t)
        let h = c.hour! % 12
        return (c.hour! < 12 ? "오전 " : "오후 ") + String(format: "%d:%02d", h == 0 ? 12 : h, c.minute!)
    }
    /// 9/28(월) — 올해가 아니면 2027/1/4(월)
    static func label(_ d: Day) -> String { (d.y != today().y ? "\(d.y)/" : "") + "\(d.m)/\(d.d)(\(KDAYS[d.weekday - 1]))" }
    /// 서버에 보낼 ISO KST(+09:00)
    static func isoOut(_ t: Date) -> String { fmt("yyyy-MM-dd'T'HH:mm:ssxxx").string(from: t) }

    /// 시스템 프롬프트용 지금 시각 — 모델은 오늘 날짜를 모른다
    static func nowLine() -> String {
        let n = Date(), d = day(of: n)
        return "지금: \(d)(\(KDAYS[d.weekday - 1])) \(hm24(n)) (한국 시간)"
    }
}

// MARK: - 실행별 기억 · 단계 요약 창구

/// 한 실행(runId) 안에서만 쓰는 기억 — 안드로이드 Agent 의 declinedSettings·assistantConfirmIds·seenEvents·assistantCalls 자리.
/// ToolPack 은 실행마다 새로 안 만들어지므로 runId 로 나눠 둔다(최근 8개 실행만)
final class RunMemo {
    var declined = Set<String>()
    var declinedRetries = 0
    var confirmIds: [String: String] = [:]
    var seenEvents: [String: JSON] = [:]
    var calls: [String] = []
    let lock = NSLock()
    func with<T>(_ f: (RunMemo) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(self) }
}

enum RemoteTools {
    private static let lock = NSLock()
    private static var memos: [(String, RunMemo)] = []
    private static var depths: [String: Int] = [:]

    static func memo(_ runId: String) -> RunMemo {
        lock.lock(); defer { lock.unlock() }
        if let m = memos.first(where: { $0.0 == runId })?.1 { return m }
        let m = RunMemo()
        memos.append((runId, m))
        if memos.count > 8 { memos.removeFirst(memos.count - 8) }
        return m
    }

    /// 자동 이어가기 실행의 사슬 깊이 — JobWatcher 가 start 직전에 방별로 적고, 그 실행의 run·claude_task 가 읽는다(계약 INPUTS §5)
    static func setChainDepth(_ room: String, _ d: Int) { lock.lock(); depths[room] = d; lock.unlock() }
    static func chainDepth(_ room: String, request: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return request.hasPrefix("↳ 이어서:") ? (depths[room] ?? 0) : 0
    }

    /// 단계 줄 요약(steps.summary) — Agent 가 원격 도구 결과마다 부른다. 원격 도구가 아니면 nil
    static func summarize(_ name: String, _ args: JSON, outcome: String) -> String? {
        if AssistantPack.NAMES.contains(name) { return AssistantPack.summarize(name, args, outcome) }
        if OaiPack.NAMES.contains(name) { return OaiPack.summarize(name, args, outcome) }
        if CapPack.NAMES.contains(name) { return CapPack.summarize(name, args, outcome) }
        return nil
    }

    /// 실행 중 상태 문구. 원격 도구가 아니면 nil
    static func status(_ name: String) -> String? {
        if AssistantPack.NAMES.contains(name) { return AssistantPack.status(name) }
        if OaiPack.NAMES.contains(name) { return OaiPack.status(name) }
        if CapPack.NAMES.contains(name) { return CapPack.status(name) }
        return nil
    }

    /// 원격 도구 이름 전부(화면을 안 쓰는 도구 — Agent 의 NO_SCREEN·REMOTE 판정)
    static var allNames: Set<String> { AssistantPack.NAMES.union(OaiPack.NAMES).union(CapPack.NAMES) }

    /// 결과 불명 판정 — 쓰기·실행 요청이 닿은 뒤 끊김·시간 초과로 끝났다(안드로이드 Agent.uncertain)
    static func uncertain(_ r: RemoteReply) -> Bool {
        let m = r.message ?? ""
        if m.contains("실행 안 함") { return false }
        return ["timeout", "cancelled", "unreachable", "server_error"].contains(r.code ?? "") || m.contains("불명") ||
            (r.code == "exec_failed" && m.hasPrefix("요청 실패("))
    }

    /// 비서 서버 실패 → 모델이 읽을 사유(계약 §3-1). 「실패: 」 머리는 부르는 쪽이 붙인다
    static func failText(_ r: RemoteReply) -> String {
        switch r.code {
        case "tt_auth_expired": return "캘린더 연동 인증 만료 — 홈 서버에서 캘린더 인증을 새로 고쳐야 함"
        case "not_allowed": return "\(r.message ?? "시험 제한") — 시험 제한이라 보내지 않았다 — 다시 시도하지 말고 finish"
        case "auth": return "홈 비서 토큰이 맞지 않다(설정 › 홈 비서) — finish 로 알릴 것"
        case "not_configured": return "홈맥에 폰 연결이 설정되지 않았다(PHONE_API_TOKEN 없음) — finish 로 알릴 것"
        case "timeout": return "홈맥 응답 시간 초과" + (r.message.map { " (\($0))" } ?? "")
        default: return (r.code ?? "unknown") + (r.message.map { " — " + $0.xTake(200) } ?? "")
        }
    }

    /// 같은 조회 반복 감시(안드로이드 Agent: 조회형 원격 도구는 화면 감시를 안 타 HARD_CAP 까지 갔다 — 리뷰 runtime#6)
    static func repeatGuard(_ ctx: ToolContext, _ name: String, key: String, kind: String) -> String? {
        let m = memo(ctx.runId)
        let n: Int = m.with { mm in
            mm.calls.append(key)
            return mm.calls.suffix(10).filter { $0 == key }.count
        }
        guard n >= 3 else { return nil }
        ctx.trace(["type": "guard", "data": ["key": key.xTake(80), "count": n, "kind": kind]])
        return "\n⚠️ 같은 조회를 최근 \(n)번 했다 — 결과는 위와 같다. 다시 부르지 말고 그 결과로 답하거나 finish 할 것."
    }

    /// 실행이 아직 도는가(비동기 감시가 볼 때)
    @MainActor static func isRunning(room: String) -> Bool { RunState.shared.busy && RunState.shared.roomId == room }

    /// 비서 토큰(키체인). DEBUG 빌드는 시뮬레이터 시험용 환경변수 FA_ASSISTANT_TOKEN 을 처음 한 번 키체인에 옮긴다(값은 로그에 안 남긴다)
    static func assistantToken() -> String {
        #if DEBUG
        if let t = ProcessInfo.processInfo.environment["FA_ASSISTANT_TOKEN"], !t.isEmpty, Secrets.get(.assistantToken) != t {
            Secrets.set(.assistantToken, t)
        }
        #endif
        return Secrets.get(.assistantToken) ?? ""
    }
}

// MARK: - 도구 스키마 도우미(OpenAI function 형식)

enum Schema {
    static func fn(_ name: String, _ desc: String, _ props: JSON = [:], _ required: [String] = []) -> JSON {
        ["type": "function", "function": ["name": name, "description": desc,
                                          "parameters": ["type": "object", "properties": props, "required": required] as JSON] as JSON]
    }
    static func p(_ type: String, _ desc: String) -> JSON { ["type": type, "description": desc] }
    static func names(_ tools: [JSON]) -> Set<String> { Set(tools.compactMap { ($0["function"] as? JSON)?["name"] as? String }) }
}
