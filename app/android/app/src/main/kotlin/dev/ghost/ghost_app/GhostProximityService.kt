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
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

class GhostProximityService : Service() {
    companion object {
        const val CHANNEL_STATUS = "ghost_proximity_status"
        const val CHANNEL_PROMPT = "ghost_proximity_prompt"
        const val NOTIF_ID_STATUS = 4201
        const val NOTIF_ID_PROMPT = 4202

        const val ACTION_START_OR_UPDATE = "dev.ghost.ghost_app.proximity.START_OR_UPDATE"
        const val ACTION_STOP = "dev.ghost.ghost_app.proximity.STOP"
        const val ACTION_USER_STOP = "dev.ghost.ghost_app.proximity.USER_STOP"
        const val ACTION_SHOW_UNLOCK_PROMPT = "dev.ghost.ghost_app.proximity.SHOW_UNLOCK_PROMPT"
        const val ACTION_CANCEL_UNLOCK_PROMPT = "dev.ghost.ghost_app.proximity.CANCEL_UNLOCK_PROMPT"
        const val ACTION_USER_CONFIRM_UNLOCK = "dev.ghost.ghost_app.proximity.USER_CONFIRM_UNLOCK"
        const val ACTION_USER_DISMISS_UNLOCK = "dev.ghost.ghost_app.proximity.USER_DISMISS_UNLOCK"

        const val EXTRA_TITLE = "title"
        const val EXTRA_BODY = "body"
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate() {
        super.onCreate()
        ensureChannels()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels()
        when (intent?.action) {
            ACTION_START_OR_UPDATE -> {
                val title = intent.getStringExtra(EXTRA_TITLE) ?: "GHOST Proximity"
                val body = intent.getStringExtra(EXTRA_BODY) ?: "Monitoring BLE signal"
                val notification = buildStatusNotification(title, body)
                try {
                    val fgsType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                    } else {
                        0
                    }
                    ServiceCompat.startForeground(this, NOTIF_ID_STATUS, notification, fgsType)
                } catch (_: Exception) {
                    stopSelf()
                }
            }

            ACTION_STOP -> {
                cancelUnlockPrompt()
                stopForegroundCompat()
                stopSelf()
            }

            ACTION_USER_STOP -> {
                cancelUnlockPrompt()
                stopForegroundCompat()
                stopSelf()
                mainHandler.post {
                    MainActivity.activeProximityChannel?.invokeMethod("stop", null)
                }
            }

            ACTION_SHOW_UNLOCK_PROMPT -> {
                val title = intent.getStringExtra(EXTRA_TITLE) ?: "Unlock PC?"
                val body = intent.getStringExtra(EXTRA_BODY) ?: "You are back in range of your GHOST Dongle."
                showUnlockPromptNotification(title, body)
            }

            ACTION_CANCEL_UNLOCK_PROMPT -> {
                cancelUnlockPrompt()
            }

            ACTION_USER_CONFIRM_UNLOCK -> {
                cancelUnlockPrompt()
                mainHandler.post {
                    MainActivity.activeProximityChannel?.invokeMethod("confirmUnlock", null)
                }
            }

            ACTION_USER_DISMISS_UNLOCK -> {
                cancelUnlockPrompt()
                mainHandler.post {
                    MainActivity.activeProximityChannel?.invokeMethod("dismissUnlock", null)
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun stopForegroundCompat() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
    }

    private fun ensureChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return

        val statusChannel = NotificationChannel(
            CHANNEL_STATUS,
            "Proximity Auto-Lock",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Quiet status notification while BLE Proximity Auto-Lock is active."
            enableVibration(false)
            setSound(null, null)
            setShowBadge(false)
        }
        nm.createNotificationChannel(statusChannel)

        val promptChannel = NotificationChannel(
            CHANNEL_PROMPT,
            "Proximity Unlock Confirmation",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Prompts to confirm unlocking your PC when you return in range."
        }
        nm.createNotificationChannel(promptChannel)
    }

    private fun buildStatusNotification(title: String, body: String): android.app.Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            10,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, GhostProximityService::class.java).apply {
            action = ACTION_USER_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            11,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_STATUS)
            .setSmallIcon(R.drawable.ic_ghost_logo)
            .setContentTitle(title)
            .setContentText(body)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setContentIntent(openPending)
            .addAction(0, "Stop", stopPending)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }

    private fun showUnlockPromptNotification(title: String, body: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            20,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val confirmIntent = Intent(this, GhostProximityService::class.java).apply {
            action = ACTION_USER_CONFIRM_UNLOCK
        }
        val confirmPending = PendingIntent.getService(
            this,
            21,
            confirmIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val dismissIntent = Intent(this, GhostProximityService::class.java).apply {
            action = ACTION_USER_DISMISS_UNLOCK
        }
        val dismissPending = PendingIntent.getService(
            this,
            22,
            dismissIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val notif = NotificationCompat.Builder(this, CHANNEL_PROMPT)
            .setSmallIcon(R.drawable.ic_ghost_logo)
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .setContentIntent(openPending)
            .setDeleteIntent(dismissPending)
            .addAction(0, "Unlock", confirmPending)
            .addAction(0, "Dismiss", dismissPending)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .build()

        nm.notify(NOTIF_ID_PROMPT, notif)
    }

    private fun cancelUnlockPrompt() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        nm?.cancel(NOTIF_ID_PROMPT)
    }
}
