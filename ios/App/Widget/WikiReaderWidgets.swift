import SwiftUI
import WidgetKit

/// Wiki Reader's widgets, for the Home Screen and the Lock Screen. They show what the app wrote
/// down for them (`WidgetFeed`), and a tap opens the article in the app through its own address.
@main
struct WikiReaderWidgets: WidgetBundle {
    var body: some Widget {
        ReadingWidget()
        DiscoverWidget()
    }
}

/// The article read last, and how far along the reader is.
struct ReadingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "reading", provider: ReadingProvider()) { entry in
            ArticleWidgetView(entry: entry, kind: .reading)
        }
        .configurationDisplayName("Reading")
        .description("The article you read last, and how far along you are.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular])
    }
}

/// A well-known article to discover, a different one each hour.
struct DiscoverWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "discover", provider: DiscoverProvider()) { entry in
            ArticleWidgetView(entry: entry, kind: .discover)
        }
        .configurationDisplayName("Discover")
        .description("A well-known article from Wikipedia, a new one every hour.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct ArticleEntry: TimelineEntry {
    enum Empty { case noFeed, noWikipedia, nothingYet }
    let date: Date
    let article: WidgetFeed.Article?
    /// Why there is no article, when there is none.
    let empty: Empty

    /// For the widget gallery, before the app has written anything.
    static let sample = ArticleEntry(date: .now, article: .init(
        title: "Moon", path: "Moon",
        summary: "Earth's only natural satellite, and after the Sun the brightest object in the sky.",
        progress: 0.4), empty: .nothingYet)
}

struct ReadingProvider: TimelineProvider {
    func placeholder(in context: Context) -> ArticleEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (ArticleEntry) -> Void) {
        let entry = current()
        completion(context.isPreview && entry.article == nil ? .sample : entry)
    }

    /// The app reloads the widgets when it writes a new article down, so one entry does.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ArticleEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .never))
    }

    private func current() -> ArticleEntry {
        guard let feed = WidgetFeed.read() else { return ArticleEntry(date: .now, article: nil, empty: .noFeed) }
        guard feed.hasWikipedia else { return ArticleEntry(date: .now, article: nil, empty: .noWikipedia) }
        return ArticleEntry(date: .now, article: feed.reading, empty: .nothingYet)
    }
}

struct DiscoverProvider: TimelineProvider {
    func placeholder(in context: Context) -> ArticleEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (ArticleEntry) -> Void) {
        let entry = entries(from: .now).first ?? .sample
        completion(context.isPreview && entry.article == nil ? .sample : entry)
    }

    /// An entry on each hour through the day, then a new timeline.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ArticleEntry>) -> Void) {
        let entries = entries(from: .now)
        completion(Timeline(entries: entries, policy: entries.count > 1 ? .atEnd : .never))
    }

    /// The picks in turn, each hour's chosen by the hour itself, so that a timeline made again
    /// within the hour shows the same article.
    private func entries(from now: Date) -> [ArticleEntry] {
        guard let feed = WidgetFeed.read() else { return [ArticleEntry(date: now, article: nil, empty: .noFeed)] }
        guard feed.hasWikipedia else { return [ArticleEntry(date: now, article: nil, empty: .noWikipedia)] }
        guard !feed.picks.isEmpty else { return [ArticleEntry(date: now, article: nil, empty: .nothingYet)] }
        let hour = Int(now.timeIntervalSince1970 / 3600)
        return (0..<feed.picks.count).map { step in
            let date = step == 0 ? now : Date(timeIntervalSince1970: TimeInterval((hour + step) * 3600))
            return ArticleEntry(date: date, article: feed.picks[(hour + step) % feed.picks.count], empty: .nothingYet)
        }
    }
}

struct ArticleWidgetView: View {
    enum Kind { case reading, discover }
    let entry: ArticleEntry
    let kind: Kind
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .widgetURL(entry.article.flatMap { WidgetFeed.link(to: $0.path, wiki: $0.wiki) })
            .widgetBackground()
    }

    @ViewBuilder private var content: some View {
        if let article = entry.article {
            switch family {
            case .accessoryCircular:
                Gauge(value: article.progress ?? 0) { Image(systemName: "book") }
                    .gaugeStyle(.accessoryCircularCapacity)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text(article.title).font(.headline).widgetAccentable().lineLimit(kind == .reading ? 2 : 1)
                    if kind == .reading {
                        ProgressView(value: article.progress ?? 0)
                    } else if let summary = article.summary {
                        Text(summary).font(.caption).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind == .reading ? "Reading" : "Discover")
                        .font(.caption2.weight(.semibold)).textCase(.uppercase).foregroundStyle(.secondary)
                    Text(article.title).font(.headline).lineLimit(3)
                    if let summary = article.summary {
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(family == .systemSmall ? (kind == .reading ? 2 : 4) : 4)
                    }
                    Spacer(minLength: 0)
                    if kind == .reading, let progress = article.progress {
                        ProgressView(value: progress).tint(.primary)
                        Text("\(Int((progress * 100).rounded()))% read").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            message
        }
    }

    /// Why there is nothing to show, in a few words.
    @ViewBuilder private var message: some View {
        let text: String = switch entry.empty {
        case .noFeed: "Open Wiki Reader to fill this in."
        case .noWikipedia: "No Wikipedia on this device yet. Download it in Wiki Reader."
        case .nothingYet: kind == .reading ? "The article you read last will show here." : "Open Wiki Reader to choose articles."
        }
        switch family {
        case .accessoryCircular:
            Image(systemName: "book")
        default:
            Text(text).font(family == .accessoryRectangular ? .caption : .footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

extension View {
    /// The system's background, as iOS 17 and later want it given.
    @ViewBuilder func widgetBackground() -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        } else {
            background(Color(uiColor: .systemBackground))
        }
    }
}
