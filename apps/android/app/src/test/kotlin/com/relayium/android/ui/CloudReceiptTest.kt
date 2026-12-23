package com.relayium.android.ui

import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class CloudReceiptTest {
    @Test
    fun shortSharesShowTheTimeAndOmitInvalidDeadlines() {
        val deadline = receiptDeadline(1_700_000_000L)
        assertNotNull(deadline)
        assertNotEquals(deadline, receiptDeadline(1_700_000_060L))
        for (invalid in listOf(-1L, 0L, 253_402_300_800L, Long.MAX_VALUE)) {
            assertNull(receiptDeadline(invalid))
        }
    }
}
