import Foundation
import SwiftUI

/// Finds and opens the Wikipedia file, and remembers a folder the user pointed the app at.
///
/// Files are looked for in the app's own Documents folder (filled over USB from the Finder, or in
/// the Files app under "On My iPhone") and in one chosen folder, which may be on an external drive.
@MainActor
final class LibraryStore: ObservableObject {
    enum State {
        case missing(String)
        case ready(Library)
    }

    @Published private(set) var state: State = .missing("")
    /// Each book found (`Snapshot.book`, as the catalog's ids are), the one to open first.
    @Published private(set) var books: [String] = []
    private var chosenFolder: URL? // kept so its security scope stays open while files are in use
    private static let preferredKey = "preferredBook"

    private var library: Library? {
        if case .ready(let library) = state { return library }
        return nil
    }

    init() { reload() }

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// Looks for the Wikipedia file again and takes hold of it. Called at launch and whenever the
    /// app comes to the front, since that is when files have been added, replaced or removed. If
    /// they are the ones already in use, nothing changes and the reader stays where it was.
    func reload() {
        LibraryStore.keepOutOfBackups(in: LibraryStore.documents)
        var folders = [LibraryStore.documents]
        // For development: point a simulator build straight at a folder of test files on the Mac.
        if let override = ProcessInfo.processInfo.environment["WIKI_DIR"] { folders.insert(URL(fileURLWithPath: override), at: 0) }
        if chosenFolder == nil { chosenFolder = restoreChosenFolder() }
        if let chosenFolder { folders.append(chosenFolder) }

        // Prefer files that have their index. Of each book only its newest snapshot counts, so that
        // an older copy left beside an update is not read instead, even when it is bigger. Of what
        // is left, the book the reader chose to read (`open(book:)`) while it is here, and
        // otherwise a Wikipedia before a Wikivoyage or Wiktionary, then the biggest first: the
        // fullest Wikipedia.
        let all = folders.flatMap(zimFiles)
        let indexed = all.contains(where: \.hasIndex) ? all.filter(\.hasIndex) : all
        let newest = Dictionary(grouping: indexed) { LibraryStore.book(of: $0.url) }
            .values.compactMap { $0.max { (Snapshot($0.url.lastPathComponent)?.date ?? "") < (Snapshot($1.url.lastPathComponent)?.date ?? "") } }
        let preferred = UserDefaults.standard.string(forKey: LibraryStore.preferredKey)
        let candidates = newest.sorted { a, b in
            let (pa, pb) = (LibraryStore.book(of: a.url) == preferred, LibraryStore.book(of: b.url) == preferred)
            if pa != pb { return pa }
            let (wa, wb) = (LibraryStore.isWikipedia(a.url), LibraryStore.isWikipedia(b.url))
            return wa != wb ? wa : a.size > b.size
        }
        let found = candidates.map { LibraryStore.book(of: $0.url) }
        if found != books { books = found }
        if let library, let first = candidates.first, library.stamp == LibraryStore.stamp(of: first.url) {
            library.hold()
            return
        }
        library?.release()
        guard !candidates.isEmpty else {
            state = .missing("No Wikipedia file found yet.")
            return
        }
        var problem = ""
        for candidate in candidates {
            do {
                state = .ready(try Library(zim: candidate.url, stamp: LibraryStore.stamp(of: candidate.url)))
                return
            } catch {
                problem = "\(candidate.url.lastPathComponent) could not be opened: \(error)"
            }
        }
        state = .missing(problem)
    }

    /// Opens the book that is open again if its files have changed since (its words or places
    /// have arrived), without looking for another book to read instead.
    func reopenIfChanged() {
        guard let library else { return }
        let stamp = LibraryStore.stamp(of: library.url)
        guard stamp != library.stamp, FileManager.default.fileExists(atPath: library.url.path),
              let fresh = try? Library(zim: library.url, stamp: stamp) else { return }
        library.release()
        state = .ready(fresh)
    }

    /// Reads `book` from now on, in place of the biggest, for as long as it is here.
    func open(book: String) {
        UserDefaults.standard.set(book, forKey: LibraryStore.preferredKey)
        reload()
    }

    /// Forgets that `book` was chosen, when it is deleted: downloaded again later, it is one more
    /// book, not the reader's choice.
    func forget(book: String) {
        if UserDefaults.standard.string(forKey: LibraryStore.preferredKey) == book {
            UserDefaults.standard.removeObject(forKey: LibraryStore.preferredKey)
        }
    }

    /// The book a file belongs to: its name without the date, or the whole name.
    private static func book(of zim: URL) -> String { Snapshot(zim.lastPathComponent)?.book ?? zim.lastPathComponent }

    /// Whether a file is a Wikipedia, or named otherwise than Kiwix names them (as test files are).
    private static func isWikipedia(_ zim: URL) -> Bool { (Wiki(name: zim.lastPathComponent)?.project ?? "wikipedia") == "wikipedia" }

    /// Marks Wikipedia and its index in `folder` as not to be backed up. iOS backs up Documents to
    /// iCloud and to a computer by default, and a 53 GB file that can be downloaded again would use
    /// the reader's iCloud storage, or make the backup fail for want of it. Done each time the files
    /// are looked for, so that files dragged in from the Finder, or replaced, are marked too. A
    /// folder the reader chose is theirs, and left alone. The mark is an extended attribute: it
    /// changes neither the size nor the date that `stamp` reads.
    nonisolated static func keepOutOfBackups(in folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where [".zim", ".zim.idx", ".zim.words", ".zim.places"].contains(where: name.hasSuffix) {
            keepOutOfBackups(folder.appendingPathComponent(name))
        }
    }

    nonisolated static func keepOutOfBackups(_ url: URL) {
        var url = url
        guard (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Lets go of the files while the app is out of sight, so that they can be replaced: a
    /// deleted file that is still open goes on taking up its space.
    func suspend() { library?.release() }

    /// Before files are deleted from the downloads screen: closes the Wikipedia open now if it is
    /// among them. `reload` afterwards opens whatever is left.
    func letGo(of names: Set<String>) {
        guard let library, names.contains(library.fileName) || names.contains(library.fileName + ".idx") else { return }
        library.release()
        state = .missing("")
    }

    private func zimFiles(in folder: URL) -> [(url: URL, size: Int, hasIndex: Bool)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return contents.filter { $0.pathExtension == "zim" }.map { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let hasIndex = FileManager.default.fileExists(atPath: url.path + ".idx")
            return (url, size, hasIndex)
        }
    }

    /// Tells one state of the files from another: which file, and the size and date of it, its
    /// index, and its words and places, so that any of them arriving later is noticed.
    private static func stamp(of zim: URL) -> String {
        [zim.path, zim.path + ".idx", zim.path + ".words", zim.path + ".places"].map { path in
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
            let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(path):\(size):\(date)"
        }.joined(separator: "|")
    }

    // MARK: A folder outside the app

    private static let bookmarkKey = "chosenFolder"

    /// Called with the folder picked in the system file browser.
    func choose(folder: URL) {
        chosenFolder?.stopAccessingSecurityScopedResource()
        _ = folder.startAccessingSecurityScopedResource()
        chosenFolder = folder
        if let bookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: LibraryStore.bookmarkKey)
        }
        reload()
    }

    private func restoreChosenFolder() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: LibraryStore.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        _ = url.startAccessingSecurityScopedResource()
        return url
    }
}

/// The articles read most recently, newest first, with how far down each one the reader was, and
/// whether an article was on screen when the app was last seen; and the articles the reader saved
/// to come back to. Kept across launches, so the app can open where it was left.
///
/// Each article belongs to a wiki (`Wiki`): Wikipedia and Wikivoyage both have a "Paris", and
/// each has its own place in it. Every list is kept whole, for every wiki, and each question is
/// asked of one wiki. What was kept before there were other wikis is English Wikipedia's.
@MainActor
final class History: ObservableObject {
    /// One article in a list, as kept. Fields added later are optional, so that what earlier
    /// versions kept still reads.
    struct Entry: Codable, Equatable {
        let title: String
        let path: String
        /// `Wiki.id`; nil for English Wikipedia, as everything kept before there were others.
        var wiki: String?

        init(title: String, path: String, in wiki: Wiki) {
            self.title = title
            self.path = path
            self.wiki = wiki == .wikipedia ? nil : wiki.id
        }

        func belongs(to wiki: Wiki) -> Bool { (self.wiki ?? Wiki.wikipedia.id) == wiki.id }
        var article: Library.Article { Library.Article(title: title, path: path) }
    }

    /// Recently read, newest first, at most `limit` of each wiki.
    @Published private var recent: [Entry] = []
    /// Saved by the reader, newest first. Unlike the recent ones they stay until removed, and so does
    /// how far each was read, after the article has left the recent ones.
    @Published private var kept: [Entry] = []
    /// By `key(wiki:path:)`: 0 at an article's top, 1 at its end. Not published: it changes with every scroll.
    private var positions: [String: Double] = [:]
    private var saving: DispatchWorkItem?
    private static let key = "recent"
    private static let positionsKey = "positions"
    private static let readingKey = "reading"
    private static let limit = 40

    /// The saved list, in a file of its own rather than with the settings: it has no limit.
    private static var savedFile: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("saved.json")
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: History.key),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            recent = list
        }
        if let data = try? Data(contentsOf: History.savedFile),
           let list = try? JSONDecoder().decode([Entry].self, from: data) {
            kept = list
        }
        if let kept = UserDefaults.standard.dictionary(forKey: History.positionsKey) as? [String: Double] {
            positions = kept
        }
        Spotlight.show(spotlit) // in step with the lists, whatever an earlier version left
    }

    /// What an article is known by, across wikis: its path in English Wikipedia, as before there
    /// were others, and `<wiki>/<path>` in any other. Reading places are kept under it.
    static func key(wiki: Wiki, path: String) -> String { wiki == .wikipedia ? path : "\(wiki.id)/\(path)" }

    /// Recently read in `wiki`, newest first.
    func articles(in wiki: Wiki) -> [Library.Article] { recent.filter { $0.belongs(to: wiki) }.map(\.article) }

    /// Saved in `wiki`, newest first.
    func saved(in wiki: Wiki) -> [Library.Article] { kept.filter { $0.belongs(to: wiki) }.map(\.article) }

    /// The article read last in `wiki`, and how far.
    func latest(in wiki: Wiki) -> (article: Library.Article, position: Double)? {
        recent.first { $0.belongs(to: wiki) }.map { ($0.article, position(of: $0.path, in: wiki)) }
    }

    /// Puts an article at the top of the list. One that was there keeps how far it was read.
    func add(path: String, title: String, in wiki: Wiki) {
        if let first = recent.first(where: { $0.belongs(to: wiki) }), first.path == path, first.title == title { return }
        var others = 0
        let kept = recent.filter { entry in
            guard entry.belongs(to: wiki) else { return true }
            guard entry.path != path else { return false }
            others += 1
            return others < History.limit
        }
        recent = [Entry(title: title, path: path, in: wiki)] + kept
        storeRecent()
    }

    /// Takes an article off the recently read list, and forgets how far it was read unless it is saved.
    func forget(path: String, in wiki: Wiki) {
        recent.removeAll { $0.belongs(to: wiki) && $0.path == path }
        storeRecent()
        save()
    }

    /// Empties the recently read list of `wiki`. Saved articles keep their places.
    func forgetAll(in wiki: Wiki) {
        recent.removeAll { $0.belongs(to: wiki) }
        storeRecent()
        save()
    }

    func isSaved(_ path: String, in wiki: Wiki) -> Bool { kept.contains { $0.belongs(to: wiki) && $0.path == path } }

    /// Puts an article at the top of the saved list.
    func addSaved(_ article: Library.Article, in wiki: Wiki) {
        kept = [Entry(title: article.title, path: article.path, in: wiki)] + kept.filter { !($0.belongs(to: wiki) && $0.path == article.path) }
        storeSaved()
    }

    /// Takes an article off the saved list, and forgets how far it was read unless it is a recent one.
    func removeSaved(path: String, in wiki: Wiki) {
        kept.removeAll { $0.belongs(to: wiki) && $0.path == path }
        storeSaved()
        save()
    }

    func position(of path: String, in wiki: Wiki) -> Double { positions[History.key(wiki: wiki, path: path)] ?? 0 }

    /// Notes how far an article in either list has been read. Kept a moment later, or at `save`.
    func setPosition(_ position: Double, of path: String, in wiki: Wiki) {
        let key = History.key(wiki: wiki, path: path)
        guard positions[key] != position,
              recent.contains(where: { $0.belongs(to: wiki) && $0.path == path }) || isSaved(path, in: wiki) else { return }
        positions[key] = position
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Keeps the reading places, of the articles in either list only.
    func save() {
        saving?.cancel()
        saving = nil
        let listed = Set((recent + kept).map { History.key(wiki: Wiki(id: $0.wiki), path: $0.path) })
        positions = positions.filter { listed.contains($0.key) }
        UserDefaults.standard.set(positions, forKey: History.positionsKey)
    }

    /// What Spotlight shows: the articles of both lists, of every wiki, each with its wiki. (One
    /// chosen there opens in a book of that wiki: see `RootView`.)
    private var spotlit: [(article: Library.Article, wiki: Wiki)] { (kept + recent).map { ($0.article, Wiki(id: $0.wiki)) } }

    private func storeRecent() {
        if let data = try? JSONEncoder().encode(recent) { UserDefaults.standard.set(data, forKey: History.key) }
        Spotlight.show(spotlit)
    }

    private func storeSaved() {
        if let data = try? JSONEncoder().encode(kept) { try? data.write(to: History.savedFile, options: .atomic) }
        Spotlight.show(spotlit)
    }

    /// Whether an article, rather than the search screen, was showing when the app was last seen.
    var reading: Bool {
        get { UserDefaults.standard.bool(forKey: History.readingKey) }
        set { if newValue != reading { UserDefaults.standard.set(newValue, forKey: History.readingKey) } }
    }
}
