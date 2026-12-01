package io.tandem.android.feature

import android.content.Context
import android.database.ContentObserver
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.provider.Telephony
import android.telephony.SmsManager
import io.tandem.android.Hub
import io.tandem.android.core.Frame
import io.tandem.android.core.msg

/**
 * SMS/MMS from the Telephony provider. Reading works for any app with READ_SMS; sending uses SmsManager
 * (SMS only; the system writes sent messages to the provider for non-default apps).
 */
object Sms {
    const val MAX_SEGMENTS = 10
    const val MAX_RECIPIENTS = 10

    private val CONVERSATIONS: Uri = Uri.parse("content://mms-sms/conversations?simple=true")
    private val CANONICAL: Uri = Uri.parse("content://mms-sms/canonical-addresses")
    private val SMS: Uri = Uri.parse("content://sms")
    private val MMS: Uri = Uri.parse("content://mms")
    private val PART: Uri = Uri.parse("content://mms/part")

    private var observer: ContentObserver? = null
    private var thread: HandlerThread? = null
    private var lastSms = 0L
    private var lastMms = 0L

    fun start(ctx: Context) {
        if (observer != null) return
        val t = HandlerThread("sms-observer").also { it.start() }
        thread = t
        val h = Handler(t.looper)
        runCatching {
            lastSms = maxId(ctx, SMS)
            lastMms = maxId(ctx, MMS)
        }
        val pending = Runnable { runCatching { scan(ctx) } }
        val o = object : ContentObserver(h) {
            override fun onChange(selfChange: Boolean) {
                h.removeCallbacks(pending)
                h.postDelayed(pending, 200)
            }
        }
        runCatching { ctx.contentResolver.registerContentObserver(Uri.parse("content://mms-sms/"), true, o) }
        observer = o
    }

    fun stop(ctx: Context) {
        observer?.let { ctx.contentResolver.unregisterContentObserver(it) }
        observer = null
        thread?.quitSafely()
        thread = null
    }

    private fun maxId(ctx: Context, uri: Uri): Long =
        ctx.contentResolver.query(uri, arrayOf("_id"), null, null, "_id DESC LIMIT 1")?.use { if (it.moveToFirst()) it.getLong(0) else 0L } ?: 0L

    /** Pushes messages added since the last scan. */
    private fun scan(ctx: Context) {
        ctx.contentResolver.query(SMS, SMS_COLS, "_id > ?", arrayOf(lastSms.toString()), "_id ASC")?.use { c ->
            while (c.moveToNext()) {
                val m = smsRow(c)
                lastSms = maxOf(lastSms, c.getLong(0))
                Hub.send(msg("sms.new", "threadId" to c.getLong(c.getColumnIndexOrThrow("thread_id")).toString(), "message" to m))
            }
        }
        ctx.contentResolver.query(MMS, MMS_COLS, "_id > ?", arrayOf(lastMms.toString()), "_id ASC")?.use { c ->
            while (c.moveToNext()) {
                val m = mmsRow(ctx, c)
                lastMms = maxOf(lastMms, c.getLong(0))
                Hub.send(msg("sms.new", "threadId" to c.getLong(c.getColumnIndexOrThrow("thread_id")).toString(), "message" to m))
            }
        }
    }

    private val SMS_COLS = arrayOf("_id", "thread_id", "address", "body", "date", "type", "read")
    private val MMS_COLS = arrayOf("_id", "thread_id", "date", "msg_box", "read", "sub")

    private fun smsRow(c: Cursor): Map<String, Any?> = mapOf(
        "id" to "s${c.getLong(0)}",
        "kind" to "sms",
        "address" to c.getString(c.getColumnIndexOrThrow("address")),
        "body" to (c.getString(c.getColumnIndexOrThrow("body")) ?: ""),
        "date" to c.getLong(c.getColumnIndexOrThrow("date")),
        "box" to c.getInt(c.getColumnIndexOrThrow("type")),
        "read" to (c.getInt(c.getColumnIndexOrThrow("read")) == 1),
    )

    private fun mmsRow(ctx: Context, c: Cursor): Map<String, Any?> {
        val id = c.getLong(0)
        val box = c.getInt(c.getColumnIndexOrThrow("msg_box"))
        var body = ""
        val parts = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(PART, arrayOf("_id", "ct", "text", "name", "cl"), "mid=?", arrayOf(id.toString()), null)?.use { p ->
            while (p.moveToNext()) {
                val ct = p.getString(1) ?: continue
                when {
                    ct == "text/plain" -> body += (p.getString(2) ?: "")
                    ct == "application/smil" -> {}
                    else -> parts += mapOf("id" to p.getLong(0).toString(), "mime" to ct, "name" to (p.getString(3) ?: p.getString(4)))
                }
            }
        }
        var from: String? = null
        val to = mutableListOf<String>()
        ctx.contentResolver.query(Uri.parse("content://mms/$id/addr"), arrayOf("address", "type"), null, null, null)?.use { a ->
            while (a.moveToNext()) {
                val addr = a.getString(0) ?: continue
                if (addr == "insert-address-token") continue
                if (a.getInt(1) == 137) from = addr else to += addr
            }
        }
        return mapOf(
            "id" to "m$id", "kind" to "mms",
            "address" to (if (box == 1) from else to.firstOrNull()),
            "body" to body.ifEmpty { c.getString(c.getColumnIndexOrThrow("sub")) ?: "" },
            "date" to c.getLong(c.getColumnIndexOrThrow("date")) * 1000,
            "box" to box, "read" to (c.getInt(c.getColumnIndexOrThrow("read")) == 1), "parts" to parts,
        )
    }

    fun handle(ctx: Context, f: Frame) {
        when (f.type) {
            "sms.threads.req" -> Hub.reply(f, msg("sms.threads", "threads" to threads(ctx, f.int("limit", 200))))
            "sms.thread.req" -> {
                val tid = f.str("threadId") ?: return Hub.fail(f, "no thread")
                Hub.reply(f, msg("sms.messages", "threadId" to tid, "messages" to messages(ctx, tid, f.long("before", Long.MAX_VALUE), f.int("limit", 60))))
            }
            "sms.part.req" -> {
                val id = f.str("partId") ?: return
                val bytes = ctx.contentResolver.openInputStream(Uri.parse("content://mms/part/$id"))?.use { it.readBytes() }
                    ?: return Hub.fail(f, "part missing")
                Hub.reply(f, msg("sms.part", "partId" to id), bytes)
            }
            "sms.send" -> {
                val body = f.str("body") ?: ""
                val arr = f.header.optJSONArray("addresses")
                val addrs = (0 until (arr?.length() ?: 0)).map { arr!!.getString(it) }.filter { it.isNotBlank() }
                if (addrs.isEmpty() || body.isBlank()) return Hub.fail(f, "nothing to send")
                val sm = ctx.getSystemService(SmsManager::class.java)
                // Carriers bill per segment: refuse anything that would fan out into a pile of texts.
                val segments = sm.divideMessage(body).size
                if (segments > MAX_SEGMENTS) return Hub.fail(f, "too long: $segments texts (limit $MAX_SEGMENTS)")
                if (addrs.size > MAX_RECIPIENTS) return Hub.fail(f, "too many recipients (limit $MAX_RECIPIENTS)")
                val failures = sendAndWait(ctx, sm, addrs, body)
                val tid = runCatching { Telephony.Threads.getOrCreateThreadId(ctx, addrs.toSet()) }.getOrDefault(0L)
                if (failures.isEmpty()) {
                    Hub.reply(f, msg("sms.sent", "ok" to true, "threadId" to tid.toString(), "group" to (addrs.size > 1)))
                    Hub.log("sms", "Sent a text to ${addrs.joinToString()}")
                } else {
                    Hub.fail(f, "not sent: ${failures.distinct().joinToString()}")
                    Hub.log("sms", "Text to ${addrs.joinToString()} failed: ${failures.distinct().joinToString()}")
                }
            }
        }
    }

    /** Sends every part and waits for the radio's sent result for each; returns the failure reasons. */
    private fun sendAndWait(ctx: Context, sm: SmsManager, addrs: List<String>, body: String): List<String> {
        val parts = sm.divideMessage(body)
        val action = "io.tandem.SMS_SENT." + java.util.UUID.randomUUID()
        val total = parts.size * addrs.size
        val latch = java.util.concurrent.CountDownLatch(total)
        val failures = java.util.Collections.synchronizedList(mutableListOf<String>())
        val receiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(c: Context, i: android.content.Intent) {
                if (resultCode != android.app.Activity.RESULT_OK) failures += when (resultCode) {
                    SmsManager.RESULT_ERROR_NO_SERVICE -> "no service"
                    SmsManager.RESULT_ERROR_RADIO_OFF -> "radio off"
                    SmsManager.RESULT_ERROR_NULL_PDU -> "bad message"
                    else -> "error $resultCode"
                }
                latch.countDown()
            }
        }
        ctx.registerReceiver(receiver, android.content.IntentFilter(action), Context.RECEIVER_NOT_EXPORTED)
        try {
            var n = 0
            for (a in addrs) {
                val intents = ArrayList(parts.map {
                    android.app.PendingIntent.getBroadcast(ctx, n++, android.content.Intent(action).setPackage(ctx.packageName), android.app.PendingIntent.FLAG_IMMUTABLE)
                })
                if (parts.size > 1) sm.sendMultipartTextMessage(a, null, parts, intents, null) else sm.sendTextMessage(a, null, body, intents[0], null)
            }
            if (!latch.await(45, java.util.concurrent.TimeUnit.SECONDS)) failures += "no answer from the radio"
        } finally {
            runCatching { ctx.unregisterReceiver(receiver) }
        }
        return failures
    }

    fun threads(ctx: Context, limit: Int): List<Map<String, Any?>> {
        val canon = HashMap<String, String>()
        ctx.contentResolver.query(CANONICAL, arrayOf("_id", "address"), null, null, null)?.use { c ->
            while (c.moveToNext()) canon[c.getLong(0).toString()] = c.getString(1) ?: ""
        }
        val out = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(
            CONVERSATIONS, arrayOf("_id", "date", "message_count", "recipient_ids", "snippet", "read", "has_attachment"),
            null, null, "date DESC",
        )?.use { c ->
            while (c.moveToNext() && out.size < limit) {
                if (c.getInt(2) == 0) continue
                val addrs = (c.getString(3) ?: "").split(" ").mapNotNull { canon[it] }.filter { it.isNotBlank() }
                out += mapOf(
                    "id" to c.getLong(0).toString(), "addresses" to addrs, "snippet" to (c.getString(4) ?: ""),
                    "date" to c.getLong(1), "unread" to (c.getInt(5) == 0), "hasMms" to (c.getInt(6) == 1), "count" to c.getInt(2),
                )
            }
        }
        return out
    }

    fun messages(ctx: Context, threadId: String, before: Long, limit: Int): List<Map<String, Any?>> {
        val all = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(SMS, SMS_COLS, "thread_id=? AND date<?", arrayOf(threadId, before.toString()), "date DESC LIMIT $limit")?.use { c ->
            while (c.moveToNext()) all += smsRow(c)
        }
        ctx.contentResolver.query(MMS, MMS_COLS, "thread_id=? AND date<?", arrayOf(threadId, (before / 1000).toString()), "date DESC LIMIT $limit")?.use { c ->
            while (c.moveToNext()) all += mmsRow(ctx, c)
        }
        return all.sortedByDescending { it["date"] as Long }.take(limit)
    }
}
