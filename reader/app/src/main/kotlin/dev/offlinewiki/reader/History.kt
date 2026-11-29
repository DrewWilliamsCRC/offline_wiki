package dev.offlinewiki.reader

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * The articles read most recently in [wiki], newest first, with how far down each one the reader
 * was, and whether an article was on screen when the app was last seen. Kept across restarts, so
 * the app can open where it was left. Used from the main thread only.
 *
 * Wikipedia and Wikivoyage both have a "Paris", so each article is kept with its wiki (`Wiki.id`;
 * none for English Wikipedia, as everything kept before there were others), all in one list, and
 * this one sees only the articles of [wiki]. The iOS app keeps its history the same way.
 */
class History(context: Context, private val wiki: Wiki) {
    /** [position] is how far the article was read: 0 at its top, 1 at its end. */
    class Entry(val title: String, val path: String, val position: Float, val wiki: String? = null) {
        fun belongs(to: Wiki) = (wiki ?: Wiki.WIKIPEDIA.id) == to.id
    }

    private val prefs = context.getSharedPreferences("history", Context.MODE_PRIVATE)
    private val entries = ArrayList<Entry>() // of every wiki
    private val mark = if (wiki == Wiki.WIKIPEDIA) null else wiki.id
    private var unsaved = false

    init {
        runCatching {
            val array = JSONArray(prefs.getString(KEY, "[]"))
            for (i in 0 until array.length()) {
                val o = array.getJSONObject(i)
                val position = o.optDouble("y", 0.0).toFloat().coerceIn(0f, 1f)
                entries += Entry(o.getString("t"), o.getString("p"), position, if (o.has("w")) o.getString("w") else null)
            }
        }
    }

    fun list(): List<Entry> = entries.filter { it.belongs(wiki) }

    /** Puts an article at the top of the list. One that was there keeps how far it was read. */
    fun add(path: String, title: String) {
        val first = entries.firstOrNull { it.belongs(wiki) }
        if (first != null && first.path == path && first.title == title) return
        val position = entries.firstOrNull { it.belongs(wiki) && it.path == path }?.position ?: 0f
        entries.removeAll { it.belongs(wiki) && it.path == path }
        entries.add(0, Entry(title, path, position, mark))
        // At most MAX of each wiki: reading one does not push another's out.
        var mine = 0
        entries.removeAll { it.belongs(wiki) && ++mine > MAX }
        unsaved = true
        save()
    }

    /** Notes how far an article in the list has been read. Kept at the next [save]. */
    fun setPosition(path: String, position: Float) {
        val i = entries.indexOfFirst { it.belongs(wiki) && it.path == path }
        if (i < 0 || entries[i].position == position) return
        entries[i] = Entry(entries[i].title, path, position, mark)
        unsaved = true
    }

    fun save() {
        if (!unsaved) return
        unsaved = false
        val array = JSONArray()
        for (e in entries) {
            val o = JSONObject().put("t", e.title).put("p", e.path).put("y", e.position.toDouble())
            if (e.wiki != null) o.put("w", e.wiki)
            array.put(o)
        }
        prefs.edit().putString(KEY, array.toString()).apply()
    }

    /** Whether an article, rather than the search screen, was showing when the app was last seen. */
    var reading: Boolean
        get() = prefs.getBoolean(READING, false)
        set(value) {
            if (value != reading) prefs.edit().putBoolean(READING, value).apply()
        }

    private companion object {
        const val KEY = "recent"
        const val READING = "reading"
        const val MAX = 40
    }
}
