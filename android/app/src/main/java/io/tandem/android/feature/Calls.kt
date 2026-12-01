package io.tandem.android.feature

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.provider.CallLog
import android.telecom.TelecomManager
import android.telephony.TelephonyManager
import io.tandem.android.Hub
import io.tandem.android.core.Frame
import io.tandem.android.core.msg

/**
 * Call state to the Mac and call control from it. Audio stays on the phone (Android does not let
 * third-party apps capture or route call audio).
 */
object Calls {
    private var receiver: BroadcastReceiver? = null
    private var lastState = "idle"
    private var lastNumber: String? = null
    private var incoming = false

    fun start(ctx: Context) {
        if (receiver != null) return
        val r = object : BroadcastReceiver() {
            @Suppress("DEPRECATION")
            override fun onReceive(c: Context, i: Intent) {
                val st = when (i.getStringExtra(TelephonyManager.EXTRA_STATE)) {
                    TelephonyManager.EXTRA_STATE_RINGING -> "ringing"
                    TelephonyManager.EXTRA_STATE_OFFHOOK -> "offhook"
                    else -> "idle"
                }
                val number = i.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER)
                // Ringing arrives first without the number; give the numbered copy a moment.
                if (number == null && st == "ringing" && lastState != "ringing") {
                    pendingRing?.let { handler.removeCallbacks(it) }
                    val r = Runnable { deliver(c, st, null) }
                    pendingRing = r
                    handler.postDelayed(r, 700)
                    return
                }
                pendingRing?.let { handler.removeCallbacks(it); pendingRing = null }
                deliver(c, st, number)
            }
        }
        ctx.registerReceiver(r, IntentFilter(TelephonyManager.ACTION_PHONE_STATE_CHANGED), Context.RECEIVER_EXPORTED)
        receiver = r
    }

    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private var pendingRing: Runnable? = null

    private fun deliver(c: Context, st: String, number: String?) {
        run {
                // The broadcast arrives twice (with and without the number); keep the one with it.
                if (number == null && st == lastState) return@run
                if (st == "ringing") incoming = true
                if (st == "idle" && lastState == "idle") return@run
                if (number != null) lastNumber = number
                lastState = st
                val n = number ?: lastNumber
                Hub.send(msg("call.state", "state" to st, "number" to n, "name" to Contacts.nameFor(c, n), "incoming" to incoming))
                InCall.push()
                if (st == "ringing") Hub.log("call", "Incoming call from ${Contacts.nameFor(c, n) ?: n ?: "unknown"}")
                if (st == "idle") { incoming = false; lastNumber = null }
        }
    }

    fun stop(ctx: Context) {
        receiver?.let { runCatching { ctx.unregisterReceiver(it) } }
        receiver = null
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    fun handle(ctx: Context, f: Frame) {
        // With the call-companion role, Telecom's own call object is the reliable way in.
        if (InCall.handle(ctx, f)) return
        if (AudioCtl.handle(ctx, f)) return
        if (f.type in setOf("call.dtmf", "call.hold")) return Hub.fail(f, "not available on this phone")
        val tm = ctx.getSystemService(TelecomManager::class.java)
        when (f.type) {
            "call.answer" -> tm.acceptRingingCall()
            "call.decline", "call.end" -> {
                val ok = tm.endCall()
                if (f.id != null) Hub.reply(f, msg("call.done", "ok" to ok))
            }
            "call.dial" -> {
                val number = f.str("number") ?: return Hub.fail(f, "no number")
                tm.placeCall(Uri.fromParts("tel", number, null), null)
                Hub.log("call", "Calling $number from the Mac")
                if (f.id != null) Hub.reply(f, msg("call.done", "ok" to true))
            }
            "call.log.req" -> Hub.reply(f, msg("call.log", "calls" to log(ctx, f.int("limit", 200))))
        }
    }

    fun log(ctx: Context, limit: Int): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(
            CallLog.Calls.CONTENT_URI,
            arrayOf(CallLog.Calls._ID, CallLog.Calls.NUMBER, CallLog.Calls.CACHED_NAME, CallLog.Calls.TYPE, CallLog.Calls.DATE, CallLog.Calls.DURATION),
            null, null, "${CallLog.Calls.DATE} DESC",
        )?.use { c ->
            while (c.moveToNext() && out.size < limit) {
                val type = when (c.getInt(3)) {
                    CallLog.Calls.INCOMING_TYPE -> "incoming"
                    CallLog.Calls.OUTGOING_TYPE -> "outgoing"
                    CallLog.Calls.MISSED_TYPE -> "missed"
                    CallLog.Calls.REJECTED_TYPE -> "declined"
                    CallLog.Calls.BLOCKED_TYPE -> "blocked"
                    CallLog.Calls.VOICEMAIL_TYPE -> "voicemail"
                    else -> "other"
                }
                out += mapOf(
                    "id" to c.getLong(0).toString(), "number" to c.getString(1), "name" to c.getString(2),
                    "type" to type, "date" to c.getLong(4), "duration" to c.getLong(5),
                )
            }
        }
        return out
    }
}
