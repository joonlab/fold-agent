import Foundation
import UniformTypeIdentifiers

/// 턴 첨부(계약 cc-capabilities §1-3) — 저장 모양 `{kind:"image"|"file"|"link", title, url?, localPath?, mime?, size?, jobId?}`.
/// 안드로이드 records/Attachments.kt 의 parse·sanitize·summary·safeName 자리. iPad 판은 content uri 대신 Paths.files 기준 상대 경로(localPath).
///   images/  — 그린 그림·받은 이미지(FoldAgent_… 이름)
///   attach/  — 그 밖의 받은 파일(<작업·시각>__<원래 이름>)
///   inbox/   — 사용자가 보낸 파일 사본(화면 갈래가 넣는다)·업로드한 이미지 1600px 사본
enum AttachmentRules {
    static let MAX = 30
    static let IMAGES = "images"
    static let ATTACH = "attach"

    /// 저장된 배열 → 목록. 모양이 틀린 것은 버린다(최대 MAX). 안드로이드 기록의 uri(파일 이름)도 받는다
    static func parse(_ a: [Any]?) -> [Attachment] {
        guard let a else { return [] }
        var out: [Attachment] = []
        for x in a {
            guard let o = x as? JSON else { continue }
            let kind = JX.s(o, "kind")
            let url = JX.opt(o, "url")
            var local = JX.opt(o, "localPath")
            if local == nil, let u = JX.opt(o, "uri"), !u.hasPrefix("content://") {
                // 안드로이드 files/attach/<이름> 은 attach/<이름> 으로 본다
                local = u.contains("/") ? u : "\(ATTACH)/\(u)"
            }
            let ok: Bool
            switch kind {
            case "link": ok = url.map { $0.hasPrefix("https://") || $0.hasPrefix("http://") } ?? false
            case "image", "file": ok = local.map { safePath($0) } ?? false
            default: ok = false
            }
            if !ok { continue }
            let title = JX.opt(o, "title") ?? (url ?? local ?? "").xTrimEnd("/").xAfterLast("/")
            let size = JX.has(o, "size") ? JX.i64(o, "size", -1) : -1
            out.append(Attachment(kind: kind, title: title, url: url, localPath: local, mime: JX.opt(o, "mime"),
                                  size: size >= 0 ? Int(size) : nil, jobId: JX.opt(o, "jobId")))
            if out.count >= MAX { break }
        }
        return out
    }

    /// 턴 저장용 — 알려진 키만 남긴 사본
    static func sanitize(_ a: [Any]?) -> [JSON] { parse(a).map(toJson) }

    static func toJson(_ a: Attachment) -> JSON {
        var o: JSON = ["kind": a.kind, "title": a.title]
        if let u = a.url { o["url"] = u }
        if let l = a.localPath { o["localPath"] = l }
        if let m = a.mime { o["mime"] = m }
        if let s = a.size { o["size"] = s }
        if let j = a.jobId { o["jobId"] = j }
        return o
    }

    /// 다음 턴 맥락용 요약 한 줄 — 「이미지 1장: 이름 · 링크: 제목」(계약 §1-3: 요약만, 경로·url 전문은 싣지 않는다)
    static func summary(_ list: [Attachment]) -> String {
        if list.isEmpty { return "" }
        let imgs = list.filter { $0.kind == "image" }, files = list.filter { $0.kind == "file" }, links = list.filter { $0.kind == "link" }
        var parts: [String] = []
        if !imgs.isEmpty { parts.append("이미지 \(imgs.count)장: " + names(imgs)) }
        if !files.isEmpty { parts.append("파일 \(files.count)개: " + names(files)) }
        if !links.isEmpty { parts.append("링크: " + names(links)) }
        return parts.joined(separator: " · ")
    }

    private static func names(_ l: [Attachment]) -> String {
        l.prefix(3).map { $0.title.xTake(40) }.joined(separator: ", ") + (l.count > 3 ? " 외 \(l.count - 3)" : "")
    }

    /// 파일 이름 하나가 안전한가 — 경로 구분자·숨김 이름·빈 이름 거부
    static func safeName(_ n: String) -> Bool {
        !n.xTrim.isEmpty && !n.contains("/") && !n.contains("\\") && !n.hasPrefix(".") && n.count <= 200
    }

    /// Paths.files 기준 상대 경로가 안전한가 — 「폴더/이름」 한 단계, 폴더는 images·attach·inbox 만
    static func safePath(_ p: String) -> Bool {
        let parts = p.components(separatedBy: "/")
        guard parts.count == 2, ["images", "attach", "inbox"].contains(parts[0]) else { return false }
        return safeName(parts[1])
    }

    /// 첨부 → 기기 안 파일 URL(없거나 안전하지 않으면 nil). 화면 갈래가 썸네일·열기·공유에 쓴다
    static func fileURL(_ a: Attachment) -> URL? {
        guard let p = a.localPath, safePath(p) else { return nil }
        let u = Paths.files.appendingPathComponent(p)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// 확장자 → MIME. 모르면 nil
    static func mimeOfName(_ n: String) -> String? {
        let ext = n.xAfterLast(".").lowercased()
        if ext.isEmpty || ext == n.lowercased() { return nil }
        if let m = EXTRA_MIME[ext] { return m }
        return UTType(filenameExtension: ext)?.preferredMIMEType
    }

    static let EXTRA_MIME: [String: String] = [
        "hwp": "application/x-hwp", "hwpx": "application/haansofthwpx", "md": "text/markdown",
        "heic": "image/heic", "m4a": "audio/mp4", "apk": "application/vnd.android.package-archive",
    ]

    /// 사진 앱·이미지로 다룰 수 있는 형식(png·jpg·webp·gif) → 확장자. 아니면 nil(파일로 둔다) — 안드로이드 Gallery.extOf
    static func imageExt(_ mime: String) -> String? {
        switch mime.lowercased() {
        case "image/png": return "png"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        default: return nil
        }
    }

    /// 파일 이름에 쓰는 시각 도장 yyyyMMdd_HHmmss(한국 시간)
    static func stamp() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "Asia/Seoul")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }
}
