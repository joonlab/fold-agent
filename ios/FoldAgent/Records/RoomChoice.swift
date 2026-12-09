import Foundation

/// 「이번 요청을 어느 대화방에 넣을까」 — 빠른 입력 카드와 홈 입력줄이 같은 규칙·같은 칩을 쓴다(2026-09-27 사용자 결정). 안드로이드 records/RoomChoice.kt.
/// 기본: 현재 방이 1분(Prefs.continueWindowSec) 안에 갱신됐으면 그 방에 이어서, 아니면 새 대화.
/// 칩: [이어서·현재 방](시간 안일 때만) [＋ 새 대화] [최근 방 3개] — 하나만 고른다.
/// (3분 기본이던 때는 메일·카톡·알람·음악 4건이 한 방에 쌓여 넷째 요청에 이전 대화 27개가 딸려 갔다)
enum RoomChoice {
    static let RECENT = 3

    /// id == nil 이면 새 대화. label = 칩 글자, room = 보낸 뒤 표시에 쓰는 방 이름
    struct Option: Hashable { var id: String?; var label: String; var room: String }
    struct Choice { var options: [Option]; var defaultIndex: Int }

    /// 메인 밖에서 부를 것(목록을 읽는다)
    static func build(_ store: RecordStore, windowSec: Int = Prefs.continueWindowSec, now: Date = Date()) -> Choice {
        let cur = store.currentId()
        let rooms = store.list(RecordFilter()).filter { $0.turns > 0 }.sorted { $0.updated > $1.updated }
        let curSum = rooms.first { $0.id == cur }
        let fresh = curSum != nil && windowSec > 0 && now.timeIntervalSince(curSum!.updated) < Double(windowSec)
        var out: [Option] = []
        if fresh, let c = curSum { out.append(Option(id: c.id, label: "이어서 · \(short(c))", room: short(c))) }
        out.append(Option(id: nil, label: "＋ 새 대화", room: "새 대화"))
        for r in rooms.filter({ !fresh || $0.id != curSum!.id }).prefix(RECENT) {
            out.append(Option(id: r.id, label: "\(short(r)) · \(whenShort(r.updated, now))", room: short(r)))
        }
        return Choice(options: out, defaultIndex: 0)
    }

    /// 고른 칩대로 현재 방을 바꾼다. 작업 중이면 select 가 throw — 부르는 쪽이 busy 를 먼저 거른다. @return 들어갈 방 id
    static func apply(_ store: RecordStore, _ opt: Option) throws -> String {
        guard let id = opt.id else { return store.startNew() }
        if store.currentId() != id { try store.select(id) }
        return id
    }

    /// 보낸 직후 상태 줄
    static func sentLabel(_ opt: Option) -> String { opt.id == nil ? "＋ 새 대화" : "↳ 「\(opt.room)」에 이어서" }

    private static func short(_ s: RecordSummary) -> String {
        let t = RX.squash(s.title.xTrim.isEmpty ? s.lastRequest : s.title)
        return t.count > 12 ? t.xTake(11) + "…" : t
    }

    private static func whenShort(_ t: Date, _ now: Date) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR")
        if cal.isDate(t, inSameDayAs: now) { f.dateFormat = "H:mm"; return f.string(from: t) }
        if now.timeIntervalSince(t) < 2 * 86_400 { return "어제" }
        f.dateFormat = "M/d"; return f.string(from: t)
    }
}
