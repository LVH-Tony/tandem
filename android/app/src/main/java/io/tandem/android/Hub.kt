package io.tandem.android

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Log
import io.tandem.android.core.Frame
import io.tandem.android.core.Link
import io.tandem.android.core.LinkStatus
import io.tandem.android.core.Pairing
import io.tandem.android.core.Transfers
import io.tandem.android.core.msg
import io.tandem.android.feature.Calls
import io.tandem.android.feature.Clipboard
import io.tandem.android.feature.Contacts
import io.tandem.android.feature.Files
import io.tandem.android.feature.FindPhone
import io.tandem.android.feature.Notifications
import io.tandem.android.feature.Photos
import io.tandem.android.feature.Sms
import io.tandem.android.feature.Status
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.json.JSONObject

data class ActivityItem(val time: Long, val kind: String, val text: String)

/** Process-wide wiring: the link, the router and the activity feed. */
object Hub {
    const val CH_LINK = "link"
    const val CH_EVENTS = "events"
    const val CH_RING = "ring"

    lateinit var app: Context
        private set
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val _status = MutableStateFlow(LinkStatus())
    val status: StateFlow<LinkStatus> = _status
    private val _activity = MutableStateFlow<List<ActivityItem>>(emptyList())
    val activity: StateFlow<List<ActivityItem>> = _activity

    var link: Link? = null
        private set
    lateinit var transfers: Transfers
        private set

    fun init(ctx: Context) {
        if (::app.isInitialized) return
        app = ctx.applicationContext
        val nm = app.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CH_LINK, "Connection", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Shows that Tandem is linked to your Mac"
            setShowBadge(false)
        })
        nm.createNotificationChannel(NotificationChannel(CH_EVENTS, "Files and actions", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(CH_RING, "Find my phone", NotificationManager.IMPORTANCE_HIGH))
        transfers = Transfers(app, { link?.session }) { name, uri, size -> Files.onReceived(name, uri, size) }
    }

    /** Called by LinkService once it is in the foreground. */
    fun startLink() {
        if (link != null) return
        val l = Link(app, scope, ::route, ::onConnected) { transfers.failAll() }
        link = l
        scope.launch { l.status.collect { _status.value = it } }
        l.start()
        Status.start(app)
        Sms.start(app)
        Photos.start(app)
        Calls.start(app)
        io.tandem.android.feature.ClipWatcher.start(app)
    }

    fun stopLink() {
        link?.stop()
        link = null
        Status.stop(app)
        Sms.stop(app)
        Photos.stop(app)
        Calls.stop(app)
    }

    fun pair(p: Pairing) {
        p.save(app)
        log("link", "Paired with ${p.macName}")
        link?.reset() ?: LinkService.start(app)
    }

    fun unpair() {
        Pairing.clear(app)
        link?.reset()
        log("link", "Unpaired")
    }

    private fun onConnected() {
        log("link", "Connected to ${link?.session?.macName} over ${if (link?.session?.kind == "lan") "Wi-Fi" else "relay"}")
        scope.launch(Dispatchers.IO) {
            Status.push(app)
            Notifications.pushAll()
        }
    }

    fun send(h: JSONObject, body: ByteArray = Frame.EMPTY): Boolean = link?.send(h, body) ?: false

    fun reply(req: Frame, h: JSONObject, body: ByteArray = Frame.EMPTY) {
        req.id?.let { h.put("re", it) }
        send(h, body)
    }

    fun fail(req: Frame, why: String) = reply(req, msg("err", "msg" to why))

    fun log(kind: String, text: String) {
        if (_activity.value.firstOrNull()?.text == text) return
        _activity.value = (listOf(ActivityItem(System.currentTimeMillis(), kind, text)) + _activity.value).take(40)
        Log.i("Tandem", "[$kind] $text")
    }

    private fun route(f: Frame) {
        if (f.type.startsWith("xfer.")) {
            transfers.handle(f)
            return
        }
        scope.launch(Dispatchers.IO) {
            try {
                when {
                    f.type.startsWith("notif.") || f.type == "app.icon.req" -> Notifications.handle(app, f)
                    f.type.startsWith("sms.") -> Sms.handle(app, f)
                    f.type.startsWith("contact") -> Contacts.handle(app, f)
                    f.type.startsWith("call.") -> Calls.handle(app, f)
                    f.type.startsWith("photo") -> Photos.handle(app, f)
                    f.type.startsWith("fs.") -> Files.handle(app, f)
                    f.type == "clip" -> Clipboard.receive(app, f.str("text") ?: "")
                    f.type == "ring" -> if (f.bool("on", true)) FindPhone.ring(app) else FindPhone.stop(app)
                    f.type == "open.url" -> f.str("url")?.let { openUrl(it) }
                    f.type == "status.req" -> Status.push(app)
                    else -> if (f.id != null) fail(f, "unknown message ${f.type}")
                }
            } catch (e: SecurityException) {
                Log.w("Tandem", "permission missing for ${f.type}: ${e.message}")
                if (f.id != null) fail(f, "permission:${f.type.substringBefore('.')}")
            } catch (e: Exception) {
                Log.e("Tandem", "handler ${f.type} failed", e)
                if (f.id != null) fail(f, e.message ?: "error")
            }
        }
    }

    private fun openUrl(url: String) {
        val i = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { app.startActivity(i) }
    }
}
