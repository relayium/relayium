package com.relayium.android.ui

import android.Manifest
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import com.relayium.android.R
import com.relayium.android.inbox.InboxAlerts

@Composable
internal fun InboxAlertControl() {
    val context = LocalContext.current
    var enabled by remember { mutableStateOf(InboxAlerts.enabled(context)) }
    fun update(value: Boolean) {
        InboxAlerts.enable(context, value)
        enabled = value
    }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        update(it)
    }
    TextButton(onClick = {
        if (!enabled && Build.VERSION.SDK_INT >= 33) {
            request.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            update(!enabled)
        }
    }) {
        Text(stringResource(if (enabled) R.string.inbox_disable_alerts else R.string.inbox_enable_alerts))
    }
}
