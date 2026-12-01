package io.tandem.android.core

import java.nio.ByteBuffer
import java.security.SecureRandom
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

object TandemCrypto {
    val SALT = "tandem-v1".toByteArray()
    private val rng = SecureRandom()

    fun hmac(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(if (key.isEmpty()) ByteArray(32) else key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    /** RFC 5869 HKDF-SHA256. */
    fun hkdf(ikm: ByteArray, salt: ByteArray, info: String, length: Int): ByteArray {
        val prk = hmac(salt, ikm)
        val out = ByteArray(length)
        var t = ByteArray(0)
        var pos = 0
        var i = 1
        while (pos < length) {
            t = hmac(prk, t + info.toByteArray() + byteArrayOf(i.toByte()))
            val n = minOf(t.size, length - pos)
            System.arraycopy(t, 0, out, pos, n)
            pos += n
            i++
        }
        return out
    }

    fun roomId(secret: ByteArray): String = hkdf(secret, SALT, "room", 16).joinToString("") { "%02x".format(it) }
    fun authKey(secret: ByteArray): ByteArray = hkdf(secret, SALT, "auth", 32)
    fun proof(authKey: ByteArray, role: String, nonce: ByteArray): ByteArray = hmac(authKey, "hello|$role|".toByteArray() + nonce)

    fun sessionKeys(secret: ByteArray, phoneNonce: ByteArray, macNonce: ByteArray): Pair<ByteArray, ByteArray> {
        val salt = phoneNonce + macNonce
        return hkdf(secret, salt, "p2m", 32) to hkdf(secret, salt, "m2p", 32)
    }

    fun random(n: Int): ByteArray = ByteArray(n).also { rng.nextBytes(it) }

    fun nonce(counter: Long): ByteArray = ByteBuffer.allocate(12).putInt(0).putLong(counter).array()

    internal fun cipher(): Cipher = try {
        Cipher.getInstance("ChaCha20/Poly1305/NoPadding")
    } catch (e: Exception) {
        Cipher.getInstance("ChaCha20-Poly1305")
    }
}

class TamperException(msg: String) : Exception(msg)

/** Per-session AEAD state: one key and one counter per direction. */
class SessionCrypto(sendKey: ByteArray, recvKey: ByteArray) {
    private val sendKey = SecretKeySpec(sendKey, "ChaCha20")
    private val recvKey = SecretKeySpec(recvKey, "ChaCha20")
    var sendCounter = 0L
        private set
    var recvCounter = 0L
        private set

    @Synchronized
    fun seal(plaintext: ByteArray): ByteArray {
        val c = TandemCrypto.cipher()
        c.init(Cipher.ENCRYPT_MODE, sendKey, IvParameterSpec(TandemCrypto.nonce(sendCounter)))
        val out = c.doFinal(plaintext)
        sendCounter++
        return out
    }

    @Synchronized
    fun open(wire: ByteArray): ByteArray {
        if (wire.size < 16) throw TamperException("short frame")
        val c = TandemCrypto.cipher()
        c.init(Cipher.DECRYPT_MODE, recvKey, IvParameterSpec(TandemCrypto.nonce(recvCounter)))
        val pt = try {
            c.doFinal(wire)
        } catch (e: AEADBadTagException) {
            throw TamperException("bad tag")
        } catch (e: Exception) {
            throw TamperException("decrypt failed: ${e.message}")
        }
        recvCounter++
        return pt
    }
}
