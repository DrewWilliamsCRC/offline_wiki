import Foundation

/// The article text index that sits next to a ZIM file (`<name>.zim.words`): the words of each
/// article's title and opening paragraphs, for finding articles by what they say rather than by
/// their title.
///
/// This is the Swift reader for the format written by `TextIndexBuilder` and documented at the top
/// of `TextIndex.kt` in reader/core. `search` follows the Kotlin one step for step, so both apps
/// list the same articles in the same order.
///
/// File layout (little-endian):
///   header   96 bytes: "WRWD", version, ZIM uuid, doc count D, word count W, section positions
///   docs     D x u32: each doc's ZIM entry index, best first
///   words    (W + 1) x u32: where each word starts in the text; the last is the text's size
///   text     the words in UTF-8, back to back, sorted by their bytes
///   lists    (W + 1) x u32: where each word's list starts in the postings; the last is their size
///   postings per word, its docs as unsigned LEB128 numbers: the first doc, then each gap to the next
public final class TextIndex {
    public static let magic: UInt32 = 0x4457_5257 // "WRWD"
    public static let version: UInt32 = 1
    static let headerSize = 96

    public let zimUuid: [UInt8]
    public let docCount: Int
    public let wordCount: Int
    private let base: UnsafeRawPointer
    private let mappedSize: Int
    private let docs: UnsafeRawPointer
    private let wordStarts: UnsafeRawPointer
    private let text: UnsafeRawPointer
    private let textLength: Int
    private let listStarts: UnsafeRawPointer
    private let postings: UnsafeRawPointer
    private let postingsLength: Int

    /// The index file that belongs to a ZIM file.
    public static func file(for zim: URL) -> URL { URL(fileURLWithPath: zim.path + ".words") }

    public init(url: URL) throws {
        let name = url.lastPathComponent
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw TitleIndex.Failure.unreadable("cannot open \(name): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= TextIndex.headerSize else {
            throw TitleIndex.Failure.unreadable("\(name) is not an article text index")
        }
        let size = Int(info.st_size)
        guard let map = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), map != MAP_FAILED else {
            throw TitleIndex.Failure.unreadable("cannot map \(name): \(String(cString: strerror(errno)))")
        }
        let start = UnsafeRawPointer(map)
        func u32(_ at: Int) -> UInt32 { start.loadUnaligned(fromByteOffset: at, as: UInt32.self).littleEndian }
        func u64(_ at: Int) -> Int { Int(exactly: start.loadUnaligned(fromByteOffset: at, as: UInt64.self).littleEndian) ?? size }
        guard u32(0) == TextIndex.magic else {
            munmap(map, size)
            throw TitleIndex.Failure.unreadable("\(name) is not an article text index")
        }
        guard u32(4) == TextIndex.version else {
            let found = u32(4)
            munmap(map, size)
            throw TitleIndex.Failure.unreadable(found > TextIndex.version
                ? "\(name) is a newer kind of article text index (version \(found)) than this reader knows (version \(TextIndex.version)); install the newer reader"
                : "\(name) is an older kind of article text index (version \(found)) than this reader needs (version \(TextIndex.version)); build it again")
        }
        let d = Int(u32(24)), w = Int(u32(28))
        let sections = [(u64(32), 4 * d), (u64(40), 4 * (w + 1)), (u64(48), u64(56)), (u64(64), 4 * (w + 1)), (u64(72), u64(80))]
        guard sections.allSatisfy({ $0.0 <= size && $0.1 <= size - $0.0 }) else {
            munmap(map, size)
            throw TitleIndex.Failure.unreadable("\(name) is cut short; copy it again")
        }
        base = start
        mappedSize = size
        zimUuid = Array(UnsafeRawBufferPointer(start: start + 8, count: 16))
        docCount = d
        wordCount = w
        docs = start + u64(32)
        wordStarts = start + u64(40)
        text = start + u64(48)
        textLength = u64(56)
        listStarts = start + u64(64)
        postings = start + u64(72)
        postingsLength = u64(80)
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: base), mappedSize) }

    private static func u32(_ p: UnsafeRawPointer, _ at: Int) -> Int {
        Int(p.loadUnaligned(fromByteOffset: at, as: UInt32.self).littleEndian)
    }

    /// The ZIM entry index of each of up to `limit` articles that hold every word of `query`, best first.
    public func search(_ query: String, limit: Int, cancelled: () -> Bool = { false }) -> [Int] {
        var seen = Set<String>()
        let words = SearchText.normalize(query).split(separator: " ").map(String.init)
            .filter { !$0.isEmpty && !SearchText.stopWords.contains($0) && seen.insert($0).inserted }
        guard !words.isEmpty, limit > 0 else { return [] }
        var lists: [Cursor] = []
        for word in words {
            guard let n = find(Array(word.utf8)) else { return [] }
            lists.append(Cursor(self, word: n))
        }
        // Stable, as Kotlin's sortedBy is: of two as long, the one asked for first leads.
        lists = lists.enumerated().sorted { $0.element.length != $1.element.length ? $0.element.length < $1.element.length : $0.offset < $1.offset }.map(\.element)
        // The shortest list leads; the others catch up with it, and when one passes it, it jumps
        // ahead to there. Any list that ends ends the search.
        let first = lists[0]
        let others = lists.dropFirst()
        var found: [Int] = []
        guard var doc = first.next() else { return found }
        var steps = 0
        while found.count < limit {
            var agreed = true
            for other in others {
                let reached = other.reach(doc)
                if reached < 0 { return found }
                if reached > doc {
                    doc = first.reach(reached)
                    if doc < 0 { return found }
                    agreed = false
                    break
                }
            }
            if agreed {
                // A damaged file can name a doc that is not there; Kotlin's reader throws there.
                guard doc >= 0, doc < docCount else { return found }
                found.append(TextIndex.u32(docs, doc * 4))
                guard let next = first.next() else { return found }
                doc = next
            }
            steps += 1
            if steps % 4096 == 0 && cancelled() { break }
        }
        return found
    }

    /// The word's number, if the index holds it.
    private func find(_ word: [UInt8]) -> Int? {
        var lo = 0, hi = wordCount
        while lo < hi {
            let mid = (lo + hi) / 2
            let c = compareWord(mid, word)
            if c == 0 { return mid }
            if c < 0 { lo = mid + 1 } else { hi = mid }
        }
        return nil
    }

    private func compareWord(_ n: Int, _ word: [UInt8]) -> Int {
        let from = TextIndex.u32(wordStarts, n * 4), to = TextIndex.u32(wordStarts, n * 4 + 4)
        // A damaged file's word that does not fit its text matches nothing, rather than read astray.
        guard from <= to, to <= textLength else { return 1 }
        for i in 0..<min(to - from, word.count) {
            let d = Int(text.load(fromByteOffset: from + i, as: UInt8.self)) - Int(word[i])
            if d != 0 { return d }
        }
        return (to - from) - word.count
    }

    /// Reads one word's list of docs in order.
    private final class Cursor {
        private let postings: UnsafeRawPointer
        private var at: Int
        private let end: Int
        let length: Int
        private var doc = -1

        init(_ index: TextIndex, word: Int) {
            postings = index.postings
            // Kept within the postings, whatever a damaged file says.
            end = min(TextIndex.u32(index.listStarts, word * 4 + 4), index.postingsLength)
            at = min(TextIndex.u32(index.listStarts, word * 4), end)
            length = end - at
        }

        /// The next doc, or nil at the end.
        func next() -> Int? {
            guard at < end else { return nil }
            var value = 0, shift = 0
            while true {
                guard at < end else { return nil } // a number cut off by the end of the list
                let b = Int(postings.load(fromByteOffset: at, as: UInt8.self))
                at += 1
                value |= (b & 0x7F) << shift
                if b & 0x80 == 0 { break }
                shift += 7
            }
            doc = doc < 0 ? value : doc &+ value
            return doc
        }

        /// Moves on to the first doc at or after `target`; the doc it stops at, or -1 at the end.
        func reach(_ target: Int) -> Int {
            while doc < target { if next() == nil { return -1 } }
            return doc
        }
    }
}
