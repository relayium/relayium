package com.relayium.android.cloud

import com.relayium.android.storage.ProviderOps
import com.relayium.protocol.FileMeta
import com.relayium.protocol.Filename
import java.security.MessageDigest

/** Compare only after authentication. No hashes, paths, or results leave the device. */
internal class CollectionCheck(private val files: List<FileMeta>) {
    private val expected = mutableListOf<ByteArray>()
    private var offset = 0L
    private val digest = MessageDigest.getInstance("SHA-256")

    init { finishFiles() }

    private fun finishFiles() {
        while (expected.size < files.size && offset == files[expected.size].size) {
            expected.add(digest.digest())
            offset = 0
        }
    }

    fun consume(bytes: ByteArray) {
        var at = 0
        while (at < bytes.size) {
            val n = minOf(files[expected.size].size - offset, (bytes.size - at).toLong()).toInt()
            check(n > 0)
            digest.update(bytes, at, n)
            at += n
            offset += n
            finishFiles()
        }
    }

    fun matches(ops: ProviderOps, root: ProviderOps.Node, active: () -> Unit): Boolean {
        check(files.size == expected.size)
        val buffer = ByteArray(64 * 1024)
        for ((index, file) in files.withIndex()) {
            active()
            val path = Filename.resolveRelativePath(file.path, file.name) as? Filename.PathVerdict.Accept
                ?: return false
            var dir = root
            for (part in path.segments) {
                dir = ops.findChild(dir, part) ?: return false
                if (!dir.isDirectory || dir.name != part) return false
            }
            val leaf = ops.findChild(dir, path.leaf) ?: return false
            if (leaf.isDirectory || leaf.name != path.leaf) return false
            val local = MessageDigest.getInstance("SHA-256")
            leaf.openForComparison().use { input ->
                var remaining = file.size
                while (remaining > 0) {
                    active()
                    val n = input.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
                    if (n <= 0) return false
                    remaining -= n
                    local.update(buffer, 0, n)
                }
                if (input.read() != -1 || !expected[index].contentEquals(local.digest())) return false
            }
        }
        return true
    }
}
