package com.relayium.android.inbox

import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardOpenOption.*

/** Optional encrypted scratch data under the private, account-specific journal.
 * It never authorizes delivery or replaces the normal manifest verification. */
internal class InboxCipherPrefix private constructor(
    private val file: File, private val channel: FileChannel,
) : Closeable {
    companion object {
        fun open(directory: File, task: String, size: Long): InboxCipherPrefix? {
            if (!InboxId.isValid(task) || size !in (1L shl 20)..(4L shl 30)) return null
            val file = File(directory, "$task.cipherpart")
            return runCatching {
                if (directory.usableSpace < size * 2 + (32L shl 20)) return null
                if (Files.exists(file.toPath(), NOFOLLOW_LINKS) &&
                    (!Files.isRegularFile(file.toPath(), NOFOLLOW_LINKS) || file.length() > size)) return null
                InboxCipherPrefix(file, FileChannel.open(file.toPath(), READ, WRITE, CREATE, NOFOLLOW_LINKS))
            }.getOrNull()
        }
    }

    fun read(bytes: ByteArray) = channel.read(ByteBuffer.wrap(bytes))
    fun rewind(offset: Long) {
        if (channel.isOpen) runCatching { channel.truncate(offset).position(offset) }.onFailure { discard() }
    }
    fun append(bytes: ByteArray, length: Int) {
        if (!channel.isOpen) return
        runCatching {
            val buf = ByteBuffer.wrap(bytes, 0, length)
            while (buf.hasRemaining()) check(channel.write(buf) > 0)
        }.onFailure { discard() }
    }
    fun discard() {
        close()
        file.delete()
    }
    override fun close() { runCatching { channel.close() } }
}
