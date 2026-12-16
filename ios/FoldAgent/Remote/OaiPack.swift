import Foundation
import UIKit

/// 직접 도구 — 직접 도구 주소(Prefs.oaiToolBase, 비우면 LLM 주소) `/v1/responses` 에 Prefs.oaiToolModel 로 부른다.
/// 빌트인 툴을 지우는 프록시를 거치면 검색·그림이 조용히 안 돈다(2026-11-04) — 그때는 빌트인 툴을 살려 두는 주소를 따로 준다. 계약 docs/server-contract/CONTRACT.md §1-1·§1-3.
/// 안드로이드 OaiTools.kt 그대로.
///
///   - 반환 = 모델이 읽을 결과 글. 실패는 「실패: 」로 시작. 사용자가 멈췄으면 정확히 「사용자가 멈춤」.
///   - 정지: ctx.isCancelled 를 요청 중에도 200ms 마다 보고 연결을 끊는다.
///   - 첨부: 만든 그림·출처 링크는 ctx.addAttachment 로. 결과 글에 첨부를 지어 넣지 않는다.
///   - 시한: web_search·read_url 60초, image_gen 150초. SSE 한 줄이 길다(그림 base64 ~1.1MB).
///   - `stream:true`, `tool_choice` 는 보내지 않는다. 키·토큰은 로그·결과에 넣지 않는다.
final class OaiPack: ToolPack {
    private static func fn(_ name: String, _ desc: String, _ props: JSON = [:], _ required: [String] = []) -> JSON { Schema.fn(name, desc, props, required) }
    private static func p(_ type: String, _ desc: String) -> JSON { Schema.p(type, desc) }

    static let TOOLS: [JSON] = [
        fn("web_search", "웹을 검색해 답과 출처를 가져온다(브라우저 앱을 열지 않는다). 최신 정보·뉴스·장소·가격처럼 네가 모르거나 바뀌는 것은 지어내지 말고 이것으로 찾는다. " +
           "출처 링크는 채팅에 자동으로 붙는다", [
            "query": p("string", "검색할 말(한국어 가능)"),
            "detail": ["type": "string", "enum": ["짧게", "자세히"], "description": "답 길이(기본 짧게)"] as JSON], ["query"]),
        fn("read_url", "링크(URL) 하나를 열어 내용을 요약하거나 필요한 부분만 뽑는다(브라우저 앱을 열지 않는다). 사용자가 준 링크의 「핵심만」「요약」 요청에 쓴다", [
            "url": p("string", "읽을 주소(http·https)"),
            "question": p("string", "무엇을 뽑을지(선택, 없으면 핵심 요약)")], ["url"]),
        fn("image_gen", "그림을 새로 그리거나 사진을 고친다. 만든 그림은 앱의 그림 폴더에 FoldAgent_gen_… 이름으로 저장되고 채팅에 붙는다(채팅의 공유 버튼으로 사진 앱 저장·보내기)", [
            "prompt": p("string", "무엇을 그릴지·어떻게 고칠지(자세할수록 좋다)"),
            "from": p("string", "고칠 사진(선택): 우리 앱이 만든 FoldAgent_ 로 시작하는 이름, 받은 파일 id, 또는 \"screen\" = 지금 조작 중인 앱 화면"),
            "size": ["type": "string", "enum": ["square", "portrait", "landscape"], "description": "크기(기본 square)"] as JSON], ["prompt"]),
    ]
    static let NAMES: Set<String> = Schema.names(TOOLS)

    static let PROMPT = """
    ## 웹·그림 도구(iPad 화면을 쓰지 않는다)
    - 최신 정보·장소·가격·뉴스처럼 바뀌거나 네가 확실히 모르는 것은 web_search 로 찾는다. 지어내지 않는다. 브라우저 앱을 열어 검색하지 않는다.
    - 사용자가 준 링크의 내용은 read_url 로 읽는다.
    - 그림 그리기·사진 고치기는 image_gen. 만든 그림은 채팅에 붙는다 — 결과 글의 FoldAgent_ 이름을 다음 image_gen 의 from 에 그대로 쓸 수 있다.
    - 출처 링크·그림은 채팅에 자동으로 붙으니 finish 에 주소를 길게 읊지 않는다.
    """

    var names: Set<String> { Self.NAMES }
    var schemas: [JSON] { Self.TOOLS }
    /// 계약 ToolPack.summarize — 단계 줄 요약(안드로이드 summarize 그대로)
    func summarize(_ name: String, _ args: JSON, _ outcome: String) -> String? { Self.NAMES.contains(name) ? Self.summarize(name, args, outcome) : nil }
    var prompt: String { Self.PROMPT }

    /// image_gen from="screen" 용 — 지금 조작 중인 앱 화면 JPEG(Agent 갈래가 iosctl shot 으로 채운다). 없으면 그 경로는 실패로 알린다
    static var screenJPEG: (() async -> Data?)?

    static let STOPPED = "사용자가 멈춤"
    static let SEARCH_TIMEOUT: TimeInterval = 60
    static let IMAGE_TIMEOUT: TimeInterval = 150
    static let TEXT_MAX = 4000
    static let MAX_LINKS = 6
    static let EDIT_RAW_MAX = 4 * 1024 * 1024

    func call(_ name: String, _ args: JSON, _ ctx: ToolContext) async -> String {
        let t0 = Date()
        ctx.status(Self.status(name))
        let outcome: String
        if ctx.isCancelled { outcome = Self.STOPPED } else {
            switch name {
            case "web_search": outcome = await Self.webSearch(args, ctx)
            case "read_url": outcome = await Self.readUrl(args, ctx)
            case "image_gen": outcome = await Self.imageGen(args, ctx)
            default: outcome = "실패: 모르는 도구 \(name)"
            }
        }
        var traceArgs = args
        if let pr = args["prompt"] as? String { traceArgs["prompt"] = pr.xTake(80) }
        ctx.trace(["type": "oai", "data": ["tool": name, "ms": Int(Date().timeIntervalSince(t0) * 1000),
                                           "ok": !outcome.hasPrefix("실패") && !outcome.hasPrefix(Self.STOPPED), "args": traceArgs, "outcome": outcome.xTake(300)] as JSON])
        return outcome
    }

    // MARK: 도구별

    private static func webSearch(_ args: JSON, _ ctx: ToolContext) async -> String {
        let query = JX.s(args, "query").xTrim
        if query.isEmpty { return "실패: query 가 비었음" }
        let detail = JX.s(args, "detail") == "자세히"
        let ask = "오늘은 \(today())(한국 시간)이다. 웹을 검색해 아래 질문에 한국어로 답하라. " +
            (detail ? "자세히(항목별로, 20줄 이내). " : "짧게(3~5문장). ") +
            "날짜·가격·장소·시간처럼 바뀌는 정보는 검색 결과에 나온 것만 쓰고, 찾지 못한 것은 못 찾았다고 적는다. 출처를 인용하라.\n\n질문: \(query)"
        let r = await stream("web_search", request([inputText(ask)], ["type": "web_search"], lowEffort: true), SEARCH_TIMEOUT, ctx)
        if let s = stopText(r, SEARCH_TIMEOUT) { return s }
        if let e = r.error { return "실패: 웹 검색 오류 — \(e)" }
        let text = cleanText(r.finalText)
        if text.isEmpty { return "실패: 웹 검색 답이 비어 있음 — 다시 한 번만 시도하거나 finish 로 알릴 것" }
        let links = Array(r.links.prefix(MAX_LINKS))
        links.forEach { ctx.addAttachment(link($0.0, $0.1)) }
        return clip(text, TEXT_MAX) + (links.isEmpty ? "\n(출처 링크 없음)" : "\n출처 \(links.count)개(채팅에 링크로 붙음): " + links.map { hostOf($0.0) }.joined(separator: " · "))
    }

    private static func readUrl(_ args: JSON, _ ctx: ToolContext) async -> String {
        let url = JX.s(args, "url").xTrim
        let low = url.lowercased()
        if !(low.hasPrefix("https://") || low.hasPrefix("http://")) || hostOf(url).isEmpty { return "실패: http·https 주소가 아니다 — 「\(url)」" }
        let question = JX.s(args, "question").xTrim
        let ask = "아래 주소의 웹페이지를 직접 열어(web_search 로 이 주소를 연다) 읽고, 한국어로 " +
            (question.isEmpty ? "핵심만 5줄 이내로 요약하라." : "다음을 뽑아 답하라: \(question)") +
            " 페이지를 열 수 없거나 내용이 없으면 그렇다고 분명히 말하고 추측으로 채우지 말 것.\n\n주소: \(url)"
        let r = await stream("read_url", request([inputText(ask)], ["type": "web_search"], lowEffort: true), SEARCH_TIMEOUT, ctx)
        if let s = stopText(r, SEARCH_TIMEOUT) { return s }
        if let e = r.error { return "실패: 링크 읽기 오류 — \(e)" }
        let text = cleanText(r.finalText)
        if text.isEmpty { return "실패: 링크 내용을 받지 못함 — finish 로 알릴 것" }
        // 출처 = 그 URL(계약 §1-1). 인용 목록에 같은 주소가 있으면 그 제목을 쓴다
        let title = r.links.first { sameUrl($0.0, url) }?.1 ?? ""
        ctx.addAttachment(link(url, title))
        return clip(text, TEXT_MAX) + "\n(출처 링크가 채팅에 붙음: \(hostOf(url)))"
    }

    private static func imageGen(_ args: JSON, _ ctx: ToolContext) async -> String {
        let prompt = JX.s(args, "prompt").xTrim
        if prompt.isEmpty { return "실패: prompt 가 비었음" }
        let from = JX.opt(args, "from")
        var content: [JSON] = []
        if let from {
            let dataUrl: String
            if from.lowercased() == "screen" {
                guard let shot = screenJPEG else {
                    return "실패: 이 iPad 판은 아직 화면을 image_gen 에 넘기지 못함 — look 으로 본 내용을 prompt 에 적어 from 없이 그리거나 finish 로 알릴 것"
                }
                guard let d = await shot() else { return "실패: 지금 화면을 찍지 못함(조작 서버 연결 확인) — from 없이 그리거나 finish 로 알릴 것" }
                dataUrl = "data:image/jpeg;base64," + d.base64EncodedString()
            } else {
                switch ownImage(from) {
                case .found(let u): dataUrl = u
                case .missing(let recent):
                    return "실패: 고칠 사진 「\(from)」를 못 찾음 — 우리 앱 사진(최근): " + (recent.isEmpty ? "없음" : recent.prefix(10).joined(separator: " · ")) + " (정확한 이름으로 다시)"
                }
            }
            if ctx.isCancelled { return STOPPED }
            content.append(inputText("image_generation 도구로 첨부한 사진을 다음 요청대로 고쳐 새 그림을 만들어라. 글로 설명하지 말고 그림을 만든다.\n\n\(prompt)"))
            content.append(["type": "input_image", "image_url": dataUrl])
        } else {
            content.append(inputText("image_generation 도구로 다음 그림을 그려라. 글로 설명하지 말고 그림을 만든다.\n\n\(prompt)"))
        }
        let size: String
        switch JX.s(args, "size") { case "portrait": size = "1024x1536"; case "landscape": size = "1536x1024"; default: size = "1024x1024" }
        let r = await stream("image_gen", request(content, ["type": "image_generation", "size": size], lowEffort: false), IMAGE_TIMEOUT, ctx)
        // 시간 초과여도 그림이 이미 왔으면 저장한다(끝 이벤트만 늦은 경우). 정지는 정지 — 저장하지 않는다
        if r.stop == .cancel { return STOPPED }
        guard let b64 = r.images.last else {
            if let s = stopText(r, IMAGE_TIMEOUT) { return s }
            if let e = r.error { return "실패: 그림 생성 오류 — \(e)" }
            let said = cleanText(r.finalText)
            return "실패: 그림이 오지 않음" + (said.isEmpty ? "" : " — 모델 답: \(said.xTake(300))")
        }
        guard let bytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return "실패: 그림 데이터를 풀지 못함" }
        guard let (ext, mime) = imageKind(bytes) else { return "실패: 받은 그림 형식을 모름(\(bytes.count)바이트)" }
        let fileName = "FoldAgent_gen_\(AttachmentRules.stamp()).\(ext)"
        let dst = Paths.dir(AttachmentRules.IMAGES).appendingPathComponent(fileName)
        do { try AtomicFile.write(bytes, to: dst) } catch { return "실패: 그림을 저장하지 못함" }
        ctx.addAttachment(Attachment(kind: "image", title: fileName, url: nil, localPath: "\(AttachmentRules.IMAGES)/\(fileName)", mime: mime, size: bytes.count, jobId: nil))
        let said = cleanText(r.finalText).xTake(200)
        return "그림 저장: \(fileName) (채팅에 붙음 — 공유 버튼으로 사진 앱 저장·보내기)" + (from != nil ? " — 「\(from!.xTake(30))」를 고친 것" : "") +
            (said.isEmpty ? "" : "\n모델 설명: \(said)")
    }

    // MARK: /v1/responses SSE

    enum Stop { case none, cancel, timeout }

    /// 스트림 하나의 결과. images = image_generation_call.result(base64).
    /// 출처: cited = 답이 인용한 것(url_citation 주석 + 답 속 마크다운 링크) · sources = 검색이 본 페이지(web_search_call.action.sources)
    final class Out {
        var text = ""
        var doneText: String?
        var cited: [(String, String)] = []
        var sources: [(String, String)] = []
        var images: [String] = []
        var error: String?
        var stop = Stop.none
        var http = 0
        var bytes = 0
        var finalText: String { text.xTrim.isEmpty ? (doneText ?? "") : text }
        /// 첨부할 출처(url, 제목): 인용한 것이 있으면 그것만, 없으면 검색이 본 페이지
        var links: [(String, String)] {
            if cited.isEmpty { return sources }
            return cited.map { (u, t) in (u, t.isEmpty ? (sources.first { $0.0 == u }?.1 ?? "") : t) }
        }
    }

    private static func inputText(_ t: String) -> JSON { ["type": "input_text", "text": t] }

    /// tool_choice 는 보내지 않는다(계약 §1-1). reasoning.effort 는 검색만 low
    private static func request(_ content: [JSON], _ tool: JSON, lowEffort: Bool) -> JSON {
        var body: JSON = ["model": Prefs.oaiToolModel, "stream": true,
                          "input": [["type": "message", "role": "user", "content": content] as JSON], "tools": [tool]]
        if lowEffort { body["reasoning"] = ["effort": "low"] }
        // 검색이 본 페이지 목록 — 답이 인용을 안 달았을 때 출처로 쓴다(실측: 이걸 줘야 action.sources 에 url 이 온다)
        if JX.s(tool, "type") == "web_search" { body["include"] = ["web_search_call.action.sources"] }
        return body
    }

    /// POST `<oaiToolBase>/responses`(stream) 를 끝까지 읽는다. 정지·전체 시한은 감시가 200ms 마다 보고 끊는다.
    /// 요청·응답 본문·키는 로그에 남기지 않는다(도구·HTTP 상태·ms·바이트만)
    private static func stream(_ tag: String, _ body: JSON, _ timeout: TimeInterval, _ ctx: ToolContext) async -> Out {
        let out = Out()
        let t0 = Date()
        guard let url = URL(string: Prefs.oaiToolBase.xTrim.xTrimEnd("/") + "/responses"), let data = JX.data(body) else {
            out.error = "주소가 잘못됨 — 설정의 서버 주소 확인"; return out
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.httpBody = data
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let key = Secrets.get(.llmKey) ?? ""
        req.setValue("Bearer \(key.isEmpty ? "dummy" : key)", forHTTPHeaderField: "Authorization")
        let deadline = Date().addingTimeInterval(timeout)
        let work = Task { () throws -> Void in
            let (stream, resp) = try await AssistantClient.session.bytes(for: req)
            out.http = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if !(200...299).contains(out.http) {
                var raw = Data()
                for try await b in stream { raw.append(b); if raw.count > 8000 { break } }
                out.error = "HTTP \(out.http)" + (errMessage(raw).map { " — \($0.xTake(200))" } ?? "")
                return
            }
            // 이벤트마다 data: 한 줄이 JSON 하나다. 여러 줄로 나뉜 이벤트는 이어 붙여 풀릴 때까지 모은다
            var buf = ""
            for try await line in stream.lines {
                out.bytes += line.utf8.count
                guard line.hasPrefix("data:") else { continue }   // event:·id:·주석(:) 줄은 type 이 data 안에 있으니 버린다
                let piece = line.hasPrefix("data: ") ? String(line.dropFirst(6)) : String(line.dropFirst(5))
                buf = buf.isEmpty ? piece : buf + "\n" + piece
                if buf == "[DONE]" { buf = ""; continue }
                if let e = JX.parse(Data(buf.utf8)) { onEvent(out, e); buf = "" }
                else if buf.count > 4_000_000 { buf = "" }
            }
        }
        let watcher = Task {
            while !Task.isCancelled {
                if ctx.isCancelled { out.stop = .cancel; work.cancel(); return }
                if Date() >= deadline { out.stop = .timeout; work.cancel(); return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        do { try await work.value } catch {
            if out.stop == .none {
                let u = error as? URLError
                switch u?.code {
                case .timedOut?: out.error = "서버 응답 없음(시간 초과)"
                case .cannotFindHost?, .cannotConnectToHost?, .dnsLookupFailed?, .notConnectedToInternet?:
                    out.error = "서버에 연결 못 함(\(u!.code.rawValue)) — 네트워크·VPN 연결 확인"
                default: out.error = "연결 오류(\(u.map { "\($0.code.rawValue)" } ?? String(describing: type(of: error))))"
                }
            }
        }
        watcher.cancel()
        if out.stop == .none { collectTextLinks(out) }
        NSLog("FoldAgent oai %@ http=%d stop=%@ %dms %d자 링크%d 그림%d", tag, out.http, "\(out.stop)", Int(Date().timeIntervalSince(t0) * 1000), out.bytes, out.links.count, out.images.count)
        return out
    }

    /// SSE 이벤트 하나 — 계약 §1-1 · probe 실측 이벤트 이름
    private static func onEvent(_ out: Out, _ e: JSON) {
        switch JX.s(e, "type") {
        case "response.output_text.delta": out.text += JX.s(e, "delta")
        case "response.output_text.annotation.added": if let a = JX.obj(e, "annotation") { addCitation(out, a) }
        case "response.output_item.done":
            guard let item = JX.obj(e, "item") else { return }
            switch JX.s(item, "type") {
            case "image_generation_call":
                if let r = JX.opt(item, "result") { out.images.append(r) }
            case "web_search_call":
                if let a = JX.obj(item, "action") {
                    if let u = JX.opt(a, "url") { addLink(&out.sources, u, "") }   // open_page
                    // sources 에는 {type:"api", name:"oai-weather"} 같은 url 없는 항목도 온다 — addLink 가 버린다
                    for o in JX.objs(a, "sources") { addLink(&out.sources, JX.s(o, "url"), JX.s(o, "title")) }
                }
            case "message":
                var sb = ""
                for part in JX.objs(item, "content") {
                    if JX.s(part, "type") == "output_text" { sb += JX.s(part, "text") }
                    for an in JX.objs(part, "annotations") { addCitation(out, an) }
                }
                if !sb.xTrim.isEmpty { out.doneText = ((out.doneText ?? "") + sb).xTrim }
            default: break
            }
        case "response.failed", "response.incomplete":
            let resp = JX.obj(e, "response")
            out.error = JX.opt(JX.obj(resp, "error"), "message")
                ?? JX.opt(JX.obj(resp, "incomplete_details"), "reason").map { "중간에 끊김(\($0))" }
                ?? JX.s(e, "type")
        case "error":
            out.error = JX.opt(JX.obj(e, "error"), "message") ?? JX.opt(e, "message") ?? "오류 이벤트"
        default: break
        }
    }

    private static func addCitation(_ out: Out, _ a: JSON) {
        if JX.s(a, "type") == "url_citation" { addLink(&out.cited, JX.s(a, "url"), JX.s(a, "title")) }
    }

    /// 답 속 마크다운 링크 `[이름](url)` 을 인용으로 모은다 — 스트림을 다 읽은 뒤 한 번
    private static func collectTextLinks(_ out: Out) {
        for g in RX.all(out.finalText, "\\[([^\\]\\n]{0,200})]\\((https?://[^)\\s]+)\\)") { addLink(&out.cited, g[2], g[1]) }
    }

    /// 인용 url 을 모은다 — http·https 만, utm_source=openai 는 뗀다. 먼저 온 제목이 비었으면 뒤의 제목으로 채운다
    private static func addLink(_ into: inout [(String, String)], _ raw: String, _ title: String) {
        let url = stripUtm(raw.xTrim)
        let low = url.lowercased()
        if !(low.hasPrefix("https://") || low.hasPrefix("http://")) || hostOf(url).isEmpty { return }
        let t = title.xTrim == "null" ? "" : title.xTrim
        if let i = into.firstIndex(where: { $0.0 == url }) { if into[i].1.isEmpty && !t.isEmpty { into[i].1 = t } }
        else if into.count < 40 { into.append((url, t)) }
    }

    private static func stopText(_ r: Out, _ timeout: TimeInterval) -> String? {
        switch r.stop {
        case .cancel: return STOPPED
        case .timeout: return "실패: 시간 초과(\(Int(timeout))초) — 같은 요청을 곧바로 반복하지 말고 finish 로 알릴 것"
        case .none: return nil
        }
    }

    private static func errMessage(_ d: Data) -> String? {
        if let j = JX.parse(d) { return JX.opt(JX.obj(j, "error"), "message") ?? JX.opt(j, "message") }
        let t = (String(data: d, encoding: .utf8) ?? "").xTrim.xTake(200)
        return t.isEmpty || t.hasPrefix("<") ? nil : t
    }

    // MARK: 고칠 사진(우리 앱 파일만)

    enum Src { case found(String), missing([String]) }

    /// 우리 앱이 만든 그림(images/)·받은 파일 사본(inbox/)을 이름(또는 일부)·파일 id 로 찾아 data URL 로. 큰 사진은 긴 변 2048px JPEG 로 줄인다
    static func ownImage(_ key: String) -> Src {
        let fm = FileManager.default
        var all: [(String, URL)] = []
        for dir in [AttachmentRules.IMAGES, "inbox"] {
            let d = Paths.dir(dir)
            let names = (try? fm.contentsOfDirectory(atPath: d.path)) ?? []
            for n in names where !n.hasPrefix(".") { all.append((n, d.appendingPathComponent(n))) }
        }
        all.sort { AtomicFile.mtimeMs($0.1) > AtomicFile.mtimeMs($1.1) }
        func n(_ x: String) -> String { RX.replace(x.lowercased(), "[\\s_]+", "").xBeforeLast(".") }
        let k = n(key.xAfterLast("/"))
        guard let hit = all.first(where: { n($0.0) == k }) ?? all.first(where: { !k.isEmpty && n($0.0).contains(k) }),
              let bytes = try? Data(contentsOf: hit.1) else {
            return .missing(all.map { $0.0 }.filter { $0.hasPrefix("FoldAgent_") })
        }
        let mime = imageKind(bytes)?.1 ?? "image/jpeg"
        if bytes.count <= EDIT_RAW_MAX { return .found("data:\(mime);base64," + bytes.base64EncodedString()) }
        guard let img = UIImage(data: bytes), let small = resized(img, maxSide: 2048).jpegData(compressionQuality: 0.9) else {
            return .missing(all.map { $0.0 })
        }
        return .found("data:image/jpeg;base64," + small.base64EncodedString())
    }

    static func resized(_ img: UIImage, maxSide: CGFloat) -> UIImage {
        let w = img.size.width * img.scale, h = img.size.height * img.scale
        let s = maxSide / max(w, h)
        if s >= 1 { return img }
        let size = CGSize(width: floor(w * s), height: floor(h * s))
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
    }

    /// 바이트 머리로 형식을 본다 — 계약상 PNG 가 온다. 모르는 형식이면 nil
    static func imageKind(_ b: Data) -> (String, String)? {
        let h = [UInt8](b.prefix(12))
        if h.count > 8 && h[0] == 0x89 && h[1] == 0x50 && h[2] == 0x4E && h[3] == 0x47 { return ("png", "image/png") }
        if h.count > 3 && h[0] == 0xFF && h[1] == 0xD8 { return ("jpg", "image/jpeg") }
        if h.count >= 12 && String(bytes: h[0..<4], encoding: .ascii) == "RIFF" && String(bytes: h[8..<12], encoding: .ascii) == "WEBP" { return ("webp", "image/webp") }
        return nil
    }

    // MARK: 글 다듬기

    private static func link(_ url: String, _ title: String) -> Attachment {
        Attachment(kind: "link", title: title.xTrim.isEmpty ? hostOf(url) : title, url: url, localPath: nil, mime: nil, size: nil, jobId: nil)
    }

    /// 답 속 마크다운 인용 링크 `([제목](url))` 은 뺀다 — 출처는 첨부로 따로 붙는다
    static func cleanText(_ t: String) -> String {
        RX.replace(RX.replace(t, "\\s*\\(\\[[^\\]]*]\\(https?://[^)\\s]*\\)\\)", ""), "\\[([^\\]]*)]\\(https?://[^)\\s]*\\)", "$1").xTrim
    }

    private static func clip(_ t: String, _ max: Int) -> String { t.count <= max ? t : t.xTake(max) + "…(이하 생략)" }

    private static func stripUtm(_ u: String) -> String {
        guard let q = u.firstIndex(of: "?") else { return u }
        let rest = u[u.index(after: q)...]
        let hashAt = rest.firstIndex(of: "#")
        let query = hashAt.map { String(rest[..<$0]) } ?? String(rest)
        let kept = query.components(separatedBy: "&").filter { !$0.isEmpty && $0.lowercased() != "utm_source=openai" }
        return String(u[..<q]) + (kept.isEmpty ? "" : "?" + kept.joined(separator: "&")) + (hashAt.map { String(rest[$0...]) } ?? "")
    }

    static func hostOf(_ u: String) -> String {
        guard let h = URLComponents(string: u)?.host else { return "" }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    private static func sameUrl(_ a: String, _ b: String) -> Bool {
        stripUtm(a).xTrimEnd("/").lowercased() == stripUtm(b).xTrimEnd("/").lowercased()
    }

    private static func today() -> String { let d = KST.today(); return "\(d)(\(KST.KDAYS[d.weekday - 1]))" }

    // MARK: 기록·상태

    static func summarize(_ name: String, _ args: JSON, _ outcome: String) -> String {
        let head: String
        switch name {
        case "web_search": head = "「\(JX.s(args, "query").xTake(40))」"
        case "read_url": head = JX.s(args, "url").xTake(60)
        case "image_gen": head = (JX.s(args, "from").xTrim.isEmpty ? "" : "고침(\(JX.s(args, "from").xTake(30))) ") + "「\(JX.s(args, "prompt").xTake(30))」"
        default: head = jsonString(args).xTake(40)
        }
        return head + (outcome.hasPrefix("실패") ? " ✗" : "")
    }

    static func status(_ name: String) -> String {
        switch name {
        case "web_search": return "🔎 웹 검색 중…"
        case "read_url": return "🔗 링크 읽는 중…"
        case "image_gen": return "🎨 그림 그리는 중…(1~2분)"
        default: return "⏳ \(name)…"
        }
    }
}
