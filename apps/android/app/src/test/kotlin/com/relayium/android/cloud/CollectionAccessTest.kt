package com.relayium.android.cloud

import com.relayium.protocol.inbox.InboxKeyMaterial
import com.relayium.protocol.stored.decryptManifestRaw
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assume.assumeTrue
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CollectionAccessTest {
    @Test
    fun browserSubmission() {
        val env = System.getenv()
        val origin = "http://127.0.0.1:19193"
        assumeTrue(env["RELAYIUM_COLLECTION_FIXTURE"] == origin)
        val access = CollectionAccess(origin, env.getValue("COLLECTION_TEST_OWNER"),
            env.getValue("COLLECTION_TEST_SESSION"), "Relayium-Android/test")
        runBlocking {
            val link = access.resolve(env.getValue("COLLECTION_TEST_REF"), env.getValue("COLLECTION_TEST_CODE"))
            val client = access.client(Dispatchers.IO)
            val meta = client.fetchMeta(link.id)
            val manifest = decryptManifestRaw(link.key, meta.encManifest)
            assertTrue(access.accepts(meta, manifest))
            var count = 0
            client.downloadBlob(link, manifest) { bytes ->
                assertTrue(bytes.all { it.toInt() == 93 })
                count += bytes.size
            }
            assertTrue(count == 64 * 1024 * 1024)
            assertTrue(access.markSaved())
        }
    }

    @Test
    fun authenticatesWebEnvelopeAndBindsAddress() {
        val fixture = ByteArray(32) { 17 }
        val key = ByteArray(32) { 41 }
        val iv = ByteArray(12) { 7 }
        val aad = """["relayium-collection-sync-v1","https://example.test","demo","generation","address","public"]""".toByteArray()
        val aes = Cipher.getInstance("AES/GCM/NoPadding")
        aes.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        aes.updateAAD(aad)
        val copy = """{"id":"address","privateKey":"${InboxKeyMaterial.encode(fixture)}"}"""
        val bytes = iv + aes.doFinal(copy.toByteArray())
        assertArrayEquals(fixture, CollectionAccess.openCopy(key, bytes, aad, "address"))
        assertTrue(runCatching { CollectionAccess.openCopy(key, bytes, aad, "other") }.isFailure)
        assertTrue(runCatching { CollectionAccess.openCopy(key, bytes, aad + 1, "address") }.isFailure)
        assertTrue(runCatching { CollectionAccess.openCopy(key, bytes.dropLast(1).toByteArray(), aad, "address") }.isFailure)
    }
}
