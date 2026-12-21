import Foundation

// 기록·원격 갈래 공용 작은 도우미 — 안드로이드 org.json 의 opt* 와 같은 너그러운 읽기.
// (Remote 갈래 소유. 다른 갈래가 써도 되지만 이름이 겹치지 않게 JX·RX 로 둔다)

enum JX {
    /// optString — 문자열은 그대로, 숫자·참거짓은 글로, null·없음은 ""
    static func s(_ o: JSON?, _ k: String) -> String {
        guard let v = o?[k] else { return "" }
        if v is NSNull { return "" }
        if let t = v as? String { return t }
        if let n = v as? NSNumber { return isBool(n) ? (n.boolValue ? "true" : "false") : n.stringValue }
        if let a = v as? [Any] { return jsonString(a) }
        if let d = v as? JSON { return jsonString(d) }
        return "\(v)"
    }
    /// 여러 키 중 처음으로 비지 않은 값(앞뒤 공백 제거). 배열이면 ", " 로 잇는다 — AssistantTools.str 과 같다
    static func first(_ o: JSON?, _ keys: String...) -> String { firstOf(o, keys) }
    static func firstOf(_ o: JSON?, _ keys: [String]) -> String {
        guard let o else { return "" }
        for k in keys {
            guard let v = o[k], !(v is NSNull) else { continue }
            let t: String
            if let a = v as? [Any] { t = a.compactMap { x -> String? in x is NSNull ? nil : (x as? String ?? "\(x)") }.joined(separator: ", ") }
            else if let n = v as? NSNumber { t = isBool(n) ? (n.boolValue ? "true" : "false") : n.stringValue }
            else if let d = v as? JSON { t = jsonString(d) }
            else { t = v as? String ?? "\(v)" }
            let tt = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tt.isEmpty { return tt }
        }
        return ""
    }
    static func i64(_ o: JSON?, _ k: String, _ def: Int64 = 0) -> Int64 {
        guard let v = o?[k] else { return def }
        if let n = v as? NSNumber { return n.int64Value }
        if let t = v as? String, let n = Int64(t.trimmingCharacters(in: .whitespaces)) { return n }
        return def
    }
    static func int(_ o: JSON?, _ k: String, _ def: Int = 0) -> Int { Int(i64(o, k, Int64(def))) }
    /// optBoolean — 참거짓·숫자·"true" 글
    static func b(_ o: JSON?, _ k: String, _ def: Bool = false) -> Bool {
        guard let v = o?[k] else { return def }
        if let n = v as? NSNumber { return n.boolValue }
        if let t = v as? String { let x = t.trimmingCharacters(in: .whitespaces).lowercased(); return x == "true" || x == "1" }
        return def
    }
    static func has(_ o: JSON?, _ k: String) -> Bool { o?[k] != nil && !(o?[k] is NSNull) }
    static func arr(_ o: JSON?, _ k: String) -> [Any]? { o?[k] as? [Any] }
    static func objs(_ o: JSON?, _ k: String) -> [JSON] { (o?[k] as? [Any])?.compactMap { $0 as? JSON } ?? [] }
    static func obj(_ o: JSON?, _ k: String) -> JSON? { o?[k] as? JSON }
    static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
    /// 값이 실제로 "null" 글이거나 비었으면 nil
    static func opt(_ o: JSON?, _ k: String) -> String? {
        let t = s(o, k).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t == "null" ? nil : t
    }
    static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
    static func ms(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970 * 1000) }
    static func parse(_ d: Data) -> JSON? { (try? JSONSerialization.jsonObject(with: d)) as? JSON }
    static func data(_ o: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(o) else { return nil }
        return try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])
    }
}

/// 정규식 도우미(NSRegularExpression). 패턴은 앱 안 상수만 — 실패하면 개발 중에 바로 보이게 try!
enum RX {
    private static var cache: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()
    static func re(_ p: String, _ opts: NSRegularExpression.Options = []) -> NSRegularExpression {
        let key = p + "|\(opts.rawValue)"
        lock.lock(); defer { lock.unlock() }
        if let r = cache[key] { return r }
        let r = try! NSRegularExpression(pattern: p, options: opts)
        cache[key] = r
        return r
    }
    static func replace(_ s: String, _ p: String, _ with: String, _ opts: NSRegularExpression.Options = []) -> String {
        re(p, opts).stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }
    static func test(_ s: String, _ p: String, _ opts: NSRegularExpression.Options = []) -> Bool {
        re(p, opts).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    /// 통째로 맞는가(Kotlin Regex.matches)
    static func full(_ s: String, _ p: String, _ opts: NSRegularExpression.Options = []) -> Bool { test(s, "^(?:" + p + ")$", opts) }
    /// 첫 일치의 묶음들(0 = 전체)
    static func groups(_ s: String, _ p: String, _ opts: NSRegularExpression.Options = []) -> [String]? {
        guard let m = re(p, opts).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }
    static func all(_ s: String, _ p: String, _ opts: NSRegularExpression.Options = []) -> [[String]] {
        re(p, opts).matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
            (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
        }
    }
    static func split(_ s: String, _ p: String) -> [String] {
        var out: [String] = []
        var last = s.startIndex
        for m in re(p).matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s) else { continue }
            out.append(String(s[last..<r.lowerBound])); last = r.upperBound
        }
        out.append(String(s[last...]))
        return out
    }
    /// 공백 여럿 → 하나, 앞뒤 공백 제거
    static func squash(_ s: String) -> String { replace(s, "\\s+", " ").trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension String {
    func xTake(_ n: Int) -> String { n <= 0 ? "" : String(prefix(n)) }
    func xLast(_ n: Int) -> String { n <= 0 ? "" : String(suffix(n)) }
    var xTrim: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func xOr(_ d: @autoclosure () -> String) -> String { isEmpty ? d() : self }
    func xAfterLast(_ c: Character) -> String { lastIndex(of: c).map { String(self[index(after: $0)...]) } ?? self }
    func xBeforeLast(_ c: Character) -> String { lastIndex(of: c).map { String(self[..<$0]) } ?? self }
    func xBefore(_ c: Character) -> String { firstIndex(of: c).map { String(self[..<$0]) } ?? self }
    func xAfter(_ sep: String, _ missing: String? = nil) -> String {
        guard let r = range(of: sep) else { return missing ?? self }
        return String(self[r.upperBound...])
    }
    func xTrimEnd(_ chars: String) -> String {
        var s = self
        while let l = s.last, chars.contains(l) { s.removeLast() }
        return s
    }
    func xTrimStart(_ chars: String) -> String {
        var s = Substring(self)
        while let f = s.first, chars.contains(f) { s = s.dropFirst() }
        return String(s)
    }
    var xBytes: Int { utf8.count }
}

/// 원자적 쓰기 — 임시 파일에 다 쓴 뒤 rename(도중에 죽어도 옛 파일이 온전히 남는다)
enum AtomicFile {
    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp")   // 점으로 시작 — 세션 목록(*.json)에 안 걸린다
        try data.write(to: tmp)
        if let h = try? FileHandle(forWritingTo: tmp) { try? h.synchronize(); try? h.close() }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
    }
    static func append(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let d = Data(text.utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            try h.seekToEnd(); try h.write(contentsOf: d)
        } else {
            try d.write(to: url)
        }
    }
    static func mtimeMs(_ url: URL) -> Int64 {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (a?[.modificationDate] as? Date).map { JX.ms($0) } ?? 0
    }
    static func size(_ url: URL) -> Int64 {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (a?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
