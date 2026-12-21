package kr.joonlab.foldagent

import android.content.Context
import android.content.Intent
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * 앱이 스스로 만든 인텐트인지 가리는 표.
 *
 * MainActivity·QuickAskActivity 는 런처·공유 시트 때문에 exported 다. 그래서 폰의 다른 앱도 extra 를 실어 이 화면을 열 수 있다.
 * 실행을 시작하거나(「이어서 하기」 알림의 continueTask) 확인·답하기 창을 여는 extra 는 앱이 만든 인텐트에서만 받아야 한다.
 * 앱이 그런 인텐트(알림 PendingIntent·서비스가 여는 창)를 만들 때 [sign] 으로 비밀 표를 붙이고, 받는 쪽은 [verify] 로 확인한다.
 *
 * 표는 설치마다 한 번 만드는 32바이트 난수다. 앱 전용 SharedPreferences(MODE_PRIVATE)에만 있어 다른 앱은 읽을 수 없다.
 * 로그에 찍지 않는다.
 */
object IntentGuard {
    const val EXTRA_KEY = "fa_guard"
    private const val PREFS = "intent_guard"
    private const val PREF_KEY = "key"

    @Volatile private var cached: String? = null

    private fun key(ctx: Context): String {
        cached?.let { return it }
        synchronized(this) {
            cached?.let { return it }
            val sp = ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val k = sp.getString(PREF_KEY, null) ?: newKey().also { sp.edit().putString(PREF_KEY, it).apply() }
            cached = k
            return k
        }
    }

    private fun newKey(): String {
        val b = ByteArray(32); SecureRandom().nextBytes(b)
        return b.joinToString("") { "%02x".format(it) }
    }

    /** 앱이 만든 인텐트에 표를 붙인다. 같은 인텐트를 돌려준다 */
    fun sign(ctx: Context, i: Intent): Intent = i.putExtra(EXTRA_KEY, key(ctx))

    /** 앱이 만든 인텐트인가. 표는 확인한 뒤 지운다(되살린 인텐트에서 다시 쓰이지 않게) */
    fun verify(ctx: Context, i: Intent): Boolean {
        val got = i.getStringExtra(EXTRA_KEY)
        i.removeExtra(EXTRA_KEY)
        return matches(key(ctx), got)
    }

    /** 상수 시간 비교. 빈 값은 늘 거짓 */
    fun matches(expected: String, got: String?): Boolean {
        if (expected.isEmpty() || got.isNullOrEmpty()) return false
        return MessageDigest.isEqual(expected.toByteArray(Charsets.UTF_8), got.toByteArray(Charsets.UTF_8))
    }
}
