package io.tandem.android.core

import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer

/** One decrypted message: JSON header + optional binary body. */
class Frame(val header: JSONObject, val body: ByteArray = EMPTY) {
    val type: String get() = header.optString("t")
    val id: String? get() = header.optString("id").ifEmpty { null }
    val re: String? get() = header.optString("re").ifEmpty { null }

    fun str(k: String): String? = if (header.has(k) && !header.isNull(k)) header.optString(k) else null
    fun long(k: String, d: Long = 0): Long = header.optLong(k, d)
    fun int(k: String, d: Int = 0): Int = header.optInt(k, d)
    fun bool(k: String, d: Boolean = false): Boolean = header.optBoolean(k, d)

    fun encode(): ByteArray {
        val h = header.toString().toByteArray(Charsets.UTF_8)
        return ByteBuffer.allocate(4 + h.size + body.size).putInt(h.size).put(h).put(body).array()
    }

    override fun toString(): String = "Frame(${header}, body=${body.size})"

    companion object {
        val EMPTY = ByteArray(0)

        fun decode(data: ByteArray): Frame {
            if (data.size < 4) throw TamperException("short plaintext")
            val len = ByteBuffer.wrap(data, 0, 4).int
            if (len < 0 || data.size < 4 + len) throw TamperException("header length")
            val header = JSONObject(String(data, 4, len, Charsets.UTF_8))
            return Frame(header, data.copyOfRange(4 + len, data.size))
        }
    }
}

/** Small builder: msg("clip", "text" to "hi"). */
fun msg(type: String, vararg kv: Pair<String, Any?>): JSONObject {
    val o = JSONObject().put("t", type)
    for ((k, v) in kv) o.put(k, wrap(v))
    return o
}

fun wrap(v: Any?): Any = when (v) {
    null -> JSONObject.NULL
    is JSONObject, is JSONArray -> v
    is Map<*, *> -> JSONObject().also { o -> v.forEach { (k, x) -> o.put(k.toString(), wrap(x)) } }
    is Collection<*> -> JSONArray().also { a -> v.forEach { a.put(wrap(it)) } }
    else -> v
}
