package wikireader.core

import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.nio.file.StandardOpenOption
import java.util.PriorityQueue
import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * The places index that sits next to a ZIM file (`<name>.zim.places`): every article with
 * coordinates, for listing those near a place, nearest first. The indexer finds the coordinates;
 * the apps only read them, on the device.
 *
 * The earth is cut into a grid of [CELL] degrees, and the articles are sorted by the cell they fall
 * in (row by latitude, then column by longitude), so that each cell's articles are one run, found by
 * binary search. [nearest] reads the cells around the place a ring at a time, until the next ring
 * can only hold articles farther than those it has.
 *
 * File layout (little-endian):
 *   header   48 bytes: "WRPL", version, ZIM uuid, record count N, records' position
 *   records  N x 16 bytes: u32 cell, u32 ZIM entry index, i32 latitude and i32 longitude in
 *            millionths of a degree; sorted by cell, then by entry
 */
class PlaceIndex(private val channel: FileChannel, private val name: String) : Closeable {
    /** [channel] is open for reading, and becomes this index's to close; [name] is for messages. */
    constructor(file: File) : this(FileChannel.open(file.toPath(), StandardOpenOption.READ), file.name)

    val zimUuid: ByteArray
    val count: Int
    private val records: ByteBuffer

    /** An article [meters] from where the search was made. */
    data class Place(val entryIndex: Int, val latitude: Double, val longitude: Double, val meters: Double)

    init {
        try {
            val h = ByteBuffer.allocate(HEADER_SIZE).order(ByteOrder.LITTLE_ENDIAN)
            while (h.hasRemaining()) if (channel.read(h, h.position().toLong()) < 0) break
            require(!h.hasRemaining() && h.getInt(0) == MAGIC) { "$name is not a places index" }
            val version = h.getInt(4)
            require(version == VERSION) {
                if (version > VERSION) "$name is a newer kind of places index (version $version) than this reader knows (version $VERSION); install the newer reader"
                else "$name is an older kind of places index (version $version) than this reader needs (version $VERSION); build it again"
            }
            zimUuid = ByteArray(16).also { h.position(8); h.get(it) }
            count = h.getInt(24)
            val pos = h.getLong(32)
            require(count >= 0 && pos >= HEADER_SIZE && pos <= channel.size() - RECORD.toLong() * count) { "$name is cut short; copy it again" }
            records = channel.map(FileChannel.MapMode.READ_ONLY, pos, RECORD.toLong() * count).order(ByteOrder.LITTLE_ENDIAN)
        } catch (e: Throwable) {
            channel.close()
            throw e
        }
    }

    override fun close() = channel.close()

    private fun cellAt(i: Int): Int = records.getInt(i * RECORD)

    /** The first record whose cell is at least [cell]. */
    private fun lower(cell: Int): Int {
        var lo = 0
        var hi = count
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (Integer.compareUnsigned(cellAt(mid), cell) < 0) lo = mid + 1 else hi = mid
        }
        return lo
    }

    /**
     * Up to [limit] articles within [maxMeters] of the place, nearest first; of two as near, the
     * one with the lower ZIM entry index.
     */
    fun nearest(latitude: Double, longitude: Double, limit: Int, maxMeters: Double = MAX_METERS): List<Place> {
        if (limit <= 0 || count == 0) return emptyList()
        // The farthest of those found so far on top, to be dropped when a nearer one comes.
        val found = PriorityQueue<Place>(limit + 1, compareByDescending<Place> { it.meters }.thenByDescending { it.entryIndex })
        val row = row(latitude)
        val col = col(longitude)
        // Rows farther north or south than this hold nothing within reach, whatever the column.
        val reach = Math.ceil(maxMeters / (CELL * METERS_PER_DEGREE)).toInt() + 1
        var ring = 0
        while (true) {
            for ((r, c) in ring(row, col, ring, reach)) {
                val cell = r * COLUMNS + c
                var i = lower(cell)
                while (i < count && cellAt(i) == cell) {
                    val at = i * RECORD
                    val lat = records.getInt(at + 8) / 1e6
                    val lon = records.getInt(at + 12) / 1e6
                    val meters = meters(latitude, longitude, lat, lon)
                    if (meters <= maxMeters) {
                        found.add(Place(records.getInt(at + 4), lat, lon, meters))
                        if (found.size > limit) found.poll()
                    }
                    i++
                }
            }
            // Every place in the next ring is at least this far away.
            val next = nearestInRing(latitude, ring + 1)
            // Near a pole a ring is barely wider than the last; once it has gone all the way round,
            // every cell within reach has been read.
            if (next > maxMeters || (found.size == limit && next > found.peek().meters) || 2 * ring + 1 >= COLUMNS) break
            ring++
        }
        return found.sortedWith(compareBy<Place> { it.meters }.thenBy { it.entryIndex })
    }

    companion object {
        const val MAGIC = 0x4C505257 // "WRPL"
        const val VERSION = 1
        const val HEADER_SIZE = 48
        const val RECORD = 16
        const val CELL = 0.1
        const val ROWS = 1800    // 180 / CELL
        const val COLUMNS = 3600 // 360 / CELL
        const val MAX_METERS = 200_000.0
        private const val EARTH = 6_371_008.8 // mean radius, meters
        private const val METERS_PER_DEGREE = EARTH * Math.PI / 180
        // Degrees to radians, as one multiplication: the Swift reader does the same, so that both
        // round alike.
        private const val RADIANS = Math.PI / 180

        /** The index file that belongs to a ZIM file. */
        fun fileFor(zim: File) = File(zim.path + ".places")

        fun row(latitude: Double): Int = floor((latitude + 90) / CELL).toInt().coerceIn(0, ROWS - 1)
        fun col(longitude: Double): Int = Math.floorMod(floor((longitude + 180) / CELL).toInt(), COLUMNS)
        fun cell(latitude: Double, longitude: Double): Int = row(latitude) * COLUMNS + col(longitude)

        /** The distance between two places along the earth's surface, taken as a sphere (haversine). */
        fun meters(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
            val dLat = (lat2 - lat1) * RADIANS
            val dLon = (lon2 - lon1) * RADIANS
            val a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * RADIANS) * cos(lat2 * RADIANS) * sin(dLon / 2) * sin(dLon / 2)
            return 2 * EARTH * asin(sqrt(minOf(1.0, a)))
        }

        /**
         * The cells [ring] steps from (row, col): the square's edge, with columns wrapping around
         * the date line, rows stopping at the poles, and no row more than [reach] rows away.
         */
        private fun ring(row: Int, col: Int, ring: Int, reach: Int): List<Pair<Int, Int>> {
            if (ring == 0) return listOf(row to col)
            val cells = LinkedHashSet<Pair<Int, Int>>()
            val width = minOf(2 * ring + 1, COLUMNS)
            for (dr in -minOf(ring, reach)..minOf(ring, reach)) {
                val r = row + dr
                if (r !in 0 until ROWS) continue
                if (dr == -ring || dr == ring) {
                    for (k in 0 until width) cells += r to Math.floorMod(col - ring + k, COLUMNS)
                } else {
                    cells += r to Math.floorMod(col - ring, COLUMNS)
                    cells += r to Math.floorMod(col + ring, COLUMNS)
                }
            }
            return cells.toList()
        }

        /**
         * A distance no place in ring [ring] around [latitude] can be nearer than: ring - 1 whole
         * cells away north or south, or east or west where a degree of longitude is shortest.
         */
        private fun nearestInRing(latitude: Double, ring: Int): Double {
            val steps = (ring - 1).coerceAtLeast(0) * CELL
            val widest = minOf(90.0, Math.abs(latitude) + ring * CELL)
            return steps * METERS_PER_DEGREE * cos(widest * RADIANS)
        }
    }
}
