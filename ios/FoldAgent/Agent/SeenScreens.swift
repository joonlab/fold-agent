import Foundation
import CryptoKit

/// 본 화면 기억 — 이번 실행에서 거쳐 간 화면을 「같은 화면은 한 줄」로 쌓는다(안드로이드 SeenScreens.kt 그대로).
/// 왜: 이전 화면 전문은 요청에서 잘리므로 모델이 방금 본 화면을 다시 보러 갔다(run 232447-007 — 개발자 옵션 두 쪽을 16번 왕복).
/// - 서명 = 앱|제목|앞 40개 라벨(숫자→#)의 해시. 숫자만 바뀌는 화면도 같은 화면으로 잡는다.
/// - block() 은 요청마다 새로 만들어 마지막 화면 메시지에만 붙인다(messages 에 저장하지 않음 → 세션·다음 턴에 안 남는다).
/// - 민감 앱(금융·메신저·노트·사진·메일·연락처)은 앱 이름과 「항목 N개」만.
final class SeenScreens {
    static let MAX_LINES = 15
    static let SIG_LABELS = 40
    static let SENSITIVE: Set<String> = [
        "com.iwilab.KakaoTalk", "jp.naver.line", "com.apple.MobileSMS", "com.apple.mobilenotes", "com.apple.mobileslideshow",
        "com.apple.mobilemail", "com.google.Gmail", "com.apple.MobileAddressBook", "com.apple.mobilephone", "com.apple.Passwords",
        "com.apple.Health", "com.apple.journal", "com.goodnotesapp.x", "com.gingerlabs.Notability", "md.obsidian",
        "com.hammerandchisel.discord", "com.apple.facetime",
    ]
    /// 금융앱은 이름이 제각각이라 목록 밖이어도 번들 조각으로 민감 처리한다
    static let SENSITIVE_PARTS = ["bank", "toss", "pay", "card", "stock", "securities", "wallet"]

    static func isSensitive(_ b: String) -> Bool { SENSITIVE.contains(b) || SENSITIVE_PARTS.contains { b.lowercased().contains($0) } }

    private static let DIGITS = Rx("\\d+")

    static func sigOf(_ s: Snapshot) -> String {
        let labels = s.nodes.prefix(SIG_LABELS).map { ScreenReader.labelOf($0, s.all) }.joined(separator: "\u{1}")
        let raw = DIGITS.replace("\(s.bundle)|\(s.title)|\(labels)", "#")
        return Insecure.SHA1.hash(data: Data(raw.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// 전문(숫자→#) 해시 — 재계획의 「새 화면」·「같은 화면」 판정용
    static func textKeyOf(_ s: Snapshot) -> String { stableHash(DIGITS.replace(s.text, "#")) }

    /// 1·3·5 — 다섯 개가 넘으면 1·3·5…15 (8회)
    static func stepsText(_ steps: [Int]) -> String {
        steps.count <= 5 ? steps.map(String.init).joined(separator: "·")
            : steps.prefix(3).map(String.init).joined(separator: "·") + "…\(steps.last!) (\(steps.count)회)"
    }

    struct Visit { let sig: String; let bundle: String; let isNew: Bool; let revisit: Bool; let visits: Int; let prevSteps: [Int]; let fresh: Bool; let textKey: String }

    private final class Entry {
        let sig: String, bundle: String, title: String, scrolled: Bool, span: (String, String)?, more: ScrollMore?, count: Int
        var steps: [Int] = []
        init(sig: String, bundle: String, title: String, scrolled: Bool, span: (String, String)?, more: ScrollMore?, count: Int) {
            self.sig = sig; self.bundle = bundle; self.title = title; self.scrolled = scrolled; self.span = span; self.more = more; self.count = count
        }
    }

    private var order: [String] = []
    private var entries: [String: Entry] = [:]
    private var current: Entry?
    private var textSteps: [String: [Int]] = [:]

    /// 블록을 붙일 만한가 — 화면이 둘 이상일 때만
    var nonEmpty: Bool { entries.count >= 2 }

    /// 단계의 결과 화면을 기록한다. changed=false 면 방문을 늘리지 않는다. 우리 앱은 조작 대상이 아니라 기록하지 않는다
    func record(_ step: Int, _ tool: String, _ snap: Snapshot, _ changed: Bool) -> Visit? {
        if snap.bundle == OWN_BUNDLE { return nil }
        let sig = Self.sigOf(snap)
        let e = entries[sig]
        if !changed, let e { current = e; return nil }
        let tk = Self.textKeyOf(snap)
        let fresh = (textSteps[tk] ?? []).isEmpty
        textSteps[tk, default: []].append(step)
        // 직전과 같은 서명인데 글자만 바뀜 = 같은 화면 안의 입력·토글·선택 — 다시 본 게 아니다
        if let e, e === current {
            return Visit(sig: sig, bundle: snap.bundle, isNew: false, revisit: false, visits: e.steps.count, prevSteps: e.steps, fresh: fresh, textKey: tk)
        }
        if let e {
            let prev = e.steps
            e.steps.append(step); current = e
            return Visit(sig: sig, bundle: snap.bundle, isNew: false, revisit: true, visits: e.steps.count, prevSteps: prev, fresh: fresh, textKey: tk)
        }
        // 같은 앱에서 scroll 직후라 제목이 사라졌으면 앞 제목을 물려받는다
        let cur = current
        let inherit = snap.title.isEmpty && tool == "scroll" && cur != nil && cur!.bundle == snap.bundle
        let title = inherit ? cur!.title : snap.title
        let scrolled = inherit || snap.scrollMore?.back == true
        let n = Entry(sig: sig, bundle: snap.bundle, title: title, scrolled: scrolled, span: snap.listSpan, more: snap.scrollMore, count: snap.nodes.count)
        n.steps.append(step)
        entries[sig] = n; order.append(sig); current = n
        return Visit(sig: sig, bundle: snap.bundle, isNew: true, revisit: false, visits: 1, prevSteps: [], fresh: fresh, textKey: tk)
    }

    func textVisitsSince(_ textKey: String, _ from: Int) -> Int { (textSteps[textKey] ?? []).filter { $0 >= from }.count }

    func describe(_ sig: String) -> String { entries[sig].map(describe) ?? "?" }

    private func describe(_ e: Entry) -> String {
        if e.bundle == "?" { return "(읽을 수 없는 화면)" }
        let app = AppCatalog.label(e.bundle)
        if Self.isSensitive(e.bundle) { return "\(app) · 항목 \(e.count)개" }
        var s = "\(app) › \(e.title.isEmpty ? "?" : e.title)"
        if e.scrolled { s += "(스크롤)" }
        if let (a, b) = e.span { s += " · 「\(a)」"; if b != a { s += "…「\(b)」" } }
        s += " · 항목 \(e.count)개"
        if let m = e.more { s += m.forward ? " [↓더 있음]" : " [↓끝]" }
        return s
    }

    /// 요청마다 새로 만드는 블록. 줄 수 상한을 넘으면 마지막 방문이 오래된 화면부터 접는다
    func block() -> String {
        let all = order.compactMap { entries[$0] }
        var keep = all
        if all.count > Self.MAX_LINES {
            var recent = Set(all.sorted { ($0.steps.last ?? 0) > ($1.steps.last ?? 0) }.prefix(Self.MAX_LINES - 1).map { $0.sig })
            if let c = current { recent.insert(c.sig) }
            keep = all.filter { recent.contains($0.sig) }
        }
        let folded = all.count - keep.count
        var s = "[지금까지 본 화면 — 같은 화면은 한 줄, 숫자는 그 화면이 나온 단계. 이미 본 곳을 다시 보러 가지 말 것]\n"
        if folded > 0 { s += "· (그 밖 \(folded)개 화면)\n" }
        for e in keep {
            s += "· \(Self.stepsText(e.steps))단계: \(describe(e))"
            if e === current { s += " ← 지금" }
            s += "\n"
        }
        return s.trimmingCharacters(in: .newlines)
    }
}
