import Foundation

/// What the app can download: each book on offer (each size of Wikipedia, Wikivoyage and Wiktionary)
/// and its title index, as `./wiki.sh publish` lists them in catalog.json on the repository's
/// "downloads" release. The books themselves come from Kiwix; only the indexes and the list are
/// kept on GitHub. The Android app reads the same file (Catalog.kt).
///
/// Wikipedia is listed under "books" and the others under "more_books", which versions of the app
/// from before they could be told apart do not read. This one reads both, as one list.
struct Catalog: Decodable {
    /// A book and its index; `files` in the order to download them: the small index first, then the
    /// book's words and places (its "extras", for searching inside articles and for Nearby) when the
    /// catalog has them, and the book itself last, so that it is used only once all is here.
    struct Book: Codable, Identifiable, Equatable {
        let id: String
        let title: String
        let about: String
        let files: [Remote]

        var size: Int64 { files.reduce(0) { $0 + $1.size } }

        private enum CodingKeys: String, CodingKey { case id, title, about, files, extras }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            title = try container.decode(String.self, forKey: .title)
            about = try container.decode(String.self, forKey: .about)
            let listed = try container.decode([Remote].self, forKey: .files)
            let extras = try container.decodeIfPresent([Remote].self, forKey: .extras) ?? []
            files = listed.filter { !$0.name.hasSuffix(".zim") } + extras + listed.filter { $0.name.hasSuffix(".zim") }
        }

        /// Kept with the extras among the files, as `Downloads` stores the book it is downloading.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encode(about, forKey: .about)
            try container.encode(files, forKey: .files)
        }

        /// Whether a file is one of a book's extras: its words or its places.
        static func isExtra(_ name: String) -> Bool { name.hasSuffix(".words") || name.hasSuffix(".places") }
    }

    /// One file to download, with what it must come to.
    struct Remote: Codable, Equatable {
        let name: String
        let url: URL
        let size: Int64
        let sha256: String
    }

    let format: Int
    let books: [Book]

    private enum CodingKeys: String, CodingKey {
        case format, books
        case moreBooks = "more_books"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(Int.self, forKey: .format)
        books = try container.decode([Book].self, forKey: .books)
            + (container.decodeIfPresent([Book].self, forKey: .moreBooks) ?? [])
    }

    /// The same address as in the Android app (Catalog.URL) and in wiki.sh (PUBLISH_REPO, PUBLISH_TAG).
    static let url = URL(string: "https://github.com/DrewWilliamsCRC/offline_wiki/releases/download/downloads/catalog.json")!

    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func fetch() async throws -> Catalog {
        // For development: a catalog on the Mac's disk in place of the published one, as the
        // simulator can read it (see WIKI_DIR in LibraryStore).
        if let file = ProcessInfo.processInfo.environment["WIKI_CATALOG"] {
            return try parse(Data(contentsOf: URL(fileURLWithPath: file)))
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Problem(message: "the server answered \(status)") }
        return try parse(data)
    }

    /// Reads catalog.json. It comes over the network, so every file's name, address, size and
    /// checksum is checked here: a name is a plain file name for this app, nothing that could lead
    /// outside its folder.
    static func parse(_ data: Data) throws -> Catalog {
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else {
            throw Problem(message: "the list of downloads could not be read")
        }
        guard catalog.format == 1 else { throw Problem(message: "the list of downloads is for a newer version of this app: update it") }
        for book in catalog.books where !book.files.contains(where: { $0.name.hasSuffix(".zim") }) {
            throw Problem(message: "the list of downloads has no .zim file for \(book.title)")
        }
        for file in catalog.books.flatMap(\.files) {
            let plain = file.name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*\.zim(\.idx|\.words|\.places)?$"#, options: .regularExpression) != nil
            let checksum = file.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
            guard plain, file.url.scheme == "https", file.size > 0, checksum else {
                throw Problem(message: "the list of downloads names a file this app cannot take: \(file.name)")
            }
        }
        return catalog
    }
}

/// Which wiki a book is, from the start of its file's name or its id (`wikivoyage_en_all_nopic`):
/// the project and the language. Every size of a wiki, with pictures or without, has the same
/// articles at the same paths, so they share the reading history; another wiki keeps its own.
/// The Android app has the same (Catalog.kt).
struct Wiki: Equatable {
    let project: String
    let language: String

    /// English Wikipedia: what the app read before there were others, and so the wiki of history
    /// kept without one, and of a file not named the way Kiwix names them.
    static let wikipedia = Wiki(project: "wikipedia", language: "en")

    init(project: String, language: String) {
        self.project = project
        self.language = language
    }

    /// Nil for a name that does not start `<project>_<language>_`.
    init?(name: String) {
        let parts = name.split(separator: "_")
        guard parts.count >= 3, parts[0].allSatisfy(\.isLetter),
              parts[1].allSatisfy({ $0.isLetter || $0 == "-" }) else { return nil }
        self.init(project: String(parts[0]), language: String(parts[1]))
    }

    /// The wiki of an `id`, as the reading history keeps it: English Wikipedia for nil.
    init(id: String?) {
        guard let id, let cut = id.firstIndex(of: "_") else {
            self = .wikipedia
            return
        }
        self.init(project: String(id[..<cut]), language: String(id[id.index(after: cut)...]))
    }

    /// "wikivoyage_en", as the reading history marks what belongs to it.
    var id: String { "\(project)_\(language)" }

    /// The wiki of an `id` from outside the app (a link), or nil for one that is not a
    /// Wikimedia project's.
    static func known(id: String) -> Wiki? {
        let wiki = Wiki(id: id)
        return wiki.id == id && wiki.host != nil ? wiki : nil
    }

    /// "<id>/<path>": an article named across wikis in one string, as a Spotlight item and an
    /// article window are, since two wikis can each have a Paris.
    func qualified(_ path: String) -> String { "\(id)/\(path)" }

    /// Takes `qualified` apart. One from before there were other wikis is a path alone, with no
    /// wiki. A path can hold "/" (AC/DC), so only a known wiki's id before the first counts.
    static func split(qualified string: String) -> (wiki: Wiki?, path: String) {
        if let cut = string.firstIndex(of: "/"), let wiki = known(id: String(string[..<cut])) {
            return (wiki, String(string[string.index(after: cut)...]))
        }
        return (nil, string)
    }

    /// "Wikivoyage", for the reader.
    var name: String {
        Wiki.names[project] ?? project.prefix(1).uppercased() + project.dropFirst()
    }

    /// Where it is on the web, "en.wikivoyage.org"; nil for a project that is not one of
    /// Wikimedia's. Kiwix names Simple English "en-simple", where Wikimedia's address says "simple".
    var host: String? {
        guard Wiki.names[project] != nil else { return nil }
        let site = language.hasSuffix("-simple") ? "simple" : language
        return "\(site).\(project).org"
    }

    private static let names = [
        "wikipedia": "Wikipedia", "wikivoyage": "Wikivoyage", "wiktionary": "Wiktionary", "wikiquote": "Wikiquote",
        "wikibooks": "Wikibooks", "wikisource": "Wikisource", "wikinews": "Wikinews", "wikiversity": "Wikiversity",
    ]
}

/// A Kiwix file name, `<book>_<flavor>_<year>-<month>.zim`, taken apart: `book` is the size it is
/// ("wikipedia_en_all_nopic", as the catalog's ids are), `date` the snapshot ("2026-09").
struct Snapshot {
    let book: String
    let date: String

    init?(_ name: String) {
        guard let match = name.wholeMatch(of: /(.+)_([0-9]{4}-(0[1-9]|1[0-2]))\.zim/) else { return nil }
        book = String(match.1)
        date = String(match.2)
    }

    /// What a book holds, in a few words, from its name: "every article, without pictures" for
    /// `wikipedia_en_all_nopic`. Nil for a name not made the way Kiwix makes them.
    static func kind(of book: String) -> String? {
        let parts = book.split(separator: "_")
        guard parts.count >= 4 else { return nil }
        let flavors = ["maxi": "with pictures", "nopic": "without pictures", "mini": "introductions only"]
        guard let flavor = flavors[String(parts[parts.count - 1])] else { return nil }
        let scope = parts[2...].dropLast().joined(separator: " ").replacingOccurrences(of: "-", with: " ")
        let what = ["all": "every article", "top": "the best-known articles"][scope] ?? scope
        return "\(what), \(flavor)"
    }

    /// "September 2026".
    var month: String {
        let parts = date.split(separator: "-")
        let months = ["January", "February", "March", "April", "May", "June",
                      "July", "August", "September", "October", "November", "December"]
        return "\(months[Int(parts[1])! - 1]) \(parts[0])"
    }
}
