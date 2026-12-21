import Foundation

/// 에이전트의 기억. 세 층이다(안드로이드 Knowledge.kt 그대로).
///   knowledge.md   — 사람·Claude Code 가 기록을 분석해 다듬는 노트. 시스템 프롬프트에 통째로 들어간다.
///                    첫 실행 때 앱에 실린 knowledge-ipad.md 를 복사한다(없을 때만 — 맥이 넣은 새 노트를 덮지 않는다).
///   learned.json   — 실행 중 스스로 배운 사실: 앱 별칭(사용자 호칭 → 번들).
///   recipes.jsonl  — 성공한 실행의 경로. 비슷한 요청이 오면 참고로 보여 준다(👎 받은 건 제외).
///   apps/<번들>.md — 그 앱에 처음 들어갈 때만 모델에게 보여 주는 앱 요령 · aliases.json — 맥에서 만든 별칭
/// 전부 Paths.files 아래. 시뮬레이터는 앱 컨테이너, 실기는 devicectl copy 로 읽고 쓴다.
final class Knowledge {
    static let shared = Knowledge()

    private let dir = Paths.files
    private var notesFile: URL { dir.appendingPathComponent("knowledge.md") }
    private var learnedFile: URL { dir.appendingPathComponent("learned.json") }
    private var recipesFile: URL { dir.appendingPathComponent("recipes.jsonl") }
    private var appsDir: URL { dir.appendingPathComponent("apps", isDirectory: true) }
    private var curatedAliasFile: URL { dir.appendingPathComponent("aliases.json") }
    private let lock = NSRecursiveLock()
    private static let recipesLock = NSLock()

    init() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: notesFile.path) {
            if let src = Bundle.main.url(forResource: "knowledge-ipad", withExtension: "md"), let t = try? String(contentsOf: src, encoding: .utf8) {
                try? t.write(to: notesFile, atomically: true, encoding: .utf8)
            } else {
                try? Self.SEED_NOTES.write(to: notesFile, atomically: true, encoding: .utf8)
            }
        }
        if !fm.fileExists(atPath: learnedFile.path) {
            try? jsonString(["aliases": [:] as JSON]).write(to: learnedFile, atomically: true, encoding: .utf8)
        }
    }

    func notes() -> String { (try? String(contentsOf: notesFile, encoding: .utf8)) ?? "" }

    /// 앱별 상세 요령. 없으면 nil
    func appNotes(_ bundle: String) -> String? {
        let f = appsDir.appendingPathComponent("\(bundle).md")
        guard let t = try? String(contentsOf: f, encoding: .utf8) else { return nil }
        let s = t.trimmed
        return s.isEmpty ? nil : s
    }

    func version() -> String {
        func info(_ u: URL) -> String {
            let a = try? FileManager.default.attributesOfItem(atPath: u.path)
            let size = (a?[.size] as? NSNumber)?.intValue ?? 0
            let m = (a?[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) } ?? 0
            return "\(size)@\(m)"
        }
        let n = (try? FileManager.default.contentsOfDirectory(atPath: appsDir.path))?.count ?? 0
        return "notes=\(info(notesFile)) learned=\(info(learnedFile)) apps=\(n)"
    }

    // MARK: learned.json

    private func learned() -> JSON {
        lock.lock(); defer { lock.unlock() }
        return (try? String(contentsOf: learnedFile, encoding: .utf8)).flatMap { jsonParse($0) as? JSON } ?? [:]
    }

    private func update(_ block: (inout JSON) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var j = learned(); block(&j)
        try? jsonString(j).write(to: learnedFile, atomically: true, encoding: .utf8)
    }

    private func curated() -> JSON {
        (try? String(contentsOf: curatedAliasFile, encoding: .utf8)).flatMap { jsonParse($0) as? JSON } ?? [:]
    }

    func aliasBundle(_ name: String) -> String? {
        let k = Self.norm(name)
        if let v = (learned()["aliases"] as? JSON)?[k] as? String, !v.isEmpty { return v }
        if let v = curated()[k] as? String, !v.isEmpty { return v }
        return nil
    }

    /// 요청 문장에 나온 앱(별칭 포함) — 앞에 나온 순서로. 앱 요령이 있는 앱만(안드로이드 mentionedPkgs).
    /// 「노트북」의 「노트」처럼 다른 낱말 속에 든 이름은 뺀다 — 이름 뒤가 끝·한글 아님·조사/동사일 때만(2026-09-26 L4 노트 요령 오주입)
    func mentionedBundles(_ text: String, max: Int = 2) -> [String] {
        let t = Self.norm(text)
        var all: [String: String] = [:]
        for (k, v) in curated() { if let s = v as? String { all[k] = s } }
        for (k, v) in (learned()["aliases"] as? JSON ?? [:]) { if let s = v as? String { all[k] = s } }
        for (n, b) in AppCatalog.builtinNames { all[Self.norm(n)] = b }
        let after = ["에서", "에", "으로", "로", "앱", "의", "을", "를", "이", "가", "은", "는", "한테", "에게", "도", "까지", "랑", "와", "과", "열", "켜", "들어", "틀", "좀", "끝", "목록"]
        func pos(_ k: String) -> Int {
            var from = t.startIndex
            while let r = t.range(of: k, range: from..<t.endIndex) {
                let rest = String(t[r.upperBound...])
                let first = rest.unicodeScalars.first
                let hangul = first.map { $0.value >= 0xAC00 && $0.value <= 0xD7A3 } ?? false
                if rest.isEmpty || !hangul || after.contains(where: { rest.hasPrefix($0) }) { return t.distance(from: t.startIndex, to: r.lowerBound) }
                from = t.index(after: r.lowerBound)
            }
            return -1
        }
        var hits: [(Int, String)] = []
        for (k, b) in all where k.count >= 2 {
            let p = pos(k)
            if p >= 0 && FileManager.default.fileExists(atPath: appsDir.appendingPathComponent("\(b).md").path) { hits.append((p, b)) }
        }
        var out: [String] = []
        for (_, b) in hits.sorted(by: { $0.0 < $1.0 }) where !out.contains(b) { out.append(b) }
        return Array(out.prefix(max))
    }

    func addAlias(_ name: String, _ bundle: String) {
        update { j in
            var a = j["aliases"] as? JSON ?? [:]
            a[Self.norm(name)] = bundle
            j["aliases"] = a
        }
    }

    func learnedSummary() -> String {
        let a = learned()["aliases"] as? JSON ?? [:]
        if a.isEmpty { return "" }
        return "- 앱 별칭(사용자 호칭 → 번들): " + a.keys.sorted().map { "\($0)→\(a[$0] ?? "")" }.joined(separator: ", ") + "\n"
    }

    // MARK: recipes.jsonl

    // 파일 쓰기는 기록 갈래의 RecipesFile 하나로 — 영구 삭제가 같은 파일을 통째로 다시 쓰므로 락을 맞춘다
    func addRecipe(_ r: JSON) { RecipesFile.append(r) }

    func markBad(_ runId: String) { RecipesFile.markBad(runId) }

    private func appendLine(_ s: String) {
        guard let d = (s + "\n").data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: recipesFile) { h.seekToEndOfFile(); h.write(d); try? h.close() }
        else { try? d.write(to: recipesFile) }
    }

    /// 요청과 글자 2-gram 이 가장 많이 겹치는 과거 성공 경로 k 개(자카드 ≥ 0.3)
    func similar(_ request: String, k: Int = 2) -> [JSON] {
        let rows = RecipesFile.rows()
        let bad = Set(rows.filter { $0.b("bad") }.map { $0.s("run") })
        let q = Self.grams(request)
        if q.isEmpty { return [] }
        let scored = rows.filter { !$0.b("bad") && !bad.contains($0.s("run")) && $0.has("request") }
            .map { ($0, Self.jaccard(q, Self.grams($0.s("request")))) }
            .filter { $0.1 >= 0.3 }
            .sorted { $0.1 > $1.1 }
        var seen = Set<String>(); var out: [JSON] = []
        for (r, _) in scored where !seen.contains(r.s("request")) {
            seen.insert(r.s("request")); out.append(r)
            if out.count >= k { break }
        }
        return out
    }

    static func norm(_ s: String) -> String { s.lowercased().components(separatedBy: .whitespacesAndNewlines).joined() }

    private static func grams(_ s: String) -> Set<String> {
        let t = Array(norm(s))
        if t.count < 2 { return t.isEmpty ? [] : [String(t)] }
        return Set((0..<(t.count - 1)).map { String(t[$0...($0 + 1)]) })
    }

    private static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    static func steps(_ arr: [Any]) -> String {
        arr.compactMap { $0 as? JSON }.map { "\($0.s("tool"))(\($0.s("summary")))" }.joined(separator: " → ")
    }

    /// 앱에 실린 knowledge-ipad.md 가 없을 때만 쓰는 최소 노트
    static let SEED_NOTES = """
    # 폴드 에이전트 — 이 iPad 에 대해 아는 것
    (맥의 Claude Code 가 실행 기록을 분석해 다듬는 노트. 스스로 배운 것은 learned.json · recipes.jsonl 에 따로 쌓인다.)

    ## 사용자
    - 한국어로 말한다. 음성 인식이 고유명사를 자주 틀린다 — 문맥으로 바로잡아 검색한다.

    """
}
