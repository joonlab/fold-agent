package kr.joonlab.foldagent

/** 모델 답의 마크다운 기호(**굵게**, # 제목, `코드`)를 걷어 낸다 — 말풍선·패널은 일반 텍스트고, 음성은 기호를 읽어 버린다. */
object Plain {
    private val bold = Regex("""\*\*(.+?)\*\*""")
    private val heading = Regex("""(?m)^#{1,6}\s*""")
    private val code = Regex("""`([^`]+)`""")
    fun of(s: String): String = s.replace(bold, "$1").replace(heading, "").replace(code, "$1")

    /** logcat 용 — 첫 줄 앞 80자 + 전체 길이. 답·상태 문장엔 화면에서 읽은 개인 정보가 섞인다 */
    fun logHead(s: String): String {
        val first = s.lineSequence().firstOrNull { it.isNotBlank() }?.trim().orEmpty()
        val cut = if (first.length > 80) first.take(80) + "…" else first
        return if (cut.length == s.trim().length) cut else "$cut (${s.length}자)"
    }
}
