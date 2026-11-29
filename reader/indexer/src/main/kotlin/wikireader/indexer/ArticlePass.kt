package wikireader.indexer

import wikireader.core.ZimFile
import java.util.stream.IntStream

/**
 * One pass over every article's HTML, a cluster at a time and clusters in parallel: what the title
 * index does not need, and the article text index and the places index do.
 */
object ArticlePass {
    /**
     * Calls [visit] for each article (an HTML entry that is not a redirect) in namespace C, with its
     * entry index and its bytes. [visit] is called from several threads at once.
     */
    fun run(zim: ZimFile, visit: (entry: Int, bytes: ByteArray, from: Int, to: Int) -> Unit) {
        val first = zim.namespaceStart('C')
        val end = zim.namespaceStart('D')
        // Which entry each item of each cluster is, for the clusters that hold articles.
        val byCluster = HashMap<Int, IntArray>()
        zim.scanEntries(first, end) { e ->
            if (zim.isHtml(e)) {
                val slots = byCluster[e.cluster]
                if (slots == null || slots.size <= e.blob) {
                    val grown = IntArray(maxOf(e.blob + 1, (slots?.size ?: 0) * 2)) { -1 }
                    slots?.copyInto(grown)
                    byCluster[e.cluster] = grown
                }
                byCluster[e.cluster]!![e.blob] = e.index
            }
        }
        val clusters = byCluster.keys.toIntArray().also { it.sort() }
        IntStream.range(0, clusters.size).parallel().forEach { n ->
            val c = clusters[n]
            val slots = byCluster[c]!!
            zim.eachItem(c) { blob, bytes, from, to ->
                val entry = slots.getOrElse(blob) { -1 }
                if (entry >= 0) visit(entry, bytes, from, to)
            }
        }
    }
}

/** What the pass reads out of an article's HTML. */
object ArticleText {
    private val GEO = "<span class=\"geo\">".toByteArray()
    private val PAGE_GEO = "\"wgCoordinates\":{\"lat\":".toByteArray()

    /**
     * The article's own coordinates, in decimal degrees. Newer builds give a page's primary ones in
     * its settings (`"wgCoordinates":{"lat":48.856,"lon":2.351}`, which Wikivoyage has too); older
     * ones only in the page, where the first `<span class="geo">48.8567; 2.3522</span>` (Wikipedia's
     * coordinate templates) is taken. Null if there is neither, or it does not read as a place.
     */
    fun coordinates(bytes: ByteArray, from: Int, to: Int): Pair<Double, Double>? {
        val page = indexOf(bytes, PAGE_GEO, from, to)
        if (page >= 0) {
            val text = text(bytes, page + PAGE_GEO.size, to, '}')
            val lat = text.substringBefore(',').toDoubleOrNull()
            val lon = text.substringAfter("\"lon\":", "").toDoubleOrNull()
            if (lat != null && lon != null) return place(lat, lon)
        }
        val at = indexOf(bytes, GEO, from, to)
        if (at < 0) return null
        val parts = text(bytes, at + GEO.size, to, '<').split(';')
        if (parts.size != 2) return null
        return place(parts[0].trim().toDoubleOrNull() ?: return null, parts[1].trim().toDoubleOrNull() ?: return null)
    }

    private fun place(lat: Double, lon: Double): Pair<Double, Double>? =
        if (lat in -90.0..90.0 && lon in -180.0..180.0) Pair(lat, lon) else null

    /** At most 64 bytes from [start], up to [stop]. */
    private fun text(bytes: ByteArray, start: Int, to: Int, stop: Char): String {
        var end = start
        while (end < to && end - start < 64 && bytes[end] != stop.code.toByte()) end++
        return String(bytes, start, end - start, Charsets.UTF_8)
    }

    /**
     * The text of the article's opening paragraphs, up to [maxWords] words: the `<p>` elements from
     * the first with real text, tags taken out, footnote marks and styles left out.
     */
    fun opening(bytes: ByteArray, from: Int, to: Int, maxWords: Int): String {
        val out = StringBuilder()
        var words = 0
        var p = from
        while (words < maxWords) {
            val open = indexOf(bytes, P_OPEN, p, to)
            if (open < 0) break
            val tagEnd = indexOf(bytes, GT, open, to)
            if (tagEnd < 0) break
            val close = indexOf(bytes, P_CLOSE, tagEnd, to)
            if (close < 0) break
            val text = plain(bytes, tagEnd + 1, close)
            p = close + P_CLOSE.size
            if (text.count(Char::isLetterOrDigit) < 20) continue // empty, or a stray coordinate line
            for (word in text.split(' ')) {
                if (word.isEmpty()) continue
                if (words++ == maxWords) break
                if (out.isNotEmpty()) out.append(' ')
                out.append(word)
            }
        }
        return out.toString()
    }

    /** Text without its tags, and without what `<sup>` (footnote marks) and `<style>` hold. */
    private fun plain(bytes: ByteArray, from: Int, to: Int): String {
        val s = String(bytes, from, to - from, Charsets.UTF_8)
        val out = StringBuilder(s.length)
        var i = 0
        var skipping: String? = null // the closing tag that ends a skipped element
        while (i < s.length) {
            val c = s[i]
            if (c == '<') {
                val end = s.indexOf('>', i)
                if (end < 0) break
                val tag = s.substring(i + 1, end)
                if (skipping != null) {
                    if (tag.startsWith(skipping)) skipping = null
                } else if (tag.startsWith("sup") || tag.startsWith("style")) {
                    skipping = "/" + tag.takeWhile(Char::isLetter)
                }
                i = end + 1
                continue
            }
            if (skipping == null) out.append(if (c == '\n') ' ' else c)
            i++
        }
        return out.toString().replace("&amp;", "&").replace("&nbsp;", " ").replace(Regex("&#?[a-zA-Z0-9]+;"), " ").trim()
    }

    private val P_OPEN = "<p".toByteArray()
    private val P_CLOSE = "</p>".toByteArray()
    private val GT = ">".toByteArray()

    private fun indexOf(bytes: ByteArray, what: ByteArray, from: Int, to: Int): Int {
        var i = from
        val last = to - what.size
        outer@ while (i <= last) {
            for (k in what.indices) if (bytes[i + k] != what[k]) { i++; continue@outer }
            // "<p" must be the paragraph tag itself, not <pre> or <param>.
            if (what === P_OPEN && i + 2 < to && bytes[i + 2] != '>'.code.toByte() && bytes[i + 2] != ' '.code.toByte()) { i++; continue }
            return i
        }
        return -1
    }
}
