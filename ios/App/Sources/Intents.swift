import AppIntents
import Foundation

// What Shortcuts, Siri and the Action button can ask of Wiki Reader. Each one opens the app and
// hands its request to the search screen, as the app's own wikireader:// addresses do (Link), so
// that it is shown in place of whatever was on screen, or as soon as a Wikipedia is open.

/// Opens the article with a title, or the search for it when no article has that title exactly.
struct OpenArticleIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Article"
    static var description = IntentDescription("Opens the article with this title in Wiki Reader, or searches for it.")
    static var openAppWhenRun = true

    @Parameter(title: "Title")
    var title: String

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$title) in Wiki Reader")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        Requests.shared.pending = .title(title)
        return .result()
    }
}

/// Searches the titles, as typing in the search field does.
struct SearchArticlesIntent: AppIntent {
    static var title: LocalizedStringResource = "Search Wiki Reader"
    static var description = IntentDescription("Searches the titles of the articles in Wiki Reader.")
    static var openAppWhenRun = true

    @Parameter(title: "Words")
    var words: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search Wiki Reader for \(\.$words)")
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
    static var description = IntentDescription("Opens a random article in Wiki Reader.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Requests.shared.pending = .random
        return .result()
    }
}

/// Opens the article a wikipedia.org address leads to. With a shortcut shown in the share sheet,
/// this is how a page in Safari is opened in Wiki Reader.
struct OpenWikipediaAddressIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Wikipedia Address"
    static var description = IntentDescription("Opens the article at a wikipedia.org address in Wiki Reader, without the network.")
    static var openAppWhenRun = true

    @Parameter(title: "Address")
    var address: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$address) in Wiki Reader")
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
