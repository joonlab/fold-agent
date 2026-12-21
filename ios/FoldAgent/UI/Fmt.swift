import Foundation

/// 글자 만들기 — 시각·날짜 머리·도구 이름·단계 묶음 요약(안드로이드 ui/Format.kt 그대로)
enum Fmt {
    private static func df(_ f: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "ko_KR"); d.dateFormat = f; return d
    }
    private static let hm = df("a h:mm")          // 「오후 9:41」
    private static let md = df("M/d")
    private static let mdLong = df("M월 d일")
    private static let ymdLong = df("yyyy년 M월 d일")
    private static let hmShort = df("H:mm")

    static func dayStart(_ t: Date = Date()) -> Date { Calendar.current.startOfDay(for: t) }
    private static let DAY: TimeInterval = 86_400

    /// 목록 줄 오른쪽 위: 오늘 「오후 9:41」 · 어제 「어제」 · 그 전 「9/24」
    static func rowTime(_ t: Date) -> String {
        let today = dayStart()
        if t >= today { return hm.string(from: t) }
        if t >= today.addingTimeInterval(-DAY) { return "어제" }
        return md.string(from: t)
    }

    /// sticky 날짜 머리: 오늘 · 어제 · 9월 24일 · 지난해 이전은 2025년 9월 24일
    static func dayHead(_ t: Date) -> String {
        let today = dayStart()
        if t >= today { return "오늘" }
        if t >= today.addingTimeInterval(-DAY) { return "어제" }
        let cal = Calendar.current
        return cal.component(.year, from: t) == cal.component(.year, from: today) ? mdLong.string(from: t) : ymdLong.string(from: t)
    }

    static func whenLong(_ t: Date) -> String { "\(dayHead(t)) \(hm.string(from: t))" }
    static func clock(_ t: Date) -> String { hm.string(from: t) }

    /// 경과 「41초」 · 「3분 12초」
    static func dur(_ sec: TimeInterval) -> String {
        let s = max(0, Int(sec))
        return s < 60 ? "\(s)초" : "\(s / 60)분" + (s % 60 > 0 ? " \(s % 60)초" : "")
    }
    static func durMs(_ ms: Int) -> String { dur(TimeInterval(ms) / 1000) }

    static func source(_ s: String) -> String {
        switch s { case "voice": return "음성"; case "text": return "입력"; case "popup": return "빠른 입력"; case "control": return "제어 센터"
        case "adb": return "시험"; case "job": return "맡긴 일"; default: return "" }
    }
    static func sourceIcon(_ s: String) -> String {
        switch s { case "voice": return "mic"; case "popup", "control": return "zap"; case "adb": return "terminal"; case "job": return "clock"; default: return "keyboard" }
    }

    static func tool(_ t: String) -> String {
        let m: [String: String] = [
            "open_app": "앱 열기", "tap": "탭", "long_press": "길게 누르기", "type_text": "입력", "scroll": "스크롤",
            "swipe": "밀기", "global": "이동", "look": "화면 보기", "note": "메모", "capture": "캡처",
            "write_note": "노트 쓰기", "open_link": "링크 열기", "open_settings": "설정 열기", "open_screen": "화면 열기",
            "set_alarm": "알람", "set_timer": "타이머", "wait": "기다림", "geocode": "위치 찾기", "list_apps": "앱 목록",
            "quick_toggle": "빠른 설정", "share_images": "사진 공유", "trash_captures": "캡처 지우기", "stopwatch": "스톱워치",
            "media": "미디어", "volume": "음량", "brightness": "밝기", "sound_mode": "소리 모드", "clipboard": "클립보드",
            "flashlight": "손전등", "system_setting": "시스템 설정", "tap_point": "좌표 탭", "save_to_downloads": "다운로드 저장",
            "agenda": "일정 보기", "briefing": "브리핑", "mail_list": "메일 목록", "mail_read": "메일 읽기",
            "memory_search": "기억 찾기", "memory_get": "기억 보기", "memory_add": "기억 추가",
            "event_create": "일정 만들기", "event_delete": "일정 지우기", "mail_send": "메일 보내기", "mail_reply": "답장",
            "web_search": "웹 검색", "read_url": "링크 읽기", "image_gen": "그림",
            "skill_search": "스킬 찾기", "skill_view": "스킬 읽기", "run": "스킬 실행", "code_run": "코드 실행",
            "mcp_tools": "MCP 도구 목록", "mcp_call": "MCP 호출", "job_status": "작업 상태", "job_cancel": "작업 취소",
            "claude_task": "맡긴 일", "choose_way": "방법 고르기", "finish": "마침",
        ]
        return m[t] ?? t
    }

    /// 목록 줄 왼쪽 타일 아이콘 — 마지막 턴의 마지막 도구 계열. 없으면 말풍선
    static func toolIcon(_ t: String) -> String {
        switch t {
        case "open_app", "open_screen", "list_apps": return "app"
        case "type_text", "clipboard": return "type"
        case "tap", "long_press", "swipe", "scroll", "global", "tap_point": return "tap"
        case "write_note", "note": return "note"
        case "geocode", "open_link": return "map"
        case "open_settings", "quick_toggle", "volume", "brightness", "sound_mode", "flashlight", "media": return "wrench"
        case "capture", "share_images", "trash_captures", "image_gen": return "camera"
        case "look": return "eye"
        case "web_search", "read_url": return "search"
        case "skill_search", "skill_view", "run", "code_run", "mcp_tools", "mcp_call", "job_status", "job_cancel", "claude_task": return "terminal"
        case "agenda", "event_create", "event_delete", "set_alarm", "set_timer", "stopwatch", "wait": return "clock"
        case "mail_list", "mail_read", "mail_send", "mail_reply", "briefing", "memory_search", "memory_get", "memory_add": return "note"
        default: return "chat"
        }
    }

    /// 「단계 6개 · 앱 열기 · 탭 ×3 · 입력」(처음 나온 순서, 최대 4종)
    static func stepsLine(_ tools: [String]) -> String {
        var order: [String] = []; var counts: [String: Int] = [:]
        for t in tools { if counts[t] == nil { order.append(t) }; counts[t, default: 0] += 1 }
        let parts = order.prefix(4).map { k in tool(k) + ((counts[k] ?? 0) > 1 ? " ×\(counts[k]!)" : "") }
        return "단계 \(tools.count)개" + parts.map { " · \($0)" }.joined() + (order.count > 4 ? " …" : "")
    }

    /// 실패 계열 상태(ok·cancel·running·paused·빈 값 말고 전부)
    static func failed(_ s: String) -> Bool { !s.isEmpty && !["ok", "cancel", "running", "paused"].contains(s) }

    static func statusLabel(_ s: String) -> String {
        switch s { case "failed": return "실패"; case "stuck": return "막힘"; case "limit": return "단계 한도"; case "error": return "오류"
        case "cancel": return "멈춤"; case "paused": return "이어서 하기 대기"; default: return s }
    }

    static func size(_ b: Int) -> String {
        if b >= 1_048_576 { return String(format: "%.1fMB", Double(b) / 1_048_576) }
        if b >= 1024 { return "\(b / 1024)KB" }
        return "\(b)B"
    }

    /// 대화방 칩 짧은 이름(12자)
    static func short(_ s: RecordSummary) -> String {
        let t = (s.title.isEmpty ? s.lastRequest : s.title).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return t.count > 12 ? String(t.prefix(11)) + "…" : t
    }
    static func whenShort(_ t: Date, now: Date = Date()) -> String {
        if Calendar.current.isDate(t, inSameDayAs: now) { return hmShort.string(from: t) }
        return now.timeIntervalSince(t) < 2 * DAY ? "어제" : md.string(from: t)
    }

    /// 빌드 시각 — 실행 파일의 수정 시각
    static var buildTime: String = {
        let d = (Bundle.main.executableURL).flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date } ?? Date()
        return df("yyyy-MM-dd HH:mm").string(from: d)
    }()
}

/// 상태 문장 정리 — 안드로이드 Plain.of 자리(여러 공백·줄바꿈을 그대로 두되 앞뒤를 걷는다)
enum PlainText { static func of(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) } }

let HITL_PAUSED_TEXT = "⏸ 사용자 차례 — 조작하거나 말한 뒤 ▶ 이어서"
