package io.tandem.android

import io.tandem.android.core.Frame
import io.tandem.android.core.SessionCrypto
import io.tandem.android.core.TamperException
import io.tandem.android.core.TandemCrypto
import io.tandem.android.core.msg
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.util.Base64

class CryptoTest {
    private val v = JSONObject(javaClass.classLoader!!.getResource("vectors.json")!!.readText())
    private fun b(k: String): ByteArray = Base64.getDecoder().decode(v.getString(k))

    @Test fun derivedValuesMatchVectors() {
        val secret = b("secret")
        assertEquals(v.getString("roomId"), TandemCrypto.roomId(secret))
        assertArrayEquals(b("authKey"), TandemCrypto.authKey(secret))
        val (p2m, m2p) = TandemCrypto.sessionKeys(secret, b("phoneNonce"), b("macNonce"))
        assertArrayEquals(b("p2m"), p2m)
        assertArrayEquals(b("m2p"), m2p)
        assertArrayEquals(b("proofPhone"), TandemCrypto.proof(b("authKey"), "phone", b("phoneNonce")))
        assertArrayEquals(b("proofMac"), TandemCrypto.proof(b("authKey"), "mac", b("macNonce")))
    }

    @Test fun framesMatchVectorsByteForByte() {
        val phone = SessionCrypto(b("p2m"), b("m2p"))
        val mac = SessionCrypto(b("m2p"), b("p2m"))
        val frames = v.getJSONArray("framesP2M")
        for (i in 0 until frames.length()) {
            val fr = frames.getJSONObject(i)
            val pt = Base64.getDecoder().decode(fr.getString("plaintext"))
            val ct = Base64.getDecoder().decode(fr.getString("ciphertext"))
            assertArrayEquals(ct, phone.seal(pt))
            assertArrayEquals(pt, mac.open(ct))
        }
    }

    @Test fun tamperedFrameIsRejected() {
        val a = SessionCrypto(b("p2m"), b("m2p"))
        val z = SessionCrypto(b("m2p"), b("p2m"))
        val wire = a.seal(Frame(msg("clip", "text" to "hello")).encode())
        wire[wire.size / 2] = (wire[wire.size / 2].toInt() xor 1).toByte()
        assertThrows(TamperException::class.java) { z.open(wire) }
    }

    @Test fun replayIsRejected() {
        val a = SessionCrypto(b("p2m"), b("m2p"))
        val z = SessionCrypto(b("m2p"), b("p2m"))
        val w = a.seal("one".toByteArray())
        z.open(w)
        assertThrows(TamperException::class.java) { z.open(w) }
    }

    @Test fun wrongSecretCannotTalk() {
        val (p2m, m2p) = TandemCrypto.sessionKeys(TandemCrypto.random(32), b("phoneNonce"), b("macNonce"))
        val evil = SessionCrypto(p2m, m2p)
        val mac = SessionCrypto(b("m2p"), b("p2m"))
        assertThrows(TamperException::class.java) { mac.open(evil.seal("x".toByteArray())) }
    }

    @Test fun frameRoundTripAcrossSizes() {
        val a = SessionCrypto(b("p2m"), b("m2p"))
        val z = SessionCrypto(b("m2p"), b("p2m"))
        for (size in listOf(0, 1, 15, 16, 17, 1000, 65536, 262144, 1 shl 20)) {
            val body = TandemCrypto.random(size)
            val out = Frame.decode(z.open(a.seal(Frame(msg("xfer.chunk", "seq" to size), body).encode())))
            assertArrayEquals(body, out.body)
            assertEquals(size, out.int("seq"))
        }
    }
}
