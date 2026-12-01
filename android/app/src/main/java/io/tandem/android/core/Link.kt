package io.tandem.android.core

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.provider.Settings
import android.util.Base64
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

enum class LinkState { UNPAIRED, SEARCHING, CONNECTED }

data class LinkStatus(
    val state: LinkState = LinkState.UNPAIRED,
    val kind: String? = null,
    val mac: String? = null,
    val since: Long = System.currentTimeMillis(),
    val detail: String = "",
)

private const val TAG = "TandemLink"

/** A WebSocket whose events land in a channel, in order. */
internal class Conn(http: OkHttpClient, url: String, val kind: String) {
    sealed class Ev {
        object Open : Ev()
        data class Text(val s: String) : Ev()
        class Bin(val b: ByteArray) : Ev()
        data class Closed(val why: String) : Ev()
    }

    val events = Channel<Ev>(Channel.UNLIMITED)
    val ws: WebSocket = http.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
        override fun onOpen(webSocket: WebSocket, response: Response) { events.trySend(Ev.Open) }
        override fun onMessage(webSocket: WebSocket, text: String) { events.trySend(Ev.Text(text)) }
        override fun onMessage(webSocket: WebSocket, bytes: ByteString) { events.trySend(Ev.Bin(bytes.toByteArray())) }
        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(1000, null)
            events.trySend(Ev.Closed("closing $code"))
        }
        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) { events.trySend(Ev.Closed("closed $code")) }
        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) { events.trySend(Ev.Closed("failure ${t.message}")) }
    })

    fun close() {
        ws.close(1000, null)
        ws.cancel()
    }
}

/** An authenticated encrypted session over one Conn. */
class Session internal constructor(internal val conn: Conn, private val crypto: SessionCrypto, val kind: String, macName: String) {
    @Volatile var macName: String = macName
        internal set
    @Volatile var alive = true
        internal set
    @Volatile var lastRx = System.currentTimeMillis()
        internal set

    fun send(header: JSONObject, body: ByteArray = Frame.EMPTY): Boolean {
        if (!alive) return false
        synchronized(this) {
            val wire = crypto.seal(Frame(header, body).encode())
            return conn.ws.send(wire.toByteString())
        }
    }

    /** Bytes queued in OkHttp and not yet written. */
    fun queued(): Long = conn.ws.queueSize()

    internal fun open(wire: ByteArray): Frame = Frame.decode(crypto.open(wire))

    fun close() {
        alive = false
        conn.close()
    }
}

/**
 * The phone side of the link: finds the Mac on the LAN (pairing hosts + Bonjour), falls back to the relay,
 * upgrades back to LAN, reconnects with backoff.
 */
class Link(
    private val ctx: Context,
    private val scope: CoroutineScope,
    private val onFrame: (Frame) -> Unit,
    private val onConnected: () -> Unit,
    private val onClosed: (Session) -> Unit = {},
) {
    private val http = OkHttpClient.Builder()
        // No protocol-level pings: the app sends its own encrypted ping every 20 s and the Mac every 10 s.
        // OkHttp's pong deadline was dropping healthy LAN sessions about once a minute.
        .connectTimeout(4, TimeUnit.SECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .build()

    private val _status = MutableStateFlow(LinkStatus())
    val status: StateFlow<LinkStatus> = _status

    @Volatile var session: Session? = null
        private set
    private var loop: Job? = null
    private val kicks = Channel<Unit>(Channel.CONFLATED)
    private val nsdHosts = ConcurrentHashMap<String, Pair<String, Int>>()
    private var nsd: NsdManager? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    var useLan = true
    var useRelay = true

    val phoneName: String
        get() = Settings.Global.getString(ctx.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL

    fun start() {
        if (loop != null) return
        loop = scope.launch(Dispatchers.IO) { runLoop() }
        startNsd()
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { kick() }
            override fun onLost(network: Network) { kick() }
        }
        cm.registerDefaultNetworkCallback(cb)
        netCallback = cb
    }

    fun stop() {
        loop?.cancel()
        loop = null
        session?.close()
        session = null
        try {
            discovery?.let { nsd?.stopServiceDiscovery(it) }
        } catch (_: Exception) {}
        netCallback?.let { ctx.getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) }
        netCallback = null
    }

    fun kick() { kicks.trySend(Unit) }

    /** Drops the current session (e.g. after re-pairing). */
    fun reset() {
        loop?.cancel()
        session?.close()
        session = null
        loop = scope.launch(Dispatchers.IO) { runLoop() }
    }

    fun send(header: JSONObject, body: ByteArray = Frame.EMPTY): Boolean = session?.send(header, body) ?: false

    private suspend fun waitKick(ms: Long) { withTimeoutOrNull(ms) { kicks.receive() } }

    private suspend fun runLoop() {
        var backoff = 1000L
        while (scope.isActive) {
            val p = Pairing.load(ctx)
            if (p == null) {
                _status.value = LinkStatus(LinkState.UNPAIRED)
                waitKick(5000)
                continue
            }
            if (_status.value.state != LinkState.SEARCHING) _status.value = LinkStatus(LinkState.SEARCHING, mac = p.macName)
            var s = (if (useLan) tryLan(p) else null) ?: (if (useRelay) tryRelay(p) else null)
            if (s == null) {
                _status.value = LinkStatus(LinkState.SEARCHING, mac = p.macName, detail = "Looking for ${p.macName}…")
                waitKick(backoff)
                backoff = minOf(backoff * 2, 8000)
                continue
            }
            backoff = 1000
            activate(s)
            while (s!!.alive) {
                waitKick(if (s.kind == "relay") 30_000 else 20_000)
                if (!s.alive) break
                if (Pairing.load(ctx) != p) { s.close(); break }
                if (System.currentTimeMillis() - s.lastRx > 50_000) {
                    Log.w(TAG, "silent for 50s, dropping ${s.kind}")
                    s.close()
                    break
                }
                s.send(msg("ping"))
                if (s.kind == "relay" && useLan) {
                    val lan = tryLan(p)
                    if (lan != null) {
                        val old = s
                        s = lan
                        activate(lan)
                        old.close()
                    }
                }
            }
            if (session === s) session = null
            _status.value = LinkStatus(LinkState.SEARCHING, mac = p.macName, detail = "Reconnecting…")
        }
    }

    private fun activate(s: Session) {
        session = s
        // Device names travel only inside the encrypted session, never in the plaintext hello.
        s.send(msg("hi", "name" to phoneName))
        _status.value = LinkStatus(LinkState.CONNECTED, kind = s.kind, mac = s.macName)
        Log.i(TAG, "connected over ${s.kind} to ${s.macName}")
        scope.launch(Dispatchers.IO) { pump(s) }
        onConnected()
    }

    private suspend fun pump(s: Session) {
        for (ev in s.conn.events) {
            when (ev) {
                is Conn.Ev.Bin -> {
                    val f = try {
                        s.open(ev.b)
                    } catch (e: Exception) {
                        Log.w(TAG, "bad frame, closing: ${e.message}")
                        s.close()
                        break
                    }
                    s.lastRx = System.currentTimeMillis()
                    when (f.type) {
                        "hi" -> {
                            f.str("name")?.takeIf { it.isNotBlank() }?.let { n ->
                                s.macName = n
                                if (session === s) _status.value = _status.value.copy(mac = n)
                            }
                        }
                        "ping" -> s.send(msg("pong"))
                        "pong" -> {}
                        else -> try {
                            onFrame(f)
                        } catch (e: Exception) {
                            Log.e(TAG, "handler failed for ${f.type}", e)
                        }
                    }
                }
                is Conn.Ev.Text -> {
                    val j = runCatching { JSONObject(ev.s) }.getOrNull() ?: continue
                    if (j.optString("t") == "peer" && j.optString("state") == "left") { s.close(); break }
                }
                is Conn.Ev.Closed -> { Log.i(TAG, "${s.kind} closed: ${ev.why}"); s.alive = false; break }
                Conn.Ev.Open -> {}
            }
        }
        s.alive = false
        onClosed(s)
        kick()
    }

    private suspend fun tryLan(p: Pairing): Session? {
        val candidates = LinkedHashSet<Pair<String, Int>>()
        nsdHosts.values.forEach { candidates.add(it) }
        p.hosts.forEach { candidates.add(it to p.port) }
        for ((host, port) in candidates) {
            val h = if (host.contains(':') && !host.startsWith("[")) "[$host]" else host
            val s = handshake(p, "ws://$h:$port/", "lan", 4500)
            if (s != null) return s
        }
        return null
    }

    private suspend fun tryRelay(p: Pairing): Session? {
        if (p.relay.isBlank()) return null
        val base = p.relay.trimEnd('/').replaceFirst("https://", "wss://").replaceFirst("http://", "ws://")
        return handshake(p, "$base/r/${p.roomId}?role=phone", "relay", 10_000)
    }

    private suspend fun handshake(p: Pairing, url: String, kind: String, timeoutMs: Long): Session? {
        val conn = try {
            Conn(http, url, kind)
        } catch (e: Exception) {
            return null
        }
        val s = withTimeoutOrNull(timeoutMs) {
            var nonce = TandemCrypto.random(16)
            for (ev in conn.events) {
                when (ev) {
                    Conn.Ev.Open -> sendHello(conn, p, nonce)
                    is Conn.Ev.Text -> {
                        val j = runCatching { JSONObject(ev.s) }.getOrNull() ?: continue
                        when (j.optString("t")) {
                            "peer" -> if (j.optString("state") == "joined") {
                                nonce = TandemCrypto.random(16)
                                sendHello(conn, p, nonce)
                            }
                            "hello" -> {
                                val echo = j.optString("echo")
                                if (j.optString("role") != "mac" || echo != b64(nonce)) continue
                                val macNonce = Base64.decode(j.optString("nonce"), Base64.NO_WRAP)
                                val proof = Base64.decode(j.optString("proof"), Base64.NO_WRAP)
                                val expect = TandemCrypto.proof(p.authKey, "mac", macNonce)
                                if (!expect.contentEquals(proof)) {
                                    Log.w(TAG, "mac proof mismatch on $kind")
                                    return@withTimeoutOrNull null
                                }
                                val (p2m, m2p) = TandemCrypto.sessionKeys(p.secret, nonce, macNonce)
                                return@withTimeoutOrNull Session(conn, SessionCrypto(p2m, m2p), kind, p.macName)
                            }
                        }
                    }
                    is Conn.Ev.Bin -> {}
                    is Conn.Ev.Closed -> return@withTimeoutOrNull null
                }
            }
            null
        }
        if (s == null) conn.close()
        return s
    }

    private fun sendHello(conn: Conn, p: Pairing, nonce: ByteArray) {
        val hello = JSONObject()
            .put("t", "hello").put("v", 1).put("role", "phone")
            .put("nonce", b64(nonce))
            .put("proof", b64(TandemCrypto.proof(p.authKey, "phone", nonce)))
        conn.ws.send(hello.toString())
    }

    private fun b64(b: ByteArray) = Base64.encodeToString(b, Base64.NO_WRAP)

    // Bonjour discovery of _tandem._tcp
    private fun startNsd() {
        val m = ctx.getSystemService(NsdManager::class.java) ?: return
        nsd = m
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceLost(info: NsdServiceInfo) { nsdHosts.remove(info.serviceName) }
            @Suppress("DEPRECATION")
            override fun onServiceFound(info: NsdServiceInfo) {
                try {
                    m.resolveService(info, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(si: NsdServiceInfo, errorCode: Int) {}
                        override fun onServiceResolved(si: NsdServiceInfo) {
                            val host = si.host?.hostAddress ?: return
                            nsdHosts[si.serviceName] = host to si.port
                            if (session == null) kick()
                        }
                    })
                } catch (_: Exception) {}
            }
        }
        try {
            m.discoverServices("_tandem._tcp", NsdManager.PROTOCOL_DNS_SD, l)
            discovery = l
        } catch (e: Exception) {
            Log.w(TAG, "nsd failed: ${e.message}")
        }
    }
}
