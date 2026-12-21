package kr.joonlab.foldagent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * exported 화면의 인텐트 구멍을 소스에서 직접 찾는 검사(기기 없이).
 *
 * 막으려는 것: 다른 앱이 MainActivity·QuickAskActivity 를 extra 와 함께 열어 에이전트를 실행시키거나 설정을 바꾸는 것.
 * 규칙:
 *  1. MainActivity 가 읽는 extra 는 모두 [MainActivity.DEBUG_EXTRAS](시험용) 아니면 아래 RELEASE_EXTRAS(알림·앱 안 이동용) 중 하나다.
 *     새 extra 를 추가하면 둘 중 어디에 넣을지 정해야 이 검사가 통과한다.
 *  2. 릴리스 빌드에서는 handle() 첫머리에서 DEBUG_EXTRAS 를 지운다.
 *  3. 실행을 시작하는 run( 호출은 BuildConfig.DEBUG 또는 IntentGuard 확인을 거친다.
 *  4. 실행·확인 창으로 이어지는 extra(continueTask·askJob·chooseReply)를 싣는 인텐트는 IntentGuard.sign 으로 만든다.
 *  5. 매니페스트의 exported 컴포넌트는 정해진 화면 둘이거나 시스템 전용 BIND_ 권한으로 묶인 서비스다.
 *  6. LLM 키·홈 서버 토큰이 든 설정 파일(agent.xml)과 인텐트 표(intent_guard.xml)는 백업·기기 이전에서 뺀다.
 */
class IntentSecurityTest {

    private fun src(rel: String): String {
        val cands = listOf(File("src/main/$rel"), File("app/src/main/$rel"))
        val f = cands.firstOrNull { it.isFile } ?: error("소스를 못 찾음: $rel (작업 폴더 ${File(".").absolutePath})")
        return f.readText()
    }

    private val main by lazy { src("java/kr/joonlab/foldagent/MainActivity.kt") }

    /** 릴리스 빌드에서도 받는 extra — 전부 앱 안 이동이거나 IntentGuard 로 확인한다 */
    private val RELEASE_EXTRAS = mapOf(
        "EXTRA_OPEN_ROOM" to "방 열기(화면 이동만)",
        "JobNotify.EXTRA_ROOM" to "방 열기(화면 이동만)",
        "JobNotify.EXTRA_CONTINUE" to "이어서 하기 — IntentGuard 확인 뒤에만 실행",
        "RemoteAsk.EXTRA_ASK_JOB" to "원격 확인 창 — IntentGuard 확인 뒤에만",
        "showChat" to "지금 방 열기(화면 이동만)",
    )

    private fun extraKeysRead(code: String): List<String> =
        Regex("""(?:get\w*Extra|hasExtra)\(\s*(?:"([^"]+)"|([\w.]+))""").findAll(code).map { m ->
            m.groupValues[1].ifEmpty { m.groupValues[2].removePrefix("kr.joonlab.foldagent.jobs.") }
        }.filter { it != "it" }.toList()   // DEBUG_EXTRAS.forEach { i.hasExtra(it) } 의 it 은 키가 아니다

    @Test fun mainActivityReadsOnlyClassifiedExtras() {
        val keys = extraKeysRead(main).toSet()
        val unknown = keys.filter { it !in MainActivity.DEBUG_EXTRAS && it !in RELEASE_EXTRAS && it != "Intent.EXTRA_TEXT" }
        assertTrue("분류 안 된 extra: $unknown — DEBUG_EXTRAS 나 이 테스트의 RELEASE_EXTRAS 에 넣을 것", unknown.isEmpty())
        // 시험 명령은 반드시 시험용 목록에 있다
        for (k in listOf("cmd", "assistantToken", "assistantBase", "screen", "posture", "cancel"))
            assertTrue("$k 는 DEBUG_EXTRAS 여야 한다", k in MainActivity.DEBUG_EXTRAS)
    }

    @Test fun releaseBuildStripsDebugExtrasFirst() {
        val body = main.substringAfter("private fun handle(i: Intent, fresh: Boolean)")
        val strip = body.indexOf("if (!BuildConfig.DEBUG) DEBUG_EXTRAS.forEach")
        assertTrue("handle() 에 릴리스 빌드 시험 extra 제거가 없다", strip >= 0)
        // 제거가 어떤 extra 를 읽는 것보다 먼저 와야 한다
        val firstRead = Regex("""(?:get\w*Extra|hasExtra)\(""").find(body)!!.range.first
        val stripRead = Regex("""(?:get\w*Extra|hasExtra)\(""").find(body.substring(strip))!!.range.first + strip
        assertEquals("시험 extra 제거가 첫 extra 읽기보다 뒤에 있다", stripRead, firstRead)
    }

    @Test fun everyRunCallIsGated() {
        val body = main.substringAfter("private fun handle(i: Intent, fresh: Boolean)").substringBefore("\n    override fun ")
        val runLines = body.lines().filter { Regex("""(?<![\w.])run\(""").containsMatchIn(it) && !it.trimStart().startsWith("//") }
        assertTrue("handle() 안에서 run( 호출을 못 찾음 — 검사가 낡았다", runLines.isNotEmpty())
        for (l in runLines) assertTrue(
            "handle() 의 run( 이 BuildConfig.DEBUG·IntentGuard 확인 없이 불린다: ${l.trim()}",
            "BuildConfig.DEBUG" in l || "signed" in l,
        )
        assertTrue("continueTask 실행 전 IntentGuard.verify 가 없다", Regex("""val signed = IntentGuard\.verify\(this, i\)""").containsMatchIn(body))
        assertTrue("askJob 처리에 IntentGuard.verify 가 없다",
            body.substringAfter("RemoteAsk.EXTRA_ASK_JOB)").substringBefore("RemoteAsk.open(").contains("IntentGuard.verify(this, i)"))
    }

    @Test fun guardedExtrasAreOnlySentSigned() {
        val files = listOf(
            "java/kr/joonlab/foldagent/jobs/JobNotify.kt",
            "java/kr/joonlab/foldagent/jobs/RemoteAsk.kt",
            "java/kr/joonlab/foldagent/AgentService.kt",
        )
        var seen = 0
        for (f in files) {
            val lines = src(f).lines()
            lines.forEachIndexed { n, l ->
                if (Regex("""putExtra\((EXTRA_CONTINUE|EXTRA_ASK_JOB|QuickAskActivity\.EXTRA_CHOOSE_REPLY)""").containsMatchIn(l)) {
                    seen++
                    // 같은 줄 또는 바로 위 두 줄 안에서 IntentGuard.sign 으로 감싼다
                    val window = lines.subList(maxOf(0, n - 2), n + 1).joinToString("\n")
                    assertTrue("$f:${n + 1} 표 없이 보내는 인텐트: ${l.trim()}", "IntentGuard.sign(" in window)
                }
            }
        }
        assertTrue("보호 대상 putExtra 를 하나도 못 찾음 — 검사가 낡았다", seen >= 4)
        val qa = src("java/kr/joonlab/foldagent/QuickAskActivity.kt")
        assertTrue("QuickAskActivity.takeReply 에 IntentGuard.verify 가 없다",
            qa.substringAfter("private fun takeReply(").substringBefore("\n    }").contains("IntentGuard.verify(this, i)"))
    }

    @Test fun quickAskDebugTextIsDebugOnlyAndShareNeverSubmits() {
        val qa = src("java/kr/joonlab/foldagent/QuickAskActivity.kt")
        val dbg = qa.substringAfter("private fun debugText(").substringBefore("\n    }")
        assertTrue("debugText 첫 줄이 릴리스 차단이 아니다", dbg.lines().drop(1).first().trim() == "if (!BuildConfig.DEBUG) return false")
        val share = qa.substringAfter("private fun takeShare(").substringBefore("\n    }")
        for (bad in listOf("submit", "send(", "run(", "startRun"))
            assertFalse("공유 받은 글을 바로 보내면 안 된다($bad)", bad in share)
    }

    @Test fun manifestExportedComponentsAreKnown() {
        val mf = src("AndroidManifest.xml")
        val comps = Regex("""<(activity|service|receiver|provider)\b([^>]*)>""").findAll(mf).map { it.groupValues[1] to it.groupValues[2] }.toList()
        assertTrue(comps.size >= 5)
        val allowedScreens = setOf(".MainActivity", ".QuickAskActivity")
        for ((kind, attrs) in comps) {
            val name = Regex("""android:name="([^"]+)"""").find(attrs)!!.groupValues[1]
            val exported = Regex("""android:exported="(true|false)"""").find(attrs)?.groupValues?.get(1)
            assertTrue("$name 에 android:exported 를 명시할 것", exported != null)
            if (exported != "true") continue
            val perm = Regex("""android:permission="([^"]+)"""").find(attrs)?.groupValues?.get(1).orEmpty()
            val ok = when (kind) {
                "activity" -> name in allowedScreens
                "service" -> perm.startsWith("android.permission.BIND_")
                else -> false
            }
            assertTrue("exported 컴포넌트 $kind $name 가 허용 목록 밖이다(permission=$perm)", ok)
        }
    }

    @Test fun secretsAreExcludedFromBackup() {
        val mf = src("AndroidManifest.xml")
        assertTrue("application 에 dataExtractionRules 가 없다", "android:dataExtractionRules=\"@xml/data_extraction_rules\"" in mf)
        assertTrue("application 에 fullBackupContent 가 없다", "android:fullBackupContent=\"@xml/backup_rules\"" in mf)
        val rules = src("res/xml/data_extraction_rules.xml")
        val legacy = src("res/xml/backup_rules.xml")
        for (f in listOf("agent.xml", "intent_guard.xml")) {
            val ex = "<exclude domain=\"sharedpref\" path=\"$f\" />"
            assertEquals("data_extraction_rules 에서 $f 제외(cloud-backup·device-transfer 둘 다)", 2, Regex(Regex.escape(ex)).findAll(rules).count())
            assertTrue("backup_rules 에서 $f 제외", ex in legacy)
        }
    }

    @Test fun guardMatchesOnlyExactKey() {
        assertTrue(IntentGuard.matches("abc123", "abc123"))
        assertFalse(IntentGuard.matches("abc123", "abc124"))
        assertFalse(IntentGuard.matches("abc123", null))
        assertFalse(IntentGuard.matches("abc123", ""))
        assertFalse(IntentGuard.matches("", ""))
    }
}
