package io.tandem.android.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.os.PowerManager
import android.provider.Settings
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.BatteryChargingFull
import androidx.compose.material.icons.outlined.Call
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.LinkOff
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.Photo
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.Sms
import androidx.compose.material.icons.outlined.UploadFile
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import io.tandem.android.Hub
import io.tandem.android.LinkService
import io.tandem.android.R
import io.tandem.android.core.LinkState
import io.tandem.android.core.LinkStatus
import io.tandem.android.core.Pairing
import io.tandem.android.feature.Files
import java.text.DateFormat
import java.util.Date

object PairRequests {
    /** A parsed pairing waiting for the user's explicit confirmation. Never applied automatically. */
    val pending = mutableStateOf<Pairing?>(null)
}

class MainActivity : androidx.fragment.app.FragmentActivity() {
    private val pairLink = mutableStateOf<String?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Hub.init(this)
        // A recreated activity (fold, rotation, dark mode) gets its old intent back: never re-pair from it.
        if (savedInstanceState == null) handleIntent(intent)
        if (Pairing.load(this) != null) LinkService.start(this)
        setContent {
            TandemTheme {
                Root(pairLink)
                ConfirmPairing(this) { p -> pairLink.value = p.macName }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(i: Intent?) {
        val data = i?.dataString ?: return
        if (data.startsWith("tandem://pair")) {
            setIntent(Intent(this, MainActivity::class.java))
            val p = Pairing.parse(data)
            if (p != null) {
                // An external link must never pair silently: any app or web page can fire this intent.
                PairRequests.pending.value = p
            } else {
                Toast.makeText(this, R.string.pair_bad_link, Toast.LENGTH_LONG).show()
            }
        }
    }
}

@Composable
private fun Root(pairLink: androidx.compose.runtime.MutableState<String?>) {
    val ctx = LocalContext.current
    var paired by remember { mutableStateOf(Pairing.load(ctx) != null) }
    LaunchedEffect(pairLink.value) { if (pairLink.value != null) paired = Pairing.load(ctx) != null }
    val status by Hub.status.collectAsState()
    LaunchedEffect(status.state) { paired = Pairing.load(ctx) != null }
    val prefs = remember { ctx.getSharedPreferences("ui", Context.MODE_PRIVATE) }
    var setupDone by remember { mutableStateOf(prefs.getBoolean("setupDone", false)) }
    var resumeTick by remember { mutableIntStateOf(0) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        resumeTick++
        io.tandem.android.feature.ClipWatcher.start(ctx)  // in case its permissions were just granted
    }
    val allGranted = remember(resumeTick, paired) { FEATURES.all { granted(ctx, it) } }
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        when {
            !paired -> PairScreen(onPaired = { paired = true })
            !setupDone && !allGranted -> SetupScreen(resumeTick) { prefs.edit().putBoolean("setupDone", true).apply(); setupDone = true }
            else -> HomeScreen(status, onUnpaired = { paired = false; prefs.edit().putBoolean("setupDone", false).apply(); setupDone = false })
        }
    }
}

// ---------- Pairing ----------

/**
 * Shows the Mac name, relay host and whether this replaces the current Mac. Replacing an existing pairing
 * also asks for the phone's lock (biometric or PIN) when one is set.
 */
@Composable
fun ConfirmPairing(activity: androidx.fragment.app.FragmentActivity, onPaired: (Pairing) -> Unit) {
    val ctx = LocalContext.current
    val p = PairRequests.pending.value ?: return
    val current = remember(p) { Pairing.load(ctx) }
    val replacing = current != null && !current.secret.contentEquals(p.secret)
    val relayHost = remember(p) { runCatching { Uri.parse(p.relay).host }.getOrNull() ?: "none" }
    fun commit() {
        PairRequests.pending.value = null
        Hub.pair(p)
        onPaired(p)
    }
    AlertDialog(
        onDismissRequest = { PairRequests.pending.value = null },
        title = { Text(ctx.getString(R.string.pair_confirm_title, p.macName)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(ctx.getString(R.string.pair_confirm_body))
                Text(ctx.getString(R.string.pair_confirm_relay, relayHost), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (replacing) Text(ctx.getString(R.string.pair_confirm_replace, current!!.macName), color = MaterialTheme.colorScheme.error)
            }
        },
        confirmButton = {
            TextButton(onClick = {
                val km = ctx.getSystemService(android.app.KeyguardManager::class.java)
                if (replacing && km.isDeviceSecure) {
                    val prompt = androidx.biometric.BiometricPrompt(activity, ContextCompat.getMainExecutor(ctx),
                        object : androidx.biometric.BiometricPrompt.AuthenticationCallback() {
                            override fun onAuthenticationSucceeded(result: androidx.biometric.BiometricPrompt.AuthenticationResult) = commit()
                        })
                    prompt.authenticate(
                        androidx.biometric.BiometricPrompt.PromptInfo.Builder()
                            .setTitle(ctx.getString(R.string.pair_confirm_auth, p.macName))
                            .setAllowedAuthenticators(androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG or androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL)
                            .build(),
                    )
                } else commit()
            }) { Text(ctx.getString(R.string.pair_confirm_yes)) }
        },
        dismissButton = { TextButton(onClick = { PairRequests.pending.value = null }) { Text(ctx.getString(android.R.string.cancel)) } },
    )
}

@Composable
private fun PairScreen(onPaired: () -> Unit) {
    val ctx = LocalContext.current
    var showPaste by remember { mutableStateOf(false) }
    val scan = rememberLauncherForActivityResult(ScanContract()) { r ->
        val p = r.contents?.let { Pairing.parse(it) }
        if (p != null) {
            PairRequests.pending.value = p
        } else if (r.contents != null) {
            Toast.makeText(ctx, R.string.pair_bad_link, Toast.LENGTH_LONG).show()
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
        val wide = maxWidth > 600.dp
        val content: @Composable () -> Unit = {
            Column(Modifier.widthIn(max = 460.dp).padding(28.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                Text("Tandem", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                Text(ctx.getString(R.string.pair_title), style = MaterialTheme.typography.displaySmall)
                Text(ctx.getString(R.string.pair_sub), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Spacer(Modifier.height(4.dp))
                Step(1, ctx.getString(R.string.pair_step1))
                Step(2, ctx.getString(R.string.pair_step2))
                Step(3, ctx.getString(R.string.pair_step3))
                Spacer(Modifier.height(8.dp))
                Button(
                    onClick = {
                        scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setBeepEnabled(false).setOrientationLocked(false).setPrompt(""))
                    },
                    modifier = Modifier.fillMaxWidth().height(54.dp),
                    shape = RoundedCornerShape(16.dp),
                ) {
                    Icon(Icons.Outlined.QrCodeScanner, null)
                    Spacer(Modifier.width(10.dp))
                    Text(ctx.getString(R.string.pair_scan))
                }
                TextButton(onClick = { showPaste = true }, modifier = Modifier.fillMaxWidth()) { Text(ctx.getString(R.string.pair_paste)) }
            }
        }
        if (wide) {
            Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f).fillMaxSize(), contentAlignment = Alignment.Center) { LinkArt(LinkState.SEARCHING, Modifier.size(320.dp)) }
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { content() }
            }
        } else {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
                Spacer(Modifier.height(24.dp))
                LinkArt(LinkState.SEARCHING, Modifier.size(220.dp))
                content()
            }
        }
    }
    if (showPaste) {
        var text by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showPaste = false },
            title = { Text(ctx.getString(R.string.pair_paste)) },
            text = { OutlinedTextField(text, { text = it }, placeholder = { Text("tandem://pair?…") }, singleLine = false) },
            confirmButton = {
                TextButton(onClick = {
                    val p = Pairing.parse(text)
                    if (p != null) {
                        PairRequests.pending.value = p
                        showPaste = false
                    } else Toast.makeText(ctx, R.string.pair_bad_link, Toast.LENGTH_LONG).show()
                }) { Text(ctx.getString(R.string.pair_connect)) }
            },
            dismissButton = { TextButton(onClick = { showPaste = false }) { Text(ctx.getString(android.R.string.cancel)) } },
        )
    }
}

@Composable
private fun Step(n: Int, text: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            Modifier.size(28.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primaryContainer),
            contentAlignment = Alignment.Center,
        ) { Text("$n", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onPrimaryContainer) }
        Spacer(Modifier.width(14.dp))
        Text(text, style = MaterialTheme.typography.bodyLarge)
    }
}

/** True when the user turned animations off (Settings › Accessibility › Remove animations). */
@Composable
fun reducedMotion(): Boolean {
    val ctx = LocalContext.current
    return remember { Settings.Global.getFloat(ctx.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
}

/** A phone and a laptop joined by a live dashed line (static when animations are off). */
@Composable
fun LinkArt(state: LinkState, modifier: Modifier = Modifier) {
    val still = reducedMotion()
    val t = rememberInfiniteTransition(label = "link")
    val moving by t.animateFloat(0f, 1f, infiniteRepeatable(tween(1400, easing = LinearEasing), RepeatMode.Restart), label = "phase")
    val phase = if (still) 0f else moving
    val primary = MaterialTheme.colorScheme.primary
    val mint = MaterialTheme.colorScheme.secondary
    val ink = MaterialTheme.colorScheme.onSurface
    val faint = MaterialTheme.colorScheme.outlineVariant
    val card = MaterialTheme.colorScheme.surfaceContainerLowest
    Canvas(modifier) {
        val w = size.width
        val h = size.height
        val stroke = minOf(w, h * 1.7f) * 0.016f
        // laptop
        val unit = minOf(w, h * 1.7f)
        val ox = (w - unit) / 2
        val lw = unit * 0.40f
        val lh = lw * 0.64f
        val lx = ox + unit * 0.56f
        val ly = h * 0.18f
        drawRoundRect(card, Offset(lx, ly), Size(lw, lh), CornerRadius(w * 0.03f))
        drawRoundRect(ink, Offset(lx, ly), Size(lw, lh), CornerRadius(w * 0.03f), style = Stroke(stroke))
        drawRoundRect(primary.copy(alpha = 0.12f), Offset(lx + lw * 0.07f, ly + lh * 0.1f), Size(lw * 0.86f, lh * 0.78f), CornerRadius(w * 0.012f))
        drawRoundRect(ink, Offset(lx - lw * 0.08f, ly + lh), Size(lw * 1.16f, h * 0.035f), CornerRadius(w * 0.02f))
        // folding phone, open
        val pw = unit * 0.27f
        val ph = pw * 1.02f
        val px = ox + unit * 0.04f
        val py = h * 0.26f
        drawRoundRect(card, Offset(px, py), Size(pw, ph), CornerRadius(w * 0.035f))
        drawRoundRect(ink, Offset(px, py), Size(pw, ph), CornerRadius(w * 0.035f), style = Stroke(stroke))
        drawLine(faint, Offset(px + pw / 2, py + stroke), Offset(px + pw / 2, py + ph - stroke), stroke * 0.6f)
        drawRoundRect(mint.copy(alpha = 0.16f), Offset(px + pw * 0.08f, py + ph * 0.08f), Size(pw * 0.84f, ph * 0.84f), CornerRadius(w * 0.02f))
        // link
        val from = Offset(px + pw + stroke * 3f, py + ph * 0.5f)
        val to = Offset(lx - stroke * 3f, ly + lh * 0.6f)
        val color = when (state) {
            LinkState.CONNECTED -> mint
            LinkState.SEARCHING -> primary
            LinkState.UNPAIRED -> faint
        }
        val dash = stroke * 1.8f
        drawLine(
            color, from, to, stroke * 1.4f, StrokeCap.Round,
            pathEffect = PathEffect.dashPathEffect(floatArrayOf(dash, dash * 0.9f), if (state == LinkState.UNPAIRED) 0f else -phase * dash * 3.8f),
        )
        drawCircle(color, stroke * 2.2f, from)
        drawCircle(color, stroke * 2.2f, to)
    }
}

// ---------- Home ----------

private data class Feature(
    val key: String, val icon: ImageVector, val title: Int, val sub: Int, val perms: List<String>,
)

private val FEATURES = listOf(
    Feature("notifications", Icons.Outlined.Notifications, R.string.f_notifications, R.string.f_notifications_sub, emptyList()),
    Feature("messages", Icons.Outlined.Sms, R.string.f_messages, R.string.f_messages_sub,
        listOf(Manifest.permission.READ_SMS, Manifest.permission.SEND_SMS, Manifest.permission.RECEIVE_SMS, Manifest.permission.READ_CONTACTS)),
    Feature("calls", Icons.Outlined.Call, R.string.f_calls, R.string.f_calls_sub,
        listOf(Manifest.permission.READ_PHONE_STATE, Manifest.permission.READ_CALL_LOG, Manifest.permission.CALL_PHONE,
            Manifest.permission.ANSWER_PHONE_CALLS, Manifest.permission.READ_CONTACTS)),
    Feature("photos", Icons.Outlined.Photo, R.string.f_photos, R.string.f_photos_sub,
        listOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)),
    Feature("files", Icons.Outlined.Folder, R.string.f_files, R.string.f_files_sub, emptyList()),
    Feature("background", Icons.Outlined.BatteryChargingFull, R.string.f_background, R.string.f_background_sub,
        listOf(Manifest.permission.POST_NOTIFICATIONS)),
    Feature("autoclip", Icons.Outlined.ContentPaste, R.string.f_autoclip, R.string.f_autoclip_sub, emptyList()),
)

private fun granted(ctx: Context, f: Feature): Boolean {
    val runtime = f.perms.all { ContextCompat.checkSelfPermission(ctx, it) == PackageManager.PERMISSION_GRANTED }
    return when (f.key) {
        "notifications" -> NotificationManagerCompat.getEnabledListenerPackages(ctx).contains(ctx.packageName)
        "files" -> Environment.isExternalStorageManager()
        "autoclip" -> io.tandem.android.feature.ClipWatcher.ready(ctx)
        "background" -> runtime && ctx.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(ctx.packageName)
        else -> runtime
    }
}

@SuppressLint("BatteryLife")
@Composable
private fun HomeScreen(status: LinkStatus, onUnpaired: () -> Unit) {
    val ctx = LocalContext.current
    var tick by remember { mutableIntStateOf(0) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { tick++ }
    var pendingSpecial by remember { mutableStateOf<String?>(null) }
    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        tick++
        pendingSpecial?.let { openSpecial(ctx, it) }
        pendingSpecial = null
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        uris.forEach { Files.sendUri(ctx, it) }
    }
    val activity by Hub.activity.collectAsState()
    var confirmUnpair by remember { mutableStateOf(false) }

    fun allow(f: Feature) {
        val missing = f.perms.filter { ContextCompat.checkSelfPermission(ctx, it) != PackageManager.PERMISSION_GRANTED }
        val special = f.key.takeIf { it in setOf("notifications", "files", "background", "autoclip") }
        if (missing.isNotEmpty()) {
            pendingSpecial = special
            permLauncher.launch(missing.toTypedArray())
        } else if (special != null) openSpecial(ctx, special)
    }

    BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
        val short = maxHeight < 560.dp
        val wide = maxWidth > 640.dp && !short
        val features: @Composable () -> Unit = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                SectionLabel(ctx.getString(R.string.features))
                key(tick) { FEATURES.forEach { f -> FeatureRow(f, granted(ctx, f)) { allow(f) } } }
            }
        }
        val left: @Composable () -> Unit = {
            Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Hero(status, compact = short)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ActionButton(Icons.Outlined.ContentPaste, ctx.getString(R.string.send_clipboard), Modifier.weight(1f)) {
                        ctx.startActivity(Intent(ctx, ClipboardActivity::class.java))
                    }
                    ActionButton(Icons.Outlined.UploadFile, ctx.getString(R.string.send_files), Modifier.weight(1f)) { picker.launch(arrayOf("*/*")) }
                }
                if (activity.isNotEmpty()) {
                    SectionLabel(ctx.getString(R.string.recent))
                    Surface(shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainerLowest) {
                        Column(Modifier.padding(vertical = 6.dp)) {
                            activity.take(8).forEach { a ->
                                Row(Modifier.padding(horizontal = 16.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Text(a.text, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(a.time)), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                        }
                    }
                }
                OutlinedButton(onClick = { confirmUnpair = true }, shape = RoundedCornerShape(14.dp)) {
                    Icon(Icons.Outlined.LinkOff, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(ctx.getString(R.string.unpair))
                }
            }
        }
        if (wide) {
            Row(Modifier.fillMaxSize().padding(horizontal = 28.dp, vertical = 20.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) { TopBar(); left() }
                Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) { Spacer(Modifier.height(52.dp)); features() }
            }
        } else {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                TopBar()
                left()
                features()
                Spacer(Modifier.height(24.dp))
            }
        }
    }
    if (confirmUnpair) {
        AlertDialog(
            onDismissRequest = { confirmUnpair = false },
            title = { Text(ctx.getString(R.string.unpair_q)) },
            text = { Text(ctx.getString(R.string.unpair_body)) },
            confirmButton = { TextButton(onClick = { Hub.unpair(); confirmUnpair = false; onUnpaired() }) { Text(ctx.getString(R.string.unpair)) } },
            dismissButton = { TextButton(onClick = { confirmUnpair = false }) { Text(ctx.getString(android.R.string.cancel)) } },
        )
    }
}

@Composable
private fun key(k: Any, content: @Composable () -> Unit) = androidx.compose.runtime.key(k) { content() }

/** First run after pairing: one focused checklist that walks through every permission, then the dashboard. */
@Composable
private fun SetupScreen(tick: Int, onDone: () -> Unit) {
    val ctx = LocalContext.current
    val states = remember(tick) { FEATURES.map { it to granted(ctx, it) } }
    val doneCount = states.count { it.second }
    var pendingSpecial by remember { mutableStateOf<String?>(null) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        pendingSpecial?.let { openSpecial(ctx, it) }
        pendingSpecial = null
    }
    fun allow(f: Feature) {
        val missing = f.perms.filter { ContextCompat.checkSelfPermission(ctx, it) != PackageManager.PERMISSION_GRANTED }
        val special = f.key.takeIf { it in setOf("notifications", "files", "background", "autoclip") }
        if (missing.isNotEmpty()) { pendingSpecial = special; launcher.launch(missing.toTypedArray()) } else if (special != null) openSpecial(ctx, special)
    }
    val next = states.firstOrNull { !it.second }?.first
    Column(
        Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(horizontal = 22.dp, vertical = 18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(ctx.getString(R.string.setup_title), style = MaterialTheme.typography.displaySmall)
        Text(ctx.getString(R.string.setup_sub), style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
        androidx.compose.material3.LinearProgressIndicator(
            progress = { doneCount / FEATURES.size.toFloat() }, modifier = Modifier.fillMaxWidth().height(6.dp).clip(CircleShape),
            color = MaterialTheme.colorScheme.secondary, trackColor = MaterialTheme.colorScheme.surfaceContainerHigh,
        )
        Text(ctx.getString(R.string.setup_progress, doneCount, FEATURES.size), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
        states.forEach { (f, ok) -> FeatureRow(f, ok) { allow(f) } }
        Spacer(Modifier.height(4.dp))
        Button(
            onClick = { if (next != null) allow(next) else onDone() },
            modifier = Modifier.fillMaxWidth().height(54.dp), shape = RoundedCornerShape(16.dp),
        ) { Text(if (next != null) "${ctx.getString(R.string.setup_next)}: ${ctx.getString(next.title)}" else ctx.getString(R.string.setup_done)) }
        TextButton(onClick = onDone, modifier = Modifier.fillMaxWidth()) { Text(ctx.getString(R.string.setup_skip)) }
    }
}

@Composable
private fun TopBar() {
    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(30.dp).clip(RoundedCornerShape(9.dp)).background(MaterialTheme.colorScheme.primary), contentAlignment = Alignment.Center) {
            Icon(androidx.compose.ui.res.painterResource(R.drawable.ic_stat_tandem), null, tint = MaterialTheme.colorScheme.onPrimary, modifier = Modifier.size(18.dp))
        }
        Spacer(Modifier.width(10.dp))
        Text("Tandem", style = MaterialTheme.typography.titleLarge)
    }
}

@Composable
private fun SectionLabel(s: String) {
    Text(s.uppercase(), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 4.dp, top = 6.dp))
}

@Composable
private fun Hero(status: LinkStatus, compact: Boolean = false) {
    val ctx = LocalContext.current
    val haptic = androidx.compose.ui.platform.LocalHapticFeedback.current
    var lastState by remember { mutableStateOf(status.state) }
    LaunchedEffect(status.state) {
        if (status.state == LinkState.CONNECTED && lastState != LinkState.CONNECTED) {
            haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.Confirm)
        }
        lastState = status.state
    }
    val (title, chip, chipColor) = when (status.state) {
        LinkState.CONNECTED -> Triple(
            ctx.getString(R.string.hero_connected, status.mac ?: "Mac"),
            ctx.getString(if (status.kind == "lan") R.string.chip_wifi else R.string.chip_relay),
            MaterialTheme.colorScheme.secondary,
        )
        LinkState.SEARCHING -> Triple(ctx.getString(R.string.hero_looking, status.mac ?: "your Mac"), ctx.getString(R.string.chip_searching), MaterialTheme.colorScheme.primary)
        LinkState.UNPAIRED -> Triple(ctx.getString(R.string.status_unpaired), "", MaterialTheme.colorScheme.outline)
    }
    Surface(shape = RoundedCornerShape(28.dp), color = MaterialTheme.colorScheme.surfaceContainerLowest, modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(22.dp)) {
            if (!compact) {
                LinkArt(status.state, Modifier.fillMaxWidth().height(160.dp))
                Spacer(Modifier.height(20.dp))
            }
            if (chip.isNotEmpty()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(8.dp).clip(CircleShape).background(chipColor))
                    Spacer(Modifier.width(8.dp))
                    Text(chip, style = MaterialTheme.typography.labelLarge, color = chipColor)
                }
                Spacer(Modifier.height(6.dp))
            }
            Text(title, style = MaterialTheme.typography.headlineSmall)
            if (status.state == LinkState.SEARCHING) {
                Spacer(Modifier.height(4.dp))
                Text(ctx.getString(R.string.hero_looking_sub), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun ActionButton(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
    FilledTonalButton(onClick = onClick, modifier = modifier.height(52.dp), shape = RoundedCornerShape(16.dp), contentPadding = PaddingValues(horizontal = 12.dp)) {
        Icon(icon, null, Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun FeatureRow(f: Feature, ok: Boolean, onAllow: () -> Unit) {
    val ctx = LocalContext.current
    Surface(shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainerLowest, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(horizontal = 16.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(40.dp).clip(RoundedCornerShape(12.dp))
                    .background(if (ok) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surfaceContainer),
                contentAlignment = Alignment.Center,
            ) {
                Icon(f.icon, null, tint = if (ok) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Text(ctx.getString(f.title), style = MaterialTheme.typography.titleMedium)
                Text(ctx.getString(f.sub), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Spacer(Modifier.width(10.dp))
            if (ok) {
                Text(ctx.getString(R.string.on), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.secondary, fontWeight = FontWeight.SemiBold)
            } else {
                Button(onClick = onAllow, shape = RoundedCornerShape(12.dp), contentPadding = PaddingValues(horizontal = 14.dp),
                    colors = ButtonDefaults.buttonColors()) { Text(ctx.getString(R.string.allow)) }
            }
        }
    }
}

@SuppressLint("BatteryLife")
private fun openSpecial(ctx: Context, key: String) {
    val i = when (key) {
        "notifications" -> Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
        "files" -> Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:${ctx.packageName}"))
        "autoclip" -> {
            if (!Settings.canDrawOverlays(ctx)) Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${ctx.packageName}"))
            else { Toast.makeText(ctx, R.string.autoclip_adb, Toast.LENGTH_LONG).show(); return }
        }
        "background" -> {
            if (ctx.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(ctx.packageName)) return
            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${ctx.packageName}"))
        }
        else -> return
    }
    runCatching { ctx.startActivity(i) }.onFailure {
        ctx.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${ctx.packageName}")))
    }
}

@Suppress("unused")
private val previewColor = Color.Unspecified
