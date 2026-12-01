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

    /** Must be called from a focused activity (Android blocks background clipboard reads). */
    fun sendCurrent(ctx: Context): Boolean {
        val cm = ctx.getSystemService(ClipboardManager::class.java)
        val clip = cm.primaryClip ?: return false
        val text = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).coerceToText(ctx)?.toString() }.joinToString("\n")
        if (text.isEmpty()) return false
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

    fun ring(ctx: Context) {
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
        val stopIntent = PendingIntent.getActivity(ctx, 9, Intent(ctx, RingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(ctx, Hub.CH_RING)
            .setSmallIcon(R.drawable.ic_stat_tandem)
            .setContentTitle(ctx.getString(R.string.ring_title))
            .setContentText(ctx.getString(R.string.ring_text))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(stopIntent, true)
            .setContentIntent(stopIntent)
            .addAction(0, ctx.getString(R.string.ring_stop), stopIntent)
            .setOngoing(true).build()
        ctx.getSystemService(NotificationManager::class.java).notify(77, n)
        Hub.log("ring", "Ringing from the Mac")
        job = Hub.scope.launch {
            delay(45_000)
            stop(ctx)
        }
    }

    fun stop(ctx: Context) {
        job?.cancel()
        job = null
        ringtone?.stop()
        ringtone = null
        ctx.getSystemService(VibratorManager::class.java).defaultVibrator.cancel()
        ctx.getSystemService(NotificationManager::class.java).cancel(77)
        if (savedVolume >= 0) {
            ctx.getSystemService(AudioManager::class.java).setStreamVolume(AudioManager.STREAM_ALARM, savedVolume, 0)
            savedVolume = -1
        }
    }
}
