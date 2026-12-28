package com.relayium.android.inbox

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.edit
import com.relayium.android.R

/** Device-local consent. No sender, identifiers, message or filenames on lock screens. */
internal object InboxAlerts {
    private const val CHANNEL = "device-inbox"
    private fun prefs(context: Context) =
        context.getSharedPreferences("inbox-alerts", Context.MODE_PRIVATE)

    fun enabled(context: Context) = prefs(context).getBoolean("enabled", false)
    fun enable(context: Context, value: Boolean) {
        prefs(context).edit { putBoolean("enabled", value) }
    }

    fun newCollection(context: Context) {
        try {
            if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            if (!manager.areNotificationsEnabled()) return
            manager.createNotificationChannel(NotificationChannel("collection", context.getString(R.string.collect_new),
                NotificationManager.IMPORTANCE_DEFAULT))
            manager.notify(1202, Notification.Builder(context, "collection")
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(context.getString(R.string.collect_new))
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setAutoCancel(true).build())
        } catch (_: RuntimeException) { /* Notifications are optional. */ }
    }

    fun received(context: Context) {
        try {
            if (!enabled(context)) return
            if (Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            if (!manager.areNotificationsEnabled()) return
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, context.getString(R.string.inbox_title),
                    NotificationManager.IMPORTANCE_DEFAULT),
            )
            manager.notify(1201, Notification.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(context.getString(R.string.inbox_received_alert))
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setAutoCancel(true)
                .build())
        } catch (_: RuntimeException) {
            // A platform notification failure must never change a durable receipt.
        }
    }
}
