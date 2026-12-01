package io.tandem.android.core

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.provider.MediaStore
import android.util.Log
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/** Chunked transfers with a 16-chunk window. Matches mac/Sources/TandemKit/Transfers.swift. */
class Transfers(
    private val ctx: Context,
    private val link: () -> Session?,
    private val onReceived: (name: String, uri: Uri, size: Long) -> Unit,
) {
    companion object {
        const val CHUNK = 256 * 1024
        const val WINDOW = 16
    }

    private class Out {
        @Volatile var acked = -1
        @Volatile var cancelled = false
        val signal = Channel<Unit>(Channel.CONFLATED)
    }

    private class In(val out: OutputStream, val uri: Uri, val name: String, val size: Long) {
        val md: MessageDigest = MessageDigest.getInstance("SHA-256")
        var next = 0
        var written = 0L
    }

    private val outgoing = ConcurrentHashMap<String, Out>()
    private val incoming = ConcurrentHashMap<String, In>()

    /** Streams [input] to the Mac. [re] ties it to a request (photo.full.req / fs.get). */
    suspend fun send(name: String, size: Long, mime: String, purpose: String, re: String?, input: InputStream): Boolean {
        val s = link() ?: return false
        val xid = "p" + UUID.randomUUID().toString().take(10)
        val o = Out()
        outgoing[xid] = o
        try {
            s.send(msg("xfer.start", "xid" to xid, "name" to name, "size" to size, "mime" to mime, "purpose" to purpose, "re" to re))
            val md = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(CHUNK)
            var seq = 0
            input.use { ins ->
                while (true) {
                    var n = 0
                    while (n < CHUNK) {
                        val r = ins.read(buf, n, CHUNK - n)
                        if (r <= 0) break
                        n += r
                    }
                    if (n == 0) break
                    while (seq - o.acked > WINDOW) {
                        if (o.cancelled || !s.alive) return false
                        if (withTimeoutOrNull(30_000) { o.signal.receive() } == null) return false
                    }
                    while (s.queued() > 8L * 1024 * 1024) delay(20)
                    val chunk = if (n == CHUNK) buf.copyOf() else buf.copyOf(n)
                    md.update(chunk)
                    if (!s.send(msg("xfer.chunk", "xid" to xid, "seq" to seq), chunk)) return false
                    seq++
                    if (n < CHUNK) break
                }
            }
            val sha = md.digest().joinToString("") { "%02x".format(it) }
            s.send(msg("xfer.end", "xid" to xid, "sha256" to sha))
            return true
        } catch (e: Exception) {
            Log.w("TandemXfer", "send failed: ${e.message}")
            s.send(msg("xfer.cancel", "xid" to xid, "reason" to (e.message ?: "error")))
            return false
        } finally {
            outgoing.remove(xid)
        }
    }

    fun handle(f: Frame) {
        val xid = f.str("xid") ?: return
        when (f.type) {
            "xfer.ack" -> outgoing[xid]?.let { it.acked = maxOf(it.acked, f.int("seq", -1)); it.signal.trySend(Unit) }
            "xfer.cancel" -> {
                outgoing[xid]?.let { it.cancelled = true; it.signal.trySend(Unit) }
                incoming.remove(xid)?.let { runCatching { it.out.close() }; ctx.contentResolver.delete(it.uri, null, null) }
            }
            "xfer.start" -> {
                val name = (f.str("name") ?: "file").substringAfterLast('/').ifBlank { "file" }
                val mime = f.str("mime") ?: "application/octet-stream"
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, name)
                    put(MediaStore.Downloads.MIME_TYPE, mime)
                    put(MediaStore.Downloads.RELATIVE_PATH, "Download/Tandem")
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val uri = ctx.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: run {
                    link()?.send(msg("xfer.cancel", "xid" to xid, "reason" to "cannot save on phone"))
                    return
                }
                val out = ctx.contentResolver.openOutputStream(uri) ?: return
                incoming[xid] = In(out, uri, name, f.long("size"))
            }
            "xfer.chunk" -> {
                val t = incoming[xid] ?: return
                val seq = f.int("seq", -1)
                if (seq != t.next) {
                    link()?.send(msg("xfer.cancel", "xid" to xid, "reason" to "out of order"))
                    incoming.remove(xid)
                    return
                }
                t.out.write(f.body)
                t.md.update(f.body)
                t.written += f.body.size
                t.next++
                if (seq % 4 == 3) link()?.send(msg("xfer.ack", "xid" to xid, "seq" to seq))
            }
            "xfer.end" -> {
                val t = incoming.remove(xid) ?: return
                link()?.send(msg("xfer.ack", "xid" to xid, "seq" to t.next - 1))
                t.out.close()
                val sha = t.md.digest().joinToString("") { "%02x".format(it) }
                val want = f.str("sha256") ?: ""
                if (want.isNotEmpty() && want != sha) {
                    ctx.contentResolver.delete(t.uri, null, null)
                    Log.w("TandemXfer", "checksum mismatch for ${t.name}")
                    return
                }
                ctx.contentResolver.update(t.uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
                onReceived(t.name, t.uri, t.written)
            }
        }
    }
}
