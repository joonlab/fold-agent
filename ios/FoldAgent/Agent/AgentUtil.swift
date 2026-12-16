import Foundation
import os

// 에이전트 갈래 공용 도우미 — 로그·정규식·JSON 꺼내기·시간
// logcat 대신 os.Logger(subsystem kr.joonlab.foldagent). 도구 인자 줄은 앞 200자만, 끝 답은 Plain.logHead.

let faLog = Logger(subsystem: "kr.joonlab.foldagent", category: "agent")

/// 우리 앱 번들(조작 대상에서 뺀다)
let OWN_BUNDLE = Bundle.main.bundleIdentifier ?? "kr.joonlab.foldagent"
let SPRINGBOARD = "com.apple.springboard"

/// 단조 시계(ms) — 안드로이드 SystemClock.uptimeMillis 자리
func nowMs() -> Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
/// 벽시계(ms) — 기록의 t
func epochMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

func sleepMs(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000) }

/// Kotlin Regex 와 같은 뜻으로 쓰려고 NSRegularExpression 을 감싼다
struct Rx {
    let re: NSRegularExpression
    init(_ p: String, ignoreCase: Bool = false) {
        re = try! NSRegularExpression(pattern: p, options: ignoreCase ? [.caseInsensitive] : [])
    }
    /// 문자열 어딘가에 맞는가(Kotlin containsMatchIn)
    func contains(_ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    /// 문자열 전체가 맞는가(Kotlin matches)
    func matchesWhole(_ s: String) -> Bool {
        let r = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, options: [.anchored], range: r) else { return false }
        return m.range.location == 0 && m.range.length == r.length
    }
    func split(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []; var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }
    func replace(_ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }
    func firstGroups(_ s: String) -> [String]? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }
}

extension String {
    /// 안드로이드 Kotlin length 와 같게(UTF-16 단위)
    var len16: Int { utf16.count }
    func take(_ n: Int) -> String { String(prefix(max(0, n))) }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var firstLine: String { split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "" }
    func substringBefore(_ d: String) -> String { range(of: d).map { String(self[..<$0.lowerBound]) } ?? self }
    func substringAfter(_ d: String, _ missing: String? = nil) -> String { range(of: d).map { String(self[$0.upperBound...]) } ?? (missing ?? self) }
    func ifBlank(_ d: String) -> String { trimmed.isEmpty ? d : self }
}

// JSON 꺼내기 — org.json opt* 자리
extension Dictionary where Key == String, Value == Any {
    func s(_ k: String, _ d: String = "") -> String {
        if let v = self[k] as? String { return v }
        if let v = self[k] as? NSNumber { return v.stringValue }
        return d
    }
    func i(_ k: String, _ d: Int = -1) -> Int {
        if let v = self[k] as? Int { return v }
        if let v = self[k] as? Double { return Int(v) }
        if let v = self[k] as? NSNumber { return v.intValue }
        if let v = self[k] as? String, let n = Int(v.trimmed) { return n }
        return d
    }
    func dbl(_ k: String, _ d: Double) -> Double {
        if let v = self[k] as? Double { return v }
        if let v = self[k] as? Int { return Double(v) }
        if let v = self[k] as? NSNumber { return v.doubleValue }
        if let v = self[k] as? String, let n = Double(v.trimmed) { return n }
        return d
    }
    func b(_ k: String, _ d: Bool = false) -> Bool {
        if let v = self[k] as? Bool { return v }
        if let v = self[k] as? NSNumber { return v.boolValue }
        if let v = self[k] as? String { return ["true", "1", "yes"].contains(v.lowercased()) }
        return d
    }
    func has(_ k: String) -> Bool { self[k] != nil && !(self[k] is NSNull) }
    func arr(_ k: String) -> [Any]? { self[k] as? [Any] }
    func obj(_ k: String) -> JSON? { self[k] as? JSON }
    func strings(_ k: String) -> [String] {
        (self[k] as? [Any] ?? []).compactMap { ($0 as? String)?.trimmed }.filter { !$0.isEmpty }
    }
}

/// JSON 으로 쓸 수 있는 값만 남긴다(Optional nil → NSNull)
func jv(_ v: Any?) -> Any { v ?? NSNull() }

/// 사본(org.json JSONObject(x.toString()) 자리)
func jcopy(_ o: JSON) -> JSON { (jsonParse(jsonString(o)) as? JSON) ?? o }

/// 안정 해시(프로세스마다 같은 값) — FNV-1a 64
func stableHash(_ s: String) -> String {
    var h: UInt64 = 0xcbf29ce484222325
    for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
    return String(h, radix: 16)
}

@MainActor func onMain(_ f: @escaping @MainActor () -> Void) { f() }

/// 어느 스레드에서든 RunState 를 바꾼다
func runState(_ f: @escaping @MainActor (RunState) -> Void) {
    Task { @MainActor in f(RunState.shared) }
}
