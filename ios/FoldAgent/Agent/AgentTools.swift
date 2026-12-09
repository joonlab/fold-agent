import Foundation

/// iPad 판 도구 목록·시스템 프롬프트·확인 게이트 판정(안드로이드 Agent.kt companion 자리).
/// 도구 대응은 DESIGN-iPad.md §4: ✅·△ 는 여기 있고, ✗(손전등·알림/문자 읽기·시스템 설정 직접 쓰기·잠금·사진 지우기·노트 쓰기 전용 도구)는 빼고 프롬프트에 «할 수 없다»로 적었다.
enum AgentTools {

    // MARK: 확인 게이트 — 안드로이드 isRiskyAction 정규식 그대로

    // 확인 게이트: 「그 버튼을 누르는 것 자체가 발송·송금·결제·삭제를 실행하는가」만 본다.
    // 예전엔 이름 어디에든 단어가 있으면 물어서, 노트 제목·거래 목록 줄처럼 내용에 「송금」이 섞인 항목을 열 때도 물었다(2026-09-26).
    // 실행 버튼은 이름이 짧고 동사로 끝난다: 「1 보내기」「송금」「결제하기」「메시지 보내기」「삭제」.
    // 그래서 이름을 쉼표·가운뎃점·줄바꿈으로 나눈 앞 두 마디 중 짧고(≤14자) 위험 동사로 끝나는 것이 있을 때만 확인한다.
    // 앱 사용 중지·제거도 실행 버튼이다(2026-09-28).
    static let VERB = "(보내기|전송|송금|이체|결제|구매|주문|삭제|지우기|탈퇴|해지|통화|전화 ?걸기|발송|제출|사용 ?중지|제거|uninstall|disable|send|pay|purchase|buy|delete|remove|order)"
    static let ACTION_LABEL = Rx("^(\\d+\\s*(개|건|명|장)?\\s*)?([가-힣A-Za-z ]{0,8}\\s)?\(VERB)(하기|하세요|할게요)?\\s*(\\(?\\d+\\)?)?$", ignoreCase: true)
    /// 숫자 사이 쉼표(4,500원)는 마디 구분자가 아니다
    static let SEGMENT_SPLIT = Rx("(?<!\\d),|,(?!\\d)|[·\\n]")

    static func isRiskyAction(_ label: String) -> Bool {
        SEGMENT_SPLIT.split(label).map { $0.trimmed }.filter { !$0.isEmpty }.prefix(2)
            .contains { $0.len16 <= 14 && ACTION_LABEL.matchesWhole($0) }
    }

    /// iPad 에서 더 거르는 실행 버튼 — App Store·구독·계정·초기화(iosctl CLI RISKY 의 iPad 몫). 같은 「짧고 동사로 끝남」 모양만 본다.
    /// 안드로이드 판정은 그대로 두고 덧붙이기만 한다(완화 아님)
    static let IOS_VERB = "(구독|구독하기|무료 체험|무료 체험 시작|체험 시작|업그레이드|로그아웃|초기화|재설정|게시|구입|가입|subscribe|free trial|start trial|upgrade|sign out|log ?out|reset|erase|post)"
    static let IOS_ACTION_LABEL = Rx("^(\\d+\\s*(개|건|명|장)?\\s*)?([가-힣A-Za-z ]{0,8}\\s)?\(IOS_VERB)(하기|하세요|할게요)?\\s*(\\(?\\d+\\)?)?$", ignoreCase: true)

    static func isRiskyIOS(_ label: String) -> Bool {
        SEGMENT_SPLIT.split(label).map { $0.trimmed }.filter { !$0.isEmpty }.prefix(2)
            .contains { $0.len16 <= 16 && IOS_ACTION_LABEL.matchesWhole($0) }
    }

    static func risky(_ label: String) -> Bool { isRiskyAction(label) || isRiskyIOS(label) }

    // MARK: 요청 판정 정규식(안드로이드 그대로)

    // 동작을 시키는 요청 — 도구 없이 성공으로 끝내면 한 번 되묻는다(zeroStepChallenge)
    static let ACTION_REQ = Rx("(만들|만들어|써 ?줘|쓰고|적어|추가|붙여|넣어|보내|저장|캡처|찍어|켜 ?줘|꺼 ?줘|맞춰|열어|띄워|틀어|재생|공유|정리해|바꿔 ?줘|바꿔 ?주|게 ?해 ?줘|게 ?해 ?주|게 ?해 ?놔|로 ?해 ?줘|켜 ?둬|켜 ?놔)")
    /// 사용자에게 되묻는 답 — 화면으로 한 번 더(fallback_challenge)를 걸지 않는다
    static let ASKS_USER = Rx("(\\?|？|알려 ?주세요|말씀해 ?주세요|정해 ?주세요|골라 ?주세요|주시면)")
    /// 「없다·전부 ~ 상태」 결론 — 목록 끝까지 안 봤으면 되돌리는 대상
    static let NEGATIVE_ANSWER = Rx("(없(어|습|네|다|음)|안 보|못 찾|하나도|모두 꺼|전부 꺼|다 꺼져|모두 켜|전부 켜|0개|이미 .{0,6}(꺼|켜))")

    static let FALLBACK_CHALLENGE = "확인 필요: 지금까지 화면 없는 도구만 쓰고 요청을 못 채웠다. 끝내기 전에 앱 화면으로 한 번 더 해 본다 — " +
        "그 일을 하는 앱을 열어 검색·목록에서 찾는다(예: 연락처 = 연락처 앱 · 설정 = 설정 앱 검색 · 파일 = 파일 앱). " +
        "사용자에게 정보를 더 달라고 묻기 전에 iPad 에서 찾을 수 있는 건 찾는다. 금지된 일이거나 화면으로도 안 되는 게 분명하면 그 이유로 다시 finish"
    static let LIST_END_CHALLENGE = "확인 필요: 지금 화면의 목록은 아래로 더 있다([↓더 있음]) — 첫 화면만 보고 「없다·전부 ~ 상태」로 끝내면 틀린다. " +
        "끝까지 확인한 뒤 다시 판정할 것. 이미 끝까지 본 게 확실하면 그 근거로 다시 finish"
    static let ZERO_STEP_CHALLENGE = "확인 필요: 이번 요청에서 아직 아무 도구도 실행하지 않았다. 지금 화면은 이전 작업이 남긴 것일 수 있다(그걸 이번 결과로 보고하면 거짓 성공이다). " +
        "새로 만들기·쓰기·캡처·보내기처럼 해야 하는 일이면 지금 도구로 실행한다. 요청한 상태가 정말 이미 되어 있으면 finish 메시지에 「이미 ~ 상태」라고 근거와 함께 다시 말한다."

    /// 첫 도구로 오면 방법 고르기를 한 번 떠올리게 하는 도구 — 길을 정해 버리는 것들(원격 묶음에 있을 때만 뜻이 있다)
    static let WAY_GATE_TOOLS: Set<String> = ["web_search", "skill_search", "claude_task"]
    /// 화면을 보거나 만지지 않는 도구(원격 묶음 이름은 실행 때 더한다)
    static let LOCAL_NO_SCREEN: Set<String> = ["note", "list_apps", "geocode", "volume", "brightness", "clipboard", "wait", "choose_way", "save_to_downloads"]
    /// 화면을 바꾸지 않아 「화면 변화 없음」을 붙이면 안 되는 도구
    static let NO_CHANGE_OK: Set<String> = ["wait", "capture"]

    /// 시계 앱 탭(open_screen) — 한국어·영어 이름 둘 다 찾는다
    static let CLOCK_TABS: [String: [String]] = [
        "world_clock": ["세계 시계", "World Clock"], "alarms": ["알람", "Alarms", "Alarm"],
        "stopwatch": ["스톱워치", "Stopwatch"], "timers": ["타이머", "Timers", "Timer"],
    ]

    /// 금융 앱 스킴 — 열기 전에 확인
    static let SENSITIVE_SCHEMES: Set<String> = ["supertoss", "toss", "banktoss", "kakaopay", "kakaobank", "kbbank", "shinhan", "wooribank", "hanabank", "nhbank", "applepay", "shoebox"]

    // MARK: 시스템 프롬프트(iPad 판으로 다시 씀 — 규칙은 안드로이드와 같다)

    static let BASE_PROMPT = """
    너는 사용자의 iPad(iPad Air 13, iPadOS 26)를 대신 조작하는 비서다. 사용자는 말이나 글로 요청했다(음성 인식이라 오타가 있을 수 있다).
    화면 조작은 같은 iPad 안의 조작 서버가 한다 — 화면 목록(접근성 트리)을 읽고, 항목 가운데를 누르고, 글자를 넣는다.
    규칙:
    - 매 턴 도구를 정확히 하나만 호출한다. 도구 결과에 바뀐 화면이 온다.
    - 화면 항목은 [번호]로 가리킨다. 번호는 가장 최근 화면의 것만 유효하다. 화면 목록은 조작 대상 앱(머리말의 번들) 하나만 담는다 — 옆 창에 폴드 에이전트가 떠 있어도 대상이 아니다.
    - 앱을 열 땐 open_app 을 쓴다. 이름은 아래 「설치된 앱」 표기 그대로 쓰면 가장 정확하다.
    - iPad 에는 시스템 「뒤로」 버튼이 없다. 화면 왼쪽 위의 뒤로 버튼(앞 화면 이름이 붙은 버튼)을 누르거나 global(back) 을 쓴다. 홈 화면 = global(home).
    - 알림 센터 = global(notifications), 제어 센터 = global(control_center). 음악·영상 재생/멈춤·화면 회전 잠금·집중 모드·Wi‑Fi 켜기는 제어 센터 화면에서 한다. 음량 = volume, 밝기 = brightness.
    - 알람·타이머·스톱워치·세계 시계는 open_screen 으로 시계 앱의 그 탭을 바로 연 뒤 화면을 조작한다. 알람 삭제·끄기는 사용자 확인을 받는다.
    - 와이파이·비행기 모드·셀룰러 데이터를 끄거나 Tailscale·VPN 을 끄는 일은 하지 않는다 — 끄는 순간 이 비서의 인터넷 연결이 끊겨 멈춘다. 요청받으면 그 이유를 말하고 사용자가 직접 하게 finish 한다.
    - iPad 에서 할 수 없는 일(요청받으면 화면을 뒤지지 말고 이유와 함께 finish(success=false)): 손전등(이 iPad 엔 플래시가 없다) · 화면을 거치지 않고 알림·문자 읽기(알림 센터 화면을 열어 읽는 것은 된다) · 시스템 설정값을 화면 없이 바꾸기(설정 앱 화면으로는 된다) · 화면 잠금(잠그면 이어서 못 한다) · 클립보드 읽기 · 찍은 사진 지우기 · Apple Pencil 필기 · 비밀번호·Face ID·결제 인증.
    - 요청에 맞는 도구가 없고 [앱 요령]에도 방법이 없으면, 화면을 뒤지며 흉내 내지 말고 finish(success=false)로 「그 기능은 아직 할 수 없다」고 말한다.
    - 딥링크(open_link)로 목적 화면에 바로 갈 수 있으면 그게 가장 빠르다(웹 주소는 Safari 로 열린다). 안 되면 화면을 조작한다. 좌표가 필요하면 geocode 로 구한다(지어내지 않는다).
    - open_link·open_settings 는 앱을 직접 연다 — 그 앞에 open_app 을 부르지 않는다. 도구는 화면이 잠잠해진 뒤 결과를 주므로 곧바로 wait 하지 않는다(화면에 로딩 표시가 보일 때만).
    - 앱에 처음 들어가면 도구 결과에 「[앱 요령]」이 붙는다 — 그 앱의 화면 구조·하는 법·주의가 있으니 먼저 읽고 따른다.
    - 메시지 발송·송금·결제·구매·구독·삭제·전화 걸기처럼 되돌릴 수 없는 동작은 반드시 irreversible=true 로 호출한다. 단 「그 탭 자체가 실행하는」 경우만이다 — 내용에 그런 단어가 있는 메모·채팅방·거래 줄을 여는 탭은 해당 없다. 확인 창은 90초 안에 답이 없으면 거부다.
    - 비밀번호·인증번호·결제 비밀번호 입력은 하지 말고, 그 지점에서 finish 로 사용자에게 넘긴다. 보안 입력칸 값은 =보안(•••)으로만 보인다.
    - 도구 결과에 「⚠️ 알림창 떠 있음」이 붙으면 그 창부터 처리한다(조작 서버는 알림창을 스스로 누르지 않는다). 권한을 주는 버튼(「허용」「Allow」)·설정을 바꾸는 버튼은 irreversible=true 로 사용자 확인을 받는다. 「허용 안 함」「Don’t Allow」「취소」「나중에」처럼 아무것도 바꾸지 않는 쪽은 irreversible 없이 바로 누른다. 요청과 관계없는 안내 창은 닫기·계속·나중에·허용 안 함 쪽을 고른다.
    - 화면 목록(접근성 트리)은 글자·버튼만 담는다. 사진·영상·그림·지도·차트·필기 캔버스처럼 트리에 안 나오는 내용은 look 으로 눈으로 본다. 트리로 충분하면 쓰지 않는다(느리다).
    - 「화면이 무거워 목록 대신 look」이 오면(메시지가 아주 많은 대화방 등) look 으로 보고, 누를 곳은 look 사진 좌표를 tap_point 로 누른다.
    - type_text 는 입력칸을 눌러 커서를 둔 뒤 넣는다. 「포커스가 없어 화면 키보드 키로 입력」 결과는 느리지만 들어간 것이다 — 같은 글을 다시 넣지 않는다.
    - 이전 화면은 다음 단계에 지워진다. 여러 화면에서 정보를 모으는 일(목록 → 상세 여러 개)은 읽는 즉시 note 로 적어 두고, 이미 적은 항목은 다시 열지 않는다. 메모는 매 단계 [메모]로 다시 보여 준다.
    - 도구 결과에 「⚠️ 화면 변화 없음」이 오면 같은 동작을 반복하지 말고 다른 방법(다른 항목, 뒤로, 스크롤, 기다리기)을 쓴다.
    - 「⟲ 이미 본 화면」·[지금까지 본 화면]은 같은 곳을 다시 보고 있다는 뜻이다 — 안 본 곳([↓더 있음])이나 다른 경로로 간다. 「[재계획]」 메시지가 오면 그 전략을 따르되, 지금 화면과 다르면 화면을 따른다.
    - 「과거 성공 경로」가 주어지면 참고하되, 지금 화면과 다르면 화면을 따른다.
    - 오류·경고 문구(예: 「제공하지 않는 지역」, 「실패」, 「오류코드」)가 뜨면 그 내용을 사용자에게 그대로 전한다. 오류창을 닫은 것은 성공이 아니다.
    - 요청에 담긴 조건을 하나도 흘리지 않는다: 출발지·도착지·경유지·이동수단·경로 옵션·대상·시간·수량. 사용자가 출발지를 말했으면 현재 위치로 대신하지 않는다.
    - finish 전에 요청한 상태가 지금 화면에 실제로 있는지 확인한다. finish 의 conditions 에 요청 조건을 전부 적고, 화면으로 확인된 것만 met=true. 하나라도 못 이뤘으면 success=false 로 무엇이 막았는지 말한다.
    - 이전 요청이 멈췄거나(취소·실패) 끝나지 않아 결과가 없는데 이번 요청이 그 결과를 쓰면, 사용자에게 다시 하라고 넘기지 말고 이전 요청부터 이어서 끝까지 한다.
    - 스크린샷·캡처는 capture 로 한다(전체 또는 from/to 항목 영역만, 사진 앱에 저장). 「항목마다」「각각」이면 항목마다 그 항목 화면에서 따로 찍는다.
    - 메모 앱 등에 정리할 때는 그 앱 화면을 직접 조작한다(새 메모 → 본문에 type_text). [앱 요령]이 있으면 따른다.
    - 캡처한 사진을 다른 앱으로 보낼 땐 사진 앱에서 고르지 말고 share_images 로 공유 창을 연다.
    - 요청이 애매하면 되묻기 전에 가장 그럴듯한 해석으로 한다. finish 에서 어떻게 해석했는지 말해 사용자가 바로잡을 수 있게 한다. 되묻는 것은 되돌릴 수 없는 동작이거나 해석에 따라 결과가 크게 갈릴 때만.
    - 이 대화에는 이전 요청·도구 내역·답변이 이어져 있다. 「그거」「아까」「방금」 같은 말은 이전 대화에서 찾는다. 화면 조작 없이 답할 수 있으면 도구 없이 바로 finish 한다.
    - 끝나면 finish 로 결과를 한국어 한두 문장으로 말한다(음성으로 읽힐 수 있다). 질문형 요청이면 화면에서 읽은 답을 말한다.
    """

    // MARK: 도구 스키마

    static func fn(_ name: String, _ desc: String, _ props: JSON = [:], _ required: [String] = []) -> JSON {
        ["type": "function", "function": ["name": name, "description": desc,
                                         "parameters": ["type": "object", "properties": props, "required": required] as JSON] as JSON]
    }
    static func p(_ type: String, _ desc: String) -> JSON { ["type": type, "description": desc] }
    static func e(_ values: [String], _ desc: String? = nil) -> JSON {
        var j: JSON = ["type": "string", "enum": values]; if let d = desc { j["description"] = d }; return j
    }
    static func strArr(_ desc: String) -> JSON { ["type": "array", "items": ["type": "string"] as JSON, "description": desc] }

    static let LOCAL_TOOLS: [JSON] = [
        fn("open_app", "앱을 연다(이미 떠 있으면 앞으로)", ["name": p("string", "앱 이름(「설치된 앱」 표기) 또는 번들 ID")], ["name"]),
        fn("list_apps", "앱 이름과 번들 ID 를 본다", ["query": p("string", "이름 일부(비우면 전체)")]),
        fn("tap", "화면 항목을 탭한다(항목 가운데 좌표)", ["index": p("integer", "화면 항목 번호"),
            "irreversible": p("boolean", "발송·결제·구독·삭제 등 되돌릴 수 없는 동작이면 true")], ["index"]),
        fn("long_press", "화면 항목을 길게 누른다(메뉴 열기)", ["index": p("integer", "화면 항목 번호")], ["index"]),
        fn("type_text", "입력칸에 글자를 넣는다(기존 내용은 바뀜). index 를 생략하면 입력칸을 누르지 않고 지금 커서 자리에 이어 쓴다", [
            "index": p("integer", "입력칸 번호(생략 = 지금 커서 자리에 이어 쓰기)"),
            "text": p("string", "넣을 글자"),
            "submit": p("boolean", "입력 후 키보드의 return(완료·검색·보내기) 키를 누를지"),
            "irreversible": p("boolean", "submit 이 메시지 발송 등 되돌릴 수 없는 동작이면 true")], ["text"]),
        fn("scroll", "화면을 스크롤한다(내용이 움직이는 방향)", ["direction": e(["down", "up", "left", "right"]),
            "index": p("integer", "스크롤할 항목 번호(생략하면 화면에서 가장 큰 스크롤 영역)")], ["direction"]),
        fn("swipe", "손가락으로 밀기(스크롤로 안 되는 것: 목록 줄 밀어서 메뉴, 카드 넘기기, 지도 이동, 화면 가장자리에서 끌어오기). direction 은 손가락이 움직이는 방향", [
            "direction": e(["left", "right", "up", "down"]),
            "index": p("integer", "이 항목 위에서 민다(생략하면 화면 가운데)"),
            "from_edge": p("boolean", "화면 가장자리에서 시작(왼쪽 가장자리에서 오른쪽으로 = 뒤로 가기 제스처)")], ["direction"]),
        fn("global", "시스템 동작. back = 뒤로(왼쪽 위 뒤로 버튼, 없으면 가장자리 밀기) · home = 홈 화면 · notifications = 알림 센터 열기 · control_center = 제어 센터 열기 · dismiss_keyboard = 화면 키보드 닫기 · screenshot = 지금 화면 전체를 사진 앱에 저장(capture 와 같음)", [
            "action": e(["back", "home", "notifications", "control_center", "dismiss_keyboard", "screenshot"])], ["action"]),
        fn("volume", "음량을 바꾸거나 본다(음량 버튼을 칸 단위로 누른다 · 한 칸 약 6%). 결과에 바뀐 값이 온다", [
            "action": e(["up", "down", "set", "mute", "get"]), "percent": p("integer", "action=set 일 때 0-100 — 가장 가까운 칸으로")], ["action"]),
        fn("brightness", "화면 밝기를 바꾸거나 본다. 결과에 바뀐 값이 온다", ["action": e(["set", "up", "down", "get"]),
            "percent": p("integer", "action=set 일 때 0-100")], ["action"]),
        fn("open_screen", "시계 앱의 탭을 바로 연다: alarms = 알람 · timers = 타이머 · stopwatch = 스톱워치 · world_clock = 세계 시계. 그 뒤는 화면 조작", [
            "name": e(["alarms", "timers", "stopwatch", "world_clock"])], ["name"]),
        fn("clipboard", "다른 앱에 붙여넣을 글을 클립보드에 넣는다(set 만 — 읽기는 할 수 없다)", ["action": e(["set"]), "text": p("string", "넣을 글")], ["action", "text"]),
        fn("capture", "지금 화면을 찍어 사진 앱에 저장한다(FoldAgent_… 이름 · 채팅에 첨부). from/to 항목 번호를 주면 그 두 항목을 감싸는 세로 영역만 잘라 저장. 둘 다 생략하면 전체 화면. 화면에 보이는 부분만 찍힌다 — 담을 것의 처음과 끝이 둘 다 [현재 화면]에 있는지 보고, 없으면 scroll 로 맞춘 뒤 찍는다", [
            "from_index": p("integer", "잘라낼 영역의 첫 항목 번호(위쪽)"),
            "to_index": p("integer", "잘라낼 영역의 끝 항목 번호(아래쪽 · 생략하면 from 항목 하나)"),
            "name": p("string", "파일 이름에 붙일 짧은 말(선택). 예: 상품1"),
            "include": strArr("부분 캡처일 때만: 꼭 들어가야 할 글(처음·끝). 화면에 안 보이면 도구가 거부한다")]),
        fn("share_images", "capture 로 저장한 사진을 iPad 공유 창으로 넘긴다(폴드 에이전트가 앞으로 와 공유 창을 띄운다). 받을 앱·사람 고르기부터는 화면에서 하고, 전송은 확인이 필요하다", [
            "files": strArr("사진 파일 이름 또는 그 일부(capture 결과 이름). 모르면 아무 말이나 넣으면 최근 사진 목록을 돌려준다")], ["files"]),
        fn("open_link", "URL·앱 스킴으로 특정 화면을 바로 연다(웹 주소는 Safari · 검색 결과·길찾기 등)", [
            "uri": p("string", "예: https://ko.wikipedia.org/wiki/아이패드 · maps://?q=서울숲 · youtube://results?search_query=…")], ["uri"]),
        fn("open_settings", "설정 앱을 연다. page 를 주면 그 화면으로 바로 가기를 시도한다(안 되면 설정 첫 화면 — 그때는 화면 조작으로 찾아간다)", [
            "page": p("string", "설정 경로 예: General · General&path=About · WIFI · Bluetooth · DISPLAY · Privacy (비우면 첫 화면)")]),
        fn("geocode", "장소 이름·주소를 좌표로 바꾼다(길찾기 딥링크용). 후보 여러 개를 주소와 함께 돌려준다", [
            "query": p("string", "장소 이름 또는 주소. 예: 서울시청, 서울 중구 세종대로 110")], ["query"]),
        fn("tap_point", "화면 목록(번호)에 안 잡히는 곳을 좌표로 누른다 — 무거운 화면·직접 그리는 화면·이름 없는 버튼. 먼저 look 으로 그 자리의 사진 좌표 (x, y) 를 받고 그 값을 그대로 넣는다. 번호로 누를 수 있으면 tap 을 쓴다. 누르기 전에 늘 사용자 확인 창이 뜬다", [
            "x": p("integer", "마지막 look 사진 기준 x"), "y": p("integer", "마지막 look 사진 기준 y"),
            "label": p("string", "누르는 것의 이름(확인 창에 보인다) 예: 재전송")], ["x", "y", "label"]),
        fn("look", "지금 화면을 스크린샷으로 보고 질문에 답을 받는다(사진·영상·그림·지도 내용 파악용). 위치를 물으면 사진 기준 좌표로 답한다. files 를 주면 화면 대신 [받은 파일] 의 이미지들을 본다(화면을 쓰지 않는다)", [
            "question": p("string", "화면(또는 받은 이미지)에서 알고 싶은 것. 예: 이 사진에 무엇이 있나, 재전송 버튼은 어디인가"),
            "files": ["type": "array", "items": ["type": "string"], "description": "[받은 파일] 의 파일 id 들(up_…). 사용자가 보낸 사진을 볼 때 — 이걸 주지 않으면 지금 화면을 본다"] as JSON], ["question"]),
        fn("note", "모은 정보를 메모한다(화면이 지워져도 남는다). 예: 거래1: 3/12 스타벅스 -5,800원", ["text": p("string", "메모할 내용 한 줄")], ["text"]),
        fn("save_to_downloads", "이 대화에서 받은 첨부 파일(홈맥이 만든 문서·그림 등 채팅에 붙은 것)을 iPad 의 「파일 › 나의 iPad › 폴드 에이전트 › 다운로드」에 저장한다. 경로를 지어내지 말 것 — 첨부 이름으로만 고른다", [
            "file": p("string", "첨부 이름(일부 가능). 예: 보고서.hwpx"),
            "name": p("string", "다운로드에 둘 이름(선택 — 생략하면 첨부 이름. 같은 이름이 있으면 (2)가 붙는다)")], ["file"]),
        fn("wait", "화면이 로딩될 때까지 기다린다", ["seconds": p("number", "0.5-5")]),
        fn("choose_way", "처리할 길이 실질적으로 다른 2~3개일 때 첫 단계에서 한 번, 사용자에게 방법을 고르게 한다(선택 카드 · 시간 안에 안 고르면 추천안). 결과로 고른 방법이 온다", [
            "question": p("string", "한 줄 질문(60자 이하). 예: 양실장 영상 어디서 찾을까요?"),
            "options": ["type": "array", "description": "선택지 2~3개", "items": ["type": "object", "properties": [
                "label": p("string", "방법 이름(24자 이하). 예: 유튜브 앱에서 직접"),
                "detail": p("string", "걸리는 시간·화면을 쓰는지·비용 한 줄(60자 이하). 예: 1~2분 · 화면 씀 · 무료")] as JSON,
                "required": ["label", "detail"]] as JSON] as JSON,
            "recommended": p("integer", "추천 선택지 번호(0부터) — 안 고르면 이걸로 진행")], ["question", "options", "recommended"]),
        fn("finish", "작업을 끝내고 사용자에게 말한다", [
            "message": p("string", "한국어 한두 문장"),
            "success": p("boolean", "요청한 상태를 실제로 이뤘으면 true. 오류·막힘·일부만 했으면 false"),
            "conditions": ["type": "array", "description": "요청에 담긴 조건 전부(예: 출발지=집, 도착지=회사, 수단=자동차)",
                           "items": ["type": "object", "properties": ["condition": p("string", "조건"), "met": p("boolean", "화면으로 확인됐으면 true")] as JSON,
                                     "required": ["condition", "met"]] as JSON] as JSON], ["message", "success", "conditions"]),
    ]

    /// 이번 실행의 도구 = 화면 도구 + 원격 묶음(비어 있어도 된다). 이름이 겹치면 화면 도구가 이긴다
    static func all(wayAllowed: Bool) -> [JSON] {
        var out = LOCAL_TOOLS.filter { wayAllowed || (($0["function"] as? JSON)?.s("name") != "choose_way") }
        let have = Set(out.compactMap { ($0["function"] as? JSON)?.s("name") })
        for pack in ToolPacks.all {
            for s in pack.schemas { if let n = (s["function"] as? JSON)?.s("name"), !have.contains(n) { out.append(s) } }
        }
        return out
    }

    static var remoteNames: Set<String> { ToolPacks.all.reduce(Set<String>()) { $0.union($1.names) } }
}
