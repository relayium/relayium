package com.relayium.android.ui

import org.junit.Assert.assertEquals
import org.junit.Test

class RateSamplesTest {
    @Test fun ignoresReplayedBytesAndBoundsHistory() {
        val rates = RateSamples(0, 100)
        rates.sample(1000, 150)
        rates.sample(2000, 120)
        rates.sample(3000, 160)
        assertEquals(listOf(50.0, 0.0, 10.0), rates.points.toList())
        assertEquals(20.0, rates.average, 0.001)
        for (i in 4L..70L) rates.sample(i * 1000, 160)
        assertEquals(60, rates.points.size)
        assertEquals(50.0, rates.peak, 0.001)
    }
}
