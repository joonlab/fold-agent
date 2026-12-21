package kr.joonlab.foldagent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * SecretStore 순수 로직 — 저장소와 암호화를 가짜로 바꿔 기기 없이 검사한다.
 * 진짜 Keystore 암호화(KeystoreBox)는 기기에서만 돈다.
 */
class SecretStoreTest {

    private class MapKV : SecretStore.KV {
        val m = linkedMapOf<String, String>()
        override fun get(name: String) = m[name]
        override fun put(name: String, value: String) { m[name] = value }
        override fun remove(name: String) { m.remove(name) }
    }

    /** 가짜 암호화: 거꾸로 뒤집고 표식을 붙인다. fail=true 면 늘 예외 */
    private class FakeBox(var failEncrypt: Boolean = false, var failDecrypt: Boolean = false) : SecretStore.SecretBox {
        override fun encrypt(plain: String): String {
            if (failEncrypt) throw IllegalStateException("keystore down")
            return "x:" + plain.reversed()
        }
        override fun decrypt(blob: String): String {
            if (failDecrypt || !blob.startsWith("x:")) throw IllegalStateException("bad")
            return blob.removePrefix("x:").reversed()
        }
    }

    @Test fun setStoresOnlyCiphertext() {
        val kv = MapKV(); val s = SecretStore(kv, FakeBox())
        assertTrue(s.set("key", "  sk-test-123  "))
        assertNull("평문 칸이 비어 있어야 함", kv.m["key"])
        assertEquals("x:321-tset-ks", kv.m["key_enc"])
        assertEquals("sk-test-123", s.get("key"))
    }

    @Test fun legacyPlaintextIsMigratedAndDeleted() {
        val kv = MapKV(); kv.m["assistantToken"] = "tok-old"
        val s = SecretStore(kv, FakeBox())
        assertTrue(s.migrate("assistantToken"))
        assertNull(kv.m["assistantToken"])
        assertEquals("x:dlo-kot", kv.m["assistantToken_enc"])
        assertEquals("tok-old", s.get("assistantToken"))
    }

    @Test fun getMigratesOnFirstRead() {
        val kv = MapKV(); kv.m["key"] = "abc"
        val s = SecretStore(kv, FakeBox())
        assertEquals("abc", s.get("key"))
        assertNull(kv.m["key"])
        assertEquals("x:cba", kv.m["key_enc"])
    }

    @Test fun migrationFailureKeepsPlaintext() {
        val kv = MapKV(); kv.m["key"] = "abc"
        val box = FakeBox(failEncrypt = true)
        val s = SecretStore(kv, box)
        assertFalse(s.migrate("key"))
        assertEquals("키를 잃지 않게 평문을 남긴다", "abc", kv.m["key"])
        assertEquals("abc", s.get("key"))
        box.failEncrypt = false
        assertEquals("abc", s.get("key"))
        assertNull("다음 읽기에서 옮긴다", kv.m["key"])
        assertEquals("x:cba", kv.m["key_enc"])
    }

    @Test fun encryptFailureNeverWritesPlaintext() {
        val kv = MapKV(); val s = SecretStore(kv, FakeBox(failEncrypt = true))
        assertFalse(s.set("key", "secret"))
        assertTrue("아무것도 저장하지 않음", kv.m.isEmpty())
        assertEquals("", s.get("key"))
    }

    @Test fun encryptFailureKeepsPreviousCiphertext() {
        val kv = MapKV(); val box = FakeBox()
        val s = SecretStore(kv, box)
        s.set("key", "first")
        box.failEncrypt = true
        assertFalse(s.set("key", "second"))
        assertEquals("first", s.get("key"))
    }

    @Test fun decryptFailureReturnsEmptyAndKeepsBlob() {
        val kv = MapKV(); kv.m["key_enc"] = "x:cba"
        val s = SecretStore(kv, FakeBox(failDecrypt = true))
        assertEquals("", s.get("key"))
        assertEquals("x:cba", kv.m["key_enc"])
    }

    @Test fun stalePlaintextNextToCiphertextIsDropped() {
        val kv = MapKV(); kv.m["key_enc"] = "x:wen"; kv.m["key"] = "old"
        val s = SecretStore(kv, FakeBox())
        assertEquals("new", s.get("key"))
        assertNull(kv.m["key"])
    }

    @Test fun blankClearsBoth() {
        val kv = MapKV(); kv.m["key"] = "old"; kv.m["key_enc"] = "x:wen"
        val s = SecretStore(kv, FakeBox())
        assertTrue(s.set("key", "   "))
        assertTrue(kv.m.isEmpty())
        assertEquals("", s.get("key"))
    }

    @Test fun blankLegacyPlaintextIsRemovedWithoutEncrypting() {
        val kv = MapKV(); kv.m["key"] = ""
        val s = SecretStore(kv, FakeBox(failEncrypt = true))
        assertTrue(s.migrate("key"))
        assertTrue(kv.m.isEmpty())
    }

    /** 소스 검사: Prefs 가 비밀 칸을 SharedPreferences 에 직접 읽고 쓰지 않는다 */
    @Test fun prefsDoesNotTouchSecretKeysDirectly() {
        val rel = "java/kr/joonlab/foldagent/Prefs.kt"
        val src = listOf(File("src/main/$rel"), File("app/src/main/$rel")).first { it.isFile }.readText()
        for (k in listOf("\"key\"", "\"assistantToken\"")) {
            val direct = Regex("""(getString|putString)\(\s*${Regex.escape(k)}""")
            assertFalse("Prefs.kt 가 $k 를 평문으로 직접 다룸", direct.containsMatchIn(src))
        }
        assertTrue(src.contains("KeystoreBox()"))
    }

    /** 소스 검사: 설정 화면의 켜고 끄기 저장이 키를 다시 쓰지 않는다(복호화 실패 때 빈 값으로 암호문을 지우는 일 방지) */
    @Test fun speechToggleDoesNotRewriteKey() {
        val rel = "java/kr/joonlab/foldagent/ui/Settings.kt"
        val src = listOf(File("src/main/$rel"), File("app/src/main/$rel")).first { it.isFile }.readText()
        val body = src.substringAfter("fun saveSpeech(").substringBefore("\n    }")
        assertFalse("saveSpeech 가 Prefs.save 로 키를 다시 씀", body.contains("Prefs.save("))
        assertFalse("saveSpeech 가 키를 읽음", body.contains("apiKey("))
    }
}
