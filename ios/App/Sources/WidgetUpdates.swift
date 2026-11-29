import Foundation
import WidgetKit

/// Keeps the widgets' file (`WidgetFeed`) up to date: the article read last each time the app
/// leaves the screen, and a new set of well-known articles once a day, or for another Wikipedia.
@MainActor
enum WidgetUpdates {
    /// One for each hour of a day.
    static let pickCount = 24
    static let pickLifetime: TimeInterval = 20 * 60 * 60
    private static var choosing = false

    /// As the app leaves the screen: what to show as being read, and whether there is a Wikipedia
    /// at all. Quick: at most one article's opening is read, when the reader moved to another.
    static func appLeft(library: Library?, history: History) {
        var feed = WidgetFeed.read() ?? WidgetFeed()
        let before = feed
        feed.hasWikipedia = library != nil
        // The open book's. A tap opens it in a book of its wiki (`WidgetFeed.link`).
        if let (last, position) = history.latest(in: library?.historyWiki ?? .wikipedia) {
            let wiki = library?.historyWiki.id
            // The opening already read for this article, not for another wiki's of the same name.
            let kept = feed.reading?.path == last.path && feed.reading?.wiki == wiki ? feed.reading?.summary : nil
            let summary = kept ?? library.flatMap { ArticleServer(library: $0).summary(of: last.path) }.map { WidgetFeed.shorten($0) }
            feed.reading = .init(title: last.title, path: last.path, summary: summary, progress: position, wiki: wiki)
        } else {
            feed.reading = nil
        }
        guard feed != before else { return }
        feed.write()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// As the app comes forward with a Wikipedia open: chooses new articles for Discover if those
    /// it has are from another file or a day old. Off the main thread, since it reads two dozen
    /// articles' openings.
    static func appCameForward(library: Library) {
        let feed = WidgetFeed.read() ?? WidgetFeed()
        let fresh = feed.picksFrom == library.stamp && !feed.picks.isEmpty
            && Date().timeIntervalSince(feed.picksMade ?? .distantPast) < pickLifetime
        guard !fresh, !choosing else { return }
        choosing = true
        let wiki = library.historyWiki.id
        DispatchQueue.global(qos: .utility).async {
            let server = ArticleServer(library: library)
            let picks = library.wellKnownArticles(pickCount).map { article in
                WidgetFeed.Article(title: article.title, path: article.path,
                                   summary: server.summary(of: article.path).map { WidgetFeed.shorten($0) }, wiki: wiki)
            }
            DispatchQueue.main.async {
                choosing = false
                guard !picks.isEmpty else { return }
                // Read again: the app may have left the screen, and noted another article, meanwhile.
                var latest = WidgetFeed.read() ?? WidgetFeed()
                latest.hasWikipedia = true
                latest.picks = picks
                latest.picksFrom = library.stamp
                latest.picksMade = Date()
                latest.write()
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }
}
