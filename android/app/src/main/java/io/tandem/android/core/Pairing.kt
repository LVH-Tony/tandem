package io.tandem.android.core

import android.content.Context
import android.net.Uri
import android.util.Base64

data class Pairing(
    val secret: ByteArray,
    val macName: String,
    val hosts: List<String>,
    val port: Int,
    val relay: String,
) {
    val roomId: String get() = TandemCrypto.roomId(secret)
    val authKey: ByteArray get() = TandemCrypto.authKey(secret)

    fun save(ctx: Context) {
        prefs(ctx).edit()
            .putString("secret", Base64.encodeToString(secret, Base64.NO_WRAP))
            .putString("mac", macName)
            .putString("hosts", hosts.joinToString(","))
            .putInt("port", port)
            .putString("relay", relay)
            .apply()
    }

    override fun equals(other: Any?) = other is Pairing && other.secret.contentEquals(secret) && other.hosts == hosts && other.relay == relay
    override fun hashCode() = secret.contentHashCode()

    companion object {
        private fun prefs(ctx: Context) = ctx.getSharedPreferences("pairing", Context.MODE_PRIVATE)

        fun load(ctx: Context): Pairing? {
            val p = prefs(ctx)
            val s = p.getString("secret", null) ?: return null
            return Pairing(
                Base64.decode(s, Base64.NO_WRAP),
                p.getString("mac", "Mac") ?: "Mac",
                (p.getString("hosts", "") ?: "").split(",").filter { it.isNotBlank() },
                p.getInt("port", 47390),
                p.getString("relay", "") ?: "",
            )
        }

        fun clear(ctx: Context) = prefs(ctx).edit().clear().apply()

        /** Parses tandem://pair?v=1&s=..&n=..&h=..&p=..&r=.. */
        fun parse(link: String): Pairing? {
            val uri = Uri.parse(link.trim())
            if (uri.scheme != "tandem" || uri.host != "pair") return null
            val s = uri.getQueryParameter("s") ?: return null
            val secret = try {
                Base64.decode(s, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
            } catch (e: IllegalArgumentException) {
                return null
            }
            if (secret.size != 32) return null
            return Pairing(
                secret,
                uri.getQueryParameter("n") ?: "Mac",
                (uri.getQueryParameter("h") ?: "").split(",").map { it.trim() }.filter { it.isNotEmpty() },
                uri.getQueryParameter("p")?.toIntOrNull() ?: 47390,
                uri.getQueryParameter("r") ?: "",
            )
        }
    }
}
