package kr.joonlab.foldagent

/**
 * 비밀 설정(LLM API 키·홈 서버 토큰)을 암호문으로만 저장한다.
 *
 * 저장소(KV)와 암호화(SecretBox)를 인터페이스로 받아서, 이 클래스 자체는 안드로이드 없이 JVM 테스트로 검사한다.
 * 앱에서는 KV = SharedPreferences("agent"), SecretBox = [KeystoreBox](Android Keystore AES/GCM)다.
 *
 * 규칙
 * - 암호문은 `<이름>_enc` 칸에 둔다. 평문 칸(`<이름>`)은 예전 버전이 쓰던 자리다.
 * - 읽을 때 평문 칸에 값이 남아 있으면(예전 버전에서 올라온 경우) 암호화해 옮기고 평문 칸을 지운다.
 *   암호화가 실패하면 평문을 지우지 않는다(키를 잃지 않게). 다음 읽기에서 다시 옮긴다.
 * - 쓸 때 암호화가 실패하면 평문으로 대신 저장하지 않는다. false 를 돌려준다.
 * - 복호화가 실패하면(Keystore 키가 사라진 경우 등) 빈 문자열을 돌려준다. 암호문은 지우지 않는다.
 * - 값·암호문을 로그에 남기지 않는다.
 */
class SecretStore(private val kv: KV, private val box: SecretBox) {

    /** 문자열 저장소. 앱에서는 SharedPreferences 를 감싼다 */
    interface KV {
        fun get(name: String): String?
        fun put(name: String, value: String)
        fun remove(name: String)
    }

    /** 문자열 ↔ 암호문(문자열). 실패하면 예외를 던진다 */
    interface SecretBox {
        fun encrypt(plain: String): String
        fun decrypt(blob: String): String
    }

    private fun encName(name: String) = name + ENC_SUFFIX

    /** 저장된 값. 없으면 빈 문자열 */
    @Synchronized
    fun get(name: String): String {
        migrate(name)
        val blob = kv.get(encName(name))
        if (!blob.isNullOrEmpty()) return runCatching { box.decrypt(blob) }.getOrDefault("")
        // 옮기지 못한 평문(암호화 실패)이 남아 있으면 그 값을 쓴다
        return kv.get(name).orEmpty()
    }

    /** 값을 암호문으로 저장한다. 빈 값은 지우기. 암호화에 실패하면 아무것도 바꾸지 않고 false */
    @Synchronized
    fun set(name: String, value: String): Boolean {
        val v = value.trim()
        if (v.isEmpty()) {
            kv.remove(encName(name)); kv.remove(name)
            return true
        }
        val blob = runCatching { box.encrypt(v) }.getOrNull() ?: return false
        kv.put(encName(name), blob)
        kv.remove(name)
        return true
    }

    /**
     * 예전 평문 값을 암호문으로 옮긴다. 옮겼거나 옮길 것이 없으면 true.
     * 암호문이 이미 있으면 평문은 낡은 값이라 지우기만 한다.
     */
    @Synchronized
    fun migrate(name: String): Boolean {
        val plain = kv.get(name) ?: return true
        if (!kv.get(encName(name)).isNullOrEmpty() || plain.isBlank()) {
            kv.remove(name)
            return true
        }
        val blob = runCatching { box.encrypt(plain.trim()) }.getOrNull() ?: return false
        kv.put(encName(name), blob)
        kv.remove(name)
        return true
    }

    companion object {
        const val ENC_SUFFIX = "_enc"
    }
}
