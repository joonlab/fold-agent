package kr.joonlab.foldagent

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * OpenAI 호환 /chat/completions 클라이언트 — 공급자 교체 지점.
 * openai-oauth 프록시든 다른 호환 엔드포인트든 base·model·key 만 바꾸면 된다.
 * 프록시는 부하 시 일시적 5xx 를 낸다(개구리 퀘스트 실측) → 5xx 만 1회 재시도.
 */
class LlmClient(
    private val base: String, private val model: String, private val apiKey: String,
    private val onRetry: (String) -> Unit = {},
) {

    class Retryable(msg: String) : IOException(msg)

    /**
     * 응답 전체를 돌려준다(choices[0].message · usage) — 스트리밍(SSE)으로 받아 non-stream 과 같은 모양으로 조립한다.
     * 왜 스트리밍인가(2026-09-30 run 211835-620): 모델이 문서 전체를 도구 인자로 쓰면 응답에 60~99초가 걸리는데(출력 1,200~1,900토큰)
     * 한 번에 받던 호출은 60초에서 끊고 같은 요청을 다시 보내 세 번 다 버렸다. 스트리밍은 글자가 오는 동안 끊지 않고,
     * [STALL_MS] 동안 아무것도 안 올 때만 끊는다. 전체 상한 [TOTAL_MS].
     * @param onProgress 받은 출력 글자 수(도구 인자 포함) — 긴 글을 쓰는 중임을 보이는 용도
     */
    fun chat(messages: JSONArray, tools: JSONArray, onProgress: (Int) -> Unit = {}): JSONObject {
        val body = JSONObject().put("model", model).put("messages", messages).put("tools", tools)
        var last: IOException? = null
        repeat(3) { attempt ->
            try {
                return postChatStream(body, onProgress)
            } catch (e: StreamUnsupported) {
                // 스트리밍을 못 받는 엔드포인트 — 한 번에 받되 넉넉히 기다린다
                return post(body, NONSTREAM_TIMEOUT_MS)
            } catch (e: IOException) {
                val transient = e is Retryable || e is java.net.SocketTimeoutException || e is java.net.ConnectException ||
                    e is java.net.UnknownHostException || e.message?.contains("reset", true) == true ||
                    e.message?.contains("unexpected end", true) == true
                if (!transient) throw e
                last = e
                if (attempt < 2) {
                    onRetry("모델 응답이 끊겨 다시 시도 중… (${attempt + 1}/2)")
                    Thread.sleep(1500)
                }
            }
        }
        throw last!!
    }

    private class StreamUnsupported(msg: String) : IOException(msg)

    /** SSE 조각(delta)을 content·tool_calls(index 별 id·name·arguments 이어 붙이기)·usage 로 모은다 */
    private fun postChatStream(body: JSONObject, onProgress: (Int) -> Unit): JSONObject {
        val sbody = JSONObject(body.toString()).put("stream", true).put("stream_options", JSONObject().put("include_usage", true))
        val conn = URL("$base/chat/completions").openConnection() as HttpURLConnection
        val t0 = System.currentTimeMillis()
        try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 15_000
            conn.readTimeout = STALL_MS          // 읽기 한 번마다의 시한 = 조각 사이 침묵 상한
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setRequestProperty("Authorization", "Bearer ${apiKey.ifEmpty { "dummy" }}")
            conn.outputStream.use { it.write(sbody.toString().toByteArray()) }
            val code = conn.responseCode
            if (code !in 200..299) {
                val t = conn.errorStream?.bufferedReader()?.use { it.readText() }.orEmpty()
                if (code >= 500) throw Retryable("HTTP $code ${t.take(200)}")
                if (code == 400 && t.contains("stream", true)) throw StreamUnsupported(t.take(200))
                throw IOException("HTTP $code ${t.take(300)}")
            }
            val ctype = conn.contentType.orEmpty()
            if (!ctype.contains("event-stream")) {
                // 스트림을 무시하고 통째로 준 경우 — 그대로 쓴다
                val t = conn.inputStream.bufferedReader().use { it.readText() }
                return JSONObject(t)
            }
            val content = StringBuilder()
            val calls = java.util.TreeMap<Int, Triple<StringBuilder, StringBuilder, StringBuilder>>()   // index → (id, name, arguments)
            var usage: JSONObject? = null
            var finish: String? = null
            var chars = 0; var lastReport = 0L; var done = false
            conn.inputStream.bufferedReader().use { r ->
                while (true) {
                    val line = r.readLine() ?: break
                    if (!line.startsWith("data:")) continue
                    val data = line.substring(5).trim()
                    if (data == "[DONE]") { done = true; break }
                    val ev = runCatching { JSONObject(data) }.getOrNull() ?: continue
                    ev.optJSONObject("usage")?.let { usage = it }
                    val ch = ev.optJSONArray("choices")?.optJSONObject(0) ?: continue
                    ch.optString("finish_reason").takeIf { it.isNotEmpty() && it != "null" }?.let { finish = it }
                    val d = ch.optJSONObject("delta") ?: continue
                    d.opt("content").let { if (it is String) { content.append(it); chars += it.length } }
                    d.optJSONArray("tool_calls")?.let { arr ->
                        for (k in 0 until arr.length()) {
                            val tc = arr.optJSONObject(k) ?: continue
                            val slot = calls.getOrPut(tc.optInt("index", 0)) { Triple(StringBuilder(), StringBuilder(), StringBuilder()) }
                            tc.optString("id").takeIf { it.isNotEmpty() }?.let { slot.first.setLength(0); slot.first.append(it) }
                            tc.optJSONObject("function")?.let { f ->
                                f.optString("name").takeIf { it.isNotEmpty() }?.let { slot.second.append(it) }
                                f.optString("arguments").let { a -> slot.third.append(a); chars += a.length }
                            }
                        }
                    }
                    val now = System.currentTimeMillis()
                    if (now - lastReport > 1500) { lastReport = now; onProgress(chars) }
                    if (now - t0 > TOTAL_MS) throw java.net.SocketTimeoutException("전체 ${TOTAL_MS / 1000}초 초과")
                }
            }
            // [DONE] 없이 끊겼는데 끝(finish_reason)도 못 받았으면 잘린 응답이다 — 반쪽 도구 인자로 실행하지 않는다
            if (!done && finish == null) throw IOException("unexpected end of stream")
            val msg = JSONObject().put("role", "assistant").put("content", if (content.isEmpty()) JSONObject.NULL else content.toString())
            if (calls.isNotEmpty()) msg.put("tool_calls", JSONArray().also { a ->
                calls.values.forEach { (id, name, args) ->
                    a.put(JSONObject().put("id", id.toString()).put("type", "function")
                        .put("function", JSONObject().put("name", name.toString()).put("arguments", args.toString())))
                }
            })
            return JSONObject().put("choices", JSONArray().put(JSONObject().put("index", 0).put("message", msg).put("finish_reason", finish ?: "stop")))
                .put("usage", usage ?: JSONObject.NULL)
        } finally {
            conn.disconnect()
        }
    }

    /** chatJson 결과 — parsed 는 응답 글에서 뽑은 첫 JSON 객체(없으면 null) */
    class JsonReply(val parsed: JSONObject?, val raw: String, val usage: JSONObject?)

    /**
     * 도구 없이 JSON 한 개를 받는 호출(재계획용). 재시도 없음 — 늦으면 부르는 쪽이 다른 모델로 한 번 더 부른다.
     * response_format 은 프록시가 받는지 몰라 넣지 않고, 응답 글에서 첫 { … } 를 꺼내 파싱한다. reasoning_effort 도 보내지 않는다
     * (설계 실험 2026-09-27: gpt-6-sol 은 high 를 줘도 추론 토큰이 같았다 — 프록시가 무시).
     */
    fun chatJson(messages: JSONArray, model: String, timeoutMs: Int): JsonReply {
        val resp = post(JSONObject().put("model", model).put("messages", messages), timeoutMs)
        val text = resp.optJSONArray("choices")?.optJSONObject(0)?.optJSONObject("message")?.opt("content")
            .let { if (it is String) it else "" }
        return JsonReply(firstJsonObject(text), text, resp.optJSONObject("usage"))
    }

    /**
     * 이미지 + 질문 → 답(글). 프록시는 /chat/completions 에 이미지를 못 받으므로 /responses + stream(SSE)로 보낸다
     * (개구리 퀘스트 실측). output_text.delta 를 이어 붙인다.
     */
    fun vision(question: String, jpegBase64: String): String = visionMany(question, listOf(jpegBase64))

    /** 이미지 여러 장 + 질문 → 답(받은 이미지 비교 등). 순서대로 붙인다 */
    fun visionMany(question: String, jpegsBase64: List<String>): String {
        val content = JSONArray().put(JSONObject().put("type", "input_text").put("text", question))
        for (j in jpegsBase64) content.put(JSONObject().put("type", "input_image").put("image_url", "data:image/jpeg;base64,$j"))
        val body = JSONObject().put("model", model).put("stream", true).put("input", JSONArray().put(
            JSONObject().put("role", "user").put("content", content)
        ))
        var last: IOException? = null
        repeat(2) {
            try { return postSse(body) } catch (e: Retryable) { last = e; Thread.sleep(1200) }
        }
        throw last!!
    }

    private fun postSse(body: JSONObject): String {
        val conn = URL("$base/responses").openConnection() as HttpURLConnection
        try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 15_000
            conn.readTimeout = 90_000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setRequestProperty("Authorization", "Bearer ${apiKey.ifEmpty { "dummy" }}")
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
            val code = conn.responseCode
            if (code !in 200..299) {
                val t = conn.errorStream?.bufferedReader()?.use { it.readText() }.orEmpty()
                if (code >= 500) throw Retryable("HTTP $code ${t.take(200)}")
                throw IOException("HTTP $code ${t.take(300)}")
            }
            val sb = StringBuilder()
            conn.inputStream.bufferedReader().useLines { lines ->
                lines.filter { it.startsWith("data:") }.forEach { line ->
                    val ev = runCatching { JSONObject(line.substring(5).trim()) }.getOrNull() ?: return@forEach
                    if (ev.optString("type") == "response.output_text.delta") sb.append(ev.optString("delta"))
                }
            }
            return sb.toString().trim()
        } finally {
            conn.disconnect()
        }
    }

    private fun post(body: JSONObject, readTimeoutMs: Int = 60_000): JSONObject {
        val conn = URL("$base/chat/completions").openConnection() as HttpURLConnection
        try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 15_000
            conn.readTimeout = readTimeoutMs
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setRequestProperty("Authorization", "Bearer ${apiKey.ifEmpty { "dummy" }}")
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (code >= 500) throw Retryable("HTTP $code ${text.take(200)}")
            if (code !in 200..299) throw IOException("HTTP $code ${text.take(300)}")
            return JSONObject(text)
        } finally {
            conn.disconnect()
        }
    }

    companion object {
        /** 스트림 조각 사이 침묵 상한 — 이만큼 아무것도 안 오면 끊고 다시 보낸다 */
        const val STALL_MS = 45_000
        /** 한 호출 전체 상한 — 멈춘 연결은 STALL_MS 가 잡고, 이건 폭주 방지. 실측: md 문서+메일 한 호출 165초·3,368토큰(2026-10-01) */
        const val TOTAL_MS = 420_000L
        /** 스트리밍을 못 받는 엔드포인트일 때 한 번에 받기 시한 */
        const val NONSTREAM_TIMEOUT_MS = 180_000

        /** 글 속 첫 번째 완결된 { … } 를 JSON 으로 — 코드펜스·앞뒤 설명이 붙어도 된다. 문자열 안의 괄호는 센다에서 뺀다 */
        fun firstJsonObject(text: String): JSONObject? {
            var from = text.indexOf('{')
            while (from >= 0) {
                var depth = 0; var inStr = false; var esc = false
                for (i in from until text.length) {
                    val ch = text[i]
                    if (inStr) {
                        if (esc) esc = false else if (ch == '\\') esc = true else if (ch == '"') inStr = false
                        continue
                    }
                    when (ch) {
                        '"' -> inStr = true
                        '{' -> depth++
                        '}' -> if (--depth == 0) {
                            runCatching { JSONObject(text.substring(from, i + 1)) }.getOrNull()?.let { return it }
                            break
                        }
                    }
                }
                from = text.indexOf('{', from + 1)
            }
            return null
        }
    }
}
