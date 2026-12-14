package dev.ghost.ghost_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.widget.RemoteViews

class GhostWidgetProvider : AppWidgetProvider() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_RUN_PRESET) {
            val presetId = intent.getStringExtra(EXTRA_PRESET_ID)?.trim()
            if (!presetId.isNullOrEmpty()) {
                val pending = goAsync()
                GhostWidgetRunner.runPresetSilently(context.applicationContext, presetId, pending)
            }
            return
        }
        super.onReceive(context, intent)
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (appWidgetId in appWidgetIds) {
            updateAppWidget(context, appWidgetManager, appWidgetId)
        }
    }

    companion object {
        const val PREFS_NAME = "ghost_widget_prefs"
        const val KEY_PRESETS_JSON = "presets_json"
        const val ACTION_RUN_PRESET = "dev.ghost.ghost_app.RUN_PRESET"
        const val EXTRA_PRESET_ID = "preset_id"

        fun refreshAllWidgets(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, GhostWidgetProvider::class.java)
            val ids = manager.getAppWidgetIds(component)
            if (ids.isEmpty()) return
            for (id in ids) {
                updateAppWidget(context, manager, id)
            }
            @Suppress("DEPRECATION")
            manager.notifyAppWidgetViewDataChanged(ids, R.id.widget_grid)
        }

        private fun updateAppWidget(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int
        ) {
            val serviceIntent = Intent(context, GhostWidgetService::class.java).apply {
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, appWidgetId)
                data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
            }

            val views = RemoteViews(context.packageName, R.layout.widget_ghost_presets)
            @Suppress("DEPRECATION")
            views.setRemoteAdapter(R.id.widget_grid, serviceIntent)
            views.setEmptyView(R.id.widget_grid, R.id.widget_empty)

            // Header opens main app cleanly
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            val immutableFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val headerPendingIntent = PendingIntent.getActivity(
                context,
                appWidgetId,
                launchIntent,
                immutableFlags
            )
            views.setOnClickPendingIntent(R.id.widget_header, headerPendingIntent)

            // Explicit broadcast PendingIntent template with FLAG_MUTABLE (silent execution without opening UI)
            val clickIntent = Intent(context, GhostWidgetProvider::class.java).apply {
                action = ACTION_RUN_PRESET
            }
            val mutableFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val templatePendingIntent = PendingIntent.getBroadcast(
                context,
                1000 + appWidgetId,
                clickIntent,
                mutableFlags
            )
            views.setPendingIntentTemplate(R.id.widget_grid, templatePendingIntent)

            appWidgetManager.updateAppWidget(appWidgetId, views)
        }
    }
}
