import SwiftUI

/// An article to show and how far down it to start: where the reader left off for a recently read
/// one, the top (0) for a search result.
struct Reading: Hashable {
    let article: Library.Article
    var position: Double = 0
}

/// The search field and its results. With an empty field it lists instead the articles the reader
/// saved and those read recently, each with how far it was read; a row is removed by swiping it,
/// and the recent ones can be cleared all at once.
///
/// A split view: on an iPad the list is a sidebar beside the article, so that a search does not
/// take the article off the screen; on an iPhone the two collapse into one screen after another,
/// as before.
struct SearchView: View {
    let library: Library
    @EnvironmentObject private var history: History
    @State private var query = ""
    @State private var results: [Library.Article] = []
    @State private var searched = ""          // the query `results` belongs to
    /// The article being read, if any: the split view's detail.
    @State private var selection: Reading?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @State private var started = false
    @State private var confirmingClear = false
    @EnvironmentObject private var downloads: Downloads
    @EnvironmentObject private var store: LibraryStore
    /// This window's requests (a link, Spotlight), and those of Shortcuts and Siri, which the first
    /// window to see one takes.
    @EnvironmentObject private var requests: Requests
    @ObservedObject private var shared = Requests.shared
    /// Said in place of "No titles match." when the search was a wikipedia.org address.
    @State private var note: String?
    /// Why an article asked for from outside did not open: its wiki is not on the device.
    @State private var elsewhere: String?
    /// Articles whose opening paragraphs hold the words of `insideFor`, found when asked.
    @State private var inside: [Library.Article] = []
    @State private var insideFor: String?
    @State private var showingNearby = false

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }
    /// Whose history this screen lists.
    private var wiki: Wiki { library.historyWiki }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if let problem = library.indexProblem {
                    Text(problem).foregroundStyle(.secondary)
                }
                if trimmed.isEmpty {
                    Button("Random article") {
                        if let article = library.randomArticle() { selection = Reading(article: article) }
                    }
                    let saved = history.saved(in: wiki)
                    if !saved.isEmpty {
                        Section("Saved") {
                            rows(saved, withPlace: true) { history.removeSaved(path: $0.path, in: wiki) }
                        }
                    }
                    let recent = history.articles(in: wiki)
                    if !recent.isEmpty {
                        Section {
                            rows(recent, withPlace: true) { history.forget(path: $0.path, in: wiki) }
                        } header: {
                            HStack {
                                Text("Recently read")
                                Spacer()
                                Button("Clear") { confirmingClear = true }
                            }
                        }
                    }
                } else {
                    if results.isEmpty && searched == trimmed {
                        Text(note ?? "No titles match.").foregroundStyle(.secondary)
                    } else {
                        rows(results, withPlace: false)
                    }
                    // The words of the articles themselves, when asked: slower than titles, and
                    // wanted less often. Not for an address, which names one article.
                    if note == nil && library.hasWords {
                        Section("Inside articles") {
                            if insideFor == trimmed {
                                if inside.isEmpty {
                                    Text("No article's opening paragraphs hold all those words.").foregroundStyle(.secondary)
                                } else {
                                    rows(inside, withPlace: false)
                                }
                            } else {
                                Button("Search inside articles for “\(trimmed)”") { Task { await searchInside(trimmed) } }
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .confirmationDialog("Clear the list of recently read articles?", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("Clear the List", role: .destructive) { history.forgetAll(in: wiki) }
                Button("Keep", role: .cancel) {}
            } message: {
                Text("Saved articles stay saved, with how far each was read.")
            }
            .safeAreaInset(edge: .bottom) { age }
            // The app's name, not the wiki's: "Wikipedia" up here reads as what the app is called,
            // which App Review refuses (guideline 4.1(c)). The last line names the wiki (`age`).
            .navigationTitle("Offgrid Encyclopedia")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search titles")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .task(id: trimmed) { await search(trimmed) }
            .toolbar {
                if library.hasPlaces {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { showingNearby = true } label: { Label("Nearby", systemImage: "location") }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { downloads.showing = true } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                }
            }
            .sheet(isPresented: $showingNearby) {
                NavigationStack {
                    NearbyView(library: library) { article in
                        showingNearby = false
                        selection = Reading(article: article)
                    }
                }
            }
        } detail: {
            if let reading = selection {
                NavigationStack {
                    // A new article gets a new web view, not the last one's history.
                    ArticleView(library: library, article: reading.article, position: reading.position, history: history)
                }
                .id(reading)
            } else {
                Text("Choose an article, or search for one.").foregroundStyle(.secondary)
            }
        }
        // Open where the app was left: on the article being read, as far down it as the reader was.
        .onAppear {
            if !started {
                started = true
                if history.reading, let last = history.latest(in: wiki) {
                    selection = Reading(article: last.article, position: last.position)
                }
            }
            takeRequest() // one that came before there was a book to show
        }
        .onChange(of: selection) { reading in
            history.reading = reading != nil
            // On an iPad the search stays beside the article, with its results, but the keyboard
            // goes, or it would cover the article's toolbar.
            if reading != nil {
                // A moment later, once the row's tap is over; the search field takes the keyboard back
                // from a plain resignFirstResponder, so editing is ended for the whole window.
                DispatchQueue.main.async {
                    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                        scene.windows.forEach { $0.endEditing(true) }
                    }
                }
            }
        }
        .onChange(of: requests.pending) { _ in takeRequest() }
        .onChange(of: shared.pending) { _ in takeRequest() }
        .alert(elsewhere ?? "", isPresented: Binding(get: { elsewhere != nil }, set: { if !$0 { elsewhere = nil } })) {
            Button("Downloads") { downloads.showing = true }
            Button("OK", role: .cancel) {}
        }
    }

    private func takeRequest() {
        if let link = requests.pending {
            requests.pending = nil
            act(on: link)
        } else if let link = shared.pending {
            shared.pending = nil
            act(on: link)
        }
    }

    /// Shows what was asked for from outside the app, in place of whatever was on screen.
    private func act(on link: Link) {
        switch link {
        case .article(let path, let wanted):
            // RootView opens a book of the wiki asked for first, so one of another wiki here is
            // one with no book on the device: not the same path in this one.
            if let wanted, wanted != wiki {
                showSearch()
                elsewhere = "That article is in \(wanted.name), which is not on this device."
                return
            }
            // An article this copy lacks still opens, to the page that says so. One that has been
            // read or saved opens where the reader left it.
            let article = library.article(at: path) ?? Library.Article(title: path, path: path)
            selection = Reading(article: article, position: history.position(of: article.path, in: wiki))
        case .title(let title):
            // The article with that title if there is one; otherwise the search, to choose from.
            let path = title.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "_")
            if library.article(at: path) != nil {
                act(on: .article(path))
            } else {
                showSearch()
                query = title
            }
        case .random:
            if let article = library.randomArticle() { selection = Reading(article: article) }
        case .search(let words):
            showSearch()
            query = words
        case .wikipedia(let language, let path):
            if let mine = library.wiki, mine != Wiki(project: "wikipedia", language: language) {
                showSearch()
                query = "https://\(language).wikipedia.org/wiki/\(path)" // the search says why it cannot open
            } else {
                act(on: .article(path))
            }
        }
    }

    /// Brings the search into view: on an iPhone that closes the article; on an iPad the article
    /// stays beside it.
    private func showSearch() {
        if sizeClass == .compact { selection = nil }
    }

    /// When this copy of the book was made, from its file's name: no network is needed to say so,
    /// and the app looks for newer ones only when asked, on the downloads screen. Past six months
    /// it says a newer copy may be out, and leads there. With more than one copy on the device it
    /// also says which this is, and leads to where another can be chosen. Nothing for a file named
    /// otherwise.
    @ViewBuilder
    private var age: some View {
        if trimmed.isEmpty, let snapshot = Snapshot(library.fileName) {
            let several = store.books.count > 1
            let which = several ? Snapshot.kind(of: snapshot.book).map { ": \($0)" } ?? "" : ""
            Group {
                if SearchView.monthsOld(snapshot) > 6 {
                    Button("\(library.wikiName) as of \(snapshot.month)\(which). A newer copy may be out: see Downloads.") { downloads.showing = true }
                } else if several {
                    Button("\(library.wikiName) as of \(snapshot.month)\(which). Another copy can be chosen in Downloads.") { downloads.showing = true }
                } else {
                    Text("\(library.wikiName) as of \(snapshot.month)").foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity)
            .padding(8)
            .background(.bar)
        }
    }

    private static func monthsOld(_ snapshot: Snapshot) -> Int {
        let parts = snapshot.date.split(separator: "-").compactMap { Int($0) }
        let now = Calendar.current.dateComponents([.year, .month], from: Date())
        guard parts.count == 2, let year = now.year, let month = now.month else { return 0 }
        return (year * 12 + month) - (parts[0] * 12 + parts[1])
    }

    /// `withPlace` rows open where the reader left the article, and say how far that is. Rows with
    /// `remove` can be swiped away.
    @ViewBuilder
    private func rows(_ articles: [Library.Article], withPlace: Bool, remove: ((Library.Article) -> Void)? = nil) -> some View {
        ForEach(articles) { article in
            let position = withPlace ? history.position(of: article.path, in: wiki) : 0
            NavigationLink(value: Reading(article: article, position: position)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(article.title).font(.body.weight(.medium))
                    if let foundAs = article.foundAs {
                        Text("also: \(foundAs)").font(.footnote).foregroundStyle(.secondary)
                    } else if Int(position * 100) >= 1 {
                        Text("\(Int(position * 100))% read").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .swipeActions {
                if let remove {
                    Button(role: .destructive) { remove(article) } label: { Label("Remove", systemImage: "trash") }
                }
            }
            // On an iPad, an article can have a window of its own.
            .contextMenu {
                if supportsMultipleWindows {
                    Button { openWindow(value: wiki.qualified(article.path)) } label: { Label("Open in New Window", systemImage: "rectangle.badge.plus") }
                }
            }
        }
    }

    /// Searches the words of the articles, off the main thread; dropped if the query has changed since.
    private func searchInside(_ text: String) async {
        let library = library
        let found = await Task.detached(priority: .userInitiated) { library.searchWords(text, limit: 40) }.value
        guard trimmed == text else { return }
        inside = found
        insideFor = text
    }

    /// Runs off the main thread. SwiftUI cancels this task when the query changes, and a result
    /// that arrives for a query no longer on screen is dropped.
    private func search(_ text: String) async {
        note = nil
        guard !text.isEmpty else {
            results = []
            searched = ""
            return
        }
        let library = library
        // A wikipedia.org address leads to its article, if this is a Wikipedia in its language.
        if let page = Link.page(typed: text) {
            let found = await Task.detached(priority: .userInitiated) { library.article(at: page.path) }.value
            guard !Task.isCancelled else { return }
            if let mine = library.wiki, mine.project != "wikipedia" {
                note = "That address is on Wikipedia; this is \(mine.name)."
                results = []
            } else if let mine = library.wiki, mine.language != page.language {
                note = "That address is for the \(Link.languageName(page.language)) Wikipedia; this copy is the \(Link.languageName(mine.language)) one."
                results = []
            } else {
                note = found == nil ? "That article is not in this copy of Wikipedia." : nil
                results = found.map { [$0] } ?? []
            }
            searched = text
            return
        }
        let found = await Task.detached(priority: .userInitiated) { library.search(text, limit: 40) }.value
        guard !Task.isCancelled else { return }
        results = found
        searched = text
    }
}
