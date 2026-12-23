import AppIntents
import Foundation

// What Shortcuts, Siri and the Action button can ask of Offgrid Encyclopedia. Each one opens the app and
// hands its request to the search screen, as the app's own wikireader:// addresses do (Link), so
// that it is shown in place of whatever was on screen, or as soon as a Wikipedia is open.

/// Opens the article with a title, or the search for it when no article has that title exactly.
struct OpenArticleIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Article"
    static var description = IntentDescription("Opens the article with this title in Offgrid, or searches for it.")
    static var openAppWhenRun = true

    @Parameter(title: "Title")
    var title: String

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$title) in Offgrid")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Requests.shared.pending = .title(title)
        return .result()
    }
}

/// Searches the titles, as typing in the search field does.
struct SearchArticlesIntent: AppIntent {
    static var title: LocalizedStringResource = "Search Offgrid"
    static var description = IntentDescription("Searches the titles of the articles in Offgrid.")
    static var openAppWhenRun = true

    @Parameter(title: "Words")
    var words: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search Offgrid for \(\.$words)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Requests.shared.pending = .search(words)
        return .result()
    }
}

/// Opens a random article, as the button on the search screen does.
struct RandomArticleIntent: AppIntent {
    static var title: LocalizedStringResource = "Open a Random Article"
    static var description = IntentDescription("Opens a random article in Offgrid.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Requests.shared.pending = .random
        return .result()
    }
}

/// Opens the article a wikipedia.org address leads to. With a shortcut shown in the share sheet,
/// this is how a page in Safari is opened in Offgrid.
struct OpenWikipediaAddressIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Article Address"
    static var description = IntentDescription("Opens the article at a wikipedia.org address in Offgrid, without the network.")
    static var openAppWhenRun = true

    @Parameter(title: "Address")
    var address: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$address) in Offgrid")
    }

    struct NotWikipedia: Error, CustomLocalizedStringResourceConvertible {
        var localizedStringResource: LocalizedStringResource { "That is not an address on wikipedia.org." }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let page = Link.page(address) ?? Link.page(typed: address.absoluteString) else { throw NotWikipedia() }
        Requests.shared.pending = .wikipedia(language: page.language, path: page.path)
        return .result()
    }
}

/// The phrases Siri knows without the reader setting anything up. Phrases cannot hold free text,
/// so Siri asks for the title or the words.
struct WikiReaderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SearchArticlesIntent(), phrases: [
            "Search \(.applicationName)",
            "Look something up in \(.applicationName)",
        ])
        AppShortcut(intent: OpenArticleIntent(), phrases: [
            "Open an article in \(.applicationName)",
        ])
        AppShortcut(intent: RandomArticleIntent(), phrases: [
            "Open a random article in \(.applicationName)",
            "Show me a random article in \(.applicationName)",
        ])
    }
}
