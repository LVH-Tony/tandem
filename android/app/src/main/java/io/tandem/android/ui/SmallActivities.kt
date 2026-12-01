package io.tandem.android.ui

import android.app.Activity
import android.content.Intent
import android.content.IntentSender
import android.net.Uri
import android.os.Bundle
import android.service.quicksettings.TileService
import android.widget.Toast
import io.tandem.android.Hub
import io.tandem.android.R
import io.tandem.android.core.msg
import io.tandem.android.feature.Clipboard
import io.tandem.android.feature.Files
import io.tandem.android.feature.FindPhone
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.ui.unit.dp

/** Invisible activity: clipboard reads are only allowed while an activity has focus. */
class ClipboardActivity : Activity() {
    private var done = false
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || done) return
        done = true
        Hub.init(this)
        val auto = intent?.getBooleanExtra("auto", false) == true
        val ok = Clipboard.sendCurrent(this, auto)
        if (!auto) Toast.makeText(this, if (ok) R.string.clip_sent else R.string.clip_failed, Toast.LENGTH_SHORT).show()
        finish()
        overridePendingTransition(0, 0)
    }
}

/** Share sheet target: links open on the Mac, text lands on its clipboard, files go to its Downloads. */
class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Hub.init(this)
        val i = intent
        var sent = false
        when (i?.action) {
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                val stream = i.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                val text = i.getStringExtra(Intent.EXTRA_TEXT)
                if (stream != null) {
                    Files.sendUri(this, stream)
                    sent = Hub.link?.session != null
                } else if (!text.isNullOrBlank()) {
                    val url = Regex("https?://\\S+").find(text)?.value
                    sent = if (url != null && url.length >= text.trim().length - 2) Hub.send(msg("share.url", "url" to url))
                    else Hub.send(msg("share.text", "text" to text))
                    if (sent) Hub.log("share", if (url != null) "Opened a link on the Mac" else "Sent text to the Mac")
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                val uris = i.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) ?: arrayListOf()
                uris.forEach { Files.sendUri(this, it) }
                sent = Hub.link?.session != null && uris.isNotEmpty()
            }
        }
        Toast.makeText(this, if (sent) R.string.share_sent else R.string.share_offline, Toast.LENGTH_SHORT).show()
        finish()
    }
}

/** Confirms a photo delete requested from the Mac (Android requires the user to approve it). */
class DeleteActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION")
        val sender = intent.getParcelableExtra<IntentSender>("sender")
        if (sender == null) { finish(); return }
        startIntentSenderForResult(sender, 1, null, 0, 0, 0)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (resultCode == RESULT_OK) Hub.send(msg("photos.changed"))
        finish()
    }
}

/** Full-screen "your Mac is ringing this phone" page, shown over the lock screen, with a big Stop. */
class RingActivity : androidx.activity.ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        if (!FindPhone.ringing) { finish(); return }
        setContent {
            TandemTheme {
                androidx.compose.material3.Surface(color = androidx.compose.material3.MaterialTheme.colorScheme.background) {
                    androidx.compose.foundation.layout.Column(
                        androidx.compose.ui.Modifier.fillMaxSize().padding(32.dp),
                        verticalArrangement = androidx.compose.foundation.layout.Arrangement.Center,
                        horizontalAlignment = androidx.compose.ui.Alignment.CenterHorizontally,
                    ) {
                        androidx.compose.material3.Text(getString(R.string.ring_title), style = androidx.compose.material3.MaterialTheme.typography.displaySmall)
                        androidx.compose.foundation.layout.Spacer(androidx.compose.ui.Modifier.height(12.dp))
                        androidx.compose.material3.Text(getString(R.string.ring_screen_text), style = androidx.compose.material3.MaterialTheme.typography.bodyLarge)
                        androidx.compose.foundation.layout.Spacer(androidx.compose.ui.Modifier.height(40.dp))
                        androidx.compose.material3.Button(
                            onClick = { FindPhone.stop(this@RingActivity); finish() },
                            modifier = androidx.compose.ui.Modifier.size(180.dp),
                            shape = androidx.compose.foundation.shape.CircleShape,
                        ) { androidx.compose.material3.Text(getString(R.string.ring_stop), style = androidx.compose.material3.MaterialTheme.typography.headlineSmall) }
                    }
                }
            }
        }
    }
}


class ClipTileService : TileService() {
    override fun onClick() {
        super.onClick()
        val i = Intent(this, ClipboardActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val pi = android.app.PendingIntent.getActivity(this, 3, i, android.app.PendingIntent.FLAG_IMMUTABLE)
        startActivityAndCollapse(pi)
    }
}
