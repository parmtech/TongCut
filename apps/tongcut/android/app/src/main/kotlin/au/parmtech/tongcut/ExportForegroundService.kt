package au.parmtech.tongcut

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * Background-export keeper (export-completion slice): a
 * foreground service (dataSync type) with a progress
 * notification, started while the Dart export queue is active
 * and stopped when it settles. It does no encoding itself — the
 * bundled FFmpeg child process does — it only keeps the app
 * process alive (and the user informed) when the app is
 * backgrounded or the screen is off.
 *
 * Contract: native_media channel methods exportBackgroundStart
 * {title} / exportBackgroundUpdate {progress, detail} /
 * exportBackgroundStop (lib/editor/export_background.dart).
 * Real-device behaviour NOT RUN (docs/EXPORT_QUEUE.md).
 */
class ExportForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Exporting"
        val detail = intent?.getStringExtra(EXTRA_DETAIL) ?: "TongCut export in progress"
        val progress = intent?.getDoubleExtra(EXTRA_PROGRESS, -1.0) ?: -1.0
        val notification = buildNotification(title, detail, progress)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        // If the system kills us, do not resurrect without the
        // Dart queue that owns the actual encode.
        return START_NOT_STICKY
    }

    private fun buildNotification(
        title: String,
        detail: String,
        progress: Double,
    ): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Export progress",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "Background export progress"
                    setShowBadge(false)
                },
            )
        }
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setContentText(detail)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentIntent(openApp)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
        if (progress >= 0.0) {
            builder.setProgress(100, (progress * 100).toInt().coerceIn(0, 100), false)
        } else {
            builder.setProgress(0, 0, true)
        }
        return builder.build()
    }

    companion object {
        private const val CHANNEL_ID = "tongcut_export"
        private const val NOTIFICATION_ID = 4711
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_DETAIL = "detail"
        private const val EXTRA_PROGRESS = "progress"

        fun start(context: Context, title: String) {
            val intent = Intent(context, ExportForegroundService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_DETAIL, "TongCut export in progress")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun update(context: Context, progress: Double, detail: String) {
            // Re-starting the service with new extras refreshes
            // the foreground notification in place.
            val intent = Intent(context, ExportForegroundService::class.java).apply {
                putExtra(EXTRA_TITLE, "Exporting")
                putExtra(EXTRA_DETAIL, detail)
                putExtra(EXTRA_PROGRESS, progress)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, ExportForegroundService::class.java))
        }
    }
}
