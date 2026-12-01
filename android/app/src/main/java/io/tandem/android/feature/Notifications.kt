package io.tandem.android.feature

import android.app.Notification
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.core.graphics.createBitmap
import io.tandem.android.Hub
import io.tandem.android.core.Frame
import io.tandem.android.core.msg
import java.io.ByteArrayOutputStream

/** Mirrors notifications to the Mac, with dismiss, reply and actions. */
object Notifications {
    @Volatile var listener: TandemNotificationListener? = null
    private val ignoredCategories = setOf(
        Notification.CATEGORY_SERVICE, Notification.CATEGORY_PROGRESS, Notification.CATEGORY_TRANSPORT,
        Notification.CATEGORY_SYSTEM, Notification.CATEGORY_NAVIGATION, Notification.CATEGORY_STOPWATCH,
    )
    private val ignoredPackages = setOf("android", "com.android.systemui", "com.samsung.android.app.routines")

    fun blocked(ctx: Context): Set<String> =
        ctx.getSharedPreferences("features", Context.MODE_PRIVATE).getStringSet("notifBlock", emptySet()) ?: emptySet()

    fun enabled(ctx: Context) = ctx.getSharedPreferences("features", Context.MODE_PRIVATE).getBoolean("notifications", true)

    fun shouldMirror(ctx: Context, sbn: StatusBarNotification): Boolean {
        val n = sbn.notification
        if (sbn.packageName == ctx.packageName) return false
        if (sbn.packageName in ignoredPackages || sbn.packageName in blocked(ctx)) return false
        if (sbn.isOngoing && n.category != Notification.CATEGORY_CALL) return false
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return false
        if (n.category in ignoredCategories) return false
        if (n.extras.getString(Notification.EXTRA_TEMPLATE)?.contains("MediaStyle") == true) return false
        val title = n.extras.getCharSequence(Notification.EXTRA_TITLE)
        val text = n.extras.getCharSequence(Notification.EXTRA_TEXT)
        return !(title.isNullOrBlank() && text.isNullOrBlank())
    }

    /** Messaging apps whose notifications carry RCS/chat conversations Android does not otherwise expose. */
    val CHAT_APPS = setOf("com.google.android.apps.messaging", "com.samsung.android.messaging")

    /** The conversation inside a MessagingStyle notification: id, title, group flag and recent messages. */
    private fun chat(sbn: StatusBarNotification): Map<String, Any?>? {
        if (sbn.packageName !in CHAT_APPS) return null
        val n = sbn.notification
        val e = n.extras
        val msgs = e.getParcelableArray(Notification.EXTRA_MESSAGES, android.os.Parcelable::class.java) ?: return null
        val list = msgs.mapNotNull { it as? Bundle }.mapNotNull { b ->
            val text = b.getCharSequence("text")?.toString() ?: return@mapNotNull null
            val person = b.getParcelable("sender_person", android.app.Person::class.java)
            val sender = person?.name?.toString() ?: b.getCharSequence("sender")?.toString()
            mapOf("sender" to sender, "text" to text, "time" to b.getLong("time"))
        }
        if (list.isEmpty()) return null
        val title = (e.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE) ?: e.getCharSequence(Notification.EXTRA_TITLE))?.toString() ?: ""
        val id = n.shortcutId ?: sbn.tag ?: title
        return mapOf("id" to "${sbn.packageName}:$id", "title" to title, "group" to e.getBoolean(Notification.EXTRA_IS_GROUP_CONVERSATION), "messages" to list)
    }

    fun toMessage(ctx: Context, sbn: StatusBarNotification): org.json.JSONObject {
        val n = sbn.notification
        val e = n.extras
        val title = e.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE) ?: e.getCharSequence(Notification.EXTRA_TITLE)
        var text = (e.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: e.getCharSequence(Notification.EXTRA_TEXT))?.toString() ?: ""
        val msgs = e.getParcelableArray(Notification.EXTRA_MESSAGES, android.os.Parcelable::class.java)
        if (!msgs.isNullOrEmpty()) {
            val last = msgs.takeLast(3).mapNotNull { (it as? Bundle) }.joinToString("\n") { b ->
                val who = b.getCharSequence("sender")
                val t = b.getCharSequence("text") ?: ""
                if (who != null && e.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE) != null) "$who: $t" else t.toString()
            }
            if (last.isNotBlank()) text = last
        }
        val actions = (n.actions ?: emptyArray()).mapIndexed { i, a ->
            mapOf("id" to i.toString(), "title" to a.title?.toString(), "input" to (a.remoteInputs?.isNotEmpty() == true))
        }
        val appName = runCatching {
            ctx.packageManager.getApplicationLabel(ctx.packageManager.getApplicationInfo(sbn.packageName, 0)).toString()
        }.getOrDefault(sbn.packageName)
        return msg(
            "notif.post", "key" to sbn.key, "pkg" to sbn.packageName, "app" to appName,
            "title" to (title?.toString() ?: ""), "text" to text, "time" to sbn.postTime,
            "actions" to actions, "silent" to (n.flags and Notification.FLAG_ONLY_ALERT_ONCE != 0 && sbn.isOngoing),
            "call" to (n.category == Notification.CATEGORY_CALL),
            "chat" to chat(sbn),
        )
    }

    fun posted(sbn: StatusBarNotification) {
        val l = listener ?: return
        if (!enabled(l) || !shouldMirror(l, sbn)) return
        Hub.send(toMessage(l, sbn))
    }

    fun removed(sbn: StatusBarNotification) {
        Hub.send(msg("notif.remove", "key" to sbn.key))
    }

    fun pushAll() {
        val l = listener ?: return
        if (!enabled(l)) return
        val active = runCatching { l.activeNotifications }.getOrNull() ?: return
        active.filter { shouldMirror(l, it) }.sortedBy { it.postTime }.forEach { Hub.send(toMessage(l, it)) }
    }

    fun handle(ctx: Context, f: Frame) {
        val l = listener
        when (f.type) {
            "notif.dismiss" -> l?.cancelNotification(f.str("key"))
            "notif.action" -> {
                val sbn = l?.activeNotifications?.firstOrNull { it.key == f.str("key") } ?: return Hub.fail(f, "notification is gone")
                val idx = f.str("action")?.toIntOrNull() ?: return
                val a = sbn.notification.actions?.getOrNull(idx) ?: return Hub.fail(f, "action is gone")
                val inputs = a.remoteInputs
                if (!inputs.isNullOrEmpty()) {
                    val intent = Intent()
                    val bundle = Bundle()
                    inputs.forEach { bundle.putCharSequence(it.resultKey, f.str("text") ?: "") }
                    RemoteInput.addResultsToIntent(inputs, intent, bundle)
                    a.actionIntent.send(ctx, 0, intent)
                } else {
                    a.actionIntent.send()
                }
                if (f.id != null) Hub.reply(f, msg("notif.done"))
            }
            "app.icon.req" -> {
                val pkg = f.str("pkg") ?: return
                val d = runCatching { ctx.packageManager.getApplicationIcon(pkg) }.getOrNull() ?: return Hub.fail(f, "no icon")
                val bmp = createBitmap(96, 96)
                d.setBounds(0, 0, 96, 96)
                d.draw(Canvas(bmp))
                val out = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
                Hub.reply(f, msg("app.icon", "pkg" to pkg), out.toByteArray())
            }
        }
    }
}

class TandemNotificationListener : NotificationListenerService() {
    override fun onListenerConnected() {
        Notifications.listener = this
        Hub.init(this)
    }

    override fun onListenerDisconnected() {
        if (Notifications.listener === this) Notifications.listener = null
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) = Notifications.posted(sbn)
    override fun onNotificationRemoved(sbn: StatusBarNotification) = Notifications.removed(sbn)
}
