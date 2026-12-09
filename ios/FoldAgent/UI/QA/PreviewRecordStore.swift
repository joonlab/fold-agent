#if DEBUG
import Foundation
import UIKit

/// 시험용 가짜 저장소(DEBUG · -qaSeed 1). 메모리에만 있고 앱을 끄면 사라진다.
/// 방 8개(작업 중·고정·실패·취소·여러 턴·첨부·시험) + 휴지통 2 + 보관 1. 이미지 첨부는 Paths.files/qa/ 에 그려 둔다.
final class PreviewRecordStore: RecordStore {
    private let lock = NSLock()
    private var rooms: [String: RecordSummary] = [:]
    private var cards: [String: [TurnCard]] = [:]
    private var current = "r2"

    init() { seed() }

    private func at(_ dayOffset: Int, _ h: Int, _ m: Int) -> Date {
        let d = Calendar.current.date(byAdding: .day, value: dayOffset, to: Fmt.dayStart())!
        return d.addingTimeInterval(TimeInterval(h * 3600 + m * 60))
    }
    private func nowMinus(_ min: Double) -> Date { Date().addingTimeInterval(-min * 60) }

    private func add(_ id: String, _ title: String, summary: String, source: String = "voice", pinned: Bool = false, archived: Bool = false,
                     trashed: Date? = nil, updated: Date, status: String, tool: String, turns: [TurnCard]) {
        rooms[id] = RecordSummary(id: id, title: title, titleSource: "llm", summary: summary, source: source, pinned: pinned, archived: archived,
                                  trashedAt: trashed, created: turns.first?.t ?? updated, updated: updated, turns: turns.count,
                                  lastStatus: status, lastRequest: turns.last?.request ?? "", lastTool: tool)
        cards[id] = turns
    }

    private func turn(_ run: String, _ req: String, _ final: String, status: String = "ok", t: Date, ms: Int, source: String = "voice",
                      steps: [(String, String)] = [], confirms: [ConfirmMark] = [], att: [Attachment] = [], files: [UserFile] = [], rating: Bool? = nil) -> TurnCard {
        TurnCard(run: run, title: "", request: req, final: final, status: status, t: t, ms: ms, source: source, rating: rating,
                 steps: steps.map { StepLine(tool: $0.0, summary: $0.1) }, confirms: confirms, attachments: att, userFiles: files)
    }

    private func seed() {
        let imgs = drawImages()
        // 1. 작업 중(실행 상태 -qaState 와 짝)
        add("r1", "화면 밝기 40%로 낮추기", summary: "설정 › 디스플레이에서 밝기 막대를 옮기는 중", updated: nowMinus(0.2), status: "running", tool: "brightness", turns: [])
        // 2. 고정 · 2턴 · 확인 기록 · 평가
        let t2 = nowMinus(30)
        add("r2", "엄마에게 도착 문자", summary: "「오늘 7시쯤 도착해요」를 보냈어요 · 확인 1회", pinned: true, updated: t2.addingTimeInterval(180), status: "ok", tool: "type_text", turns: [
            turn("run-r2-1", "엄마한테 7시쯤 도착한다고 문자 보내 줘", "엄마에게 「오늘 7시쯤 도착해요」를 보냈어요.", t: t2, ms: 29_000,
                 steps: [("open_app", "메시지"), ("tap", "엄마"), ("tap", "입력칸"), ("type_text", "오늘 7시쯤 도착해요"), ("tap", "보내기"), ("look", "보낸 말풍선 확인")],
                 confirms: [ConfirmMark(question: "엄마에게 문자 보내기", result: "ok", t: t2.addingTimeInterval(20))], rating: true),
            turn("run-r2-2", "기차 타고 간다고도 덧붙여 줘", "「기차 타고 가요」를 이어서 보냈어요.", t: t2.addingTimeInterval(180), ms: 12_000, source: "text",
                 steps: [("tap", "입력칸"), ("type_text", "기차 타고 가요"), ("tap", "보내기")],
                 confirms: [ConfirmMark(question: "엄마에게 문자 보내기", result: "ok", t: t2.addingTimeInterval(190))]),
        ])
        // 3. 링크 첨부 · 마크다운 목록
        let t3 = nowMinus(70)
        add("r3", "쿠팡 주문 3건 배송 조회", summary: "3건 모두 내일 도착 예정이에요", updated: t3, status: "ok", tool: "web_search", turns: [
            turn("run-r3", "쿠팡 주문한 거 언제 와?", "**3건 모두 내일 도착 예정**이에요.\n\n- 무선 충전기 — 내일 오전\n- 커피 원두 1kg — 내일 오전\n- 수건 6장 — 내일 오후\n\n자세한 건 [배송 조회](https://www.coupang.com/)에서 볼 수 있어요.", t: t3, ms: 41_000,
                 steps: [("open_app", "쿠팡"), ("tap", "마이쿠팡"), ("tap", "주문 목록"), ("look", "배송 상태"), ("scroll", "아래로")],
                 att: [Attachment(kind: "link", title: "쿠팡 주문 목록", url: "https://www.coupang.com/", localPath: nil, mime: nil, size: nil, jobId: nil)]),
        ])
        // 4. 실패
        let t4 = nowMinus(140)
        add("r4", "TMAP 서울역까지 길찾기", summary: "출발지 「회사」를 찾지 못해 멈췄어요", updated: t4, status: "failed", tool: "geocode", turns: [
            turn("run-r4", "회사에서 서울역까지 길 찾아 줘", "출발지 「회사」를 지도에서 찾지 못했어요. 회사 주소를 알려 주시면 다시 해 볼게요.", status: "failed", t: t4, ms: 33_000,
                 steps: [("geocode", "회사"), ("open_app", "TMAP"), ("tap", "출발지"), ("type_text", "회사")]),
        ])
        // 5. 어제 · 3턴 · 파일 첨부 · 사용자 파일
        let t5 = at(-1, 15, 10)
        add("r5", "주간회의 메모 이어쓰기", summary: "메모 「11월 주간회의」 끝에 두 문단을 붙였어요", source: "text", updated: t5.addingTimeInterval(1500), status: "ok", tool: "write_note", turns: [
            turn("run-r5-1", "주간회의 메모 열어 줘", "메모 앱에서 「11월 주간회의」를 열었어요.", t: t5, ms: 9_000, source: "text", steps: [("open_app", "메모"), ("tap", "11월 주간회의")]),
            turn("run-r5-2", "이 파일 내용 요약해서 끝에 붙여 줘", "요약 두 문단을 메모 끝에 붙였어요. 원문 요약은 첨부 파일로도 남겨 뒀어요.", t: t5.addingTimeInterval(600), ms: 52_000, source: "text",
                 steps: [("read_url", "회의록.pdf"), ("tap", "메모 끝"), ("type_text", "요약 2문단")],
                 att: [Attachment(kind: "file", title: "회의록-요약.txt", url: nil, localPath: "qa/summary.txt", mime: "text/plain", size: 2_310, jobId: nil)],
                 files: [UserFile(title: "회의록.pdf", mime: "application/pdf", size: 1_843_200, fileId: nil)]),
            turn("run-r5-3", "제목에 날짜도 넣어 줘", "제목을 「11월 주간회의 (11/7)」로 바꿨어요.", t: t5.addingTimeInterval(1500), ms: 14_000, steps: [("tap", "제목"), ("type_text", "(11/7)")], rating: false),
        ])
        // 6. 어제 · 취소 · 이미지 첨부
        let t6 = at(-1, 11, 40)
        add("r6", "단체방 사진 저장", summary: "4단계에서 사용자가 멈췄어요", updated: t6, status: "cancel", tool: "capture", turns: [
            turn("run-r6", "가족 단체방 사진 저장해 줘", "사진 2장을 저장한 뒤 멈췄어요.", status: "cancel", t: t6, ms: 21_000,
                 steps: [("open_app", "카카오톡"), ("tap", "가족"), ("capture", "사진 1"), ("capture", "사진 2")],
                 att: imgs.map { Attachment(kind: "image", title: $0, url: nil, localPath: "qa/\($0)", mime: "image/png", size: 120_000, jobId: nil) }),
        ])
        // 7. 지난 날 · 코드 블록
        let t7 = at(-5, 9, 2)
        add("r7", "오늘 일정 브리핑", summary: "일정 3건 · 메일 2통 요약", source: "popup", updated: t7, status: "ok", tool: "briefing", turns: [
            turn("run-r7", "오늘 브리핑 해 줘", "## 오늘\n1. 10:00 주간회의\n2. 14:00 고객 통화\n3. 19:00 저녁 약속\n\n> 메일 2통이 답을 기다려요.\n\n```\nagenda --today\n3 events\n```", t: t7, ms: 18_000, source: "popup",
                 steps: [("agenda", "오늘"), ("mail_list", "안 읽은 메일")]),
        ])
        // 8. 시험
        let t8 = nowMinus(200)
        add("r8", "시험: 설정 열기", summary: "설정 앱을 열었어요", source: "adb", updated: t8, status: "ok", tool: "open_app", turns: [
            turn("run-r8", "설정 열어 줘", "설정 앱을 열었어요.", t: t8, ms: 4_000, source: "adb", steps: [("open_app", "설정")]),
        ])
        // 보관 · 휴지통
        add("a1", "지난주 택배 반품", summary: "반품 접수 완료", archived: true, updated: at(-9, 13, 0), status: "ok", tool: "tap", turns: [
            turn("run-a1", "택배 반품 접수해 줘", "반품을 접수했어요.", t: at(-9, 13, 0), ms: 60_000)])
        add("x1", "알람 7시로", summary: "알람을 맞췄어요", trashed: Date().addingTimeInterval(-3 * 86_400), updated: at(-4, 22, 0), status: "ok", tool: "set_alarm", turns: [
            turn("run-x1", "내일 7시 알람", "7시 알람을 맞췄어요.", t: at(-4, 22, 0), ms: 8_000)])
        add("x2", "날씨 묻기", summary: "맑음 21도", trashed: Date().addingTimeInterval(-20 * 86_400), updated: at(-21, 8, 0), status: "ok", tool: "web_search", turns: [
            turn("run-x2", "오늘 날씨", "맑고 21도예요.", t: at(-21, 8, 0), ms: 6_000)])
    }

    private func drawImages() -> [String] {
        let dir = Paths.dir("qa")
        try? "11월 주간회의 요약\n\n1. 일정 조정\n2. 다음 주 목표".write(to: dir.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        let specs: [(String, UIColor, UIColor)] = [("family-1.png", .systemOrange, .systemPink), ("family-2.png", .systemTeal, .systemIndigo)]
        for (name, a, b) in specs {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { continue }
            let img = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 450)).image { c in
                let cg = c.cgContext
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [a.cgColor, b.cgColor] as CFArray, locations: [0, 1])!
                cg.drawLinearGradient(g, start: .zero, end: CGPoint(x: 600, y: 450), options: [])
                UIColor.white.withAlphaComponent(0.85).setFill()
                cg.fillEllipse(in: CGRect(x: 380, y: 60, width: 120, height: 120))
                UIColor.black.withAlphaComponent(0.25).setFill()
                cg.fill(CGRect(x: 0, y: 330, width: 600, height: 120))
            }
            try? img.pngData()?.write(to: url)
        }
        return specs.map(\.0)
    }

    // MARK: RecordStore

    func list(_ f: RecordFilter) -> [RecordSummary] {
        lock.lock(); defer { lock.unlock() }
        var r = Array(rooms.values)
        switch f.shelf {
        case .active: r = r.filter { !$0.archived && $0.trashedAt == nil }
        case .archived: r = r.filter { $0.archived && $0.trashedAt == nil }
        case .trash: r = r.filter { $0.trashedAt != nil }
        }
        if !f.includeTests { r = r.filter { $0.source != "adb" } }
        if f.pinnedOnly { r = r.filter(\.pinned) }
        if let s = f.since { r = r.filter { $0.updated >= s } }
        if let st = f.status { r = r.filter { $0.lastStatus == st } }
        let q = f.query.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { r = r.filter { $0.title.contains(q) || $0.lastRequest.contains(q) || $0.summary.contains(q) } }
        return r.sorted { ($0.pinned ? 1 : 0, $0.updated) > ($1.pinned ? 1 : 0, $1.updated) }
    }
    func get(_ id: String) -> [TurnCard]? { lock.lock(); defer { lock.unlock() }; return cards[id] }
    func trace(_ runId: String) -> URL? { nil }
    func currentId() -> String { lock.lock(); defer { lock.unlock() }; return current }
    func select(_ id: String) throws { lock.lock(); current = id; lock.unlock() }
    func startNew() -> String {
        let id = "n" + String(Int(Date().timeIntervalSince1970))
        lock.lock()
        rooms[id] = RecordSummary(id: id, title: "", titleSource: "rule", summary: "", source: "text", pinned: false, archived: false, trashedAt: nil,
                                  created: Date(), updated: Date(), turns: 0, lastStatus: "", lastRequest: "", lastTool: "")
        cards[id] = []; current = id
        lock.unlock()
        Records.post(.changed(id)); return id
    }
    func appendTurn(_ id: String, turn: JSON, source: String) {}
    func historyMessages(_ id: String) -> [JSON] { [] }
    func rate(_ runId: String, good: Bool) {}
    func applyGenerated(_ id: String, title: String?, summary: String?, turnRun: String?, turnTitle: String?) {}
    private func mutate(_ id: String, _ f: (inout RecordSummary) -> Void) {
        lock.lock(); if var r = rooms[id] { f(&r); rooms[id] = r }; lock.unlock()
        Records.post(.changed(id))
    }
    func rename(_ id: String, title: String) { mutate(id) { $0.title = title; $0.titleSource = "user" } }
    func pin(_ id: String, _ on: Bool) { mutate(id) { $0.pinned = on } }
    func archive(_ id: String, _ on: Bool) { mutate(id) { $0.archived = on } }
    func delete(_ id: String) { mutate(id) { $0.trashedAt = Date() }; Records.post(.removed(id, toTrash: true)) }
    func restore(_ id: String) -> String { mutate(id) { $0.trashedAt = nil }; Records.post(.restored(id)); return id }
    func purge(_ ids: [String]?, olderThanDays: Int) -> Int {
        lock.lock(); let gone = (ids ?? []).filter { rooms[$0]?.trashedAt != nil }; gone.forEach { rooms[$0] = nil; cards[$0] = nil }; lock.unlock()
        Records.post(.purged(gone, runs: gone.count)); return gone.count
    }
    func rebuildIndex() {}
}
#endif
