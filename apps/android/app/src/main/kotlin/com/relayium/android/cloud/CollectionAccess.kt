package com.relayium.android.cloud

import com.relayium.android.account.AccountRequest
import com.relayium.android.account.OkHttpAccountTransport
import com.relayium.android.account.TransportResult
import com.relayium.protocol.Json
import com.relayium.protocol.inbox.InboxDeviceKeyPair
import com.relayium.protocol.inbox.InboxKeyMaterial
import com.relayium.protocol.inbox.InboxProtocol
import com.relayium.protocol.stored.StoredManifest
import com.relayium.protocol.stored.cipherSize
import kotlinx.coroutines.CoroutineDispatcher
import okhttp3.HttpUrl.Companion.toHttpUrl
import java.io.IOException
import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Ephemeral, scoped to one signed-in session and one explicit review. */
internal class CollectionAccess(
    private val origin: String,
    private val owner: String,
    private val bearer: String,
    private val agent: String,
) {
    private val transport = OkHttpAccountTransport(origin, userAgent = agent)
    private val id = Regex("[a-f0-9]{32}")
    private lateinit var entry: Json.Obj
    private fun Json.Obj.text(name: String) = (this[name] as Json.Str).value
    private fun Json.Obj.number(name: String) = (this[name] as Json.Num).value.toLong()
    private suspend fun get(path: String): Json.Obj {
        val result = transport.send(AccountRequest("GET", "api/collections$path", bearer = bearer))
        check(result is TransportResult.Answered && result.response.status == 200)
        return Json.parse(result.response.body) as Json.Obj
    }

    enum class Filter(val query: String) {
        ALL(""), PENDING("&status=pending"), SOON("&status=soon&order=expiry");

        fun path(cursor: String): String {
            require(cursor.isEmpty() || Regex("[0-9]+\\.[0-9a-f]{32}").matches(cursor))
            return "?limit=20&cursor=$cursor$query"
        }
    }

    data class Summary(
        val reference: String, val title: String, val files: Long,
        val date: Long, val status: String, val expires: Long? = null,
    )
    data class Page(
        val rows: List<Summary>, val next: String, val version: Long,
        val pending: Long? = null, val soon: Long? = null, val total: Long? = null,
    ) {
        fun matches(query: String): List<Summary> {
            val term = query.trim()
            return rows.filter { it.title.contains(term, true) || it.reference.contains(term, true) }
        }
    }

    suspend fun page(cursor: String = "", versionOnly: Boolean = false, filter: Filter = Filter.ALL): Page {
        val page = get(if (versionOnly) "?limit=1&versionOnly=1" else filter.path(cursor))
        return parsePage(page)
    }

    private fun Json.Obj.optionalCount(key: String): Long? =
        (this[key] as? Json.Num)?.value?.takeIf { it in 0.0..9_007_199_254_740_991.0 && it % 1.0 == 0.0 }?.toLong()

    internal fun parsePage(page: Json.Obj): Page {
        check(page.text("owner") == owner)
        val titles = (page["links"] as Json.Arr).items.map { it as Json.Obj }
            .associate { it.text("id") to it.text("title") }
        val rows = (page["entries"] as Json.Arr).items.map {
            val e = it as Json.Obj
            Summary(e.text("reference"), titles[e.text("link")].orEmpty(), e.number("files"),
                e.number("committed"), e.text("status"), e.optionalCount("fileExpires"))
        }
        val overview = page["overview"] as? Json.Obj
        return Page(rows, page.text("next"), page.number("version"),
            overview?.optionalCount("pending"), overview?.optionalCount("soon"), page.optionalCount("total"))
    }

    suspend fun resolve(reference: String, code: String): StoredLink {
        require(Regex("[A-F0-9]{12}").matches(reference))
        val key = InboxKeyMaterial.decode(code, 32)
        val scope = listOf("relayium-collection-sync-v1", origin, owner)
        fun binding(vararg fields: String) =
            Json.stringify(Json.Arr((scope + fields).map { Json.Str(it) })).toByteArray()
        val generation = MessageDigest.getInstance("SHA-256").digest(binding(code))
            .joinToString("") { "%02x".format(it) }
        var cursor = ""
        try {
            repeat(500) {
                val page = get("?limit=50&reference=$reference&cursor=$cursor")
                check(page.text("owner") == owner && (page["profile"] as Json.Obj).text("syncId") == generation)
                val found = (page["entries"] as Json.Arr).items.map { it as Json.Obj }
                    .singleOrNull { it.text("reference") == reference }
                if (found == null) {
                    cursor = page.text("next")
                    check(Regex("[0-9]+\\.[a-f0-9]{32}").matches(cursor))
                    return@repeat
                }
                entry = found
                val link = entry.text("link")
                check(id.matches(link) && id.matches(entry.text("fileId")))
                val address = (page["links"] as Json.Arr).items.map { it as Json.Obj }.single { it.text("id") == link }
                val public = address.text("publicKey")
                val copy = get("/sync?generation=$generation&link=$link").text(link)
                check(copy.length <= 4096)
                val bytes = Base64.getUrlDecoder().decode(copy)
                val secret = openCopy(key, bytes, binding(generation, link, public), link)
                val pair = try {
                    InboxDeviceKeyPair(InboxKeyMaterial.validatePublicKey(InboxProtocol.KEY_ALGORITHM, public), secret)
                } finally { secret.fill(0) }
                val content = try {
                    InboxKeyMaterial.unsealContentKey(InboxProtocol.KEY_ALGORITHM, entry.text("sealed"), pair)
                } finally { pair.destroy() }
                return checkNotNull(StoredLink.of(entry.text("fileId"), content))
            }
            error("No matching submission")
        } finally { key.fill(0) }
    }

    fun prefix(root: java.io.File?, availableBytes: (java.io.File) -> Long?): com.relayium.android.inbox.InboxCipherPrefix? {
        if (root == null) return null
        return runCatching {
            root.mkdirs()
            val cutoff = System.currentTimeMillis() - 86_400_000
            root.listFiles()?.filter { it.name.endsWith(".cipherpart") && it.lastModified() < cutoff }
                ?.forEach { it.delete() }
            val id = listOf(origin, owner, entry.text("fileId"), entry.text("sealed")).joinToString("\u0000")
            val tag = Base64.getUrlEncoder().withoutPadding().encodeToString(
                MessageDigest.getInstance("SHA-256").digest(id.toByteArray()))
            com.relayium.android.inbox.InboxCipherPrefix.open(root, tag, entry.number("wire"), availableBytes(root))
        }.getOrNull()
    }

    fun accepts(meta: StoredFileMeta, manifest: StoredManifest): Boolean {
        val sizes = manifest.files.map { it.size }
        return sizes.size.toLong() == entry.number("files") && sizes.sum() == entry.number("plain") &&
            meta.size == entry.number("wire") && cipherSize(sizes) == meta.size
    }

    /** Keep the existing bounded verified stream and resume. A redirect
     * cannot carry this capability, even to another object on this host. */
    fun client(io: CoroutineDispatcher): CloudClient {
        val root = origin.toHttpUrl()
        val file = entry.text("fileId")
        val transport = CloudClient.authedClient().newBuilder().addInterceptor { chain ->
            val req = chain.request()
            val url = req.url
            if (req.method != "GET" || url.scheme != root.scheme || url.host != root.host || url.port != root.port ||
                url.query != null || url.encodedPath !in listOf("/api/files/$file/meta", "/api/files/$file/blob")
            ) throw IOException("Unexpected collection request")
            val target = root.newBuilder().encodedPath(url.encodedPath.replace("/api/files/", "/api/collections/files/")).build()
            val response = chain.proceed(req.newBuilder().url(target).removeHeader("X-Relayium-Direct-Download")
                .header("Authorization", "Bearer $bearer").build())
            if (response.isRedirect) {
                response.close()
                throw IOException("Collection redirect refused")
            }
            response
        }.build()
        return CloudClient(origin, agent, anonymous = transport, io = io)
    }

    suspend fun markSaved(): Boolean {
        val body = Json.stringify(Json.obj("files" to Json.Arr(listOf(Json.Str(entry.text("fileId")))), "status" to Json.Str("saved")))
        val result = transport.send(AccountRequest("PUT", "api/collections/marks", body, bearer))
        return result is TransportResult.Answered && result.response.status == 204
    }

    companion object {
        internal fun openCopy(key: ByteArray, bytes: ByteArray, aad: ByteArray, address: String): ByteArray {
            val aes = Cipher.getInstance("AES/GCM/NoPadding")
            aes.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, bytes, 0, 12))
            aes.updateAAD(aad)
            val plain = aes.doFinal(bytes, 12, bytes.size - 12)
            try {
                val record = Json.parse(String(plain, Charsets.UTF_8)) as Json.Obj
                require((record["id"] as Json.Str).value == address)
                return InboxKeyMaterial.decode((record["privateKey"] as Json.Str).value, 32)
            } finally { plain.fill(0) }
        }
    }
}
