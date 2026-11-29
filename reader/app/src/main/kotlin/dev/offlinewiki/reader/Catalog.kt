package dev.offlinewiki.reader

import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * What the app can download: each book on offer (each size of Wikipedia, Wikivoyage and Wiktionary)
 * and its title index, as `./wiki.sh publish` lists them in catalog.json on this repository's
 * "downloads" release. The books themselves come from Kiwix; only the indexes and the list are kept
 * on GitHub.
 *
 * Wikipedia is listed under "books" and the others under "more_books", which versions of the app
 * from before they could be told apart do not read: those would open only the biggest book. This
 * one reads both, as one list.
 */
class Catalog(val books: List<Book>) {
    /**
     * A book and its index; [files] in the order to download them: the small index first, then the
     * book's words and places (its "extras", for searching inside articles and for Nearby) when the
     * catalog has them, and the book itself last, so that it is used only once all is here.
     */
    class Book(val id: String, val title: String, val about: String, val files: List<Remote>) {
        val size: Long get() = files.sumOf { it.size }
    }

    /** One file to download, with what it must come to. */
    class Remote(val name: String, val url: String, val size: Long, val sha256: String)

    companion object {
        /** The same address as in the iOS app (Catalog.url) and in wiki.sh (PUBLISH_REPO and PUBLISH_TAG). */
        const val URL = "https://github.com/DrewWilliamsCRC/offline_wiki/releases/download/downloads/catalog.json"
        private const val FORMAT = 1

        /** Fetches the catalog. Slow, so not on the main thread. Fails with words for the reader. */
        fun fetch(): Catalog {
            val connection = Http.open(URL)
            try {
                if (connection.responseCode != 200) throw IOException("the server answered ${connection.responseCode}")
                return parse(connection.inputStream.use { it.readBytes() }.toString(Charsets.UTF_8))
            } finally {
                connection.disconnect()
            }
        }

        /**
         * Reads catalog.json. It comes over the network, so every file's name, address, size and
         * checksum is checked here: a name is a plain file name for this app, nothing that could
         * lead outside the Download folder.
         */
        fun parse(text: String): Catalog = try {
            val json = JSONObject(text)
            if (json.getInt("format") != FORMAT) throw IOException("the list of downloads is for a newer Wiki Reader: update the app")
            val listed = json.getJSONArray("books")
            val more = json.optJSONArray("more_books")
            val books = (0 until listed.length()).map(listed::getJSONObject) +
                (0 until (more?.length() ?: 0)).map { more!!.getJSONObject(it) }
            Catalog(books.map { book ->
                fun remotes(key: String): List<Remote> {
                    val files = book.optJSONArray(key) ?: return emptyList()
                    return (0 until files.length()).map { j ->
                        val file = files.getJSONObject(j)
                        Remote(file.getString("name"), file.getString("url"), file.getLong("size"), file.getString("sha256")).also {
                            if (!NAME.matches(it.name) || !it.url.startsWith("https://") || it.size <= 0 || !SHA256.matches(it.sha256)) {
                                throw IOException("the list of downloads names a file this app cannot take: ${it.name}")
                            }
                        }
                    }
                }
                if (!book.has("files")) throw IOException("the list of downloads has no files for ${book.optString("title")}")
                val (zims, others) = remotes("files").partition { it.name.endsWith(".zim") }
                Book(
                    book.getString("id"),
                    book.getString("title"),
                    book.optString("about"),
                    others + remotes("extras") + zims,
                ).also {
                    if (it.files.none { file -> file.name.endsWith(".zim") }) {
                        throw IOException("the list of downloads has no .zim file for ${it.title}")
                    }
                }
            })
        } catch (e: JSONException) {
            throw IOException("the list of downloads could not be read (${e.message})")
        }

        private val NAME = Regex("[A-Za-z0-9][A-Za-z0-9_.-]*\\.zim(\\.idx|\\.words|\\.places)?")
        private val SHA256 = Regex("[0-9a-f]{64}")
    }
}

/** HTTPS requests, following redirects: Kiwix sends each download to a mirror, GitHub to its file store. */
object Http {
    fun open(url: String, from: Long = 0): HttpURLConnection =
        (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 30_000
            readTimeout = 60_000
            instanceFollowRedirects = true
            setRequestProperty("User-Agent", "WikiReader (Android)")
            if (from > 0) setRequestProperty("Range", "bytes=$from-")
        }
}

/**
 * Which wiki a book is, from the start of its file's name or its id (`wikivoyage_en_all_nopic`):
 * the project and the language. Every size of a wiki, with pictures or without, has the same
 * articles at the same paths, so they share the reading history; another wiki keeps its own. The
 * iOS app has the same (Catalog.swift).
 */
data class Wiki(val project: String, val language: String) {
    /** "wikivoyage_en", as the reading history marks what belongs to it. */
    val id: String get() = "${project}_$language"

    /** "Wikivoyage", for the reader. */
    val name: String get() = NAMES[project] ?: project.replaceFirstChar { it.uppercaseChar() }

    /** "Wikivoyage, the travel guide": the wiki, and what it is to a reader who has not met it. */
    val heading: String get() = KINDS[project]?.let { "$name, $it" } ?: name

    companion object {
        /**
         * English Wikipedia: what the app read before there were others, and so the wiki of
         * history kept without one, and of a file not named the way Kiwix names them.
         */
        val WIKIPEDIA = Wiki("wikipedia", "en")

        /** Nil for a name that does not start `<project>_<language>_`. */
        fun of(name: String): Wiki? {
            val parts = name.split("_")
            if (parts.size < 3 || parts[0].isEmpty() || !parts[0].all(Char::isLetter)) return null
            if (parts[1].isEmpty() || !parts[1].all { it.isLetter() || it == '-' }) return null
            return Wiki(parts[0], parts[1])
        }

        /** The wiki of an [id], as the reading history keeps it: English Wikipedia for null. */
        fun ofId(id: String?): Wiki {
            val cut = id?.indexOf('_') ?: -1
            return if (id == null || cut < 0) WIKIPEDIA else Wiki(id.substring(0, cut), id.substring(cut + 1))
        }

        private val NAMES = mapOf("wikipedia" to "Wikipedia", "wikivoyage" to "Wikivoyage", "wiktionary" to "Wiktionary")
        private val KINDS = mapOf("wikipedia" to "the encyclopedia", "wikivoyage" to "the travel guide", "wiktionary" to "the dictionary")
    }
}

/**
 * A Kiwix file name, `<book>_<flavor>_<year>-<month>.zim`, taken apart: [book] is the size it is
 * ("wikipedia_en_all_nopic", as the catalog's ids are), [date] the snapshot ("2026-09").
 */
class Snapshot(val book: String, val date: String) {
    /** "September 2026". */
    val month: String
        get() {
            val (year, number) = date.split("-")
            return "${MONTHS[number.toInt() - 1]} $year"
        }

    companion object {
        private val NAME = Regex("(.+)_([0-9]{4}-(0[1-9]|1[0-2]))\\.zim")
        private val MONTHS = listOf(
            "January", "February", "March", "April", "May", "June",
            "July", "August", "September", "October", "November", "December",
        )

        fun of(name: String): Snapshot? = NAME.matchEntire(name)?.let { Snapshot(it.groupValues[1], it.groupValues[2]) }
    }
}
