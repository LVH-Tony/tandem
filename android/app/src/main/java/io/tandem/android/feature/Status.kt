package io.tandem.android.feature

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.provider.Settings
import android.telephony.TelephonyManager
import io.tandem.android.Hub
import io.tandem.android.core.msg
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Battery, signal, network, ringer and DND. Pushed on connect, on change and every minute. */
object Status {
    private var receiver: BroadcastReceiver? = null
    private var ticker: Job? = null
    private var lastSent = ""

    fun start(ctx: Context) {
        if (receiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) { Hub.scope.launch { push(c) } }
        }
        val f = IntentFilter().apply {
            addAction(Intent.ACTION_BATTERY_CHANGED)
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
            addAction(AudioManager.RINGER_MODE_CHANGED_ACTION)
            addAction(NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED)
        }
        ctx.registerReceiver(r, f, Context.RECEIVER_EXPORTED)
        receiver = r
        ticker = Hub.scope.launch {
            while (true) {
                delay(60_000)
                lastSent = ""
                push(ctx)
            }
        }
    }

    fun stop(ctx: Context) {
        receiver?.let { runCatching { ctx.unregisterReceiver(it) } }
        receiver = null
        ticker?.cancel()
    }

    fun snapshot(ctx: Context): org.json.JSONObject {
        val bat = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = bat?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = bat?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val plugged = (bat?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0
        val pct = if (level >= 0) level * 100 / scale.coerceAtLeast(1) else -1

        val tm = ctx.getSystemService(TelephonyManager::class.java)
        val signal = runCatching { tm.signalStrength?.level ?: -1 }.getOrDefault(-1)
        val network = runCatching { netName(tm.dataNetworkType) }.getOrDefault("")
        val carrier = runCatching { tm.networkOperatorName }.getOrDefault("")

        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork)
        val wifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true

        val am = ctx.getSystemService(AudioManager::class.java)
        val ringer = when (am.ringerMode) {
            AudioManager.RINGER_MODE_SILENT -> "silent"
            AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
            else -> "normal"
        }
        val nm = ctx.getSystemService(NotificationManager::class.java)
        val dnd = nm.currentInterruptionFilter > NotificationManager.INTERRUPTION_FILTER_ALL

        val name = Settings.Global.getString(ctx.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
        return msg(
            "status",
            "battery" to pct, "charging" to plugged, "signal" to signal, "network" to network, "carrier" to carrier,
            "wifi" to wifi, "ringer" to ringer, "dnd" to dnd,
            "device" to mapOf("name" to name, "model" to Build.MODEL, "android" to Build.VERSION.RELEASE, "maker" to Build.MANUFACTURER),
        )
    }

    fun push(ctx: Context) {
        val s = snapshot(ctx)
        val key = s.toString()
        if (key == lastSent) return
        if (Hub.send(s)) lastSent = key
    }

    private fun netName(t: Int) = when (t) {
        TelephonyManager.NETWORK_TYPE_NR -> "5G"
        TelephonyManager.NETWORK_TYPE_LTE -> "LTE"
        TelephonyManager.NETWORK_TYPE_HSPAP, TelephonyManager.NETWORK_TYPE_HSPA, TelephonyManager.NETWORK_TYPE_UMTS -> "3G"
        TelephonyManager.NETWORK_TYPE_EDGE, TelephonyManager.NETWORK_TYPE_GPRS -> "2G"
        TelephonyManager.NETWORK_TYPE_UNKNOWN -> ""
        else -> "4G"
    }
}
