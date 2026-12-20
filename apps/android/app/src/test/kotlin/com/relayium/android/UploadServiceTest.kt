package com.relayium.android

import com.relayium.android.cloud.CloudUploadModel.State
import com.relayium.android.UploadLifetime.Action
import org.junit.Assert.assertEquals
import org.junit.Test

class UploadServiceTest {
    @Test fun onlyVisibleWorkCanStartAndInterruptionStopsExactlyOnce() {
        val life = UploadLifetime()
        val held = State.Interrupted(1, 50, true, null)
        assertEquals(Action.NONE, life.update(false, State.Uploading(1, 50)))
        assertEquals(Action.START, life.update(true, State.Staging(1, 50)))
        assertEquals(Action.NONE, life.update(false, State.Uploading(10, 50)))
        assertEquals(Action.STOP, life.update(false, held))
        assertEquals(Action.NONE, life.update(true, held))
        assertEquals(Action.START, life.update(true, State.Uploading(11, 50)))
        assertEquals(Action.STOP, life.update(true, State.Uncertain(1, 50)))
    }
}
