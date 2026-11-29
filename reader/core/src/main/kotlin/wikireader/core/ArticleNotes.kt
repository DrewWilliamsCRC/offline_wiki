package wikireader.core

/**
 * Finds a footnote's text in an article, for showing it over the article when its mark ([12]) is
 * tapped, rather than jumping to the references at the end.
 *
 * MediaWiki writes each note as `<li id="cite_note-…">`, holding a back-link to each place that
 * cites it (`<span class="mw-cite-backlink">`, the ^ and its letters) and the note itself
 * (`<span class="reference-text">`). The note's HTML is returned without the back-links, and
 * without the `<style>` and `<link>` elements templates put inside it, which a note shown on its
 * own does not want. Like [ArticleSections], this scans the bytes rather than decoding the whole
 * article. Only the Android app uses it: the iOS app reads the note from the page with a script.
 */
object ArticleNotes {
    /** The HTML of the note whose element has [id] (`cite_note-Smith-3`); null if there is none. */
    fun find(html: ByteArray, id: String): String? {
        // An id holding "&" is written "&amp;" in the attribute, but reaches us decoded.
        val candidates = listOf(id, id.replace("&", "&amp;")).distinct()
        val at = candidates.map { find(html, "id=\"$it\"".toByteArray(), 0, html.size) }.firstOrNull { it >= 0 } ?: return null
        // The note is the first reference-text after the id, before the next note begins. (Not
        // before the first </li>: a note can hold a list of its own.)
        val end = find(html, NOTE_ID, at + 1, html.size).let { if (it < 0) html.size else it }
        val marker = referenceText(html, at, end)
        if (marker < 0) return null
        val open = lastIndexOf(html, LT, marker)
        if (open < at) return null
        val name = tagName(html, open + 1)
        if (name.isEmpty()) return null
        val start = find(html, GT, marker, end).takeIf { it >= 0 }?.plus(1) ?: return null
        val close = matchingClose(html, name, start, html.size) ?: return null
        val inner = String(html, start, close - start, Charsets.UTF_8)
        return inner.replace(STYLE, "").replace(LINK, "").trim().takeIf { it.isNotEmpty() }
    }

    /**
     * Where the first `reference-text` class name in [from]..[to] is: a whole class name inside a
     * tag, as written by older builds (`class="reference-text"`) and newer ones (`class="mw-reference-text
     * reference-text"`), and not the same letters in an id (`id="mw-reference-text-cite_note-…"`).
     */
    private fun referenceText(html: ByteArray, from: Int, to: Int): Int {
        var at = from
        while (true) {
            val hit = find(html, REFERENCE_TEXT, at, to)
            if (hit < 0) return -1
            at = hit + REFERENCE_TEXT.size
            val before = html[hit - 1]
            val after = if (at < html.size) html[at] else 0
            if ((before != '"'.code.toByte() && before != ' '.code.toByte()) || (after != '"'.code.toByte() && after != ' '.code.toByte())) continue
            // Inside a tag's class attribute: the last `class="` before it, with no quote between.
            val attr = lastIndexOf(html, CLASS_ATTR, hit)
            val tagStart = lastIndexOf(html, LT, hit)
            if (attr < 0 || attr < tagStart || find(html, QUOTE, attr + CLASS_ATTR.size, hit) >= 0) continue
            return hit
        }
    }

    /** The ids of the notes an article's footnote marks lead to, in the order they first appear. */
    fun linked(html: ByteArray): List<String> {
        val ids = LinkedHashSet<String>()
        var at = 0
        while (true) {
            val href = find(html, HREF_NOTE, at, html.size)
            if (href < 0) break
            val start = href + HREF_NOTE.size - "cite_note-".length
            val end = find(html, QUOTE, start, html.size)
            if (end < 0) break
            ids += String(html, start, end - start, Charsets.UTF_8)
            at = end
        }
        return ids.toList()
    }

    /** Where the `</name>` closing the element opened just before [from] is, counting nested ones. */
    private fun matchingClose(html: ByteArray, name: String, from: Int, to: Int): Int? {
        val opening = "<$name".toByteArray()
        val closing = "</$name>".toByteArray()
        var depth = 1
        var at = from
        while (at < to) {
            val nextClose = find(html, closing, at, to)
            if (nextClose < 0) return null
            var nextOpen = find(html, opening, at, nextClose)
            while (nextOpen >= 0) {
                // "<span" must be a whole tag name, not the start of "<spanner".
                if (nextOpen + opening.size < html.size && isNameEnd(html[nextOpen + opening.size])) depth++
                nextOpen = find(html, opening, nextOpen + opening.size, nextClose)
            }
            depth--
            if (depth == 0) return nextClose
            at = nextClose + closing.size
        }
        return null
    }

    private fun tagName(html: ByteArray, from: Int): String {
        var end = from
        while (end < html.size && (html[end].toInt().toChar().isLetterOrDigit())) end++
        return String(html, from, end - from, Charsets.US_ASCII)
    }

    private fun isNameEnd(b: Byte): Boolean =
        b == '>'.code.toByte() || b == '/'.code.toByte() || b == ' '.code.toByte() || b == '\t'.code.toByte() ||
            b == '\n'.code.toByte() || b == '\r'.code.toByte()

    private fun find(data: ByteArray, wanted: ByteArray, from: Int, to: Int): Int {
        val last = to - wanted.size
        var i = from
        outer@ while (i <= last) {
            for (k in wanted.indices) if (data[i + k] != wanted[k]) { i++; continue@outer }
            return i
        }
        return -1
    }

    private fun lastIndexOf(data: ByteArray, wanted: ByteArray, before: Int): Int {
        var i = before - wanted.size
        outer@ while (i >= 0) {
            for (k in wanted.indices) if (data[i + k] != wanted[k]) { i--; continue@outer }
            return i
        }
        return -1
    }

    private fun lastIndexOf(data: ByteArray, b: Byte, before: Int): Int {
        var i = before - 1
        while (i >= 0 && data[i] != b) i--
        return i
    }

    private val REFERENCE_TEXT = "reference-text".toByteArray()
    private val CLASS_ATTR = "class=\"".toByteArray()
    private val HREF_NOTE = "href=\"#cite_note-".toByteArray()
    private val NOTE_ID = "id=\"cite_note-".toByteArray()
    private const val LT = '<'.code.toByte()
    private val GT = ">".toByteArray()
    private val QUOTE = "\"".toByteArray()
    private val STYLE = Regex("<style\\b.*?</style>", RegexOption.DOT_MATCHES_ALL)
    private val LINK = Regex("<link\\b[^>]*>")
}
