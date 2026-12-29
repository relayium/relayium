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
import org.junit.Assert.assertEquals
import com.relayium.protocol.Json

class CollectionAccessTest {
    @Test
    fun collectionFilterKeepsOverviewSeparateFromActiveUploads() {
        val access = CollectionAccess("http://127.0.0.1:19193", "owner", "unused", "test")
        val page = access.parsePage(Json.parse("""
            {"owner":"owner","links":[{"id":"abc","title":"Album"}],"next":"","version":3,"total":1,
             "overview":{"pending":5,"soon":1},"day":{"pending":8},
             "entries":[{"reference":"00abcd","link":"abc","status":"unread","files":1,"committed":2,"fileExpires":5}]}
        """.trimIndent()) as Json.Obj)
        assertEquals(5L, page.pending)
        assertEquals(1L, page.soon)
        assertEquals(1L, page.total)
        assertEquals(5L, page.matches(" ALBUm ").single().expires)
        assertEquals(page.rows, page.matches("00ABC"))
        assertTrue(page.matches("unknown").isEmpty())
        val cursor = "123." + "a".repeat(32)
        assertEquals("?limit=20&cursor=$cursor&status=soon&order=expiry", CollectionAccess.Filter.SOON.path(cursor))
        assertEquals("?limit=20&cursor=&status=pending", CollectionAccess.Filter.PENDING.path(""))
        assertTrue(runCatching { CollectionAccess.Filter.ALL.path("&order=expiry") }.isFailure)
    }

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
            assertTrue(meta.canResumeCollection)
            val dir = java.nio.file.Files.createTempDirectory("browser-collection").toFile()
            try {
                // Stop a live transfer mid-file. Reopen the receipt with no in-memory
                // download state and verify both replayed bytes and the live suffix.
                assertTrue(access.prefix(dir) { null } == null)
                assertTrue(access.prefix(dir) { throw java.io.IOException("Volume unavailable") } == null)
                assertTrue(access.prefix(dir) { meta.size } == null)
                class Interrupted : RuntimeException()
                var first = 0
                try {
                    client.downloadCollection(link, manifest, checkNotNull(access.prefix(dir) { 1L shl 30 }), {}) { bytes ->
                        first += bytes.size
                        if (first >= 2 * 1024 * 1024) throw Interrupted()
                    }
                    error("Expected to interrupt the transfer")
                } catch (_: Interrupted) { }
                assertTrue(dir.listFiles()!!.single().length() in 1 until meta.size)
                val reopened = CollectionAccess(origin, env.getValue("COLLECTION_TEST_OWNER"),
                    env.getValue("COLLECTION_TEST_SESSION"), "Relayium-Android/test")
                val fresh = reopened.resolve(env.getValue("COLLECTION_TEST_REF"), env.getValue("COLLECTION_TEST_CODE"))
                val resumed = reopened.client(Dispatchers.IO)
                val current = resumed.fetchMeta(fresh.id)
                val plan = decryptManifestRaw(fresh.key, current.encManifest)
                assertTrue(current.canResumeCollection && reopened.accepts(current, plan))
                var count = 0
                resumed.downloadCollection(fresh, plan, checkNotNull(reopened.prefix(dir) { 1L shl 30 }), {}) { bytes ->
                    assertTrue(bytes.all { it.toInt() == 93 })
                    count += bytes.size
                }
                assertTrue(count == 64 * 1024 * 1024)
                assertTrue(dir.listFiles()!!.isEmpty())
            } finally { dir.deleteRecursively() }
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
