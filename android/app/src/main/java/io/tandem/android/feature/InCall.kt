package io.tandem.android.feature

import android.bluetooth.BluetoothDevice
import android.content.Context
import android.telecom.Call
import android.telecom.CallAudioState
import android.telecom.InCallService
import io.tandem.android.Hub
import io.tandem.android.core.Frame
import io.tandem.android.core.msg
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Bound by Telecom for every call when Tandem holds the call-companion role (the role watch apps use).
 * It has no UI (Samsung's Phone app stays in charge) and gives the Mac mute, audio route, keypad and hold.
 * Without the role Android never binds it and the Mac shows answer / decline / hang up only.
 */
class TandemInCallService : InCallService() {
    private val callback = object : Call.Callback() {
        override fun onStateChanged(call: Call, state: Int) = InCall.push()
        override fun onDetailsChanged(call: Call, details: Call.Details) = InCall.push()
    }

    override fun onCreate() {
        super.onCreate()
        Hub.init(this)
        InCall.service = this
    }

    override fun onDestroy() {
        if (InCall.service === this) InCall.service = null
        super.onDestroy()
    }

    override fun onCallAdded(call: Call) {
        call.registerCallback(callback)
        InCall.push()
    }

    override fun onCallRemoved(call: Call) {
        call.unregisterCallback(callback)
        InCall.push()
    }

    override fun onCallAudioStateChanged(audioState: CallAudioState) = InCall.push()
}

object InCall {
    @Volatile var service: TandemInCallService? = null

    val available: Boolean get() = service != null

    private fun current(): Call? = service?.calls?.firstOrNull { it.details.state != Call.STATE_DISCONNECTED }

    private fun routeName(r: Int) = when (r) {
        CallAudioState.ROUTE_SPEAKER -> "speaker"
        CallAudioState.ROUTE_BLUETOOTH -> "bluetooth"
        CallAudioState.ROUTE_WIRED_HEADSET -> "headset"
        else -> "phone"
    }

    /** Sends the live call controls state to the Mac. */
    fun push() {
        if (service == null) return AudioCtl.push(Hub.app)
        val s = service
        val call = current()
        val audio = s?.callAudioState
        val routes = mutableListOf<Map<String, Any?>>()
        if (audio != null) {
            val mask = audio.supportedRouteMask
            if (mask and CallAudioState.ROUTE_EARPIECE != 0) routes += mapOf("route" to "phone", "name" to "Phone")
            if (mask and CallAudioState.ROUTE_WIRED_HEADSET != 0) routes += mapOf("route" to "headset", "name" to "Headset")
            if (mask and CallAudioState.ROUTE_SPEAKER != 0) routes += mapOf("route" to "speaker", "name" to "Speaker")
            if (mask and CallAudioState.ROUTE_BLUETOOTH != 0) {
                val devices = runCatching { audio.supportedBluetoothDevices.toList() }.getOrDefault(emptyList())
                if (devices.isEmpty()) routes += mapOf("route" to "bluetooth", "name" to "Bluetooth")
                devices.forEach { d -> routes += mapOf("route" to "bluetooth", "name" to (runCatching { d.name }.getOrNull() ?: "Bluetooth"), "address" to d.address) }
            }
        }
        val active = runCatching { audio?.activeBluetoothDevice?.address }.getOrNull()
        Hub.send(
            msg(
                "call.controls",
                "available" to (s != null),
                "active" to (call != null),
                "held" to (call?.details?.state == Call.STATE_HOLDING),
                "canHold" to (call?.details?.can(Call.Details.CAPABILITY_HOLD) == true),
                "muted" to (audio?.isMuted == true),
                "route" to (audio?.route?.let { routeName(it) }),
                "bluetoothActive" to active,
                "routes" to routes,
                "keypad" to true,
            ),
        )
    }

    /** Mac → phone call controls. Returns false when the companion service is not bound. */
    fun handle(ctx: Context, f: Frame): Boolean {
        val s = service ?: return false
        val call = current()
        when (f.type) {
            "call.mute" -> s.setMuted(f.bool("on", true))
            "call.route" -> {
                val route = when (f.str("route")) {
                    "speaker" -> CallAudioState.ROUTE_SPEAKER
                    "bluetooth" -> CallAudioState.ROUTE_BLUETOOTH
                    "headset" -> CallAudioState.ROUTE_WIRED_HEADSET
                    else -> CallAudioState.ROUTE_EARPIECE
                }
                val addr = f.str("address")
                val device: BluetoothDevice? = if (route == CallAudioState.ROUTE_BLUETOOTH && addr != null)
                    runCatching { s.callAudioState?.supportedBluetoothDevices?.firstOrNull { it.address == addr } }.getOrNull() else null
                if (device != null) s.requestBluetoothAudio(device) else s.setAudioRoute(route)
            }
            "call.dtmf" -> {
                val c = f.str("digit")?.firstOrNull() ?: return true
                call?.playDtmfTone(c)
                Hub.scope.launch {
                    delay(180)
                    call?.stopDtmfTone()
                }
            }
            "call.hold" -> if (f.bool("on", true)) call?.hold() else call?.unhold()
            "call.answer" -> call?.answer(0)
            "call.decline" -> if (call?.details?.state == Call.STATE_RINGING) call.reject(false, null) else call?.disconnect()
            "call.end" -> call?.disconnect()
            else -> return false
        }
        if (f.id != null) Hub.reply(f, msg("call.done", "ok" to true))
        return true
    }

}

/**
 * Mute and speaker through AudioManager, for phones where Tandem cannot bind to calls (no call-companion
 * role on Android 17). No keypad or hold: Android exposes those only to the dialer.
 */
object AudioCtl {
    private fun name(d: android.media.AudioDeviceInfo): Pair<String, String>? = when (d.type) {
        android.media.AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "phone" to "Phone"
        android.media.AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker" to "Speaker"
        android.media.AudioDeviceInfo.TYPE_WIRED_HEADSET, android.media.AudioDeviceInfo.TYPE_USB_HEADSET -> "headset" to "Headset"
        android.media.AudioDeviceInfo.TYPE_BLUETOOTH_SCO, android.media.AudioDeviceInfo.TYPE_BLE_HEADSET ->
            "bluetooth" to (d.productName?.toString()?.ifBlank { null } ?: "Bluetooth")
        else -> null
    }

    fun push(ctx: Context) {
        val am = ctx.getSystemService(android.media.AudioManager::class.java)
        val inCall = am.mode == android.media.AudioManager.MODE_IN_CALL || am.mode == android.media.AudioManager.MODE_IN_COMMUNICATION
        val devices = runCatching { am.availableCommunicationDevices }.getOrDefault(emptyList())
        val current = runCatching { am.communicationDevice }.getOrNull()
        val routes = devices.mapNotNull { d -> name(d)?.let { mapOf("route" to it.first, "name" to it.second, "address" to d.id.toString()) } }
            .distinctBy { it["name"] }
        Hub.send(
            msg(
                "call.controls",
                "available" to inCall, "active" to inCall, "held" to false, "canHold" to false, "keypad" to false,
                "muted" to am.isMicrophoneMute,
                "route" to current?.let { name(it)?.first },
                "bluetoothActive" to current?.id?.toString(),
                "routes" to routes,
            ),
        )
    }

    fun handle(ctx: Context, f: Frame): Boolean {
        val am = ctx.getSystemService(android.media.AudioManager::class.java)
        when (f.type) {
            "call.mute" -> am.isMicrophoneMute = f.bool("on", true)
            "call.route" -> {
                val devices = runCatching { am.availableCommunicationDevices }.getOrDefault(emptyList())
                val want = f.str("address")?.toIntOrNull()
                val target = devices.firstOrNull { it.id == want } ?: devices.firstOrNull { name(it)?.first == f.str("route") }
                val toPhone = target == null || name(target)?.first == "phone"
                // The modern API first; the legacy speakerphone switch is what some One UI builds honour mid-call.
                if (toPhone) am.clearCommunicationDevice() else am.setCommunicationDevice(target!!)
                @Suppress("DEPRECATION")
                am.isSpeakerphoneOn = !toPhone && target?.let { name(it)?.first } == "speaker"
            }
            else -> return false
        }
        Hub.scope.launch {
            delay(350)  // let the audio route settle, then report what actually happened
            push(ctx)
        }
        if (f.id != null) Hub.reply(f, msg("call.done", "ok" to true))
        return true
    }
}
