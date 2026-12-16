import Foundation
import UIKit
import UniformTypeIdentifiers

/// 사용자가 보낸 파일 → 홈맥 작업(계약 cc-capabilities/INPUTS.md §1). 안드로이드 Uploads.kt 의 올리기·블록 부분.
/// 화면 갈래가 고른 파일의 사본을 `Paths.dir("inbox")` 에 넣고, Agent 갈래가 실행 시작 전에 `uploadAll` 로 올린 뒤
/// `UserFile.fileId` 를 채워 TaskMeta.userFiles 로 넘긴다. **하나라도 실패하면 실행하지 않는다**(계약 §1 — 칩에 오류, 다시 보내기).
/// 이미지는 올린 직후 긴 변 1600px JPEG 사본을 `inbox/<fileId>.jpg` 에 둔다 — look(files=…) 가 홈맥을 거치지 않고 바로 본다.
enum Uploads {
    static let MAX_FILES = 5
    private static let LOCAL_MAX_PX: CGFloat = 1600

    struct UploadError: Error, LocalizedError {
        /// 실패한 파일(0부터)·이름·서버 code(too_large·auth·unreachable·cancelled·no_token…)
        var index: Int
        var name: String
        var code: String
        var message: String
        var errorDescription: String? { "「\(name)」 올리기 실패 — \(message)" }
    }

    /// 파일들을 차례로 올린다(메인 밖에서 돈다). 성공하면 같은 순서의 UserFile(fileId 채움).
    /// - progress: (파일 순번, 보낸 바이트) — 부르는 쪽 스레드 아님(화면 반영은 부르는 쪽이 메인으로)
    static func uploadAll(_ files: [URL], progress: ((Int, Int64) -> Void)? = nil,
                          cancelled: @escaping () -> Bool = { false }) async -> Result<[UserFile], UploadError> {
        if files.count > MAX_FILES {
            return .failure(UploadError(index: MAX_FILES, name: files[MAX_FILES].lastPathComponent, code: "too_many", message: "파일은 \(MAX_FILES)개까지예요"))
        }
        let token = RemoteTools.assistantToken()
        if token.isEmpty { return .failure(UploadError(index: 0, name: files.first?.lastPathComponent ?? "", code: "no_token", message: "홈 비서 토큰이 없어요(설정 › 홈 비서)")) }
        var out: [UserFile] = []
        for (i, f) in files.enumerated() {
            if cancelled() { return .failure(UploadError(index: i, name: f.lastPathComponent, code: "cancelled", message: "멈춤")) }
            let name = displayName(f)
            let mime = mimeOf(f)
            let size = AtomicFile.size(f)
            if size > AssistantClient.MAX_UPLOAD_BYTES {
                return .failure(UploadError(index: i, name: name, code: "too_large", message: "25MB 넘는 파일은 보낼 수 없어요"))
            }
            let r = await AssistantClient(token: token).upload(file: f, name: name, mime: mime, progress: { progress?(i, $0) }, cancelled: cancelled)
            guard r.ok, let id = JX.opt(r.data, "fileId") else {
                return .failure(UploadError(index: i, name: name, code: r.code ?? "error", message: r.message ?? r.code ?? "오류"))
            }
            if mime.hasPrefix("image/") { keepLocalImage(f, fileId: id) }
            out.append(UserFile(title: name, mime: mime, size: Int(size), fileId: id))
        }
        return .success(out)
    }

    /// Agent 가 실행 시작 전에 부른다 — TaskMeta.userFiles 중 fileId 가 비고 localPath(Paths.files 기준)가 있는 것을 올려 fileId 를 채운다.
    /// 이미 fileId 가 있는 것은 그대로 둔다. 하나라도 실패하면 .failure(실행하지 말 것 — 칩에 오류). 성공 목록은 순서·개수가 입력과 같다.
    static func uploadPending(_ files: [UserFile], progress: ((Int, Int64) -> Void)? = nil,
                              cancelled: @escaping () -> Bool = { false }) async -> Result<[UserFile], UploadError> {
        var out = files
        let todo = files.indices.filter { files[$0].fileId == nil && files[$0].localPath != nil }
        if todo.isEmpty { return .success(out) }
        if files.count > MAX_FILES {
            return .failure(UploadError(index: MAX_FILES, name: files[MAX_FILES].title, code: "too_many", message: "파일은 \(MAX_FILES)개까지예요"))
        }
        for i in todo {
            let rel = files[i].localPath!
            let parts = rel.components(separatedBy: "/")
            // inbox/ 아래 한 단계만(경로 탈출 막기)
            guard parts.count == 2, parts[0] == "inbox", AttachmentRules.safeName(parts[1]) else {
                return .failure(UploadError(index: i, name: files[i].title, code: "bad_path", message: "파일 위치가 이상해요"))
            }
            let url = Paths.dir("inbox").appendingPathComponent(parts[1])
            guard FileManager.default.fileExists(atPath: url.path) else {
                return .failure(UploadError(index: i, name: files[i].title, code: "missing", message: "파일 사본이 없어요 — 다시 골라 주세요"))
            }
            switch await uploadOne(url, name: files[i].title, mime: files[i].mime, index: i, progress: progress, cancelled: cancelled) {
            case .failure(let e): return .failure(e)
            case .success(let id):
                out[i].fileId = id
                if out[i].size == nil { out[i].size = Int(AtomicFile.size(url)) }
                if out[i].mime == nil { out[i].mime = mimeOf(url) }
            }
        }
        return .success(out)
    }

    private static func uploadOne(_ f: URL, name: String, mime: String?, index i: Int, progress: ((Int, Int64) -> Void)?,
                                  cancelled: @escaping () -> Bool) async -> Result<String, UploadError> {
        let token = RemoteTools.assistantToken()
        if token.isEmpty { return .failure(UploadError(index: i, name: name, code: "no_token", message: "홈 비서 토큰이 없어요(설정 › 홈 비서)")) }
        if cancelled() { return .failure(UploadError(index: i, name: name, code: "cancelled", message: "멈춤")) }
        let m = mime ?? mimeOf(f)
        if AtomicFile.size(f) > AssistantClient.MAX_UPLOAD_BYTES {
            return .failure(UploadError(index: i, name: name, code: "too_large", message: "25MB 넘는 파일은 보낼 수 없어요"))
        }
        let r = await AssistantClient(token: token).upload(file: f, name: name, mime: m, progress: { progress?(i, $0) }, cancelled: cancelled)
        guard r.ok, let id = JX.opt(r.data, "fileId") else {
            return .failure(UploadError(index: i, name: name, code: r.code ?? "error", message: r.message ?? r.code ?? "오류"))
        }
        if m.hasPrefix("image/") { keepLocalImage(f, fileId: id) }
        return .success(id)
    }

    /// 사본 이름에서 원래 이름 — 화면 갈래가 「<무엇>__<원래 이름>」으로 넣었으면 뒤쪽만
    static func displayName(_ f: URL) -> String {
        let n = f.lastPathComponent
        return n.contains("__") ? n.xAfter("__") : n
    }

    static func mimeOf(_ f: URL) -> String {
        if let m = AttachmentRules.mimeOfName(f.lastPathComponent) { return m }
        return UTType(filenameExtension: f.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// 받은 이미지 사본(look files= 용). 없으면 nil
    static func localImage(_ fileId: String) -> URL? {
        let safe = String(fileId.filter { $0.isLetter && $0.isASCII || $0.isNumber || $0 == "_" || $0 == "-" })
        let u = Paths.dir("inbox").appendingPathComponent("\(safe).jpg")
        return AtomicFile.size(u) > 0 ? u : nil
    }

    private static func keepLocalImage(_ f: URL, fileId: String) {
        guard let img = UIImage(contentsOfFile: f.path) else { return }
        let small = OaiPack.resized(img, maxSide: LOCAL_MAX_PX)
        guard let d = small.jpegData(compressionQuality: 0.85) else { return }
        let dir = Paths.dir("inbox")
        try? AtomicFile.write(d, to: dir.appendingPathComponent("\(fileId).jpg"))
        // 7일 지난 것·40개 넘는 것은 지운다(우리가 만든 <fileId>.jpg 사본만 — 화면 갈래가 넣은 원본 사본은 건드리지 않는다)
        let cut = JX.nowMs() - 7 * 86_400_000
        let mine = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".jpg") && RX.full(String($0.dropLast(4)), CapPack.FILE_ID_RE) }
            .map { dir.appendingPathComponent($0) }
            .sorted { AtomicFile.mtimeMs($0) > AtomicFile.mtimeMs($1) }
        for (i, u) in mine.enumerated() where i >= 40 || AtomicFile.mtimeMs(u) < cut { try? FileManager.default.removeItem(at: u) }
    }

    static func sizeLabel(_ b: Int) -> String {
        if b >= 1_048_576 { return String(format: "%.1fMB", Double(b) / 1_048_576) }
        if b >= 1024 { return "\(b / 1024)KB" }
        return "\(b)B"
    }

    /// 첫 user 메시지에 붙일 블록(계약 §1). 비면 "".
    /// `[받은 파일] 1) 보고서.pdf (application/pdf · 1.2MB) — 파일 id up_xxx` + 규칙 줄
    static func block(_ list: [UserFile]) -> String {
        let ups = list.filter { $0.fileId != nil }.prefix(MAX_FILES)
        if ups.isEmpty { return "" }
        let lines = ups.enumerated().map { k, u -> String in
            let size = u.size.map { " · \(sizeLabel($0))" } ?? ""
            let img = (u.mime ?? "").hasPrefix("image/") ? " · 기기에서 바로 보기 가능" : ""
            return "\(k + 1)) \(u.title.xTake(120)) (\(u.mime ?? "?")\(size)) — 파일 id \(u.fileId!)\(img)"
        }
        return "[받은 파일] " + lines.joined(separator: "\n") +
            "\n이미지의 내용 파악(무엇이 있나·글자 읽기·비교·설명)은 look 의 files 에 id 를 넣어 기기에서 바로 본다 — 홈맥에 맡기지 않는다. 자르기·변환·편집 같은 가공만 아래처럼." +
            "\n이 파일은 code_run·claude_task·run 의 inputs 로 id 를 넘겨 쓴다. 기기 경로를 지어내지 말 것." +
            // 모델이 from_job 의 /in 과 헷갈려 경로를 지어냈다(2026-09-28 실기) — 어디에 놓이는지 그대로 적는다
            "\n놓이는 곳: 작업 폴더의 in/<이름>(code_run 에선 in/… 또는 /in/…, run 은 argv 에 in/…). 이름이 바뀔 수 있으니 확실치 않으면 os.listdir(\"in\") 로 찾는다."
    }

    /// 사용자 턴 기록용(appendTurn 의 turn["userFiles"]) — 이름·mime·크기·fileId 만(localPath 는 남기지 않는다)
    static func turnRecord(_ list: [UserFile]) -> [JSON] {
        list.map { u in
            var o: JSON = ["kind": "file", "title": u.title.xTake(200)]
            if let m = u.mime { o["mime"] = m }
            if let f = u.fileId { o["fileId"] = f }
            if let s = u.size { o["size"] = s }
            return o
        }
    }
}

/// 받은 첨부를 사용자에게 보이는 「다운로드」 폴더(파일 앱 › 나의 iPad › 폴드 에이전트 › 다운로드)에 둔다 — `save_to_downloads` 도구.
/// 모델이 경로를 지어내지 못하게 이번 대화의 첨부 목록(Agent 가 넘긴다)에서만 고른다. 같은 이름이 있으면 「이름 (2).확장자」. 안드로이드 DownloadSaver.kt
enum DownloadSaver {
    static var dir: URL {
        let u = Paths.documents.appendingPathComponent("다운로드", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// 도구 결과 글로 — known: 이번 대화의 첨부(새것부터) · file: 모델이 준 이름(첨부 제목·파일 이름, 일부 가능) · name: 저장할 이름(선택)
    static func save(_ known: [Attachment], file: String, name: String) -> String {
        var seen = Set<String>()
        let cands = known.filter { $0.kind != "link" && $0.localPath != nil && seen.insert($0.localPath!).inserted }
        if cands.isEmpty { return "실패: 이 대화에 받은 첨부 파일이 없다 — 저장할 수 있는 건 이 대화에서 받은(채팅에 붙은) 파일뿐이다" }
        let key = file.xTrim
        if key.isEmpty { return "실패: file 에 첨부 이름을 줄 것. 받은 첨부: " + names(cands) }
        // attach/ 파일 이름은 「<작업·시각>__<원래 이름>」 — 뒤쪽만 이름으로 본다
        func base(_ a: Attachment) -> String { (a.localPath ?? "").xAfterLast("/").xAfter("__") }
        let exact = cands.filter { $0.title.caseInsensitiveCompare(key) == .orderedSame || base($0).caseInsensitiveCompare(key) == .orderedSame
            || ($0.localPath ?? "").caseInsensitiveCompare(key) == .orderedSame }
        let hits = exact.isEmpty ? cands.filter { $0.title.range(of: key, options: .caseInsensitive) != nil || base($0).range(of: key, options: .caseInsensitive) != nil } : exact
        if hits.isEmpty { return "실패: 「\(key)」 에 맞는 첨부가 없다(이름을 지어내지 말 것). 받은 첨부: " + names(cands) }
        if Set(hits.map { $0.title }).count > 1 { return "실패: 「\(key)」 에 맞는 첨부가 여럿이다 — 정확한 이름으로 다시: " + names(hits) }
        do {
            let u = try save(hits[0], name: name.xTrim.isEmpty ? nil : name)
            let size = Int(AtomicFile.size(u))
            let want = cleanName(name.xTrim.xOr(hits[0].title), ext: extOf(hits[0]))
            return "다운로드/\(u.lastPathComponent) 에 저장(\(kb(size))) — 파일 앱 › 나의 iPad › 폴드 에이전트 › 다운로드" +
                (u.lastPathComponent != want ? " · 같은 이름이 있어 「\(u.lastPathComponent)」로 저장" : "")
        } catch {
            return "실패: 「\(hits[0].title)」 복사 중 오류 — \((error as? LocalizedError)?.errorDescription ?? "\(error)")"
        }
    }

    /// 첨부 하나를 다운로드 폴더로 복사한다. 실제로 저장된 URL
    static func save(_ a: Attachment, name: String? = nil) throws -> URL {
        guard let src = AttachmentRules.fileURL(a) else {
            throw NSError(domain: "download", code: 1, userInfo: [NSLocalizedDescriptionKey: "원본 파일이 없다(지워졌거나 앱을 다시 깔았다)"])
        }
        let want = cleanName(name ?? a.title, ext: extOf(a))
        let dst = unique(want)
        try FileManager.default.copyItem(at: src, to: dst)
        return dst
    }

    private static func extOf(_ a: Attachment) -> String {
        let t = a.title.pathExtensionLike
        return t.isEmpty ? (a.localPath ?? "").pathExtensionLike : t
    }

    /// 경로 문자는 걷고, 확장자가 없으면 원래 확장자를 붙인다
    private static func cleanName(_ n: String, ext: String) -> String {
        var w = RX.replace(n, "[/\\\\:*?\"<>|\\x00-\\x1f]", "_").xTrimStart(".").xTake(120)
        if w.xTrim.isEmpty { w = "file" }
        if !ext.isEmpty && !w.lowercased().hasSuffix(".\(ext.lowercased())") { w += ".\(ext)" }
        return w
    }

    private static func unique(_ want: String) -> URL {
        let fm = FileManager.default
        var u = dir.appendingPathComponent(want)
        if !fm.fileExists(atPath: u.path) { return u }
        let dot = want.lastIndex(of: ".").flatMap { $0 > want.startIndex ? $0 : nil } ?? want.endIndex
        for k in 2...50 {
            u = dir.appendingPathComponent(String(want[..<dot]) + " (\(k))" + String(want[dot...]))
            if !fm.fileExists(atPath: u.path) { return u }
        }
        return dir.appendingPathComponent(UUID().uuidString.xTake(8) + "_" + want)
    }

    private static func names(_ l: [Attachment]) -> String {
        l.prefix(8).map { "「\($0.title)」" }.joined(separator: ", ") + (l.count > 8 ? " 외 \(l.count - 8)개" : "")
    }

    private static func kb(_ n: Int) -> String { n >= 1_048_576 ? String(format: "%.1fMB", Double(n) / 1_048_576) : "\((n + 1023) / 1024)KB" }
}

private extension String {
    /// 「a.b.md」 → "md". 점이 없거나 맨 앞 점뿐이면 ""
    var pathExtensionLike: String {
        guard let i = lastIndex(of: "."), i > startIndex else { return "" }
        let e = String(self[index(after: i)...])
        return e.count <= 8 && !e.contains("/") ? e : ""
    }
}
