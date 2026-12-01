package io.tandem.android.feature

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.VibrationEffect
import android.os.VibratorManager
import androidx.core.app.NotificationCompat
import io.tandem.android.Hub
import io.tandem.android.R
import io.tandem.android.core.msg
import io.tandem.android.ui.RingActivity
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

object Clipboard {
    @Volatile var lastFromMac: String? = null

    fun receive(ctx: Context, text: String) {
        if (text.isEmpty() || text == lastFromMac) return
        lastFromMac = text
        val cm = ctx.getSystemService(ClipboardManager::class.java)
        cm.setPrimaryClip(ClipData.newPlainText("From Mac", text))
        Hub.log("clip", "Clipboard from the Mac")
    }

    @Volatile var lastSent: String? = null

    /** Must be called from a focused activity (Android blocks background clipboard reads). */
    fun sendCurrent(ctx: Context, auto: Boolean = false): Boolean {
        val cm = ctx.getSystemService(ClipboardManager::class.java)
        val clip = cm.primaryClip ?: return false
        // Never echo what just came from the Mac, and skip password-manager copies.
        if (clip.description?.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return false
        val text = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).coerceToText(ctx)?.toString() }.joinToString("\n")
        if (text.isEmpty()) return false
        if (auto && (text == lastFromMac || text == lastSent)) return true
        lastSent = text
        val ok = Hub.send(msg("clip", "text" to text))
        if (ok) Hub.log("clip", "Sent clipboard to the Mac")
        return ok
    }
}

/** Rings at full alarm volume even on silent, until stopped or 45 s pass. */
object FindPhone {
    private var ringtone: Ringtone? = null
    private var job: Job? = null
    private var savedVolume = -1
    private var vibrating = false

    fun ring(c: Context) {
        val ctx = c.applicationContext  // one context for start and stop: per-context vibration attribution
        stop(ctx)
        val am = ctx.getSystemService(AudioManager::class.java)
        savedVolume = am.getStreamVolume(AudioManager.STREAM_ALARM)
        am.setStreamVolume(AudioManager.STREAM_ALARM, am.getStreamMaxVolume(AudioManager.STREAM_ALARM), 0)
        val uri = RingtoneManager.getActualDefaultRingtoneUri(ctx, RingtoneManager.TYPE_RINGTONE)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
        ringtone = RingtoneManager.getRingtone(ctx, uri)?.apply {
            audioAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
            isLooping = true
            play()
        }
        val vib = ctx.getSystemService(VibratorManager::class.java).defaultVibrator
        vib.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 600, 400), 0))
        vibrating = true
        val screen = PendingIntent.getActivity(ctx, 9, Intent(ctx, RingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
        val stopIntent = PendingIntent.getBroadcast(ctx, 10, Intent(ctx, RingStopReceiver::class.java), PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(ctx, Hub.CH_RING)
            .setSmallIcon(R.drawable.ic_stat_tandem)
            .setContentTitle(ctx.getString(R.string.ring_title))
            .setContentText(ctx.getString(R.string.ring_text))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(screen, true)
            .setContentIntent(screen)
            .addAction(0, ctx.getString(R.string.ring_stop), stopIntent)
            .setOngoing(true).build()
        ctx.getSystemService(NotificationManager::class.java).notify(77, n)
        Hub.log("ring", "Ringing from the Mac")
        job = Hub.scope.launch {
            delay(45_000)
            stop(ctx)
        }
    }

    val ringing: Boolean get() = ringtone != null

    fun stop(c: Context) {
        val ctx = c.applicationContext
        job?.cancel()
        job = null
        ringtone?.stop()
        ringtone = null
        ctx.getSystemService(VibratorManager::class.java).defaultVibrator.cancel()
        if (vibrating) runCatching { ctx.getSystemService(VibratorManager::class.java).cancel() }
        vibrating = false
        ctx.getSystemService(NotificationManager::class.java).cancel(77)
        if (savedVolume >= 0) {
            ctx.getSystemService(AudioManager::class.java).setStreamVolume(AudioManager.STREAM_ALARM, savedVolume, 0)
            savedVolume = -1
        }
    }
}

class RingStopReceiver : android.content.BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = FindPhone.stop(context)
}

/**
 * Automatic phone -> Mac clipboard (the KDE Connect technique). Android 10+ blocks background clipboard
 * reads, but it logs a "Denying clipboard access to <us>" line when the clipboard changes. With READ_LOGS
 * (granted once over adb) we watch for that line and open the invisible ClipboardActivity for a moment,
 * which may read it. Opening it from the background needs "Display over other apps".
 */
object ClipWatcher {
    @Volatile private var thread: Thread? = null

    // Off: One UI 8 / Android 17 logs no clipboard-denial line, so this KDE Connect technique has no trigger.
    // Kept for phones where the log line exists; nothing starts it unless READ_LOGS + overlay are granted.
    fun enabled(ctx: Context) = ctx.getSharedPreferences("features", Context.MODE_PRIVATE).getBoolean("autoClip", false)

    fun ready(ctx: Context) =
        ctx.checkSelfPermission(android.Manifest.permission.READ_LOGS) == android.content.pm.PackageManager.PERMISSION_GRANTED &&
            android.provider.Settings.canDrawOverlays(ctx)

    fun start(ctx: Context) {
        if (thread != null || !ready(ctx) || !enabled(ctx)) return
        val app = ctx.applicationContext
        // Register a listener so the system evaluates (and logs) our access on every change.
        app.getSystemService(ClipboardManager::class.java).addPrimaryClipChangedListener { trigger(app) }
        val t = Thread {
            var last = 0L
            try {
                val proc = ProcessBuilder("logcat", "-T", "1", "-s", "ClipboardService:E", "ClipboardService:W").redirectErrorStream(true).start()
                proc.inputStream.bufferedReader().forEachLine { line ->
                    if (line.contains(app.packageName) && System.currentTimeMillis() - last > 600) {
                        last = System.currentTimeMillis()
                        trigger(app)
                    }
                }
            } catch (_: Exception) {
            } finally {
                thread = null
            }
        }
        t.isDaemon = true
        t.start()
        thread = t
        Hub.log("clip", "Clipboard sync is automatic")
    }

    private fun trigger(ctx: Context) {
        if (Hub.link?.session == null || !enabled(ctx)) return
        runCatching {
            ctx.startActivity(Intent(ctx, io.tandem.android.ui.ClipboardActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
                .putExtra("auto", true))
        }
    }
}
