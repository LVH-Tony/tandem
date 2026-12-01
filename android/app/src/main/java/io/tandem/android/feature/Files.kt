package io.tandem.android.feature

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Environment
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.tandem.android.Hub
import io.tandem.android.R
import io.tandem.android.core.Frame
import io.tandem.android.core.msg
import kotlinx.coroutines.launch
import java.io.File

/** Phone storage browsing (needs All files access) and file send/receive. */
object Files {
    val root: File get() = Environment.getExternalStorageDirectory()

    private fun safe(path: String?): File? {
        val f = File(root, (path ?: "").trimStart('/')).canonicalFile
        return if (f.path.startsWith(root.canonicalPath)) f else null
    }

    fun handle(ctx: Context, f: Frame) {
        when (f.type) {
            "fs.list" -> {
                if (!Environment.isExternalStorageManager()) return Hub.fail(f, "permission:files")
                val dir = safe(f.str("path")) ?: return Hub.fail(f, "outside storage")
                val entries = (dir.listFiles() ?: emptyArray())
                    .filter { !it.name.startsWith(".") }
                    .sortedWith(compareBy({ !it.isDirectory }, { it.name.lowercase() }))
                    .map { mapOf("name" to it.name, "dir" to it.isDirectory, "size" to if (it.isDirectory) (it.list()?.size ?: 0).toLong() else it.length(), "mtime" to it.lastModified()) }
                val rel = dir.path.removePrefix(root.canonicalPath).ifEmpty { "/" }
                Hub.reply(f, msg("fs.entries", "path" to rel, "entries" to entries))
            }
            "fs.get" -> {
                if (!Environment.isExternalStorageManager()) return Hub.fail(f, "permission:files")
                val file = safe(f.str("path")) ?: return Hub.fail(f, "outside storage")
                if (!file.isFile) return Hub.fail(f, "not a file")
                val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
                Hub.scope.launch { Hub.transfers.send(file.name, file.length(), mime, "fs", f.id, file.inputStream()) }
            }
        }
    }

    /** Sends a content Uri (from the share sheet or picker) to the Mac's Downloads. */
    fun sendUri(ctx: Context, uri: Uri) {
        var name = "file"
        var size = -1L
        ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst()) {
                name = it.getString(0) ?: name
                if (!it.isNull(1)) size = it.getLong(1)
            }
        }
        val mime = ctx.contentResolver.getType(uri) ?: "application/octet-stream"
        var spool: java.io.File? = null
        val input = if (size > 0) {
            ctx.contentResolver.openInputStream(uri) ?: return
        } else {
            // Providers may omit the size: copy it out first so the Mac gets the true length.
            val f = java.io.File.createTempFile("share", ".bin", ctx.cacheDir)
            ctx.contentResolver.openInputStream(uri)?.use { i -> f.outputStream().use { o -> i.copyTo(o) } } ?: return
            spool = f
            size = f.length()
            f.inputStream()
        }
        val id = ("send" + name).hashCode()
        val nm = NotificationManagerCompat.from(ctx)
        fun post(title: String, text: String, ongoing: Boolean) = runCatching {
            nm.notify(id, NotificationCompat.Builder(ctx, Hub.CH_EVENTS).setSmallIcon(R.drawable.ic_stat_tandem)
                .setContentTitle(title).setContentText(text).setOngoing(ongoing).setOnlyAlertOnce(true)
                .apply { if (ongoing) setProgress(0, 0, true) }.build())
        }
        post(name, ctx.getString(R.string.sending_to_mac), true)
        Hub.scope.launch {
            val ok = try { Hub.transfers.send(name, size, mime, "file", null, input) } finally { spool?.delete() }
            val why = Hub.transfers.lastError ?: "not connected"
            Hub.log("file", if (ok) "Sent $name to the Mac" else "Could not send $name: $why")
            // Only now, after the Mac verified and stored it, say it was sent.
            if (ok) post(name, ctx.getString(R.string.sent_to_mac), false) else post(ctx.getString(R.string.send_failed, name), why, false)
        }
    }

    fun onReceived(name: String, uri: Uri, size: Long) {
        val ctx = Hub.app
        Hub.log("file", "Received $name from the Mac")
        val open = Intent(Intent.ACTION_VIEW).setDataAndType(uri, ctx.contentResolver.getType(uri)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        val pi = android.app.PendingIntent.getActivity(ctx, name.hashCode(), open, android.app.PendingIntent.FLAG_IMMUTABLE)
        val n = NotificationCompat.Builder(ctx, Hub.CH_EVENTS)
            .setSmallIcon(R.drawable.ic_stat_tandem)
            .setContentTitle(name)
            .setContentText(ctx.getString(R.string.received_from_mac))
            .setContentIntent(pi).setAutoCancel(true).build()
        runCatching { NotificationManagerCompat.from(ctx).notify(name.hashCode(), n) }
    }
}
