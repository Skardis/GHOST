package dev.ghost.ghost_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import kotlin.math.ceil
import kotlin.math.min

private data class WidgetPresetSpec(
    val id: String,
    val name: String,
    val iconKey: String
)

open class GhostWidgetProvider : AppWidgetProvider() {

    protected open fun defaultWidthDp(): Int = 280
    protected open fun defaultHeightDp(): Int = 280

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
            updateAppWidget(
                context,
                appWidgetManager,
                appWidgetId,
                defaultWidthDp(),
                defaultHeightDp()
            )
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        updateAppWidget(
            context,
            appWidgetManager,
            appWidgetId,
            defaultWidthDp(),
            defaultHeightDp()
        )
    }

    companion object {
        const val PREFS_NAME = "ghost_widget_prefs"
        const val KEY_PRESETS_JSON = "presets_json"
        const val ACTION_RUN_PRESET = "dev.ghost.ghost_app.RUN_PRESET"
        const val EXTRA_PRESET_ID = "preset_id"

        fun refreshAllWidgets(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            refreshProvider(context, manager, GhostWidgetProvider::class.java, 280, 280)
            refreshProvider(context, manager, GhostWidgetMediumProvider::class.java, 280, 136)
            refreshProvider(context, manager, GhostWidgetSmallProvider::class.java, 136, 136)
        }

        private fun refreshProvider(
            context: Context,
            manager: AppWidgetManager,
            cls: Class<out GhostWidgetProvider>,
            defaultW: Int,
            defaultH: Int
        ) {
            val ids = manager.getAppWidgetIds(ComponentName(context, cls))
            for (id in ids) {
                updateAppWidget(context, manager, id, defaultW, defaultH)
            }
        }

        private fun loadPresets(context: Context): List<WidgetPresetSpec> {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(KEY_PRESETS_JSON, "[]") ?: "[]"
            val parsed = mutableListOf<WidgetPresetSpec>()
            try {
                val arr = JSONArray(raw)
                for (i in 0 until arr.length()) {
                    val obj = arr.optJSONObject(i) ?: continue
                    val id = obj.optString("id", "").trim()
                    val name = obj.optString("name", "Preset").trim()
                    if (id.isEmpty()) continue
                    parsed.add(
                        WidgetPresetSpec(
                            id = id,
                            name = name,
                            iconKey = obj.optString("iconKey", "key")
                        )
                    )
                }
            } catch (_: Exception) {
                // Keep empty list on malformed cache.
            }
            return parsed
        }

        fun iconResForKey(iconKey: String): Int = when (iconKey) {
            "school" -> R.drawable.ic_preset_school
            "work" -> R.drawable.ic_preset_work
            "terminal" -> R.drawable.ic_preset_terminal
            "lock" -> R.drawable.ic_preset_lock
            "home" -> R.drawable.ic_preset_home
            "bolt" -> R.drawable.ic_preset_bolt
            "star" -> R.drawable.ic_preset_star
            else -> R.drawable.ic_preset_key
        }

        private fun updateAppWidget(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int,
            defaultWidthDp: Int,
            defaultHeightDp: Int
        ) {
            val opts = appWidgetManager.getAppWidgetOptions(appWidgetId)
            val minW = opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
            val minH = opts.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
            val widthDp = if (minW > 0) minW else defaultWidthDp
            val heightDp = if (minH > 0) minH else defaultHeightDp

            val views = RemoteViews(context.packageName, R.layout.widget_ghost_presets)

            // Compact widths show only the clean GHOST mark; wider widgets show mark + GHOST.
            views.setViewVisibility(
                R.id.widget_brand,
                if (widthDp >= 180) View.VISIBLE else View.GONE
            )

            // Tapping anywhere outside a preset tile opens GHOST.
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            }
            val immutableFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val openAppIntent = PendingIntent.getActivity(
                context,
                appWidgetId,
                launchIntent,
                immutableFlags
            )
            views.setOnClickPendingIntent(R.id.widget_root, openAppIntent)
            views.setOnClickPendingIntent(R.id.widget_header, openAppIntent)
            views.setOnClickPendingIntent(R.id.widget_rows, openAppIntent)
            views.setOnClickPendingIntent(R.id.widget_empty, openAppIntent)

            views.removeAllViews(R.id.widget_rows)
            val items = loadPresets(context)

            if (items.isEmpty()) {
                views.setViewVisibility(R.id.widget_rows, View.GONE)
                views.setViewVisibility(R.id.widget_empty, View.VISIBLE)
                appWidgetManager.updateAppWidget(appWidgetId, views)
                return
            }

            views.setViewVisibility(R.id.widget_empty, View.GONE)
            views.setViewVisibility(R.id.widget_rows, View.VISIBLE)

            val padH = 22f
            val headerAndPadV = 48f
            val availW = (widthDp.toFloat() - padH).coerceAtLeast(56f)
            val availH = (heightDp.toFloat() - headerAndPadV).coerceAtLeast(56f)
            val gap = if (widthDp < 190 || heightDp < 160) 6f else 8f
            val minTile = if (widthDp < 190) 44f else 52f

            val maxCols = (((availW + gap) / (minTile + gap)).toInt()).coerceIn(1, 4)
            val maxRows = (((availH + gap) / (minTile + gap)).toInt()).coerceIn(1, 4)

            // Pick (cols, rows) that fits as many items as possible while keeping square tiles large.
            var bestCols = 1
            var bestRows = 1
            var bestShown = -1
            var bestTile = 0f

            for (c in 1..maxCols) {
                val neededRows = ceil(items.size / c.toFloat()).toInt().coerceIn(1, maxRows)
                val shown = min(items.size, c * neededRows)
                val wPerTile = (availW - (c - 1) * gap) / c
                val hPerTile = (availH - (neededRows - 1) * gap) / neededRows
                val tile = min(wPerTile, hPerTile).coerceIn(44f, 118f)
                if (shown > bestShown || (shown == bestShown && tile > bestTile)) {
                    bestCols = c
                    bestRows = neededRows
                    bestShown = shown
                    bestTile = tile
                }
            }

            val tileDp = bestTile
            val visibleCount = min(items.size, bestCols * bestRows)
            val compactText = tileDp < 60f

            for (r in 0 until bestRows) {
                val rowStart = r * bestCols
                if (rowStart >= visibleCount) break

                val rowViews = RemoteViews(context.packageName, R.layout.widget_row)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && r > 0) {
                    rowViews.setViewLayoutMargin(
                        R.id.widget_row,
                        RemoteViews.MARGIN_TOP,
                        gap,
                        TypedValue.COMPLEX_UNIT_DIP
                    )
                }

                for (c in 0 until bestCols) {
                    val idx = rowStart + c
                    if (idx < visibleCount) {
                        val item = items[idx]
                        val tile = RemoteViews(context.packageName, R.layout.widget_preset_tile)
                        tile.setImageViewResource(R.id.tile_icon, iconResForKey(item.iconKey))
                        tile.setTextViewText(R.id.tile_title, item.name)
                        tile.setTextViewTextSize(
                            R.id.tile_title,
                            TypedValue.COMPLEX_UNIT_SP,
                            if (compactText) 10f else 11.5f
                        )

                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            tile.setViewLayoutWidth(
                                R.id.tile_root,
                                tileDp,
                                TypedValue.COMPLEX_UNIT_DIP
                            )
                            tile.setViewLayoutHeight(
                                R.id.tile_root,
                                tileDp,
                                TypedValue.COMPLEX_UNIT_DIP
                            )
                            if (c > 0) {
                                tile.setViewLayoutMargin(
                                    R.id.tile_root,
                                    RemoteViews.MARGIN_START,
                                    gap,
                                    TypedValue.COMPLEX_UNIT_DIP
                                )
                            }
                            val iconDp = (tileDp * 0.34f).coerceIn(18f, 28f)
                            tile.setViewLayoutWidth(
                                R.id.tile_icon,
                                iconDp,
                                TypedValue.COMPLEX_UNIT_DIP
                            )
                            tile.setViewLayoutHeight(
                                R.id.tile_icon,
                                iconDp,
                                TypedValue.COMPLEX_UNIT_DIP
                            )
                        }

                        val runIntent = Intent(context, GhostWidgetProvider::class.java).apply {
                            action = ACTION_RUN_PRESET
                            putExtra(EXTRA_PRESET_ID, item.id)
                        }
                        val reqCode = 10000 + appWidgetId * 32 + idx
                        val runPending = PendingIntent.getBroadcast(
                            context,
                            reqCode,
                            runIntent,
                            immutableFlags
                        )
                        tile.setOnClickPendingIntent(R.id.tile_root, runPending)
                        rowViews.addView(R.id.widget_row, tile)
                    } else if (r > 0) {
                        // Keep partial last row aligned with previous rows; clicking blank spot opens app.
                        val spacer = RemoteViews(context.packageName, R.layout.widget_tile_spacer)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            spacer.setViewLayoutWidth(
                                R.id.tile_spacer,
                                tileDp,
                                TypedValue.COMPLEX_UNIT_DIP
                            )
                            spacer.setViewLayoutHeight(
                                R.id.tile_spacer,
                                tileDp,
                                TypedValue.COMPLEX_UNIT_DIP
                            )
                            if (c > 0) {
                                spacer.setViewLayoutMargin(
                                    R.id.tile_spacer,
                                    RemoteViews.MARGIN_START,
                                    gap,
                                    TypedValue.COMPLEX_UNIT_DIP
                                )
                            }
                        }
                        spacer.setOnClickPendingIntent(R.id.tile_spacer, openAppIntent)
                        rowViews.addView(R.id.widget_row, spacer)
                    }
                }

                views.addView(R.id.widget_rows, rowViews)
            }

            appWidgetManager.updateAppWidget(appWidgetId, views)
        }
    }
}

class GhostWidgetMediumProvider : GhostWidgetProvider() {
    override fun defaultWidthDp(): Int = 280
    override fun defaultHeightDp(): Int = 136
}

class GhostWidgetSmallProvider : GhostWidgetProvider() {
    override fun defaultWidthDp(): Int = 136
    override fun defaultHeightDp(): Int = 136
}
