import Foundation

/// 규칙 제목·설명 — 턴을 저장하는 순간 동기로 채운다(지연 0). LLM 제목은 이 위에 비동기로 덮인다(FileRecordStore.generate).
/// 안드로이드 records/TitleMaker.kt 그대로.
///
/// 실측(2026-09-26 수거본 196턴): 요청 중앙값 31자·p90 106자, 40자 초과가 36% — 옛 제목 take(40) 은 셋 중 하나가 어절 중간에서 잘렸다.
/// 목록 한 줄에 들어가는 24자로 줄이고, 어절 경계에서 자른다.
enum TitleMaker {
    static let TITLE_MAX = 24
    static let SUMMARY_MAX = 60

    // 말로 시킨 요청의 앞 군말(음성 인식이 그대로 적는다)
    private static let LEAD = "^((음|어|아|저기|그|자)+[\\s,.…]+)+"
    // 「설정해 줘」 → 「설정」: 하다 동사는 어간만 남기면 명사가 된다
    private static let HAE_TAIL = "\\s*해\\s*(줘요?|줄래요?|주세요|주실래요\\??|줄\\s*수\\s*있어요?|주라|봐요?|보세요|주면\\s*좋겠어요?)$"
    // 「보내 줘」 → 「보내」 → (아래 표) 「보내기」
    private static let JWO_TAIL = "\\s*(줘요?|줄래요?|주세요|주실래요\\??|줄\\s*수\\s*있어요?|주라|봐요?|보세요)$"
    private static let POLITE_TAIL = "\\s*(부탁해요?|부탁합니다|부탁드려요|좀)$"
    private static let PUNCT_TAIL = "[\\s.?!~。？！…,]+$"
    private static let JOM = "(^|\\s)좀(?=\\s|$)"
    // 흔한 연결형 → 명사형. 표에 없으면 그대로 둔다(억지 변환보다 낫다). "" = 낱말을 뺀다(「날씨 알려 줘」 → 「날씨」)
    private static let NOUN_FORM: [String: String] = [
        "열어": "열기", "보내": "보내기", "켜": "켜기", "꺼": "끄기", "틀어": "틀기", "찾아": "찾기",
        "알려": "", "보여": "", "만들어": "만들기", "써": "쓰기", "적어": "적기", "찍어": "찍기", "맞춰": "맞추기",
        "띄워": "띄우기", "올려": "올리기", "내려": "내리기", "줄여": "줄이기", "늘려": "늘리기", "지워": "지우기",
        "골라": "고르기", "읽어": "읽기", "들어": "듣기", "봐": "보기", "넣어": "넣기", "붙여": "붙이기",
        "옮겨": "옮기기", "바꿔": "바꾸기", "걸어": "걸기", "눌러": "누르기", "닫아": "닫기", "멈춰": "멈추기",
        "재생해": "재생", "캡처해": "캡처", "공유해": "공유",
    ]

    /// 턴 제목(= 첫 턴이면 방 제목). 요청이 비면 ""
    static func rule(_ request: String) -> String {
        var s = RX.squash(request)
        if s.isEmpty { return "" }
        s = RX.replace(RX.replace(s, LEAD, ""), PUNCT_TAIL, "")
        let orig = s
        s = RX.replace(RX.replace(s, POLITE_TAIL, ""), PUNCT_TAIL, "")
        if RX.test(s, HAE_TAIL) {
            s = RX.replace(s, HAE_TAIL, "")
        } else if RX.test(s, JWO_TAIL) {
            let base = RX.replace(s, JWO_TAIL, "")
            var words = base.components(separatedBy: " ")
            let last = words.last ?? ""
            if let n = NOUN_FORM[last] {
                words.removeLast()
                words.append(n)
                s = words.filter { !$0.isEmpty }.joined(separator: " ")
            } else { s = base }
        }
        s = RX.replace(RX.replace(RX.replace(s, JOM, " "), "\\s+", " "), PUNCT_TAIL, "").xTrim
        if s.count < 2 { s = orig }   // 「해 줘」만 남는 식으로 다 지워지면 원문
        return clip(s, TITLE_MAX)
    }

    /// 방 설명 = 마지막 결과의 첫 문장(60자). 결과가 비면 ""
    static func summary(_ finalMsg: String) -> String {
        let s = RX.squash(finalMsg)
        if s.isEmpty { return "" }
        let first = (RX.split(s, "(?<=[.!?。])\\s").first ?? "").xTrim
        return clip(first.xOr(s), SUMMARY_MAX)
    }

    /// max 자 안으로 — 첫 문장이 들어가면 첫 문장, 아니면 어절 경계에서 자르고 「…」. 첫 어절부터 넘치면 글자로 자른다.
    static func clip(_ text: String, _ max: Int) -> String {
        let s = text.xTrim
        if s.count <= max { return s }
        let sentence = (RX.split(s, "(?<=[.!?。])\\s").first ?? "").xTrim.xTrimEnd(".。")
        if (6...max).contains(sentence.count) { return sentence }
        var sb = ""
        for w in s.components(separatedBy: " ") {
            let add = sb.isEmpty ? w.count : w.count + 1
            if sb.count + add > max - 1 { break }
            if !sb.isEmpty { sb += " " }
            sb += w
        }
        let cut = sb.count >= max / 3 ? sb : s.xTake(max - 1)
        return cut.xTrimEnd(", ·") + "…"
    }
}
