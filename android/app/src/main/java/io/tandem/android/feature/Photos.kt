package io.tandem.android.feature

import android.app.PendingIntent
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.database.ContentObserver
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.provider.MediaStore
import android.util.Size
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.tandem.android.Hub
import io.tandem.android.R
import io.tandem.android.core.Frame
import io.tandem.android.core.msg
import io.tandem.android.ui.DeleteActivity
import kotlinx.coroutines.launch
import java.io.ByteArrayOutputStream

/** Recent photos and videos from MediaStore, thumbnails, originals, and live change pushes. */
object Photos {
    private val FILES: Uri = MediaStore.Files.getContentUri(MediaStore.VOLUME_EXTERNAL)
    private var observer: ContentObserver? = null
    private var thread: HandlerThread? = null

    fun start(ctx: Context) {
        if (observer != null) return
        val t = HandlerThread("photo-observer").also { it.start() }
        thread = t
        val h = Handler(t.looper)
        val ping = Runnable { Hub.send(msg("photos.changed")) }
        val o = object : ContentObserver(h) {
            override fun onChange(selfChange: Boolean) {
                h.removeCallbacks(ping)
                h.postDelayed(ping, 1200)
            }
        }
        runCatching {
            ctx.contentResolver.registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, o)
            ctx.contentResolver.registerContentObserver(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true, o)
        }
        observer = o
    }

    fun stop(ctx: Context) {
        observer?.let { ctx.contentResolver.unregisterContentObserver(it) }
        observer = null
        thread?.quitSafely()
    }

    private fun itemUri(id: Long, video: Boolean): Uri =
        ContentUris.withAppendedId(if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)

    private fun kindOf(ctx: Context, id: Long): Pair<Boolean, Map<String, Any?>>? {
        val sel = "${MediaStore.Files.FileColumns._ID}=?"
        ctx.contentResolver.query(FILES, COLS, sel, arrayOf(id.toString()), null)?.use { c ->
            if (c.moveToFirst()) {
                val row = row(c)
                return (row["kind"] == "video") to row
            }
        }
        return null
    }

    private val COLS = arrayOf(
        MediaStore.Files.FileColumns._ID, MediaStore.Files.FileColumns.MEDIA_TYPE, MediaStore.Files.FileColumns.DISPLAY_NAME,
        MediaStore.Files.FileColumns.DATE_TAKEN, MediaStore.Files.FileColumns.DATE_ADDED, MediaStore.Files.FileColumns.WIDTH,
        MediaStore.Files.FileColumns.HEIGHT, MediaStore.Files.FileColumns.SIZE, MediaStore.Files.FileColumns.MIME_TYPE,
        MediaStore.Files.FileColumns.DURATION, MediaStore.Files.FileColumns.ORIENTATION,
    )

    private fun row(c: android.database.Cursor): Map<String, Any?> {
        val taken = c.getLong(3)
        val added = c.getLong(4) * 1000
        val video = c.getInt(1) == MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO
        var w = c.getInt(5)
        var h = c.getInt(6)
        if (c.getInt(10) % 180 == 90) { val t = w; w = h; h = t }
        return mapOf(
            "id" to c.getLong(0).toString(), "kind" to if (video) "video" else "image", "name" to c.getString(2),
            "date" to if (taken > 0) taken else added, "w" to w, "h" to h, "size" to c.getLong(7),
            "mime" to c.getString(8), "duration" to c.getLong(9),
        )
    }

    fun list(ctx: Context, offset: Int, limit: Int): Pair<List<Map<String, Any?>>, Int> {
        val sel = "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (${MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE},${MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO})"
        val total = ctx.contentResolver.query(FILES, arrayOf(MediaStore.Files.FileColumns._ID), Bundle().apply {
            putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION, sel)
        }, null)?.use { it.count } ?: 0
        val args = Bundle().apply {
            putString(android.content.ContentResolver.QUERY_ARG_SQL_SELECTION, sel)
            putStringArray(android.content.ContentResolver.QUERY_ARG_SORT_COLUMNS, arrayOf(MediaStore.Files.FileColumns.DATE_ADDED))
            putInt(android.content.ContentResolver.QUERY_ARG_SORT_DIRECTION, android.content.ContentResolver.QUERY_SORT_DIRECTION_DESCENDING)
            putInt(android.content.ContentResolver.QUERY_ARG_LIMIT, limit)
            putInt(android.content.ContentResolver.QUERY_ARG_OFFSET, offset)
        }
        val items = mutableListOf<Map<String, Any?>>()
        ctx.contentResolver.query(FILES, COLS, args, null)?.use { c -> while (c.moveToNext()) items += row(c) }
        return items to total
    }

    fun handle(ctx: Context, f: Frame) {
        when (f.type) {
            "photos.req" -> {
                val (items, total) = list(ctx, f.int("offset", 0), f.int("limit", 120).coerceIn(1, 500))
                Hub.reply(f, msg("photos", "items" to items, "total" to total, "offset" to f.int("offset", 0)))
            }
            "photo.thumb.req" -> {
                val id = f.str("pid")?.toLongOrNull() ?: return Hub.fail(f, "no photo id")
                val (video, _) = kindOf(ctx, id) ?: return Hub.fail(f, "gone")
                val px = f.int("size", 320).coerceIn(64, 1024)
                val bmp = ctx.contentResolver.loadThumbnail(itemUri(id, video), Size(px, px), null)
                val out = ByteArrayOutputStream()
                bmp.compress(Bitmap.CompressFormat.JPEG, 82, out)
                Hub.reply(f, msg("photo.thumb", "pid" to id.toString()), out.toByteArray())
            }
            "photo.full.req" -> {
                val id = f.str("pid")?.toLongOrNull() ?: return Hub.fail(f, "no photo id")
                val (video, row) = kindOf(ctx, id) ?: return Hub.fail(f, "gone")
                val uri = itemUri(id, video)
                val input = ctx.contentResolver.openInputStream(uri) ?: return Hub.fail(f, "cannot open")
                Hub.scope.launch {
                    Hub.transfers.send(row["name"] as? String ?: "photo", row["size"] as? Long ?: 0, row["mime"] as? String ?: "image/jpeg", "photo", f.id, input)
                }
            }
            "photo.delete" -> {
                val id = f.str("pid")?.toLongOrNull() ?: return Hub.fail(f, "no photo id")
                val (video, _) = kindOf(ctx, id) ?: return Hub.fail(f, "gone")
                val req = MediaStore.createDeleteRequest(ctx.contentResolver, listOf(itemUri(id, video)))
                val i = Intent(ctx, DeleteActivity::class.java).putExtra("sender", req.intentSender).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                val pi = PendingIntent.getActivity(ctx, id.toInt(), i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
                val n = NotificationCompat.Builder(ctx, Hub.CH_EVENTS)
                    .setSmallIcon(R.drawable.ic_stat_tandem)
                    .setContentTitle(ctx.getString(R.string.delete_confirm_title))
                    .setContentText(ctx.getString(R.string.delete_confirm_text))
                    .setContentIntent(pi).setAutoCancel(true).build()
                runCatching { NotificationManagerCompat.from(ctx).notify(5000 + (id % 1000).toInt(), n) }
                if (f.id != null) Hub.reply(f, msg("photo.delete.pending"))
            }
        }
    }
}
