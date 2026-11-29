import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Puts the articles the reader has read lately or saved into the device's own search (Spotlight),
/// so that typing a title on the Home Screen finds one, and choosing it opens it where it was left
/// (`RootView`'s `onContinueUserActivity`). Only those articles, not all of Wikipedia: the index
/// follows the two lists, and an article taken off both leaves it.
///
/// The index stays on the device, like the lists themselves.
@MainActor
enum Spotlight {
    private static let domain = "dev.offlinewiki.reader.articles"
    /// What the index holds, as far as this run of the app knows. Nil until the first update, which
    /// starts by clearing whatever an earlier run left.
    private static var indexed: Set<String>?
    private static var pending: DispatchWorkItem?

    /// The path of the article chosen in Spotlight, from what iOS hands the app for it.
    nonisolated static func path(of activity: NSUserActivity) -> String? {
        guard let path = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, !path.isEmpty else { return nil }
        return path
    }

    /// Makes the index hold exactly `articles`, a moment later: the lists change with every
    /// article opened, and one update for a burst of changes is enough.
    static func show(_ articles: [Library.Article]) {
        pending?.cancel()
        let work = DispatchWorkItem { apply(articles) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private static func apply(_ articles: [Library.Article]) {
        let index = CSSearchableIndex.default()
        var unique: [String: Library.Article] = [:]
        for article in articles where unique[article.path] == nil { unique[article.path] = article }
        let items = unique.values.map { article in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = article.title
            attributes.displayName = article.title
            attributes.contentDescription = "Wiki Reader"
            let item = CSSearchableItem(uniqueIdentifier: article.path, domainIdentifier: domain, attributeSet: attributes)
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
