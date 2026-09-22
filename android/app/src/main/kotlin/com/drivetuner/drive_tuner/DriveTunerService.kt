package com.drivetuner.drive_tuner

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/** Foreground dataSync service that keeps downloads/syncs alive off-screen. */
class DriveTunerService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        startInForeground(buildNotification(this, "DriveTuner is working", "Starting…"))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra("title") ?: "DriveTuner"
        val text = intent?.getStringExtra("text") ?: "Working…"
        startInForeground(buildNotification(this, title, text))
        // Keep the foreground worker alive when the Activity/task is removed.
        // The Dart download owns the actual transfer while the process remains
        // alive; this service prevents Android from treating the app as idle.
        return START_STICKY
    }

    private fun startInForeground(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(ID, notification)
        }
    }

    companion object {
        const val ID = 41
        const val CHANNEL_ID = "drivetuner_tasks"

        fun ensureChannel(context: Context) {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Background tasks", NotificationManager.IMPORTANCE_LOW)
            )
        }

        fun buildNotification(context: Context, title: String, text: String): Notification {
            ensureChannel(context)
            return NotificationCompat.Builder(context, CHANNEL_ID)
                .setContentTitle(title)
                .setContentText(text)
                .setSmallIcon(R.drawable.ic_stat_drivetuner)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .build()
        }

        fun start(context: Context, title: String, text: String) {
            val intent = Intent(context, DriveTunerService::class.java)
                .putExtra("title", title)
                .putExtra("text", text)
            context.startService(intent)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, DriveTunerService::class.java))
        }
    }
}
