package dev.offlinewiki.reader

import android.content.Context
import wikireader.core.PlaceIndex
import wikireader.core.TextIndex
import wikireader.core.TitleIndex
import wikireader.core.ZimFile
import java.nio.channels.ClosedChannelException
import java.util.Random

/**
 * The book's file in the reader's [Folder] (a Wikipedia, Wikivoyage or Wiktionary) and, if it can be
 * used, the title index built for it.
 *
 * The files are kept open only while the app is on screen. An open file keeps its space on the
 * disk even after it is deleted, so a reader that held on to Wikipedia in the background would
 * stop `wiki.sh update` from replacing it: the old snapshot would be gone from the folder with its
 * 53 GB still taken. [release] lets go when the app leaves the screen and [hold] takes hold again
 * when it returns; anything read in between opens the files for just that read.
 */
class Library private constructor(private val folder: Folder, private val doc: Folder.Doc, private val stamp: String) {
    /** The book's file name. */
    val name: String get() = doc.name

    /** Which wiki this is, from its file's name (`wikivoyage_en_...`); null if the name does not say. */
    val wiki: Wiki? get() = Wiki.of(name)

    /** What the reader is told this is: "Wikivoyage". A file named otherwise is taken for Wikipedia. */
    val wikiName: String get() = wiki?.name ?: "Wikipedia"

    /** The wiki whose reading history goes with this file: one named otherwise has Wikipedia's. */
    val historyWiki: Wiki get() = wiki ?: Wiki.WIKIPEDIA

    private val random = Random()
    private val gate = Any()
    private var files: Files? = null // guarded by gate, like the two below
    private var readers = 0          // reads in progress
    private var holds = 0            // screens that want the files kept open between reads

    /** Why titles cannot be searched, in words for the reader; null when they can. */
    @Volatile
    var indexProblem: String? = null
        private set

    /** An article the reader can open. [foundAs] is the other name that matched, when it was not the title. */
    class Article(val title: String, val path: String, val foundAs: String? = null)

    class Item(val mimeType: String, val bytes: ByteArray)

    /**
     * The open files. [words] and [places], for searching inside articles and for Nearby, are
     * optional, and used only if they were built for this file.
     */
    private class Files(
        val zim: ZimFile,
        val index: TitleIndex?,
        val indexProblem: String?,
        val words: TextIndex? = null,
        val places: PlaceIndex? = null,
    ) {
        fun close() {
            runCatching { zim.close() }
            runCatching { index?.close() }
            runCatching { words?.close() }
            runCatching { places?.close() }
        }
    }

    /** Runs [block] with the files open, opening them first if they are not. */
    private inline fun <T> read(block: (Files) -> T): T {
        val open = synchronized(gate) {
            val f = files ?: openFiles(folder, doc).also {
                files = it
                indexProblem = it.indexProblem
            }
            readers++
            f
        }
        try {
            return block(open)
        } catch (e: ClosedChannelException) {
            // Something closed the file under this read. Forget it, so that the next read opens it afresh.
            synchronized(gate) { if (files === open) close() }
            throw e
        } finally {
            synchronized(gate) { if (--readers == 0 && holds == 0) close() }
        }
    }

    private fun close() {
        files?.close()
        files = null
    }

    /** Keeps the files open between reads from now on. Each call is undone by one [release]. */
    fun hold() {
        synchronized(gate) { holds++ }
    }

    /** Closes the files as soon as nothing is reading them, unless another [hold] is in force. */
    fun release() {
        synchronized(gate) {
            if (holds > 0) holds--
            if (holds == 0 && readers == 0) close()
        }
    }

    /** Lets go for good, whoever holds it: the files have changed and another library takes over. */
    private fun retire() {
        synchronized(gate) {
            holds = 0
            if (readers == 0) close()
        }
    }

    /** [cancelled] lets a search that the next keystroke has made pointless stop early. */
    fun search(query: String, limit: Int, cancelled: () -> Boolean): List<Article> = read { f ->
        f.index?.search(query, limit, cancelled)?.map { article(f.zim, it) } ?: emptyList()
    }

    private fun article(zim: ZimFile, hit: TitleIndex.Hit): Article {
        val target = zim.entry(hit.targetIndex)
        if (hit.entryIndex == hit.targetIndex) return Article(target.title, target.path)
        return Article(target.title, target.path, foundAs = zim.entry(hit.entryIndex).title)
    }

    fun randomArticle(): Article? = read { f -> f.index?.randomArticle(random)?.let { article(f.zim, it) } }

    /** Whether this copy can be searched by the words of its articles: their index is beside it. */
    val hasWords: Boolean get() = runCatching { read { it.words != null } }.getOrDefault(false)

    /** Whether this copy knows where its articles are: their places are beside it, and hold some. (A dictionary's hold none.) */
    val hasPlaces: Boolean get() = runCatching { read { (it.places?.count ?: 0) > 0 } }.getOrDefault(false)

    /** Up to [limit] articles whose title and opening paragraphs hold every word of [query], best first. */
    fun searchWords(query: String, limit: Int, cancelled: () -> Boolean): List<Article> = read { f ->
        f.words?.search(query, limit, cancelled)?.map { entry -> f.zim.entry(entry).let { Article(it.title, it.path) } } ?: emptyList()
    }

    /** An article near where the reader is, [meters] away. */
    class Nearby(val article: Article, val meters: Double)

    /** Up to [limit] articles nearest the place, nearest first, within 200 km. */
    fun nearby(latitude: Double, longitude: Double, limit: Int): List<Nearby> = read { f ->
        f.places?.nearest(latitude, longitude, limit)?.map { p ->
            Nearby(f.zim.entry(p.entryIndex).let { Article(it.title, it.path) }, p.meters)
        } ?: emptyList()
    }

    /** Where an article path really leads once redirects are followed; null if this copy lacks it. */
    fun resolvePath(path: String): String? = read { f -> f.zim.find('C', path)?.let(f.zim::resolve)?.path }

    /** An article or one of its stylesheets, by path. */
    fun item(path: String): Item? = read { f ->
        val entry = f.zim.find('C', path)?.let(f.zim::resolve) ?: return@read null
        Item(f.zim.mimeType(entry), f.zim.content(entry))
    }

    companion object {
        @Volatile
        private var current: Library? = null

        /**
         * The book in the reader's folder to read, opened and held; null if there is none, or no
         * folder yet. While the files there are the ones it was last opened for, this is the same
         * library as before.
         */
        fun open(context: Context): Library? {
            val folder = Folder.chosen(context)
            val doc = folder?.let { findZim(it, chosen(context)) }
            val stamp = doc?.let { stampOf(folder, it) }
            current?.let {
                if (it.stamp == stamp) return it.also(Library::hold)
                it.retire()
            }
            current = null
            if (folder == null || doc == null || stamp == null) return null
            val library = Library(folder, doc, stamp)
            library.hold()
            library.read { } // opened here, so that a file that cannot be opened is reported here
            return library.also { current = it }
        }

        /**
         * Whether the files in the folder are no longer the ones [open] last found: a newer
         * snapshot or its index was copied over or downloaded, or Wikipedia was removed.
         */
        fun changed(context: Context): Boolean {
            val library = current ?: return false
            val folder = Folder.chosen(context) ?: return true
            return library.stamp != findZim(folder, chosen(context))?.let { stampOf(folder, it) }
        }

        /**
         * Reads [book] (`Snapshot.book`, as the catalog's ids are) from now on, in place of the
         * biggest, for as long as it is here: the downloads screen's Open.
         */
        fun choose(context: Context, book: String) {
            prefs(context).edit().putString(CHOSEN, book).apply()
        }

        /** Forgets that [book] was chosen, when it is deleted: downloaded again, it is one more book, not the reader's choice. */
        fun forget(context: Context, book: String) {
            if (chosen(context) == book) prefs(context).edit().remove(CHOSEN).apply()
        }

        private fun chosen(context: Context): String? = prefs(context).getString(CHOSEN, null)

        private fun prefs(context: Context) = context.getSharedPreferences("library", Context.MODE_PRIVATE)

        private const val CHOSEN = "book"

        private fun openFiles(folder: Folder, doc: Folder.Doc): Files {
            val zim = ZimFile(folder.channel(doc), doc.name)
            val indexName = doc.name + ".idx"
            val indexDoc = folder.find(indexName)
                ?: return Files(zim, null, "No search index found next to ${doc.name}. Download it again from Downloads, or copy its .idx file into ${folder.name}.")
            val index = try {
                TitleIndex(folder.channel(indexDoc), indexName)
            } catch (e: Exception) {
                return Files(zim, null, "Titles cannot be searched: ${e.message ?: e}.")
            }
            if (!index.zimUuid.contentEquals(zim.uuid)) { // an index built for another file would mislead
                index.close()
                return Files(zim, null, "Titles cannot be searched: $indexName was built for a different file. Download it again from Downloads.")
            }
            fun <T : java.io.Closeable> extra(suffix: String, open: (java.nio.channels.FileChannel, String) -> T, uuid: (T) -> ByteArray): T? {
                val found = folder.find(doc.name + suffix) ?: return null
                val opened = runCatching { open(folder.channel(found), found.name) }.getOrNull() ?: return null
                if (uuid(opened).contentEquals(zim.uuid)) return opened
                opened.close()
                return null
            }
            return Files(
                zim, index, null,
                extra(".words", ::TextIndex) { it.zimUuid },
                extra(".places", ::PlaceIndex) { it.zimUuid },
            )
        }

        /**
         * Tells one state of the files from another: which file, and the size and date of it, its
         * index, and its words and places, so that any of them arriving later is noticed.
         */
        private fun stampOf(folder: Folder, zim: Folder.Doc): String {
            val docs = folder.list().associateBy { it.name } // one listing, not one per file
            return listOf(zim, docs[zim.name + ".idx"], docs[zim.name + ".words"], docs[zim.name + ".places"])
                .joinToString("|") { "${it?.name}:${it?.size}:${it?.modified}" }
        }

        /**
         * Prefers a file that has its index. Of each book only its newest snapshot counts, so that
         * an older copy left beside an update is not read instead, even when it is bigger. Of what
         * is left, the book the reader chose ([choose]) while it is here, and otherwise a Wikipedia
         * before a Wikivoyage or Wiktionary, then the biggest: the fullest Wikipedia.
         */
        private fun findZim(folder: Folder, chosen: String?): Folder.Doc? {
            val docs = folder.list()
            val names = docs.mapTo(HashSet()) { it.name }
            val zims = docs.filter { it.name.endsWith(".zim") }
            val indexed = zims.filter { (it.name + ".idx") in names }.ifEmpty { zims }
            val newest = indexed.groupBy { Snapshot.of(it.name)?.book ?: it.name }.values
                .map { snapshots -> snapshots.maxBy { Snapshot.of(it.name)?.date ?: "" } }
            fun isWikipedia(doc: Folder.Doc) = (Wiki.of(doc.name)?.project ?: "wikipedia") == "wikipedia"
            return newest.firstOrNull { chosen != null && Snapshot.of(it.name)?.book == chosen }
                ?: newest.filter(::isWikipedia).maxByOrNull { it.size }
                ?: newest.maxByOrNull { it.size }
        }
    }
}
