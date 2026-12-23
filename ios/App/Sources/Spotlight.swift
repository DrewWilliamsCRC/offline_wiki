import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Puts the articles the reader has read lately or saved into the device's own search (Spotlight),
/// so that typing a title on the Home Screen finds one, and choosing it opens it where it was left
/// (`RootView`'s `onContinueUserActivity`). Only those articles, not all of Wikipedia: the index
/// follows the two lists, and an article taken off both leaves it. Each item is known by its wiki
/// and path (`Wiki.qualified`), since Wikipedia and Wikivoyage can each have a Paris, and opens in
/// a book of that wiki.
///
/// The index stays on the device, like the lists themselves.
@MainActor
enum Spotlight {
    private static let domain = "dev.offlinewiki.reader.articles"
    /// What the index holds, as far as this run of the app knows. Nil until the first update, which
    /// starts by clearing whatever an earlier run left.
    private static var indexed: Set<String>?
    private static var pending: DispatchWorkItem?

    /// The article chosen in Spotlight, from what iOS hands the app for it: with its wiki, except
    /// for an item from before there were others, which named the path alone.
    nonisolated static func link(of activity: NSUserActivity) -> Link? {
        guard let item = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        let (wiki, path) = Wiki.split(qualified: item)
        return path.isEmpty ? nil : .article(path, wiki: wiki)
    }

    /// Makes the index hold exactly `articles`, a moment later: the lists change with every
    /// article opened, and one update for a burst of changes is enough.
    static func show(_ articles: [(article: Library.Article, wiki: Wiki)]) {
        pending?.cancel()
        let work = DispatchWorkItem { apply(articles) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private static func apply(_ articles: [(article: Library.Article, wiki: Wiki)]) {
        let index = CSSearchableIndex.default()
        var unique: [String: (article: Library.Article, wiki: Wiki)] = [:]
        for entry in articles {
            let id = entry.wiki.qualified(entry.article.path)
            if unique[id] == nil { unique[id] = entry }
        }
        let items = unique.map { id, entry in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = entry.article.title
            attributes.displayName = entry.article.title
            // Which wiki, where it is not Wikipedia: a Paris read in each would look the same.
            attributes.contentDescription = entry.wiki == .wikipedia ? "Offgrid Encyclopedia" : "\(entry.wiki.name), in Offgrid Encyclopedia"
            let item = CSSearchableItem(uniqueIdentifier: id, domainIdentifier: domain, attributeSet: attributes)
            // Spotlight drops an item after 30 days by default, which would lose a saved article
            // whenever the app goes that long unopened. The lists decide when one leaves.
            item.expirationDate = .distantFuture
            return item
        }
        let wanted = Set(unique.keys)
        guard let known = indexed else {
            indexed = wanted
            index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
                index.indexSearchableItems(items) { _ in }
            }
            return
        }
        let gone = known.subtracting(wanted)
        if !gone.isEmpty { index.deleteSearchableItems(withIdentifiers: Array(gone)) { _ in } }
        index.indexSearchableItems(items) { _ in }
        indexed = wanted
    }
}
