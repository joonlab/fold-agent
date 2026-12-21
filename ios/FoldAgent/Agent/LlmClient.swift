import Foundation

/// OpenAI 호환 /chat/completions 클라이언트 — 공급자 교체 지점(안드로이드 LlmClient.kt 그대로).
/// 사설망의 OpenAI 호환 프록시처럼 키가 필요 없는 주소도 있어, 키가 없으면 Authorization 헤더를 보내지 않는다.
/// 프록시는 부하 시 일시적 5xx 를 낸다(개구리 퀘스트 실측) → 일시적 오류만 다시 보낸다(최대 3번).
final class LlmClient: LLM {
    static let shared = LlmClient()

    /// 스트림 조각 사이 침묵 상한 — 이만큼 아무것도 안 오면 끊고 다시 보낸다
    static let STALL_SEC: TimeInterval = 45
    /// 한 호출 전체 상한 — 실측: md 문서+메일 한 호출 165초·3,368토큰(2026-10-01)
    static let TOTAL_SEC: TimeInterval = 420
    /// 스트리밍을 못 받는 엔드포인트일 때 한 번에 받기 시한
    static let NONSTREAM_SEC: TimeInterval = 180

    enum Failure: Error, LocalizedError {
        case http(Int, String), retryable(String), streamUnsupported(String), truncated, total, notJSON(String)
        var errorDescription: String? {
            switch self {
            case .http(let c, let t): return "HTTP \(c) \(t)"
            case .retryable(let t): return t
            case .streamUnsupported(let t): return "stream 미지원 \(t)"
            case .truncated: return "unexpected end of stream"
            case .total: return "전체 \(Int(LlmClient.TOTAL_SEC))초 초과"
            case .notJSON(let t): return "응답이 JSON 아님 \(t)"
            }
        }
    }

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = LlmClient.STALL_SEC          // 조각 사이 침묵 상한
        c.timeoutIntervalForResource = LlmClient.TOTAL_SEC + 15
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    private func request(_ path: String, _ body: JSON, timeout: TimeInterval) -> URLRequest {
        var r = URLRequest(url: URL(string: Prefs.base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path)!)
        r.httpMethod = "POST"
        r.timeoutInterval = timeout
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let k = Secrets.get(.llmKey), !k.isEmpty { r.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        r.httpBody = jsonString(body).data(using: .utf8)
        return r
    }

    private static func transient(_ e: Error) -> Bool {
        if case Failure.retryable = e { return true }
        if case Failure.truncated = e { return true }
        if let u = e as? URLError {
            return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed].contains(u.code)
        }
        return false
    }

    /// 응답 전체(choices[0].message · usage) — 스트리밍(SSE)으로 받아 non-stream 과 같은 모양으로 조립한다.
    /// 왜 스트리밍인가(2026-09-30): 모델이 문서 전체를 도구 인자로 쓰면 60~99초가 걸리는데 한 번에 받던 호출은 60초에서 끊고
    /// 같은 요청을 세 번 다 버렸다. 스트리밍은 글자가 오는 동안 끊지 않고 45초 침묵일 때만 끊는다.
    /// - onProgress: 받은 출력 글자 수(도구 인자 포함)
    func chat(messages: [JSON], tools: [JSON], model: String? = nil, onProgress: @escaping (Int) -> Void = { _ in },
              onRetry: @escaping (String) -> Void = { _ in }) async throws -> JSON {
        let body: JSON = ["model": model ?? Prefs.model, "messages": messages, "tools": tools]
        var last: Error?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                return try await postChatStream(body, onProgress: onProgress)
            } catch Failure.streamUnsupported {
                return try await postJSON("/chat/completions", body, timeout: Self.NONSTREAM_SEC)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if !Self.transient(error) { throw error }
                last = error
                if attempt < 2 {
                    onRetry("모델 응답이 끊겨 다시 시도 중… (\(attempt + 1)/2)")
                    await sleepMs(1500)
                }
            }
        }
        throw last ?? Failure.truncated
    }

    /// SSE 조각(delta)을 content·tool_calls(index 별 id·name·arguments 이어 붙이기)·usage 로 모은다
    private func postChatStream(_ body: JSON, onProgress: @escaping (Int) -> Void) async throws -> JSON {
        var b = body; b["stream"] = true; b["stream_options"] = ["include_usage": true]
        let req = request("/chat/completions", b, timeout: Self.STALL_SEC)
        let t0 = Date()
        let (bytes, resp) = try await session.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(code) {
            var t = ""
            for try await line in bytes.lines { t += line; if t.count > 400 { break } }
            if code >= 500 { throw Failure.retryable("HTTP \(code) \(t.take(200))") }
            if code == 400 && t.lowercased().contains("stream") { throw Failure.streamUnsupported(t.take(200)) }
            throw Failure.http(code, t.take(300))
        }
        let ctype = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
        if !ctype.contains("event-stream") {
            // 스트림을 무시하고 통째로 준 경우 — 그대로 쓴다
            var t = ""
            for try await line in bytes.lines { t += line + "\n" }
            guard let j = jsonParse(t) as? JSON else { throw Failure.notJSON(t.take(200)) }
            return j
        }
        var content = ""
        var calls: [Int: (id: String, name: String, args: String)] = [:]
        var usage: Any = NSNull()
        var finish: String?
        var chars = 0, lastReport = Date.distantPast, done = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if Date().timeIntervalSince(t0) > Self.TOTAL_SEC { throw Failure.total }
            guard line.hasPrefix("data:") else { continue }
            let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if data == "[DONE]" { done = true; break }
            guard let ev = jsonParse(data) as? JSON else { continue }
            if let u = ev["usage"] as? JSON { usage = u }
            guard let ch = (ev["choices"] as? [JSON])?.first else { continue }
            if let f = ch["finish_reason"] as? String, !f.isEmpty { finish = f }
            guard let d = ch["delta"] as? JSON else { continue }
            if let c = d["content"] as? String { content += c; chars += c.count }
            for tc in (d["tool_calls"] as? [JSON]) ?? [] {
                let idx = tc.i("index", 0)
                var slot = calls[idx] ?? ("", "", "")
                if let id = tc["id"] as? String, !id.isEmpty { slot.id = id }
                if let f = tc["function"] as? JSON {
                    if let n = f["name"] as? String, !n.isEmpty { slot.name += n }
                    if let a = f["arguments"] as? String { slot.args += a; chars += a.count }
                }
                calls[idx] = slot
            }
            if Date().timeIntervalSince(lastReport) > 1.5 { lastReport = Date(); onProgress(chars) }
        }
        // [DONE] 없이 끊겼는데 끝(finish_reason)도 못 받았으면 잘린 응답이다 — 반쪽 도구 인자로 실행하지 않는다
        if !done && finish == nil { throw Failure.truncated }
        var msg: JSON = ["role": "assistant", "content": content.isEmpty ? NSNull() : content]
        if !calls.isEmpty {
            msg["tool_calls"] = calls.keys.sorted().map { k -> JSON in
                let c = calls[k]!
                return ["id": c.id, "type": "function", "function": ["name": c.name, "arguments": c.args] as JSON]
            }
        }
        return ["choices": [["index": 0, "message": msg, "finish_reason": finish ?? "stop"] as JSON], "usage": usage]
    }

    private func postJSON(_ path: String, _ body: JSON, timeout: TimeInterval) async throws -> JSON {
        let (d, resp) = try await session.data(for: request(path, body, timeout: timeout))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let t = String(data: d, encoding: .utf8) ?? ""
        if code >= 500 { throw Failure.retryable("HTTP \(code) \(t.take(200))") }
        if !(200..<300).contains(code) { throw Failure.http(code, t.take(300)) }
        guard let j = jsonParse(t) as? JSON else { throw Failure.notJSON(t.take(200)) }
        return j
    }

    struct JsonReply { let parsed: JSON?; let raw: String; let usage: Any }

    /// 도구 없이 JSON 한 개를 받는 호출(재계획용). 재시도 없음 — 늦으면 부르는 쪽이 다른 모델로 한 번 더 부른다.
    /// response_format 은 프록시가 받는지 몰라 넣지 않고, 응답 글에서 첫 { … } 를 꺼내 파싱한다.
    func chatJson(messages: [JSON], model: String, timeout: TimeInterval) async throws -> JsonReply {
        let resp = try await postJSON("/chat/completions", ["model": model, "messages": messages], timeout: timeout)
        let text = (((resp["choices"] as? [JSON])?.first?["message"] as? JSON)?["content"] as? String) ?? ""
        return JsonReply(parsed: Self.firstJsonObject(text), raw: text, usage: resp["usage"] ?? NSNull())
    }

    /// 이미지 + 질문 → 답(글). 프록시는 /chat/completions 에 이미지를 못 받으므로 /responses + stream(SSE)로 보낸다
    func vision(_ question: String, jpegsBase64: [String], model: String? = nil) async throws -> String {
        var content: [JSON] = [["type": "input_text", "text": question]]
        for j in jpegsBase64 { content.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(j)"]) }
        let body: JSON = ["model": model ?? Prefs.model, "stream": true, "input": [["role": "user", "content": content] as JSON]]
        var last: Error?
        for _ in 0..<2 {
            do { return try await postSse(body) } catch Failure.retryable(let m) { last = Failure.retryable(m); await sleepMs(1200) }
        }
        throw last ?? Failure.truncated
    }

    private func postSse(_ body: JSON) async throws -> String {
        let (bytes, resp) = try await session.bytes(for: request("/responses", body, timeout: 90))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(code) {
            var t = ""
            for try await line in bytes.lines { t += line; if t.count > 400 { break } }
            if code >= 500 { throw Failure.retryable("HTTP \(code) \(t.take(200))") }
            throw Failure.http(code, t.take(300))
        }
        var sb = ""
        for try await line in bytes.lines where line.hasPrefix("data:") {
            guard let ev = jsonParse(String(line.dropFirst(5)).trimmed) as? JSON else { continue }
            if ev.s("type") == "response.output_text.delta" { sb += ev.s("delta") }
        }
        return sb.trimmed
    }

    // MARK: LLM 프로토콜 — 제목 짓기·맡긴 일 요약(Remote 갈래)이 쓴다

    func text(system: String, user: String, model: String?, timeout: TimeInterval) async throws -> String {
        let body: JSON = ["model": model ?? Prefs.model, "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        let resp = try await postJSON("/chat/completions", body, timeout: timeout)
        return ((((resp["choices"] as? [JSON])?.first?["message"] as? JSON)?["content"] as? String) ?? "").trimmed
    }

    /// 글 속 첫 번째 완결된 { … } 를 JSON 으로 — 코드펜스·앞뒤 설명이 붙어도 된다. 문자열 안의 괄호는 세지 않는다
    static func firstJsonObject(_ text: String) -> JSON? {
        let ch = Array(text)
        var from = ch.firstIndex(of: "{")
        while let f = from {
            var depth = 0, inStr = false, esc = false
            var i = f
            while i < ch.count {
                let c = ch[i]
                if inStr {
                    if esc { esc = false } else if c == "\\" { esc = true } else if c == "\"" { inStr = false }
                } else if c == "\"" { inStr = true }
                else if c == "{" { depth += 1 }
                else if c == "}" {
                    depth -= 1
                    if depth == 0 {
                        if let j = jsonParse(String(ch[f...i])) as? JSON { return j }
                        break
                    }
                }
                i += 1
            }
            from = ch[(f + 1)...].firstIndex(of: "{")
        }
        return nil
    }
}
