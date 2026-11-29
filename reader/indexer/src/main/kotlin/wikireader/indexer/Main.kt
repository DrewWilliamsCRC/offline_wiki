package wikireader.indexer

import wikireader.core.ArticleNotes
import wikireader.core.ArticleSections
import wikireader.core.PlaceIndex
import wikireader.core.TextIndex
import wikireader.core.TitleIndex
import wikireader.core.ZimFile
import java.io.File
import kotlin.math.roundToLong
import kotlin.system.exitProcess
import kotlin.system.measureNanoTime

private const val USAGE = """usage:
  build <file.zim> [popular.zim ...]
                               write <file.zim>.idx, the title index the app searches. Articles that
                               also appear in the "popular" files (Kiwix's top-articles builds, most
                               select first) are ranked higher in search results.
  articles <file.zim>          write <file.zim>.words and <file.zim>.places from every article: the
                               words of its title and opening paragraphs, and its coordinates. Reads
                               each article's rank from <file.zim>.idx, so build that first
  search <file.zim> <words>    search the index and print what the app would show
  words <file.zim> <words>     search the articles' words (<file.zim>.words), as the app's "Search
                               inside articles" does
  nearby <file.zim> <lat> <lon>
                               list the articles nearest a place (<file.zim>.places), as the app's
                               Nearby does, with each one's distance in meters
  random <file.zim> [count]    print articles as the app's Random button would pick them
  cat <file.zim> <path>        print an item's content (follows redirects), e.g. cat wiki.zim Photosynthesis
  sections <file.zim> <path>   print an article's section headings as the app's menu lists them:
                               level, id and title, tab-separated
  notes <file.zim> <path>...   print the note each of an article's footnote marks leads to, as the
                               Android app shows it: path, id and the note's text (tags removed),
                               tab-separated, or NOT FOUND
  info <file.zim>              print basic facts about the file"""

fun main(args: Array<String>) {
    if (args.size < 2) fail(USAGE)
    val zimFile = File(args[1])
    if (!zimFile.isFile) fail("no such file: $zimFile")
    try {
        run(args, zimFile)
    } catch (e: Exception) {
        // A file that is damaged, cut short or of the wrong kind: say which, without the stack trace.
        fail("error: ${e.message ?: e}", status = 1)
    }
}

private fun run(args: Array<String>, zimFile: File) {
    ZimFile(zimFile).use { zim ->
        when (args[0]) {
            "build" -> {
                val started = System.nanoTime()
                val popular = args.drop(2).map { articlePaths(File(it)) }
                IndexBuilder(zim, popular) { println("[${(System.nanoTime() - started) / 1_000_000_000}s] $it") }
                    .build(TitleIndex.fileFor(zimFile))
            }
            "articles" -> {
                val started = System.nanoTime()
                fun log(line: String) = println("[${(System.nanoTime() - started) / 1_000_000_000}s] $line")
                val ranks = index(zim, zimFile).use { it.articleRanks(zim.entryCount) }
                val text = TextIndexBuilder(ranks, ::log)
                val places = PlaceIndexBuilder()
                log("reading every article")
                ArticlePass.run(zim) { entry, bytes, from, to ->
                    ArticleText.coordinates(bytes, from, to)?.let { (lat, lon) -> places.add(entry, lat, lon) }
                    if (text.wants(entry)) text.add(entry, zim.entry(entry).title, ArticleText.opening(bytes, from, to, OPENING_WORDS))
                }
                places.write(PlaceIndex.fileFor(zimFile), zim.uuid)
                log("wrote ${PlaceIndex.fileFor(zimFile).name}: ${places.size} places")
                text.write(TextIndex.fileFor(zimFile), zim.uuid)
            }
            "words" -> words(zim, zimFile, args.drop(2).joinToString(" "))
            "nearby" -> nearby(zim, zimFile, args.getOrNull(2)?.toDoubleOrNull(), args.getOrNull(3)?.toDoubleOrNull())
            "search" -> search(zim, zimFile, args.drop(2).joinToString(" "))
            "random" -> index(zim, zimFile).use { index ->
                val random = java.util.Random()
                repeat(args.getOrNull(2)?.toIntOrNull() ?: 1) {
                    index.randomArticle(random)?.let { println(zim.entry(it.targetIndex).title) }
                }
            }
            "cat" -> {
                val entry = zim.find('C', args.getOrNull(2) ?: fail(USAGE)) ?: fail("not found: ${args[2]}")
                System.out.write(zim.content(zim.resolve(entry)))
                System.out.flush()
            }
            "sections" -> {
                val entry = zim.find('C', args.getOrNull(2) ?: fail(USAGE)) ?: fail("not found: ${args[2]}")
                for (s in ArticleSections.parse(zim.content(zim.resolve(entry)))) println("${s.level}\t${s.id}\t${s.title}")
            }
            "notes" -> for (path in args.drop(2).ifEmpty { fail(USAGE) }) {
                val entry = zim.find('C', path) ?: fail("not found: $path")
                val html = zim.content(zim.resolve(entry))
                for (id in ArticleNotes.linked(html)) {
                    val text = ArticleNotes.find(html, id)?.replace(Regex("<[^>]*>"), "")?.replace(Regex("\\s+"), " ")?.trim()
                    println("$path\t$id\t${text ?: "NOT FOUND"}")
                }
            }
            "info" -> {
                println("entries: ${zim.entryCount}, clusters: ${zim.clusterCount}")
                println("content entries: ${zim.namespaceStart('D') - zim.namespaceStart('C')}")
                zim.find('W', "mainPage")?.let { println("main page: ${zim.resolve(it).path}") }
            }
            else -> fail(USAGE)
        }
    }
}

/** The paths of every article (not redirect) in a ZIM file. */
private fun articlePaths(file: File): Set<String> {
    if (!file.isFile) fail("no such file: $file")
    val paths = HashSet<String>()
    ZimFile(file).use { z -> z.scanEntries(z.namespaceStart('C'), z.namespaceStart('D')) { if (z.isHtml(it)) paths += it.path } }
    return paths
}

/** The title index beside a ZIM file, having checked that it was built for that file. */
private fun index(zim: ZimFile, zimFile: File): TitleIndex =
    TitleIndex(TitleIndex.fileFor(zimFile)).also {
        if (!it.zimUuid.contentEquals(zim.uuid)) {
            it.close()
            fail("the index was built for a different file")
        }
    }

private fun search(zim: ZimFile, zimFile: File, query: String) {
    index(zim, zimFile).use { index ->
        var hits: List<TitleIndex.Hit> = emptyList()
        val nanos = measureNanoTime { hits = index.search(query, 20) }
        for (h in hits) {
            val title = zim.entry(h.entryIndex).title
            println(if (h.entryIndex == h.targetIndex) title else "$title  ->  ${zim.entry(h.targetIndex).title}")
        }
        println("(${hits.size} results in ${nanos / 1000} µs; index has ${index.recordCount} titles)")
    }
}

/** How many words of each article's opening paragraphs the article text index holds. */
private const val OPENING_WORDS = 60

private fun words(zim: ZimFile, zimFile: File, query: String) {
    val file = TextIndex.fileFor(zimFile)
    if (!file.isFile) fail("no such file: $file")
    TextIndex(file).use { index ->
        if (!index.zimUuid.contentEquals(zim.uuid)) fail("${file.name} was built for a different file")
        var found: List<Int> = emptyList()
        val nanos = measureNanoTime { found = index.search(query, 20) }
        for (entry in found) println(zim.entry(entry).title)
        println("(${found.size} results in ${nanos / 1000} µs; index has ${index.docCount} articles)")
    }
}

private fun nearby(zim: ZimFile, zimFile: File, latitude: Double?, longitude: Double?) {
    if (latitude == null || longitude == null) fail(USAGE)
    val file = PlaceIndex.fileFor(zimFile)
    if (!file.isFile) fail("no such file: $file")
    PlaceIndex(file).use { index ->
        if (!index.zimUuid.contentEquals(zim.uuid)) fail("${file.name} was built for a different file")
        var found: List<PlaceIndex.Place> = emptyList()
        val nanos = measureNanoTime { found = index.nearest(latitude, longitude, 20) }
        for (p in found) println("${p.meters.roundToLong()}\t${zim.entry(p.entryIndex).title}")
        println("(${found.size} results in ${nanos / 1000} µs; index has ${index.count} places)")
    }
}

private fun fail(message: String, status: Int = 2): Nothing {
    System.err.println(message)
    exitProcess(status)
}
