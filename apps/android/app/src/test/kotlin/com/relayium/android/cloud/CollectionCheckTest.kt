package com.relayium.android.cloud

import com.relayium.android.storage.ProviderOps
import com.relayium.protocol.FileMeta
import org.junit.Assert.*
import org.junit.Test

class CollectionCheckTest {
    private class Node(override val name: String, val data: ByteArray? = null) : ProviderOps.Node {
        override val isDirectory = data == null
        override fun delete(): Boolean = error("unexpected delete")
        override fun openOut(): java.io.OutputStream = error("unexpected write")
        override fun openForComparison() = checkNotNull(data).inputStream()
    }

    @Test fun compareNeverWritesEvenOnMissingOrDifferentFiles() {
        val root = Node("root")
        val nested = Node("dir")
        val nodes = mutableMapOf<Pair<ProviderOps.Node, String>, Node>()
        val ops = object : ProviderOps {
            override fun findChild(parent: ProviderOps.Node, name: String) = nodes[parent to name]
            override fun createDirectory(parent: ProviderOps.Node, name: String): Node = error("write")
            override fun createFile(parent: ProviderOps.Node, name: String): Node = error("write")
        }
        val check = CollectionCheck(listOf(FileMeta("zero", 0), FileMeta("a", 2, "dir/a"), FileMeta("b", 1)))
        check.consume(byteArrayOf(1))
        check.consume(byteArrayOf(2, 3))
        nodes[root to "zero"] = Node("zero", byteArrayOf())
        nodes[root to "dir"] = nested
        nodes[nested to "a"] = Node("a", byteArrayOf(1, 2))
        assertFalse(check.matches(ops, root) {})
        nodes[root to "b"] = Node("b", byteArrayOf(3))
        assertTrue(check.matches(ops, root) {})
        nodes[root to "b"] = Node("b", byteArrayOf(4))
        assertFalse(check.matches(ops, root) {})
        nodes[root to "b"] = Node("b", byteArrayOf(3, 4))
        assertFalse(check.matches(ops, root) {})
    }
}
