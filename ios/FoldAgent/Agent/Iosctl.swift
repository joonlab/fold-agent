import Foundation

/// 같은 iPad 안의 iosctl 조작 서버(XCUITest 러너) 클라이언트 — 안드로이드 접근성 서비스 자리.
/// `POST {iosctlBase}/cmd` JSON {"op":…}, 헤더 X-Iosctl-Token(키체인 · 맥 `iosctl ipad pair` 가 foldagent://pair?t=… 로 넣는다).
/// 401 → RunState.server = .unauthorized · 연결 거부 → .down. 토큰은 어디에도 찍지 않는다(끝 4자만).
/// 서버는 명령을 한 번에 하나씩 처리한다 — 무거운 tree 가 오래 걸리면 뒤 명령도 그만큼 기다린다(카톡 대화방 실측).
final class Iosctl {
    static let shared = Iosctl()

    struct Reply {
        var ok: Bool
        var json: JSON
        var status: Int
        var data: Data?
        /// 모델에게 보일 짧은 실패 이유(성공이면 nil)
        var error: String?
        var alerts: [String] { json.strings("alertsOpen") }
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 60
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    private var base: String { Prefs.iosctlBase.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    /// 명령 하나. timeout 은 그 명령의 상한(초) — tree 는 8초(무거운 화면 판정)
    func cmd(_ op: String, _ args: JSON = [:], timeout: TimeInterval = 40) async -> Reply {
        var body = args; body["op"] = op
        var r = URLRequest(url: URL(string: base + "/cmd")!)
        r.httpMethod = "POST"
        r.timeoutInterval = timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let token = Secrets.get(.iosctlToken)
        if let token, !token.isEmpty { r.setValue(token, forHTTPHeaderField: "X-Iosctl-Token") }
        r.httpBody = jsonString(body).data(using: .utf8)
        do {
            let (d, resp) = try await session.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ctype = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
            if code == 401 {
                runState { $0.server = (token?.isEmpty ?? true) ? .noToken : .unauthorized }
                return Reply(ok: false, json: [:], status: 401, data: nil,
                             error: (token?.isEmpty ?? true) ? "조작 서버 토큰 없음 — 맥에서 `iosctl ipad pair` 를 해야 한다" : "조작 서버가 토큰을 거부함(맥에서 serve 를 다시 띄웠으면 `iosctl ipad pair` 다시)")
            }
            if !ctype.hasPrefix("application/json") {
                return Reply(ok: (200..<300).contains(code), json: [:], status: code, data: d, error: (200..<300).contains(code) ? nil : "HTTP \(code)")
            }
            let j = (try? JSONSerialization.jsonObject(with: d)) as? JSON ?? [:]
            let ok = (200..<300).contains(code) && j.b("ok", true)
            return Reply(ok: ok, json: j, status: code, data: nil, error: ok ? nil : (j.s("error").ifBlank("HTTP \(code)")).take(300))
        } catch {
            let u = error as? URLError
            if let u, [.cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost].contains(u.code) {
                runState { $0.server = .down("연결 안 됨") }
                return Reply(ok: false, json: [:], status: 0, data: nil, error: "조작 서버 연결 안 됨(맥에서 `iosctl ipad serve` 가 떠 있어야 한다)")
            }
            if u?.code == .timedOut {
                return Reply(ok: false, json: [:], status: 0, data: nil, error: "조작 서버 응답 없음(\(Int(timeout))초)")
            }
            if error is CancellationError || u?.code == .cancelled {
                return Reply(ok: false, json: [:], status: 0, data: nil, error: "취소됨")
            }
            return Reply(ok: false, json: [:], status: 0, data: nil, error: "조작 서버 오류: \(error.localizedDescription.take(120))")
        }
    }

    /// /ping — 인증 없이 서버·버전만
    func ping() async -> (ok: Bool, version: String, error: String?) {
        var r = URLRequest(url: URL(string: base + "/ping")!)
        r.timeoutInterval = 4
        do {
            let (d, _) = try await session.data(for: r)
            let j = (try? JSONSerialization.jsonObject(with: d)) as? JSON ?? [:]
            return (j.b("ok"), j.s("version"), nil)
        } catch {
            return (false, "", error.localizedDescription)
        }
    }

    /// 화면 JPEG. max = 긴 변 픽셀(0 = 원본 크기)
    func shot(max: Int = 1024, quality: Double = 0.7) async -> Data? {
        var a: JSON = ["format": "jpeg", "quality": quality]
        if max > 0 { a["max"] = max }
        let r = await cmd("shot", a, timeout: 30)
        guard let d = r.data, !d.isEmpty else { return nil }
        return d
    }
}
