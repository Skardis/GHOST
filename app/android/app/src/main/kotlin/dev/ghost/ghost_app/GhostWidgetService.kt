package dev.ghost.ghost_app

import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.json.JSONArray

class GhostWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory {
        return GhostWidgetFactory(applicationContext)
    }
}

private data class WidgetPresetItem(
    val id: String,
    val name: String,
    val iconKey: String,
    val summary: String
)

private class GhostWidgetFactory(
    private val context: Context
) : RemoteViewsService.RemoteViewsFactory {

    private var items: List<WidgetPresetItem> = emptyList()

    override fun onCreate() {
        loadItems()
    }

    override fun onDataSetChanged() {
        loadItems()
    }

    override fun onDestroy() {
        items = emptyList()
    }

    override fun getCount(): Int = items.size

    override fun getViewAt(position: Int): RemoteViews {
        if (position < 0 || position >= items.size) {
            return RemoteViews(context.packageName, R.layout.widget_preset_tile)
        }
        val item = items[position]
        val views = RemoteViews(context.packageName, R.layout.widget_preset_tile)
        views.setTextViewText(R.id.tile_badge, badgeForIcon(item.iconKey))
        views.setTextViewText(R.id.tile_title, item.name)
        views.setTextViewText(R.id.tile_summary, item.summary)

        val fillInIntent = Intent().apply {
            putExtra(GhostWidgetProvider.EXTRA_PRESET_ID, item.id)
        }
        views.setOnClickFillInIntent(R.id.tile_root, fillInIntent)
        return views
    }

    override fun getLoadingView(): RemoteViews? = null

    override fun getViewTypeCount(): Int = 1

    override fun getItemId(position: Int): Long {
        return if (position in items.indices) {
            items[position].id.hashCode().toLong()
        } else {
            position.toLong()
        }
    }

    override fun hasStableIds(): Boolean = true

    private fun loadItems() {
        val prefs = context.getSharedPreferences(
            GhostWidgetProvider.PREFS_NAME,
            Context.MODE_PRIVATE
        )
        val raw = prefs.getString(GhostWidgetProvider.KEY_PRESETS_JSON, "[]") ?: "[]"
        val parsed = mutableListOf<WidgetPresetItem>()
        try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val id = obj.optString("id", "").trim()
                val name = obj.optString("name", "Preset").trim()
                if (id.isEmpty()) continue
                parsed.add(
                    WidgetPresetItem(
                        id = id,
                        name = name,
                        iconKey = obj.optString("iconKey", "key"),
                        summary = obj.optString("summary", "")
                    )
                )
            }
        } catch (_: Exception) {
            // Keep empty list on malformed cache.
        }
        items = parsed
    }

    private fun badgeForIcon(iconKey: String): String = when (iconKey) {
        "school" -> "EDU"
        "work" -> "WRK"
        "terminal" -> ">_"
        "lock" -> "LCK"
        "home" -> "HOM"
        "bolt" -> "ACT"
        "star" -> "PIN"
        else -> "KEY"
    }
}
