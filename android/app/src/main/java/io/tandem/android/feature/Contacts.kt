package io.tandem.android.feature

import android.content.Context
import android.net.Uri
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Phone
import io.tandem.android.Hub
import io.tandem.android.core.Frame
import io.tandem.android.core.msg

object Contacts {
    fun handle(ctx: Context, f: Frame) {
        when (f.type) {
            "contacts.req" -> Hub.reply(f, msg("contacts", "contacts" to all(ctx)))
            "contact.photo.req" -> {
                val id = f.str("cid")?.toLongOrNull() ?: return Hub.fail(f, "no contact id")
                val uri = Uri.withAppendedPath(
                    android.content.ContentUris.withAppendedId(ContactsContract.Contacts.CONTENT_URI, id),
                    ContactsContract.Contacts.Photo.CONTENT_DIRECTORY,
                )
                val bytes = ctx.contentResolver.query(uri, arrayOf(ContactsContract.Contacts.Photo.PHOTO), null, null, null)?.use {
                    if (it.moveToFirst()) it.getBlob(0) else null
                } ?: return Hub.fail(f, "no photo")
                Hub.reply(f, msg("contact.photo", "cid" to id.toString()), bytes)
            }
        }
    }

    fun all(ctx: Context): List<Map<String, Any?>> {
        data class C(val id: Long, val name: String, val photo: Boolean, val numbers: MutableList<Map<String, Any?>> = mutableListOf())
        val byId = LinkedHashMap<Long, C>()
        ctx.contentResolver.query(
            Phone.CONTENT_URI,
            arrayOf(Phone.CONTACT_ID, Phone.DISPLAY_NAME_PRIMARY, Phone.NUMBER, Phone.TYPE, Phone.LABEL, Phone.PHOTO_THUMBNAIL_URI),
            null, null, "${Phone.DISPLAY_NAME_PRIMARY} COLLATE NOCASE ASC",
        )?.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                val contact = byId.getOrPut(id) { C(id, c.getString(1) ?: "", c.getString(5) != null) }
                val number = c.getString(2) ?: continue
                if (contact.numbers.none { digits(it["n"] as String) == digits(number) }) {
                    val label = Phone.getTypeLabel(ctx.resources, c.getInt(3), c.getString(4)).toString()
                    contact.numbers += mapOf("n" to number, "label" to label)
                }
            }
        }
        return byId.values.filter { it.numbers.isNotEmpty() }.map {
            mapOf("id" to it.id.toString(), "name" to it.name, "numbers" to it.numbers, "photo" to it.photo)
        }
    }

    fun nameFor(ctx: Context, number: String?): String? {
        if (number.isNullOrBlank()) return null
        val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(number))
        return runCatching {
            ctx.contentResolver.query(uri, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        }.getOrNull()
    }

    private fun digits(s: String) = s.filter { it.isDigit() }.takeLast(9)
}
