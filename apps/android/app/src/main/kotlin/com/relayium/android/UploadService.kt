package com.relayium.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import com.relayium.android.cloud.CloudUploadModel

/** No credentials or jobs cross this boundary. The existing model owns all IO.
 * Start only while visible. Once stopped, never recreate work from an intent. */
internal class UploadLifetime {
    private var requested = false

    enum class Action { START, STOP, NONE }

    fun update(visible: Boolean, state: CloudUploadModel.State): Action {
        val busy = state is CloudUploadModel.State.Staging || state is CloudUploadModel.State.Uploading
        if (busy && visible && !requested) {
            requested = true
            return Action.START
        }
        if (!busy && requested) {
            requested = false
            return Action.STOP
        }
        return Action.NONE
    }

    fun observe(context: Context, visible: Boolean, state: CloudUploadModel.State) {
        val action = update(visible, state)
        if (action == Action.NONE) return
        val intent = Intent(context, UploadService::class.java)
        when (action) {
            Action.START -> try {
                context.startForegroundService(intent)
            } catch (_: IllegalStateException) {
                // Visibility can change between the state emission and start.
            } catch (_: SecurityException) {
                // Continue with the ordinary durable upload.
            }
            Action.STOP -> context.stopService(intent)
            Action.NONE -> Unit
        }
    }
}

class UploadService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val channel = "active-upload"
        val title = getString(R.string.active_upload)
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channel, title, NotificationManager.IMPORTANCE_LOW),
        )
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notice = Notification.Builder(this, channel)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle(title)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOngoing(true)
            .setContentIntent(open)
            .build()
        try {
            startForeground(4132, notice)
        } catch (_: IllegalStateException) {
            stopSelf()
        } catch (_: SecurityException) {
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }
}
