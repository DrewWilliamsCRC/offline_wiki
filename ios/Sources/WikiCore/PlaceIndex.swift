import Foundation

/// The places index that sits next to a ZIM file (`<name>.zim.places`): every article with
/// coordinates, for listing those near a place, nearest first.
///
/// This is the Swift reader for the format written by `PlaceIndexBuilder` and documented at the top
/// of `PlaceIndex.kt` in reader/core. `nearest` follows the Kotlin one step for step, so both apps
/// list the same places in the same order.
///
/// File layout (little-endian):
///   header   48 bytes: "WRPL", version, ZIM uuid, record count N, records' position
///   records  N x 16 bytes: u32 cell, u32 ZIM entry index, i32 latitude and i32 longitude in
///            millionths of a degree; sorted by cell, then by entry
public final class PlaceIndex {
    /// An article `meters` from where the search was made.
    public struct Place: Equatable {
        public let entryIndex: Int
        public let latitude: Double
        public let longitude: Double
        public let meters: Double
    }

    public static let magic: UInt32 = 0x4C50_5257 // "WRPL"
    public static let version: UInt32 = 1
    public static let headerSize = 48
    static let record = 16
    public static let cell = 0.1
    static let rows = 1800
    static let columns = 3600
    public static let maxMeters = 200_000.0
    private static let earth = 6_371_008.8
    private static let metersPerDegree = earth * Double.pi / 180
    /// Degrees to radians, as one multiplication, as the Kotlin reader does, so that both round alike.
    private static let radians = Double.pi / 180

    public let zimUuid: [UInt8]
    public let count: Int
    private let base: UnsafeRawPointer
    private let mappedSize: Int
    private let records: UnsafeRawPointer

    /// The index file that belongs to a ZIM file.
    public static func file(for zim: URL) -> URL { URL(fileURLWithPath: zim.path + ".places") }

    public init(url: URL) throws {
        let name = url.lastPathComponent
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw TitleIndex.Failure.unreadable("cannot open \(name): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= PlaceIndex.headerSize else { throw TitleIndex.Failure.unreadable("\(name) is not a places index") }
        let size = Int(info.st_size)
        guard let map = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), map != MAP_FAILED else {
            throw TitleIndex.Failure.unreadable("cannot map \(name): \(String(cString: strerror(errno)))")
        }
        let start = UnsafeRawPointer(map)
        func u32(_ at: Int) -> UInt32 { start.loadUnaligned(fromByteOffset: at, as: UInt32.self).littleEndian }
        guard u32(0) == PlaceIndex.magic else {
            munmap(map, size)
            throw TitleIndex.Failure.unreadable("\(name) is not a places index")
        }
        guard u32(4) == PlaceIndex.version else {
            let found = u32(4)
            munmap(map, size)
            throw TitleIndex.Failure.unreadable(found > PlaceIndex.version
                ? "\(name) is a newer kind of places index (version \(found)) than this reader knows (version \(PlaceIndex.version)); install the newer reader"
                : "\(name) is an older kind of places index (version \(found)) than this reader needs (version \(PlaceIndex.version)); build it again")
        }
        let n = Int(u32(24))
        let pos = Int(exactly: start.loadUnaligned(fromByteOffset: 32, as: UInt64.self).littleEndian) ?? size
        guard pos >= PlaceIndex.headerSize, pos <= size, PlaceIndex.record * n <= size - pos else {
            munmap(map, size)
            throw TitleIndex.Failure.unreadable("\(name) is cut short; copy it again")
        }
        base = start
        mappedSize = size
        zimUuid = Array(UnsafeRawBufferPointer(start: start + 8, count: 16))
        count = n
        records = start + pos
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: base), mappedSize) }

    private func u32(_ at: Int) -> UInt32 { records.loadUnaligned(fromByteOffset: at, as: UInt32.self).littleEndian }
    private func i32(_ at: Int) -> Int32 { Int32(bitPattern: u32(at)) }
    private func cellAt(_ i: Int) -> UInt32 { u32(i * PlaceIndex.record) }

    /// The first record whose cell is at least `cell`.
    private func lower(_ cell: UInt32) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cellAt(mid) < cell { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Up to `limit` articles within `maxMeters` of the place, nearest first; of two as near, the
    /// one with the lower ZIM entry index.
    public func nearest(latitude: Double, longitude: Double, limit: Int, maxMeters: Double = PlaceIndex.maxMeters) -> [Place] {
        guard limit > 0, count > 0 else { return [] }
        var found: [Place] = [] // kept sorted, nearest first
        func before(_ a: Place, _ b: Place) -> Bool { a.meters != b.meters ? a.meters < b.meters : a.entryIndex < b.entryIndex }
        let row = PlaceIndex.row(latitude), col = PlaceIndex.col(longitude)
        // Rows farther north or south than this hold nothing within reach, whatever the column.
        let reach = Int((maxMeters / (PlaceIndex.cell * PlaceIndex.metersPerDegree)).rounded(.up)) + 1
        var ring = 0
        while true {
            for (r, c) in PlaceIndex.ring(row: row, col: col, ring: ring, reach: reach) {
                let cell = UInt32(r * PlaceIndex.columns + c)
                var i = lower(cell)
                while i < count && cellAt(i) == cell {
                    let at = i * PlaceIndex.record
                    let lat = Double(i32(at + 8)) / 1e6
                    let lon = Double(i32(at + 12)) / 1e6
                    let meters = PlaceIndex.meters(latitude, longitude, lat, lon)
                    if meters <= maxMeters {
                        let place = Place(entryIndex: Int(u32(at + 4)), latitude: lat, longitude: lon, meters: meters)
                        let k = found.firstIndex { before(place, $0) } ?? found.count
                        if k < limit {
                            found.insert(place, at: k)
                            if found.count > limit { found.removeLast() }
                        }
                    }
                    i += 1
                }
            }
            // Every place in the next ring is at least this far away.
            let next = PlaceIndex.nearestInRing(latitude, ring + 1)
            // Near a pole a ring is barely wider than the last; once it has gone all the way round,
            // every cell within reach has been read.
            if next > maxMeters || (found.count == limit && next > found[limit - 1].meters) || 2 * ring + 1 >= PlaceIndex.columns { break }
            ring += 1
        }
        return found
    }

    static func row(_ latitude: Double) -> Int { min(max(Int(((latitude + 90) / cell).rounded(.down)), 0), rows - 1) }
    static func col(_ longitude: Double) -> Int { floorMod(Int(((longitude + 180) / cell).rounded(.down)), columns) }
    private static func floorMod(_ a: Int, _ n: Int) -> Int { ((a % n) + n) % n }

    /// The distance between two places along the earth's surface, taken as a sphere (haversine).
    public static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * radians
        let dLon = (lon2 - lon1) * radians
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1 * radians) * cos(lat2 * radians) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earth * asin(sqrt(min(1.0, a)))
    }

    /// The cells `ring` steps from (row, col): the square's edge, with columns wrapping around the
    /// date line, rows stopping at the poles, and no row more than `reach` rows away.
    private static func ring(row: Int, col: Int, ring: Int, reach: Int) -> [(Int, Int)] {
        if ring == 0 { return [(row, col)] }
        var cells: [(Int, Int)] = []
        var seen = Set<Int>()
        func add(_ r: Int, _ c: Int) { if seen.insert(r * columns + c).inserted { cells.append((r, c)) } }
        let width = min(2 * ring + 1, columns)
        for dr in -min(ring, reach)...min(ring, reach) {
            let r = row + dr
            guard r >= 0 && r < rows else { continue }
            if dr == -ring || dr == ring {
                for k in 0..<width { add(r, floorMod(col - ring + k, columns)) }
            } else {
                add(r, floorMod(col - ring, columns))
                add(r, floorMod(col + ring, columns))
            }
        }
        return cells
    }

    /// A distance no place in ring `ring` around `latitude` can be nearer than: ring - 1 whole cells
    /// away north or south, or east or west where a degree of longitude is shortest.
    private static func nearestInRing(_ latitude: Double, _ ring: Int) -> Double {
        let steps = Double(max(ring - 1, 0)) * cell
        let widest = min(90.0, abs(latitude) + Double(ring) * cell)
        return steps * metersPerDegree * cos(widest * radians)
    }
}
