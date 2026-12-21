package moe.zako.viewer

import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log

/**
 * Lightweight Android foreground service that keeps active video downloads alive
 * and renders a silent progress notification with click-to-open navigation.
 */
class DownloadForegroundService : Service() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var isForegroundStarted = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == ACTION_STOP) {
            stopAndCleanup()
            return START_NOT_STICKY
        }

        val title = intent.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
            ?: "正在下载视频"
        val subtitle = intent.getStringExtra(EXTRA_SUBTITLE).orEmpty()
        val progress = intent.getIntExtra(EXTRA_PROGRESS, 0)
        val max = intent.getIntExtra(EXTRA_MAX, 100).coerceAtLeast(1)
        val indeterminate = intent.getBooleanExtra(EXTRA_INDETERMINATE, true)

        val notification = buildNotification(
            title = title,
            subtitle = subtitle,
            progress = progress.coerceIn(0, max),
            max = max,
            indeterminate = indeterminate,
        )

        if (!isForegroundStarted) {
            val started = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
                true
            } catch (e: SecurityException) {
                emitDiagnostic("WARN", "startForeground rejected (SecurityException): ${e.message}")
                false
            } catch (e: Throwable) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    e is ForegroundServiceStartNotAllowedException
                ) {
                    emitDiagnostic("WARN", "startForeground degraded (ForegroundServiceStartNotAllowedException): ${e.message}")
                } else if (e is IllegalStateException) {
                    emitDiagnostic("WARN", "startForeground failed (IllegalStateException): ${e.message}")
                } else {
                    emitDiagnostic("WARN", "startForeground failed (${e.javaClass.simpleName}): ${e.message}")
                }
                false
            }
            if (!started) {
                isForegroundStarted = false
                stopSelf()
                return START_NOT_STICKY
            }
            isForegroundStarted = true
            emitDiagnostic("INFO", "Foreground service started (dataSync)")
        } else {
            try {
                val manager = getSystemService(NotificationManager::class.java)
                manager?.notify(NOTIFICATION_ID, notification)
            } catch (_: Throwable) {
                // Best-effort notification refresh; never crash active downloads.
            }
        }

        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        isForegroundStarted = false
        emitDiagnostic("WARN", "Foreground service onTimeout (startId=$startId, fgsType=$fgsType)")
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
            // Ignore if already detached by the framework.
        }
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager?.cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
            // Best-effort cleanup.
        }
        stopSelf(startId)
        stopSelf()
        mainHandler.post {
            onTimeoutCallback?.invoke(fgsType)
        }
    }

    override fun onDestroy() {
        isForegroundStarted = false
        super.onDestroy()
    }

    private fun stopAndCleanup() {
        isForegroundStarted = false
        emitDiagnostic("INFO", "Foreground service stopped")
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
            // Ignore if foreground state was never entered.
        }
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager?.cancel(NOTIFICATION_ID)
        } catch (_: Throwable) {
            // Best-effort cleanup.
        }
        stopSelf()
    }

    private fun buildNotification(
        title: String,
        subtitle: String,
        progress: Int,
        max: Int,
        indeterminate: Boolean,
    ): Notification {
        ensureNotificationChannel(this)
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_NAVIGATE_ROUTE, DOWNLOADS_ROUTE)
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            PENDING_INTENT_REQUEST_CODE,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(subtitle)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setContentIntent(pendingIntent)
            .setProgress(
                if (indeterminate) 0 else max,
                if (indeterminate) 0 else progress,
                indeterminate,
            )
            .build()
    }

    companion object {
        const val CHANNEL_ID = "zako_download_progress"
        const val NOTIFICATION_ID = 30101
        const val EXTRA_NAVIGATE_ROUTE = "moe.zako.viewer.extra.NAVIGATE_ROUTE"
        const val DOWNLOADS_ROUTE = "/downloads"

        private const val ACTION_UPDATE = "moe.zako.viewer.action.DOWNLOAD_UPDATE"
        private const val ACTION_STOP = "moe.zako.viewer.action.DOWNLOAD_STOP"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_SUBTITLE = "subtitle"
        private const val EXTRA_PROGRESS = "progress"
        private const val EXTRA_MAX = "max"
        private const val EXTRA_INDETERMINATE = "indeterminate"
        private const val PENDING_INTENT_REQUEST_CODE = 30102

        @Volatile
        var onTimeoutCallback: ((Int) -> Unit)? = null

        @Volatile
        var onDiagnosticCallback: ((String, String) -> Unit)? = null

        private const val LOG_TAG = "DownloadFGS"

        fun emitDiagnostic(level: String, message: String) {
            try {
                if (level == "WARN" || level == "ERROR") {
                    Log.w(LOG_TAG, message)
                } else {
                    Log.i(LOG_TAG, message)
                }
                onDiagnosticCallback?.invoke(level, message)
            } catch (_: Throwable) {
                // Never break download execution due to logging failures.
            }
        }

        fun ensureNotificationChannel(context: Context) {
            try {
                val manager = context.getSystemService(NotificationManager::class.java) ?: return
                if (manager.getNotificationChannel(CHANNEL_ID) != null) return
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "下载进度",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "后台视频下载进度与保活通知"
                    setShowBadge(false)
                    enableVibration(false)
                    enableLights(false)
                    setSound(null, null)
                }
                manager.createNotificationChannel(channel)
            } catch (_: Throwable) {
                // Swallow safely so channel creation issues never break downloads.
            }
        }

        fun startOrUpdate(
            context: Context,
            title: String,
            subtitle: String,
            progress: Int,
            max: Int,
            indeterminate: Boolean,
        ): Boolean {
            ensureNotificationChannel(context)
            val intent = Intent(context, DownloadForegroundService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_SUBTITLE, subtitle)
                putExtra(EXTRA_PROGRESS, progress)
                putExtra(EXTRA_MAX, max)
                putExtra(EXTRA_INDETERMINATE, indeterminate)
            }
            return try {
                context.startForegroundService(intent)
                true
            } catch (e: SecurityException) {
                emitDiagnostic("WARN", "startForegroundService rejected (SecurityException): ${e.message}")
                false
            } catch (e: Throwable) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    e is ForegroundServiceStartNotAllowedException
                ) {
                    emitDiagnostic("WARN", "startForegroundService degraded (ForegroundServiceStartNotAllowedException): ${e.message}")
                } else if (e is IllegalStateException) {
                    emitDiagnostic("WARN", "startForegroundService failed (IllegalStateException): ${e.message}")
                } else {
                    emitDiagnostic("WARN", "startForegroundService failed (${e.javaClass.simpleName}): ${e.message}")
                }
                false
            }
        }

        fun stop(context: Context) {
            try {
                val intent = Intent(context, DownloadForegroundService::class.java).apply {
                    action = ACTION_STOP
                }
                context.stopService(intent)
            } catch (_: Throwable) {
                // Ignore if service is not running.
            }
            try {
                val manager = context.getSystemService(NotificationManager::class.java)
                manager?.cancel(NOTIFICATION_ID)
            } catch (_: Throwable) {
                // Best-effort cleanup.
            }
        }
    }
}
