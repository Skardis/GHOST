package dev.ghost.ghost_app

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.widget.Toast
import androidx.annotation.RequiresApi

@RequiresApi(Build.VERSION_CODES.N)
class GhostQuickTileService : TileService() {

    companion object {
        const val KEY_QS_PRESET_ID = "qs_preset_id"
        const val KEY_QS_PRESET_NAME = "qs_preset_name"
        const val KEY_QS_PRESET_ICON = "qs_preset_icon"

        fun requestTileRefresh(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    requestListeningState(
                        context,
                        ComponentName(context, GhostQuickTileService::class.java)
                    )
                } catch (_: Exception) {
                }
            }
        }
    }

    override fun onStartListening() {
        super.onStartListening()
        refreshTileVisual(active = false)
    }

    override fun onClick() {
        super.onClick()
        val prefs = getSharedPreferences(GhostWidgetProvider.PREFS_NAME, Context.MODE_PRIVATE)
        val presetId = prefs.getString(KEY_QS_PRESET_ID, null)?.trim()
        if (presetId.isNullOrEmpty()) {
            Toast.makeText(
                applicationContext,
                "Pick a preset in GHOST -> Presets -> Quick Settings Tile",
                Toast.LENGTH_SHORT
            ).show()
            openApp()
            return
        }

        if (isLocked) {
            unlockAndRun { runTilePreset(presetId) }
        } else {
            runTilePreset(presetId)
        }
    }

    private fun runTilePreset(presetId: String) {
        refreshTileVisual(active = true)
        GhostWidgetRunner.runPresetFromService(applicationContext, presetId) {
            refreshTileVisual(active = false)
        }
    }

    private fun refreshTileVisual(active: Boolean) {
        val tile = qsTile ?: return
        val prefs = getSharedPreferences(GhostWidgetProvider.PREFS_NAME, Context.MODE_PRIVATE)
        val presetId = prefs.getString(KEY_QS_PRESET_ID, null)?.trim()
        val presetName = prefs.getString(KEY_QS_PRESET_NAME, null)?.trim()
        val iconKey = prefs.getString(KEY_QS_PRESET_ICON, "bolt") ?: "bolt"

        tile.label = if (!presetName.isNullOrEmpty()) presetName else "GHOST Preset"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (active) {
                "Sending..."
            } else if (!presetId.isNullOrEmpty()) {
                "Tap to run"
            } else {
                "Set in GHOST"
            }
        }
        tile.icon = Icon.createWithResource(
            this,
            GhostWidgetProvider.iconResForKey(iconKey)
        )
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.updateTile()
    }

    private fun openApp() {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pi = PendingIntent.getActivity(
                this,
                4201,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(launchIntent)
        }
    }
}
