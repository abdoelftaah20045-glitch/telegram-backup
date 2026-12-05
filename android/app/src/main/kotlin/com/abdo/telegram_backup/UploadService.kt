package com.abdo.telegram_backup

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps the upload alive while the phone is locked or the app is in the
 * background, with a notification that shows progress and a stop button.
 * The upload itself runs in the Flutter engine; this only stops Android from
 * freezing or killing the process.
 */
class UploadService : Service() {

    companion object {
        const val CHANNEL_ID = "upload"
        const val NOTIFICATION_ID = 4711
        const val ACTION_START = "com.abdo.telegram_backup.START"
        const val ACTION_UPDATE = "com.abdo.telegram_backup.UPDATE"
        const val ACTION_STOP = "com.abdo.telegram_backup.STOP"
        const val EXTRA_TEXT = "text"
        const val EXTRA_TITLE = "title"

        /** Set by SourcesChannel so the stop button can reach the Dart side. */
        var channel: MethodChannel? = null

        fun start(context: Context, title: String, text: String) {
            val i = Intent(context, UploadService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
            }
            if (Build.VERSION.SDK_INT >= 26) {
                context.startForegroundService(i)
            } else {
                context.startService(i)
            }
        }

        fun update(context: Context, title: String, text: String) {
            val i = Intent(context, UploadService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
            }
            try {
                context.startService(i)
            } catch (t: Throwable) {
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, UploadService::class.java))
            } catch (t: Throwable) {
            }
        }
    }

    private var title = "نسخة تيليجرام"
    private var text = "بنجهّز الرفع..."

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                channel?.invokeMethod("stopTapped", null)
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_START, ACTION_UPDATE -> {
                intent.getStringExtra(EXTRA_TITLE)?.let { title = it }
                intent.getStringExtra(EXTRA_TEXT)?.let { text = it }
            }
        }
        startForegroundCompat()
        return START_STICKY
    }

    private fun startForegroundCompat() {
        createChannel()
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stop = PendingIntent.getService(
            this, 1,
            Intent(this, UploadService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .addAction(
                Notification.Action.Builder(
                    null, "إيقاف", stop
                ).build()
            )
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, notification, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= 24) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(CHANNEL_ID, "رفع الملفات", NotificationManager.IMPORTANCE_LOW)
        ch.setShowBadge(false)
        nm.createNotificationChannel(ch)
    }
}
