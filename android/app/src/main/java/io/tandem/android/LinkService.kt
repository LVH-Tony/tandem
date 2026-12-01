package io.tandem.android

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import io.tandem.android.core.LinkState
import io.tandem.android.core.Pairing
import io.tandem.android.ui.ClipboardActivity
import io.tandem.android.ui.MainActivity
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** Keeps the link alive in the background (Samsung kills anything less). */
class LinkService : Service() {
    private var watch: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        Hub.init(this)
        ServiceCompat.startForeground(this, 1, build(getString(R.string.status_searching)), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        Hub.startLink()
        // Listeners get unbound after updates and by aggressive battery savers; ask for a rebind.
        if (io.tandem.android.feature.Notifications.listener == null &&
            androidx.core.app.NotificationManagerCompat.getEnabledListenerPackages(this).contains(packageName)
        ) {
            android.service.notification.NotificationListenerService.requestRebind(
                android.content.ComponentName(this, io.tandem.android.feature.TandemNotificationListener::class.java),
            )
        }
        watch = Hub.scope.launch {
            Hub.status.collect { st ->
                val text = when (st.state) {
                    LinkState.CONNECTED -> getString(if (st.kind == "lan") R.string.status_connected_wifi else R.string.status_connected_relay, st.mac ?: "Mac")
                    LinkState.SEARCHING -> getString(R.string.status_looking, st.mac ?: "your Mac")
                    LinkState.UNPAIRED -> getString(R.string.status_unpaired)
                }
                getSystemService(NotificationManager::class.java).notify(1, build(text))
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_KICK) Hub.link?.kick()
        return START_STICKY
    }

    override fun onDestroy() {
        watch?.cancel()
        Hub.stopLink()
        super.onDestroy()
    }

    private fun build(text: String): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val clip = PendingIntent.getActivity(
            this, 1, Intent(this, ClipboardActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, Hub.CH_LINK)
            .setSmallIcon(R.drawable.ic_stat_tandem)
            .setContentTitle("Tandem")
            .setContentText(text)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(open)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .addAction(0, getString(R.string.send_clipboard), clip)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    companion object {
        const val ACTION_KICK = "io.tandem.KICK"

        fun start(ctx: Context) {
            ctx.startForegroundService(Intent(ctx, LinkService::class.java))
        }
    }
}

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (Pairing.load(context) != null) LinkService.start(context)
    }
}

class TandemApp : android.app.Application() {
    override fun onCreate() {
        super.onCreate()
        Hub.init(this)
    }
}
