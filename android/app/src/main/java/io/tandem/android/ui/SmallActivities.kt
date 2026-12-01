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

/** Invisible activity: clipboard reads are only allowed while an activity has focus. */
class ClipboardActivity : Activity() {
    private var done = false
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || done) return
        done = true
        Hub.init(this)
        val ok = Clipboard.sendCurrent(this)
        Toast.makeText(this, if (ok) R.string.clip_sent else R.string.clip_failed, Toast.LENGTH_SHORT).show()
        finish()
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

/** Stops find-my-phone. */
class RingActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        FindPhone.stop(this)
        finish()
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
