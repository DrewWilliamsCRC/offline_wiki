package wikireader.indexer

import wikireader.core.PlaceIndex
import java.io.BufferedOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

/**
 * Writes the places index ([PlaceIndex] has the layout) from the coordinates [ArticlePass] finds.
 * Thread-safe to fill, since the pass runs on several threads.
 */
class PlaceIndexBuilder {
    private val entries = ArrayList<Long>() // entry index, then latitude and longitude in millionths of a degree
    private val coordinates = ArrayList<Long>()

    @Synchronized
    fun add(entry: Int, latitude: Double, longitude: Double) {
        entries += entry.toLong()
        coordinates += ((latitude * 1e6).roundToInt().toLong() shl 32) or ((longitude * 1e6).roundToInt().toLong() and 0xFFFFFFFFL)
    }

    val size: Int @Synchronized get() = entries.size

    /** Writes the index to [out] (through a temporary file beside it, flushed to disk before it takes the name). */
    @Synchronized
    fun write(out: File, zimUuid: ByteArray) {
        val n = entries.size
        val latOf = IntArray(n) { (coordinates[it] shr 32).toInt() }
        val lonOf = IntArray(n) { coordinates[it].toInt() }
        val cellOf = IntArray(n) { PlaceIndex.cell(latOf[it] / 1e6, lonOf[it] / 1e6) }
        val order = (0 until n).sortedWith(compareBy<Int>({ cellOf[it] }, { entries[it] }))
        val tmp = File(out.path + ".tmp")
        tmp.outputStream().use { file ->
            BufferedOutputStream(file, 1 shl 20).use { o ->
                val header = ByteBuffer.allocate(PlaceIndex.HEADER_SIZE).order(ByteOrder.LITTLE_ENDIAN)
                header.putInt(PlaceIndex.MAGIC).putInt(PlaceIndex.VERSION).put(zimUuid).putInt(n).putInt(0)
                header.putLong(PlaceIndex.HEADER_SIZE.toLong())
                o.write(header.array())
                val record = ByteBuffer.allocate(PlaceIndex.RECORD).order(ByteOrder.LITTLE_ENDIAN)
                for (i in order) {
                    record.clear()
                    record.putInt(cellOf[i]).putInt(entries[i].toInt()).putInt(latOf[i]).putInt(lonOf[i])
                    o.write(record.array())
                }
                o.flush()
                file.fd.sync()
            }
        }
        check(tmp.renameTo(out)) { "could not move $tmp into place" }
    }
}
