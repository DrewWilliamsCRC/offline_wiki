import Foundation

/// What the app leaves for its widgets, in a small file in the App Group's container that both can
/// read. The widgets never open Wikipedia themselves: the file is in the app's own Documents
/// folder, and an extension has too little memory for it. So the app writes down the article read
/// last, with how far along the reader is, whenever it leaves the screen, and once a day a few
/// dozen well-known articles with their opening paragraphs, which Discover shows one an hour.
struct WidgetFeed: Codable, Equatable {
    struct Article: Codable, Equatable {
        var title: String
        var path: String
        /// The opening paragraph, shortened.
        var summary: String?
        /// How far down it the reader got: 0 at its top, 1 at its end.
        var progress: Double?
        /// The wiki the article is from (`Wiki.id`), as Wikipedia and Wikivoyage both have a
        /// "Paris"; nil in a file written before there were others.
        var wiki: String?
    }

    /// False when there is no Wikipedia on the device to read.
    var hasWikipedia = false
    /// The article read last; nil until one has been read.
    var reading: Article?
    /// Well-known articles, in the order Discover shows them.
    var picks: [Article] = []
    /// Which Wikipedia the picks came from (`Library.stamp`), and when: they are chosen again for
    /// another file, or once they are a day old.
    var picksFrom: String?
    var picksMade: Date?

    static let appGroup = "group.dev.offlinewiki.reader"

    static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("widget.json")
    }

    static func read() -> WidgetFeed? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(WidgetFeed.self, from: data)
    }

    func write() {
        guard let file = WidgetFeed.file, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// The app's own address for an article (see Links.swift): wikireader://article/<path>, and
    /// ?wiki=<id> for one whose wiki is known, which opens it in a book of that wiki.
    static func link(to path: String, wiki: String? = nil) -> URL? {
        var parts = URLComponents()
        parts.scheme = "wikireader"
        parts.host = "article"
        parts.path = "/" + path // URLComponents encodes what a path cannot hold, "?" and "#" among it
        if let wiki { parts.queryItems = [URLQueryItem(name: "wiki", value: wiki)] }
        return parts.url
    }

    /// An opening paragraph cut to a length a widget can show: whole words, and an ellipsis.
    static func shorten(_ text: String, to length: Int = 280) -> String {
        guard text.count > length else { return text }
        let cut = text.prefix(length)
        let words = cut.range(of: " ", options: .backwards).map { cut[..<$0.lowerBound] } ?? cut
        return words.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }
}
