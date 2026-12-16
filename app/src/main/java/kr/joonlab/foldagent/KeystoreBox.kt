package kr.joonlab.foldagent

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Android Keystore 의 AES-256 키로 AES/GCM 암호화한다. 키는 Keystore 밖으로 나오지 않는다.
 *
 * 암호문 형식: `v1:` + Base64(IV 12바이트 + 암호문·태그). IV 는 암호화할 때마다 Keystore 가 새로 만든다.
 * 키는 처음 쓸 때 만든다. 앱을 지우면 키도 지워지고, 백업에서 되살린 암호문은 풀리지 않는다
 * (그래서 agent.xml 은 백업에서 뺀다 — res/xml/data_extraction_rules.xml).
 */
class KeystoreBox(private val alias: String = ALIAS) : SecretStore.SecretBox {

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER)
        gen.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build()
        )
        return gen.generateKey()
    }

    override fun encrypt(plain: String): String {
        val c = Cipher.getInstance(TRANSFORM)
        c.init(Cipher.ENCRYPT_MODE, key())
        val iv = c.iv
        require(iv.size == IV_LEN) { "unexpected IV length" }
        val ct = c.doFinal(plain.toByteArray(Charsets.UTF_8))
        return PREFIX + Base64.getEncoder().encodeToString(iv + ct)
    }

    override fun decrypt(blob: String): String {
        require(blob.startsWith(PREFIX)) { "unknown format" }
        val raw = Base64.getDecoder().decode(blob.removePrefix(PREFIX))
        require(raw.size > IV_LEN) { "too short" }
        val c = Cipher.getInstance(TRANSFORM)
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, raw, 0, IV_LEN))
        return String(c.doFinal(raw, IV_LEN, raw.size - IV_LEN), Charsets.UTF_8)
    }

    companion object {
        const val ALIAS = "foldagent_prefs_secret_v1"
        private const val PROVIDER = "AndroidKeyStore"
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val IV_LEN = 12
        private const val TAG_BITS = 128
        private const val PREFIX = "v1:"
    }
}
