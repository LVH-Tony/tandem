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
            .remove("secret")
            .putString("secretEnc", Vault.seal(secret))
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
            val secret = p.getString("secretEnc", null)?.let { runCatching { Vault.open(it) }.getOrNull() }
                ?: p.getString("secret", null)?.let { Base64.decode(it, Base64.NO_WRAP) }  // migrate pre-Keystore installs
                ?: return null
            val pairing = Pairing(
                secret,
                p.getString("mac", "Mac") ?: "Mac",
                (p.getString("hosts", "") ?: "").split(",").filter { it.isNotBlank() },
                p.getInt("port", 47390),
                p.getString("relay", "") ?: "",
            )
            if (p.contains("secret")) pairing.save(ctx)
            return pairing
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

/** Wraps the pairing secret with a non-exportable AES-GCM key in the Android Keystore. */
object Vault {
    private const val ALIAS = "tandem-pairing"

    private fun key(): javax.crypto.SecretKey {
        val ks = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? javax.crypto.SecretKey)?.let { return it }
        val gen = javax.crypto.KeyGenerator.getInstance(android.security.keystore.KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            android.security.keystore.KeyGenParameterSpec.Builder(
                ALIAS, android.security.keystore.KeyProperties.PURPOSE_ENCRYPT or android.security.keystore.KeyProperties.PURPOSE_DECRYPT,
            ).setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build(),
        )
        return gen.generateKey()
    }

    fun seal(plain: ByteArray): String {
        val c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        c.init(javax.crypto.Cipher.ENCRYPT_MODE, key())
        return Base64.encodeToString(c.iv + c.doFinal(plain), Base64.NO_WRAP)
    }

    fun open(sealed: String): ByteArray {
        val all = Base64.decode(sealed, Base64.NO_WRAP)
        val c = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")
        c.init(javax.crypto.Cipher.DECRYPT_MODE, key(), javax.crypto.spec.GCMParameterSpec(128, all, 0, 12))
        return c.doFinal(all, 12, all.size - 12)
    }
}
