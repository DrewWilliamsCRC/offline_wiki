package wikireader.indexer

import wikireader.core.SearchText
import wikireader.core.TextIndex
import wikireader.core.TitleIndex
import java.io.BufferedOutputStream
import java.io.File
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * Writes the article text index ([TextIndex] has the layout) from each article's title and opening
 * paragraphs, which [ArticlePass] reads. [add] is called from several threads at once.
 *
 * The docs are the articles with something to read (ranked at least [TitleIndex.MIN_ARTICLE_RANK]:
 * not the pages that only forward to another), numbered best first by [ranks] (from the title
 * index, by ZIM entry). Memory: one small array of word numbers per doc, then one array of every
 * (word, doc) pair, which for all of Wikipedia is a few gigabytes.
 */
class TextIndexBuilder(ranks: IntArray, private val log: (String) -> Unit) {
    private val entryOfDoc: IntArray
    private val docOfEntry: IntArray
    private val numbers = ConcurrentHashMap<String, Int>(1 shl 20)
    private val nextNumber = AtomicInteger()
    private val wordsOfDoc: Array<IntArray?>

    init {
        val articles = ranks.indices.filter { ranks[it] >= TitleIndex.MIN_ARTICLE_RANK }
        entryOfDoc = articles.sortedWith(compareByDescending<Int> { ranks[it] }.thenBy { it }).toIntArray()
        docOfEntry = IntArray(ranks.size) { -1 }
        for ((doc, entry) in entryOfDoc.withIndex()) docOfEntry[entry] = doc
        wordsOfDoc = arrayOfNulls(entryOfDoc.size)
    }

    /** Whether [entry] is one of the articles this index holds. */
    fun wants(entry: Int): Boolean = entry in docOfEntry.indices && docOfEntry[entry] >= 0

    /** An article's title and opening text. */
    fun add(entry: Int, title: String, opening: String) {
        val doc = docOfEntry.getOrElse(entry) { -1 }
        if (doc < 0) return
        val words = LinkedHashSet<String>()
        for (text in arrayOf(title, opening)) {
            for (word in SearchText.normalize(text).split(' ')) {
                if (word.isNotEmpty() && word.length <= MAX_WORD && word !in SearchText.STOP_WORDS) words += word
            }
        }
        wordsOfDoc[doc] = IntArray(words.size).also { out ->
            for ((i, word) in words.withIndex()) out[i] = numbers.computeIfAbsent(word) { nextNumber.getAndIncrement() }
        }
    }

    /** Writes the index to [out] (through a temporary file beside it, flushed to disk before it takes the name). */
    fun write(out: File, zimUuid: ByteArray) {
        val wordCount = nextNumber.get()
        // Each word's place in the file: sorted by its bytes.
        val words = arrayOfNulls<ByteArray>(wordCount)
        for ((word, n) in numbers) words[n] = word.toByteArray(Charsets.UTF_8)
        numbers.clear()
        log("sorting $wordCount words")
        val sorted = (0 until wordCount).sortedWith { a, b -> compareBytes(words[a]!!, words[b]!!) }.toIntArray()

        // Every (word, doc) pair, grouped by word; filled in doc order, so each word's docs are in order.
        val counts = IntArray(wordCount + 1)
        var pairs = 0L
        for (list in wordsOfDoc) if (list != null) { for (w in list) counts[w + 1]++; pairs += list.size }
        check(pairs <= Int.MAX_VALUE) { "too many words for one index: $pairs" }
        for (w in 0 until wordCount) counts[w + 1] += counts[w]
        val starts = counts.copyOf()
        val docsOfWord = IntArray(pairs.toInt())
        for (doc in wordsOfDoc.indices) {
            val list = wordsOfDoc[doc] ?: continue
            for (w in list) docsOfWord[starts[w]++] = doc
            wordsOfDoc[doc] = null
        }
        log("$pairs pairs of a word and a doc")

        // How many bytes each word's list takes, to place the lists before writing them.
        fun listBytes(w: Int): Long {
            var bytes = 0L
            var previous = -1
            for (i in counts[w] until counts[w + 1]) {
                val doc = docsOfWord[i]
                bytes += leb128Size(if (previous < 0) doc else doc - previous)
                previous = doc
            }
            return bytes
        }
        val listSizes = LongArray(wordCount) { listBytes(sorted[it]) }
        val postingsSize = listSizes.sum()
        val textSize = words.sumOf { it!!.size.toLong() }
        check(postingsSize <= UInt.MAX_VALUE.toLong() && textSize <= UInt.MAX_VALUE.toLong()) { "the index would be too large" }

        val docsPos = TextIndex.HEADER_SIZE.toLong()
        val wordStartsPos = docsPos + 4L * entryOfDoc.size
        val textPos = wordStartsPos + 4L * (wordCount + 1)
        val listStartsPos = textPos + textSize
        val postingsPos = listStartsPos + 4L * (wordCount + 1)

        val tmp = File(out.path + ".tmp")
        tmp.outputStream().use { file ->
            BufferedOutputStream(file, 1 shl 20).use { o ->
                val header = ByteBuffer.allocate(TextIndex.HEADER_SIZE).order(ByteOrder.LITTLE_ENDIAN)
                header.putInt(TextIndex.MAGIC).putInt(TextIndex.VERSION).put(zimUuid).putInt(entryOfDoc.size).putInt(wordCount)
                header.putLong(docsPos).putLong(wordStartsPos).putLong(textPos).putLong(textSize)
                header.putLong(listStartsPos).putLong(postingsPos).putLong(postingsSize)
                o.write(header.array())
                val four = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN)
                fun u32(v: Long) { four.clear(); four.putInt(v.toInt()); o.write(four.array()) }
                for (entry in entryOfDoc) u32(entry.toLong())
                var at = 0L
                for (w in sorted) { u32(at); at += words[w]!!.size }
                u32(at)
                for (w in sorted) o.write(words[w]!!)
                at = 0L
                for (i in 0 until wordCount) { u32(at); at += listSizes[i] }
                u32(at)
                for (w in sorted) {
                    var previous = -1
                    for (i in counts[w] until counts[w + 1]) {
                        val doc = docsOfWord[i]
                        writeLeb128(o, if (previous < 0) doc else doc - previous)
                        previous = doc
                    }
                }
                o.flush()
                file.fd.sync()
            }
        }
        check(tmp.renameTo(out)) { "could not move $tmp into place" }
        log("wrote ${out.name}: ${entryOfDoc.size} articles, $wordCount words, ${out.length() / 1_000_000} MB")
    }

    private fun compareBytes(a: ByteArray, b: ByteArray): Int {
        for (i in 0 until minOf(a.size, b.size)) {
            val d = (a[i].toInt() and 0xFF) - (b[i].toInt() and 0xFF)
            if (d != 0) return d
        }
        return a.size - b.size
    }

    private fun leb128Size(value: Int): Int {
        var v = value
        var n = 1
        while (v ushr 7 != 0) { v = v ushr 7; n++ }
        return n
    }

    private fun writeLeb128(o: OutputStream, value: Int) {
        var v = value
        while (v ushr 7 != 0) {
            o.write((v and 0x7F) or 0x80)
            v = v ushr 7
        }
        o.write(v)
    }

    companion object {
        /** Words longer than this are left out: links, formulas and the like, which nobody types. */
        const val MAX_WORD = 40
    }
}
