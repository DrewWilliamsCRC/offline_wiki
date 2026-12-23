import CoreSpotlight
import SwiftUI
import UniformTypeIdentifiers

@main
struct WikiReaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = LibraryStore()
    @StateObject private var history = History()
    @StateObject private var downloads = Downloads.shared

    init() {
        ArticleView.adoptSystemTextSize()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(history)
                .environmentObject(downloads)
        }
        // An article in a window of its own, on an iPad (Open in New Window), by its wiki and path
        // (`Wiki.qualified`). A link or a Spotlight result never makes one: they go to the search
        // (see RootView).
        WindowGroup("Article", for: String.self) { $article in
            ArticleWindow(article: article)
                .environmentObject(store)
                .environmentObject(history)
                .environmentObject(downloads)
        }
        .handlesExternalEvents(matching: [])
    }
}

/// Shows the search screen once a Wikipedia file is open, and how to add one until then.
struct RootView: View {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var history: History
    @EnvironmentObject private var downloads: Downloads
    /// What was asked of this window from outside: a link or Spotlight, which iOS sends to one
    /// window. (What Shortcuts and Siri ask goes to `Requests.shared`, for whichever window takes it.)
    @StateObject private var requests = Requests()
    /// The reader's theme, chosen in the article menu: the app around the article follows it.
    @AppStorage("theme") private var theme = Theme.system

    var body: some View {
        Group {
            switch store.state {
            case .ready(let library):
                // A different file gets a new search screen, not the old one's articles.
                SearchView(library: library).id(library.stamp).environmentObject(requests)
            case .missing(let reason):
                SetupView(reason: reason)
            }
        }
        .modifier(HoldsFiles())
        // Links and Spotlight's results come here, and bring this window forward, even when an
        // article window is in front: that one has nothing to search with, and would drop them.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        // A first Wikipedia that has just arrived is opened at once, in place of the downloads
        // screen. One that arrives while another is open waits for the reader to choose Open, so
        // as not to pull them out of it. The open book's own words and places (Add) are taken up
        // at once, by opening the same book again.
        .onChange(of: downloads.arrivals) { _ in
            if case .missing = store.state {
                store.reload()
                if case .ready = store.state { downloads.showing = false }
            } else {
                store.reopenIfChanged()
            }
        }
        // An article or a search asked for from outside (see Link).
        .onOpenURL { url in
            if let link = Link(url) { take(link) }
        }
        // An article chosen in the device's search (see Spotlight), by its wiki and path.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let link = Spotlight.link(of: activity) { take(link) }
        }
        // Here rather than on the screens beneath, which can change while it is up.
        .sheet(isPresented: $downloads.showing) {
            NavigationStack { DownloadsView() }
        }
        .preferredColorScheme(theme.colorScheme)
    }

    /// Hands what was asked for from outside to the search screen, which acts on it over the
    /// downloads screen if that is up. An article of another wiki than the open book's opens a book
    /// of that wiki first, whose new search screen takes the link as it appears; with none on the
    /// device, the search says so.
    private func take(_ link: Link) {
        downloads.showing = false
        if case .article(_, let wiki?) = link, case .ready(let library) = store.state, library.historyWiki != wiki,
           let book = store.books.first(where: { (Wiki(name: $0) ?? .wikipedia) == wiki }) {
            store.open(book: book)
        }
        requests.pending = link
    }
}

/// What to do when there is no Wikipedia file yet: where to put one, or where to find one.
struct SetupView: View {
    let reason: String
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var downloads: Downloads
    @State private var choosingFolder = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Offgrid Encyclopedia").font(.largeTitle.bold())
                Text(reason)
                Text("Download Wikipedia here, over Wi-Fi. It comes in several sizes, from under 1 GB to over 50 GB.")
                Button("Download Wikipedia…") { downloads.showing = true }
                    .buttonStyle(.borderedProminent)
                Text("Or copy two files into this app's folder: the Wikipedia file (ending in .zim) and its index (ending in .zim.idx).")
                Text("From a Mac: connect this device, select it in the Finder, open the Files tab and drag both files onto Offgrid.")
                Text("They can also stay on an external drive. Connect it and choose the folder that holds them.")
                Button("Choose a folder…") { choosingFolder = true }
                    .buttonStyle(.bordered)
                Button("Look again") { store.reload() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(24)
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let folder) = result { store.choose(folder: folder) }
        }

    }
}

/// Lets go of Wikipedia's files once every window of the app is out of sight, and looks for them
/// again as one comes forward. Files arrive, and are replaced, while the app is in the background;
/// a deleted file that is still open keeps its space. With several windows (on an iPad), one
/// going to the background must not close the files under another still on screen. The widgets
/// are told what was read on the way out, and get new articles to discover on the way back
/// (`WidgetUpdates`).
struct HoldsFiles: ViewModifier {
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var history: History
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                store.reload()
                if case .ready(let library) = store.state { WidgetUpdates.appCameForward(library: library) }
            case .background:
                history.save()
                let shown = UIApplication.shared.connectedScenes.contains {
                    $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
                }
                if !shown {
                    // Before the files go: it reads the opening of the last article read.
                    var library: Library?
                    if case .ready(let open) = store.state { library = open }
                    WidgetUpdates.appLeft(library: library, history: history)
                    store.suspend()
                }
            default: break
            }
        }
    }
}

/// An article in a window of its own: Open in New Window, on an iPad.
struct ArticleWindow: View {
    /// Its wiki and path (`Wiki.qualified`); a path alone in a window from before there were
    /// other wikis, which shows it in the book that is open.
    let article: String?
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var history: History
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if case .ready(let library) = store.state, let article {
                let wanted = Wiki.split(qualified: article)
                NavigationStack {
                    Group {
                        if let wiki = wanted.wiki, wiki != library.historyWiki {
                            // Another book was chosen since (in Downloads, say): not the same path in it.
                            Text("This window's article is in \(wiki.name), and \(library.wikiName) is open now.")
                                .foregroundStyle(.secondary)
                                .padding()
                        } else {
                            let found = library.article(at: wanted.path) ?? Library.Article(title: wanted.path, path: wanted.path)
                            ArticleView(library: library, article: found, position: history.position(of: found.path, in: library.historyWiki), history: history)
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { CloseWindowButton() }
                    }
                }
                .id(library.stamp + "\u{0}" + article)
            } else {
                Text("No Wikipedia is open.").foregroundStyle(.secondary)
            }
        }
        .modifier(HoldsFiles())
        // Links and Spotlight's results go to a search window (RootView), never here.
        .handlesExternalEvents(preferring: [], allowing: [])
        // But iOS hands Spotlight's result to the window in front all the same (it has no address
        // to match). Passed on as the app's own link, it goes where links go.
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard case .article(let path, let wiki)? = Spotlight.link(of: activity),
                  let link = WidgetFeed.link(to: path, wiki: wiki?.id) else { return }
            openURL(link)
        }
    }
}

/// Closes the window it is in: an article window, which otherwise stays (and comes back at the next
/// launch) until closed from the app switcher. iOS 16 has no way to, so it shows nothing there.
struct CloseWindowButton: View {
    var body: some View {
        if #available(iOS 17, *) { Closer() }
    }

    @available(iOS 17, *)
    private struct Closer: View {
        @Environment(\.dismissWindow) private var dismissWindow
        var body: some View {
            Button { dismissWindow() } label: { Label("Close Window", systemImage: "xmark") }
        }
    }
}
