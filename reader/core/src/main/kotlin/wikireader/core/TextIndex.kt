package wikireader.core

import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.nio.file.StandardOpenOption

/**
 * The article text index that sits next to a ZIM file (`<name>.zim.words`): the words of each
 * article's title and opening paragraphs, for finding articles by what they say rather than by
 * their title. The indexer reads the articles; the apps only search the words.
 *
 * The articles it holds ("docs") are numbered by rank, best first. Each word, normalized as titles
 * are (`SearchText.normalize`), has the list of docs it is in, in order. A search wants every word
 * of the query but the stop words, so it walks their lists together, and the first docs they all
 * share are the best-ranked matches: it can stop as soon as it has enough.
 *
 * File layout (little-endian):
 *   header   96 bytes: "WRWD", version, ZIM uuid, doc count D, word count W, section positions
 *   docs     D x u32: each doc's ZIM entry index, best first
 *   words    (W + 1) x u32: where each word starts in the text; the last is the text's size
 *   text     the words in UTF-8, back to back, sorted by their bytes
 *   lists    (W + 1) x u32: where each word's list starts in the postings; the last is their size
 *   postings per word, its docs as unsigned LEB128 numbers: the first doc, then each gap to the next
 */
class TextIndex(private val channel: FileChannel, private val name: String) : Closeable {
    /** [channel] is open for reading, and becomes this index's to close; [name] is for messages. */
    constructor(file: File) : this(FileChannel.open(file.toPath(), StandardOpenOption.READ), file.name)

    val zimUuid: ByteArray
    val docCount: Int
    val wordCount: Int
    private val docs: ByteBuffer
    private val wordStarts: ByteBuffer
    private val text: ByteBuffer
    private val listStarts: ByteBuffer
    private val postings: ByteBuffer

    init {
        try {
            val h = ByteBuffer.allocate(HEADER_SIZE).order(ByteOrder.LITTLE_ENDIAN)
            while (h.hasRemaining()) if (channel.read(h, h.position().toLong()) < 0) break
            require(!h.hasRemaining() && h.getInt(0) == MAGIC) { "$name is not an article text index" }
            val version = h.getInt(4)
            require(version == VERSION) {
                if (version > VERSION) "$name is a newer kind of article text index (version $version) than this reader knows (version $VERSION); install the newer reader"
                else "$name is an older kind of article text index (version $version) than this reader needs (version $VERSION); build it again"
            }
            zimUuid = ByteArray(16).also { h.position(8); h.get(it) }
            docCount = h.getInt(24)
            wordCount = h.getInt(28)
            require(docCount >= 0 && wordCount >= 0) { "$name is too large for this reader" }
            val size = channel.size()
            fun section(pos: Long, length: Long): ByteBuffer {
                require(pos >= 0 && length >= 0 && pos <= size - length) { "$name is cut short; copy it again" }
                return channel.map(FileChannel.MapMode.READ_ONLY, pos, length).order(ByteOrder.LITTLE_ENDIAN)
            }
            docs = section(h.getLong(32), 4L * docCount)
            wordStarts = section(h.getLong(40), 4L * (wordCount + 1))
            text = section(h.getLong(48), h.getLong(56))
            listStarts = section(h.getLong(64), 4L * (wordCount + 1))
            postings = section(h.getLong(72), h.getLong(80))
        } catch (e: Throwable) {
            channel.close()
            throw e
        }
    }

    override fun close() = channel.close()

    /** The ZIM entry index of each of up to [limit] articles that hold every word of [query], best first. */
    fun search(query: String, limit: Int, cancelled: () -> Boolean = { false }): List<Int> {
        val words = SearchText.normalize(query).split(' ').filter { it.isNotEmpty() && it !in SearchText.STOP_WORDS }.distinct()
        if (words.isEmpty() || limit <= 0) return emptyList()
        val lists = words.map { word -> find(word.toByteArray(Charsets.UTF_8))?.let(::Cursor) ?: return emptyList() }
            .sortedBy { it.length }
        // The shortest list leads; the others catch up with it, and when one passes it, it jumps
        // ahead to there. Any list that ends ends the search.
        val first = lists[0]
        val others = lists.drop(1)
        val found = ArrayList<Int>(minOf(limit, 64))
        var doc = first.next() ?: return found
        var steps = 0
        while (found.size < limit) {
            var agreed = true
            for (other in others) {
                val reached = other.reach(doc)
                if (reached < 0) return found
                if (reached > doc) {
                    doc = first.reach(reached)
                    if (doc < 0) return found
                    agreed = false
                    break
                }
            }
            if (agreed) {
                found += docs.getInt(doc * 4)
                doc = first.next() ?: return found
            }
            if (++steps % 4096 == 0 && cancelled()) break
        }
        return found
    }

    /** The word's number, if the index holds it. */
    private fun find(word: ByteArray): Int? {
        var lo = 0
        var hi = wordCount
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            val c = compareWord(mid, word)
            if (c == 0) return mid
            if (c < 0) lo = mid + 1 else hi = mid
        }
        return null
    }

    private fun compareWord(n: Int, word: ByteArray): Int {
        val from = wordStarts.getInt(n * 4)
        val to = wordStarts.getInt(n * 4 + 4)
        for (i in 0 until minOf(to - from, word.size)) {
            val d = (text.get(from + i).toInt() and 0xFF) - (word[i].toInt() and 0xFF)
            if (d != 0) return d
        }
        return (to - from) - word.size
    }

    /** Reads one word's list of docs in order. */
    private inner class Cursor(word: Int) {
        private var at = listStarts.getInt(word * 4)
        private val end = listStarts.getInt(word * 4 + 4)
        val length = end - at
        private var doc = -1

        /** The next doc, or null at the end. */
        fun next(): Int? {
            if (at >= end) return null
            var value = 0
            var shift = 0
            while (true) {
                val b = postings.get(at++).toInt()
                value = value or ((b and 0x7F) shl shift)
                if (b and 0x80 == 0) break
                shift += 7
            }
            doc = if (doc < 0) value else doc + value
            return doc
        }

        /** Moves on to the first doc at or after [target]; the doc it stops at, or -1 at the end. */
        fun reach(target: Int): Int {
            while (doc < target) if (next() == null) return -1
            return doc
        }
    }

    companion object {
        const val MAGIC = 0x44575257 // "WRWD"
        const val VERSION = 1
        const val HEADER_SIZE = 96

        /** The index file that belongs to a ZIM file. */
        fun fileFor(zim: File) = File(zim.path + ".words")
    }
}
