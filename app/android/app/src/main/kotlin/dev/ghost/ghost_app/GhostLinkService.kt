package dev.ghost.ghost_app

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
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

class GhostLinkService : Service() {
    companion object {
        const val CHANNEL_ID = "ghost_link_host"
        const val NOTIF_ID = 4301

        const val ACTION_START_OR_UPDATE = "dev.ghost.ghost_app.link.START_OR_UPDATE"
        const val ACTION_STOP = "dev.ghost.ghost_app.link.STOP"
        const val ACTION_USER_STOP = "dev.ghost.ghost_app.link.USER_STOP"

        const val EXTRA_TITLE = "title"
        const val EXTRA_BODY = "body"

        private const val WAKE_LOCK_TIMEOUT_MS = 65L * 60L * 1000L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannel()
        when (intent?.action) {
            ACTION_START_OR_UPDATE -> {
                val title = intent.getStringExtra(EXTRA_TITLE) ?: "GHOST Link active"
                val body = intent.getStringExtra(EXTRA_BODY) ?: "Hosting dongle remotely"
                acquireWakeLock()
                val notification = buildNotification(title, body)
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        try {
                            ServiceCompat.startForeground(
                                this,
                                NOTIF_ID,
                                notification,
                                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                            )
                        } catch (_: SecurityException) {
                            ServiceCompat.startForeground(
                                this,
                                NOTIF_ID,
                                notification,
                                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                            )
                        }
                    } else {
                        ServiceCompat.startForeground(this, NOTIF_ID, notification, 0)
                    }
                } catch (_: Exception) {
                    releaseWakeLock()
                    stopSelf()
                }
            }

            ACTION_STOP -> {
                releaseWakeLock()
                stopForegroundCompat()
                stopSelf()
            }

            ACTION_USER_STOP -> {
                releaseWakeLock()
                stopForegroundCompat()
                stopSelf()
                mainHandler.post {
                    MainActivity.activeLinkChannel?.invokeMethod("disconnect", null)
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }

    private fun acquireWakeLock() {
        try {
            val existing = wakeLock
            val wl = if (existing != null) {
                existing
            } else {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
                pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ghost_app:link_host").apply {
                    setReferenceCounted(false)
                }.also { wakeLock = it }
            }
            wl.acquire(WAKE_LOCK_TIMEOUT_MS)
        } catch (_: Exception) {
        }
    }

    private fun releaseWakeLock() {
        try {
            val wl = wakeLock
            if (wl != null && wl.isHeld) {
                wl.release()
            }
        } catch (_: Exception) {
        }
    }

    private fun stopForegroundCompat() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "GHOST Link Remote Hosting",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Keeps the encrypted GHOST Link relay and BLE connection alive while hosting."
            enableVibration(false)
            setSound(null, null)
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    private fun buildNotification(title: String, body: String): android.app.Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            30,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, GhostLinkService::class.java).apply {
            action = ACTION_USER_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            31,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_ghost_logo)
            .setContentTitle(title)
            .setContentText(body)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setContentIntent(openPending)
            .addAction(0, "Disconnect", stopPending)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }
}
