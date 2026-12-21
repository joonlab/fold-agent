import Foundation

/// 사람 개입(HITL, 사용자 2026-09-28) — 에이전트가 헤맬 때 사용자가 「✋ 내가 할게」로 잠깐 넘겨받아 화면을 조작하거나 말로 알려 주고,
/// 「▶ 이어서」로 돌려준다. 에이전트는 멈춘 화면과 지금 화면의 차이 + 사용자가 한 말을 요약으로 받아 **그 지점부터** 잇는다.
/// iPad 차이: 안드로이드는 접근성 이벤트로 사람이 누른 것을 하나하나 받았지만 iPad 는 다른 앱의 터치를 받을 수 없다 → 화면 전후 차이로 적는다.
/// 🔒 사용자가 한 말은 이번 실행의 모델에게만 — trace·세션에는 「n자」만(summary(typed: false)).
final class Hitl {
    let id = "hitl\(nowMs())"
    let requestedAt = nowMs()
    /// 에이전트가 멈춤을 받아들였다(도구 사이에 섰거나, 모델 대기 중이라 그 답을 버리기로 했다). 이때부터 사람 차례
    var acked = false
    var ackAt: Int64 = 0
    var resumed = false
    var note: String?

    /// 이어서가 없으면 이 시간 뒤 작업을 멈춘다(사용자 결정 2026-09-28: 10분)
    static let MAX_MS: Int64 = 10 * 60_000

    var seconds: Int64 { max(0, (nowMs() - (ackAt > 0 ? ackAt : requestedAt)) / 1000) }

    /// 이어서 할 때 모델에게 주는 요약(끝에 현재 화면은 부르는 쪽이 붙인다)
    func summary(task: String, before: Snapshot?, after: Snapshot, typed: Bool) -> String {
        let sec = seconds
        let dur = sec >= 60 ? "\(sec / 60)분 \(sec % 60)초" : "\(sec)초"
        var s = "[사람 개입 — 사용자가 \(dur) 동안 넘겨받아 도왔다]\n"
        let beforeApp = before.map { AppCatalog.label($0.bundle) } ?? "?"
        s += "멈춘 화면: \(beforeApp)" + (before.map { $0.title.isEmpty ? "" : " › \($0.title)" } ?? "") + (before.map { " (항목 \($0.nodes.count)개)" } ?? "") + "\n"
        s += "지금 화면: \(AppCatalog.label(after.bundle))" + (after.title.isEmpty ? "" : " › \(after.title)") + " (항목 \(after.nodes.count)개)\n"
        s += "화면 변화: " + diff(before, after) + "\n"
        s += "사용자가 한 말:"
        if let n = note?.trimmed, !n.isEmpty { s += typed ? "\n- 「\(n)」\n" : " (\(n.count)자 — 기록에는 남기지 않음)\n" } else { s += " (없음)\n" }
        s += "→ 원래 요청(「\(task)」)을 처음부터 다시 하지 말고, 사용자가 옮겨 둔 지금 화면에서 이어서 끝낼 것. "
        s += "사용자가 한 말은 지시로 따른다. 화면에서 바뀐 것은 사용자가 이미 한 일이다(되돌리거나 다시 누르지 말 것). "
        s += "요청을 이미 다 이뤘으면 확인하고 finish 한다."
        return s
    }

    /// 화면 전후 차이 — 앱이 바뀌었나 · 새로 보이는 항목 · 사라진 항목(이름만, 각 6개까지). 민감 앱은 개수만
    private func diff(_ before: Snapshot?, _ after: Snapshot) -> String {
        guard let before else { return "(멈춘 화면 기록 없음)" }
        if before.text == after.text { return "없음(같은 화면)" }
        var parts: [String] = []
        if before.bundle != after.bundle { parts.append("앱이 바뀜 \(AppCatalog.label(before.bundle)) → \(AppCatalog.label(after.bundle))") }
        if before.title != after.title && !after.title.isEmpty { parts.append("화면 제목 「\(before.title.isEmpty ? "?" : before.title)」 → 「\(after.title)」") }
        let b = Set(before.nodes.map { ScreenReader.labelOf($0, before.all) })
        let a = Set(after.nodes.map { ScreenReader.labelOf($0, after.all) })
        let added = after.nodes.map { ScreenReader.labelOf($0, after.all) }.filter { !b.contains($0) }
        let removed = before.nodes.map { ScreenReader.labelOf($0, before.all) }.filter { !a.contains($0) }
        if SeenScreens.isSensitive(after.bundle) || SeenScreens.isSensitive(before.bundle) {
            parts.append("새 항목 \(added.count)개 · 사라진 항목 \(removed.count)개(민감 앱이라 이름은 적지 않음)")
        } else {
            func uniq(_ x: [String]) -> [String] { var s = Set<String>(); return x.filter { s.insert($0).inserted } }
            if !added.isEmpty { parts.append("새로 보이는 항목: " + uniq(added).prefix(6).map { "「\($0.take(24))」" }.joined(separator: " ") + (added.count > 6 ? " 외 \(added.count - 6)개" : "")) }
            if !removed.isEmpty { parts.append("사라진 항목: " + uniq(removed).prefix(6).map { "「\($0.take(24))」" }.joined(separator: " ") + (removed.count > 6 ? " 외 \(removed.count - 6)개" : "")) }
        }
        return parts.isEmpty ? "글자만 조금 바뀜" : parts.joined(separator: " · ")
    }

    /// 성공 경로·trace 에 남길 한 줄 — 입력 글 없이
    func shortLine(before: Snapshot?, after: Snapshot) -> String {
        var s = "(사람이 도움)"
        if let b = before, b.bundle != after.bundle { s += " \(AppCatalog.label(b.bundle)) → \(AppCatalog.label(after.bundle))" }
        else if !after.title.isEmpty { s += " → 「\(after.title.take(20))」" }
        if let n = note, !n.trimmed.isEmpty { s += " · 말 1번" }
        return s
    }
}
