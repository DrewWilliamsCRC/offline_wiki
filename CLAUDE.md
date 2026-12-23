# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

English Wikipedia, fully offline, on an Android e-ink reader. The content is a single `.zim` file
published by Kiwix (the `nopic` build: every article, no images, 52.7 GB). Two things live here:

- [wiki.sh](wiki.sh): a macOS shell script that downloads and verifies the `.zim`, builds the search
  index and the app, and copies everything to the e-reader over USB.
- [reader/](reader/): **Wiki Reader**, a purpose-built Android app that reads the `.zim` directly,
  plus the tool that builds its title index. It exists because Kiwix's own title search is very
  slow on this device.

[README.md](README.md) is the user-facing guide (setup, the on-device steps, how search ranks).

## Commands

```sh
./wiki.sh help            # every command
./wiki.sh fetch           # download + checksum the Wikipedia file into data/zim/
./wiki.sh index           # build data/zim/<file>.zim.idx, then its .words and .places
./wiki.sh app             # build data/app/wiki-reader-<hash>.apk
./wiki.sh push            # app + index + Wikipedia to the e-reader (skips what is already there)
./wiki.sh update          # move to Kiwix's newest snapshot end to end
./wiki.sh publish         # let the apps download every book: indexes + catalog.json to the GitHub release
bash -n wiki.sh           # the only "lint" for the script
```

Building the Gradle project directly (what `index` and `app` do):

```sh
cd reader && ANDROID_HOME=/opt/homebrew/share/android-commandlinetools \
  ./gradlew --no-daemon -q :indexer:installDist :app:assembleRelease
```

There is no unit test suite and no linter. Verification is done with the indexer's own commands,
which exercise the same `core` code the app runs. `ci/compare.sh <file.zim>` runs them and their
Swift counterparts over a set of searches and articles and fails on any difference, and
`ci/device.sh <file.zim>` runs `push`, `update` and `verify device` against a stand-in e-reader;
CI does both on every pull request (see Conventions).

```sh
I=reader/indexer/build/install/indexer/bin/indexer
$I search data/zim/<file>.zim <words>   # exactly what the app would list, with timing
$I random data/zim/<file>.zim [count]   # articles as the app's Random button would pick them
$I cat data/zim/<file>.zim <Path>       # an article's bytes (follows redirects)
$I sections data/zim/<file>.zim <Path>  # its section headings, as the app's Sections menu lists them
$I notes data/zim/<file>.zim <Path>...  # the note each footnote mark leads to, as the Android app shows it
$I articles data/zim/<file>.zim         # build its .words and .places from every article (after build)
$I words data/zim/<file>.zim <words>    # what "Search inside articles" would list, with timing
$I nearby data/zim/<file>.zim <lat> <lon>   # what Nearby would list there, with meters
$I info data/zim/<file>.zim
```

Work against a small build rather than the 52.7 GB file: `WIKI_BOOK` selects another Kiwix
Wikipedia, and every command honours it.

```sh
WIKI_BOOK=wikipedia_en_ray-charles ./wiki.sh fetch nopic   # 28 MB; has two published snapshots
WIKI_BOOK=wikipedia_en_top ./wiki.sh fetch nopic           # 2.7 GB; realistic, and also the ranking input
```

## The e-reader, and why testing is indirect

The device is a Viwoods AiPaper Reader, on Android 16 since late 2026, with the Play Store. It
shapes most decisions here:

- **adb is useless on it.** It appears in `adb devices`, but its firmware refuses shell commands,
  `adb install` and `adb push`. Nothing can be installed, launched or inspected from the Mac.
- **Files go over MTP** via the libmtp tools (`mtp-files`, `mtp-sendfile`, ...): Wikipedia and its
  index into the folder Wiki Reader was given (`Wikipedia` at the top of its storage), an APK into
  Download, where the user installs it by tapping it in the e-reader's file manager. Since 1.0 the
  app also comes from Google Play (see "Google Play" below), which installs and updates it.
- So **test in an emulator before pushing**, and expect each on-device round trip to cost the user
  manual steps. An Android 16 AVD shaped like the e-reader's screen (824x1648 at 300 dpi) works;
  `wikitest16` on this Mac (`wikitest` is an Android 14 one, for the oldest behaviour still met):

```sh
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools ADB_MDNS=0
$ANDROID_HOME/emulator/emulator -avd wikitest16 -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect &
adb -e install -r data/app/wiki-reader-*.apk
adb -e shell am start -n dev.offlinewiki.reader/.MainActivity   # then choose its folder: tap through the picker
adb -e push data/zim/wikipedia_en_top_nopic_*.zim /sdcard/Wikipedia/     # and its .idx; or download in the app
adb -e exec-out screencap -p > shot.png                                  # then look at it
adb -e shell settings put system font_scale 1.3                          # reproduces the e-reader's larger text
adb -e shell sync; adb -e shell reboot -p                                # to stop it: a hard stop loses writes
```

  `uiautomator dump` lists what is on screen with its position, for tapping by text through the
  folder picker and the app's own screens.

`adb` hangs at startup on this Mac unless `ADB_MDNS=0` is set.

MTP behaviour that the script works around (keep these in mind when touching `mtp_query`,
`push_file` or `cmd_update`):

- Sessions opened back to back fail while still exiting 0. Signs are `PANIC`, `Error <n>:`,
  "no devices", or a file listing with no files. Pause about 3 seconds between sessions and retry.
- `mtp-sendfile <local> <folder id>/<name>` keeps the **local** file's name; only the folder id in
  the second argument is used.
- There is no resume and no overwrite: a partial or outdated file must be deleted, then sent again.
- The e-reader must be in "File transfer" USB mode. In charge-only mode it is on USB (and in adb)
  but exposes no MTP interface.
- A file listing with no files in it is asked for again, and believed only when every try says the
  same (an e-reader with nothing on it yet). Any error text in between means "cannot talk to it".
- The awk programs that read a listing must read all of it. One that stops at its first match
  (`exit`) breaks the pipe on an e-reader with a few hundred files, and under `pipefail` that ends
  the script silently with status 141.
- A deleted file that an app still has open keeps its space. Wiki Reader therefore lets go of its
  files whenever it is not on screen (see Architecture); `push` says so when room is short.

The device half of `wiki.sh` is tested without the e-reader by `ci/device.sh <small file.zim>`. It
puts `ci/fake-mtp.sh` first on `PATH` under each libmtp tool's name, backed by a folder that plays
the e-reader, serves "Kiwix's" snapshots from a web server on this machine, and works in a scratch
folder, so it touches neither `data/` nor the network. `publish` goes to a stand-in `gh` there,
which keeps "GitHub's" release in a folder. `wiki.sh` reads these variables for it: `WIKI_DATA`
(where `data/` is), `WIKI_ZIM_URL` (where snapshots are listed and fetched: a folder for each project,
`wikipedia/`, `wikivoyage/`, as at Kiwix), `WIKI_MTP_PAUSE`
(seconds between sessions, 3 on a real device), `WIKI_DOWNLOADS` (the folder that is the Mac's
`~/Downloads`), and `WIKI_PUBLISH` and `WIKI_PUBLISH_REPO` (the books to publish, and where).
Add a scenario there when you change `push`, `update`, `verify device`, `publish` or `mtp_query`,
and check that it fails without the change.

## Architecture

```
Kiwix .zim ──indexer──▶ <file>.zim.idx ─┐
     │                                   ├─ MTP ─▶ e-reader Wikipedia/ ─▶ Wiki Reader
     └───────────────────────────────────┘
```

`reader/` has three Gradle modules:

- **core** (plain Kotlin, no Android): `ZimFile` reads the archive (directory entries by binary
  search, zstd clusters with a small cache); `TitleIndex` memory-maps and searches the index;
  `SearchText.normalize` turns titles and queries into the form the index is sorted in;
  `ArticleSections` finds an article's headings for the Sections menu; `TextIndex` and
  `PlaceIndex` read the words and places of the articles (below).
- **indexer** (JVM, runs on the Mac): `IndexBuilder` holds every title in memory, ranks, sorts and
  writes the index. Needs about 3 GB of heap for full Wikipedia and takes under a minute. `indexer
  articles` then reads every article's HTML (`ArticlePass`, a cluster at a time, in parallel) and
  writes the words and places (`TextIndexBuilder`, `PlaceIndexBuilder`): about 9 minutes for full Wikipedia
  (June 2026) on this Mac with others at work, 22 s for the "top" build, and at most 4.4 GB of
  memory, hence the indexer's 6 GB heap.
- **app** (Android): one activity swapping a `SearchScreen` and a `ReaderScreen`. Plain views and a
  WebView; no AndroidX, no JavaScript. The network is used only by the Downloads screen.

Things that span files:

- **The index format is a contract between `IndexBuilder.write` and `TitleIndex`.** Its layout is
  documented at the top of `TitleIndex.kt`. Change the layout and you must bump
  `TitleIndex.VERSION`, rebuild the index and push it again; the app refuses other versions.
- **Two more files beside each book, both optional: `<file>.zim.words` and `<file>.zim.places`**
  (#44, #45). Their layouts are at the top of `TextIndex.kt` and `PlaceIndex.kt`, contracts like
  the title index's, each with its own version, and each with a Swift reader in WikiCore that
  `ci/compare.sh` holds to the Kotlin. The apps use them only if they carry the `.zim`'s UUID, and
  do without them otherwise.
  - **Searching inside articles** (`TextIndex`): the words of each article's title and first 60
    words of its opening paragraphs, normalized as titles are, stop words left out. The articles
    are numbered by the title index's rank (`TitleIndex.articleRanks`), so each word's list of
    articles is in rank order and a search, which wants every word, stops at its first matches.
    Our own index rather than Kiwix's Xapian one, which is GPL. Only articles ranked at least
    `MIN_ARTICLE_RANK` are in it. "top": 5 MB; full Wikipedia: 459 MB, for 7.3 million articles and 4.1 million
    words; a search takes about 4 ms on this Mac.
  - **Nearby** (`PlaceIndex`): each article's coordinates, from the page's own (`wgCoordinates`,
    which newer builds and Wikivoyage have) or else its first `<span class="geo">`, sorted by a
    0.1° grid. A search reads the cells around the place a ring at a time until the next ring can
    only hold farther ones, within 200 km; near a pole, rows out of reach are skipped. Distances
    are haversine, with degrees turned into radians the same way in both languages so that they
    round alike. Wikivoyage: 29,548 places; "top": 6,853; full Wikipedia: 1,332,750 (21 MB).
- **`SearchText.normalize` is shared by the indexer and the app and must give identical results in
  both.** Changing it invalidates existing indexes without changing their version.
- **Search** is binary search for the query's prefix range, then the best-ranked entries of that
  range via stored block maxima (`TitleIndex.Ranks`), in three passes: titles starting with the
  query, titles with a later word starting with it, then all words in any order. A search that
  still has fewer than eight results adds up to eight near misses (`TitleIndex.nearMisses`):
  every spelling one slip from the query (a letter dropped, added, changed, or two swapped, the
  first letter kept), each looked up as a title prefix. It needs nothing new in the index, and
  takes about 0.15 ms a search in Swift on this Mac, on the full file.
- **Ranking** is decided at build time in `IndexBuilder.rankArticles`. The ZIM has no page-view
  data, so rank comes from membership of Kiwix's "top articles" build (passed to `indexer build` as
  a second file), article length, and capped inbound-redirect count. Redirect titles get a fraction
  of their article's rank. Random uses the rank too: it only picks articles at or above
  `TitleIndex.MIN_ARTICLE_RANK`, which the forwarding pages described below fall under.
  Wikivoyage is ranked with Wikipedia's "top" build too, since it names places as Wikipedia does
  ("par" then lists Paraguay and Parma before the districts of Paris); Wiktionary is not, since the
  list would put Paris and Goofy before park and good (`cmd_index`). A category's page
  (`Category:…`), which Wiktionary has, as does Kiwix's Ray Charles build of October 2026, is a
  list, the longest kind of page, so it ranks 0: findable, but after every word starting the
  same, and never Random's. The parts of a category's list (`_categories_partials_…`), which
  Kiwix's own reader fetches with a script, are left out of the index.
- **The app finds its data by convention**: a `*.zim` with a `<name>.zim.idx` beside it, in the
  one folder the reader gave it. On Android that is chosen once through the system's folder
  picker, which grants that folder alone, with lasting permission (`Folder.kt`): Google Play does
  not allow "all files access" to an app like this, and Android will not grant the Download folder
  itself, so the folder is `Wikipedia` at the top of storage, where `push` copies to. Files are
  reached as documents, by name, and opened from file descriptors, which is why `ZimFile` and
  `TitleIndex` take a `FileChannel`. On iOS it is the app's Documents folder. Of each
  book (`<book>_<flavor>`, the name without its `_<year>-<month>.zim`) only the newest snapshot
  counts (`Library.findZim`, `LibraryStore.reload`). Of those, a book the reader opened from the
  downloads screen comes first, for as long as it is there, and is forgotten when it is deleted
  there (`Library.choose` on Android, `LibraryStore.open(book:)`, kept as `preferredBook`, on
  iOS); then a Wikipedia before a Wikivoyage or Wiktionary (the dictionary, at 15 GB, is bigger
  than Wikipedia's "top" build); then the biggest. Newest before biggest, because an update can be
  smaller than what it replaces (Kiwix's "top" with pictures went from 7.8 to 6.5 GB) and an older
  copy may linger beside it. On iOS the search screen's last line names the copy open when there
  are several (`Snapshot.kind`), and `-preferredBook <book>` sets the choice for one launch, as
  the UI tests do.
- **Both apps hold the files open only while on screen** (`Library.hold` and `release`, called from
  `MainActivity.onStart`/`onStop` and, on iOS, from `HoldsFiles`, once every window is out of
  sight). Out of sight, a read opens them for just that read. Otherwise a snapshot deleted over USB
  would keep its 53 GB and `update` could not send the new one. Coming forward, each app compares
  the files' names, sizes and dates with what it opened (`Library.changed`, `LibraryStore.reload`)
  and starts afresh if they differ, which is also how a newly copied index is noticed. On Android
  the index is memory-mapped and only unmapped by the garbage collector, hence the `gc()` in
  `onStop`.
- **Both apps open where they were left.** The history keeps, per article, how far down it the
  reader was (0 to 1), and whether an article or the search screen was showing. Recently read
  articles reopen at that place; search results open at the top. **Each wiki has its own
  history** (`Wiki`, from the file's name: `wikivoyage_en`), as Wikipedia and Wikivoyage both have
  a "Paris": every entry is kept in one list with its wiki, none meaning English Wikipedia (all
  that was kept before), and each screen asks for its own. On iOS a reading place is kept under
  `History.key(wiki:path:)`, the path alone for English Wikipedia. Every size of a wiki shares its
  history, since their paths are the same. Android has no scripts, so it
  scrolls after the page has loaded and its height has stopped changing (`ReaderScreen.settle`);
  iOS scrolls with one script call when the page finishes.
- **When titles cannot be searched, the search screen says why** (`Library.indexProblem`): the
  index is missing, cut short, of another version, or built for another file. The wording for the
  first three comes from `TitleIndex` in each language.
- **Both apps can download Wikipedia, Wikivoyage and Wiktionary, each with its index**
  (Downloads.kt and DownloadScreen.kt on Android; Downloads.swift and DownloadsView.swift on iOS),
  under a heading for each wiki. What they offer is `catalog.json` on
  this repository's GitHub release `downloads`, written and uploaded by `./wiki.sh publish`: each
  book's index (uploaded there, since only this repository builds it) and its `.zim` (fetched
  from Kiwix's own address), each with its size and SHA-256. The address is built into three
  places that must agree: `Catalog.URL` (Kotlin), `Catalog.url` (Swift) and `PUBLISH_REPO` and
  `PUBLISH_TAG` in `wiki.sh`. The catalog is untrusted input: each app accepts only plain
  `.zim`/`.zim.idx` file names, HTTPS addresses and 64-hex checksums. Wikipedia is listed under
  `books`, and Wikivoyage and Wiktionary under `more_books`, which the apps from before them do
  not read: those would call each one Wikipedia, and Android's could not open one beside a
  Wikipedia. On iOS, `WIKI_CATALOG=<file>` reads a catalog from the Mac's disk instead, for
  development and `WikisUITests`.

  `publish` goes through `PUBLISH_BOOKS` (every English size of Wikipedia, then Wikivoyage with and
  without pictures, then Wiktionary, which Kiwix publishes without only) and offers Kiwix's newest snapshot
  of each. Its index is the one built here, or else the one already on the release, or else the
  snapshot is downloaded, indexed and deleted again; a size this Mac has no room to download is
  skipped with a note. Sizes and checksums come from Kiwix, so no `.zim` has to stay here. Run it
  again when Kiwix publishes: that is how the apps learn of updates. As of 2026-11-27 the release
  offers four sizes; "all, introductions only" (14 GB) and "all, with pictures" (128 GB) await a
  Mac with that much room free. Rules both apps follow:
  - **A file is used only once it is whole and its SHA-256 matches.** Android writes
    `<name>.part` in the folder, carries a stopped one on with an HTTP range from its size as it
    is then (never a listing kept from a moment before), checks it and renames it.
    iOS uses a background `URLSession`, which carries on with the app suspended and leaves resume
    data when stopped; a file that has arrived waits in Application Support/Downloads until it
    is checked, then moves into Documents. Checking 53 GB takes a minute or more. iOS gives
    each read of the check an `autoreleasepool` of its own: without one the whole file stayed in
    memory, and iOS ended the app at every launch (#54). The simulator sets no memory limit, so it
    cannot show that, but `footprint <pid>` gives a simulator app's `phys_footprint_peak`.
  - **The index comes first**, the `.zim` last: an index alone is harmless, as both apps look
    for a `.zim`, so Wikipedia appears to the app only when it is complete.
  - **Wi-Fi only, and room checked first** (the space still needed plus 100 MB). One book at a
    time.
  - **Every size Kiwix publishes can be offered**, each a book of its own: all of English
    Wikipedia or its best-known articles, with pictures (`maxi`), without (`nopic`) or only the
    opening paragraphs (`mini`). The reader handles pictures: they sit in uncompressed clusters,
    which `ZimFile` reads directly. Wikivoyage (0.3 GB, 1.1 GB with pictures) and Wiktionary
    (15 GB; its index is 378 MB) are read as Wikipedia is, and named as what they are on screen
    (`Library.wikiName`): the search screen's title (on iOS its last line, as the title there is
    the app's name), "Downloading Wikivoyage", Open on Wiktionary. A wikipedia.org address pasted
    while one of them is open is answered with a note.
  - **Updates**: a book whose snapshot here is older than the catalog's offers Update. The new
    one downloads beside the old, and the old one (with its index) is deleted once the new one is
    checked and in place. If both will not fit but the new one would without the old, it offers
    Replace instead, which asks, then deletes the old one first. Delete removes a book, also
    after asking (in place on Android, where dialogs animate; a confirmation dialog on iOS).
    Before deleting, each app closes the file if it is the one open (`MainActivity.letGo`,
    `LibraryStore.letGo`), since a deleted file that is still open keeps its space.
  - **A file is flushed to disk before it takes its name**, so that a device that loses power
    just after is not left with an empty file under the final name. (A hard stop of the emulator
    did exactly that to an index before this.)
  - Android runs the download in a foreground service (`dataSync`) with a wake lock, and the
    screen reads `Downloads.status` every two seconds, changing only text that changed (e-ink).
    iOS wakes through `AppDelegate`'s background-session handler.
  - **iOS says how a download ended when the app is out of sight**, with a notification in the
    downloads screen's words (`Downloads.tell`): ready, stopped, or arrived but still to be
    checked. Permission is asked when the first download starts, not at launch. A check that
    starts out of sight asks for background time (`Downloads.holdOn`), which iOS limits to about
    half a minute: enough for the smaller sizes, not for the full Wikipedia's 54 GB. When it runs
    out the notification says to open the app to finish, and never that the book is ready, and
    the check carries on when the app comes forward. A tap on a stopped or unchecked one opens
    the downloads screen. The simulator does not enforce the limit (a check there runs to the end
    out of sight), so that path shows only on a device.
  - A first Wikipedia opens as soon as it arrives, judged at the moment the download ends (not
    later, when a deletion has left nothing open). One that arrives while another is open is not
    switched to on the spot, so as not to pull the reader out of an article: the downloads
    screen offers Open, and otherwise the app moves to it the next time it comes forward, as it
    does for files copied over, if it comes first by the rule above. Both apps' downloads
    screens offer Open on every book on the device but the one open. On iOS the downloads sheet
    hangs off `RootView`, not the screen beneath, which can change while it is up.
- **Articles are served to the WebView** from `https://wiki.offline/<zim path>` through
  `shouldInterceptRequest`, so the articles' relative links and stylesheets resolve unchanged.
  `ReaderScreen.STYLE` is injected into each article to adapt Wikipedia's CSS for e-ink.
- **The Sections menu** lists what `ArticleSections.parse` finds in the article's HTML: every
  `<h2>` to `<h6>` with an `id`, which is also the anchor to scroll to. Each app reads them as it
  serves the page. The two jump differently. Android has no scripts, so it loads the page's own
  address with `#id`: no reload, and Back returns to where the reader was, as it does after any
  link within the page. iOS scrolls with a script call of its own, which adds nothing to back/forward.
  Both stylesheets set the headings' `scroll-margin-top`, which Wikipedia's skin puts at 75px for
  a sticky header that is not there.
- **A tap on a footnote mark shows its note** over the article, in both apps. Android has no
  scripts, so `ReaderScreen.withNotes` rewrites each `href="#cite_note-…"` it serves to
  `wikinote:cite_note-…`, which reaches `shouldOverrideUrlLoading` (a link within the page might
  only scroll), and `ArticleNotes.find` in `core` takes the note from the article's HTML: the
  `reference-text` after the element with that id, without the back-links (^), `<style>` or
  `<link>`. Older builds write `class="reference-text"`; newer ones (the Ray Charles file)
  `class="mw-reference-text reference-text"`, and number their marks apart from the ids. In the
  note, a link to another note replaces it, others open as the article's do, and a note that
  cannot be found is jumped to as before. Back closes it, as does following a link in the article
  above it, and the page keys page through it.
  `indexer notes` lists the note behind every mark of an article: none missing in about 5,000
  notes from 130 articles of the June 2026 file and the Ray Charles one. Only Android uses
  `ArticleNotes`; iOS reads the note from the page with a script (`NoteView`), so there is no
  Swift copy to keep in step.
- Wikipedia contains over a million tiny HTML pages that only forward to a section of another
  article (a meta refresh). They are HTML entries, not ZIM redirects, so the index lists them as
  low-ranked articles and the reader passes through them.

ZIM details that are easy to get wrong: this file uses the new namespace scheme (content in `C`,
indexes in `X`), has **no** title pointer list (`titlePtrPos` is all ones; only
`X/listing/titleOrdered/v1` exists), and every content cluster is zstd.

## iOS (ios/)

An iPhone/iPad version that reads the same `.zim` and `.zim.idx` files. **It is called Offgrid
Encyclopedia**, and `Offgrid` under its icon, where the full name does not fit. It was Wiki Reader
until Apple rejected 1.1 (build 11) in December 2026 for using Wikipedia's brand in its name
(guideline 4.1(c)). So no name a person sees may hold "Wiki": not the app's, a screen's title, a
widget's, a Shortcuts action's or a keyword. Saying that the content is Wikipedia's is fine. The
bundle ID, the App Group, `wikireader://` and the Xcode targets keep the old name, as changing the
first three would break installed copies. The Android app is still Wiki Reader.

- `ios/Package.swift` defines **WikiCore**, a Swift port of `reader/core` (`ZimFile`, `TitleIndex`,
  `SearchText`), and **wikicheck**, a command-line tool for comparing it with the Kotlin code.
- `ios/App/Sources` is the SwiftUI app: `SearchView`, `ArticleView`, and `WebController`, which
  serves articles to a WKWebView from `wiki://offline/<zim path>` through a `WKURLSchemeHandler`
  (`ArticleServer`). `ios/App/UITests` drives it in the simulator.
- `ios/project.yml` describes the Xcode project; `xcodegen generate` writes `WikiReader.xcodeproj`,
  which is git-ignored.

As of 2026-11-16 the app builds, its UI tests pass in the iPhone and iPad simulators against the
full Wikipedia file, and it runs on a real iPhone with that file in its Documents folder.

**Look at the device before saying what it has or needs.** Unlike the e-reader, a paired iPhone or
iPad can be inspected and installed to from the Mac, over USB or Wi-Fi:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun devicectl list devices                         # paired devices, their ids, whether reachable
xcrun devicectl device info apps --device <id>       # is the app installed, and which version
xcrun devicectl device info files --device <id> --domain-type appDataContainer \
  --domain-identifier dev.offlinewiki.reader --subdirectory Documents     # its .zim and .zim.idx

# Build for a device and install. Xcode must be signed in to an Apple developer account. The team
# id goes on the command line, not into project.yml: this repository is public.
cd ios && xcodegen generate
xcodebuild -project WikiReader.xcodeproj -scheme WikiReader -configuration Release \
  -derivedDataPath DerivedData -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=<team id> build
xcrun devicectl device install app --device <id> DerivedData/Build/Products/Release-iphoneos/WikiReader.app
```

Installing over the app keeps its Documents folder, so the 53 GB file is not copied again. Raise
`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `ios/project.yml` for every build that goes to
a device; otherwise the installed build cannot be told from the one before it. Installing changes
the user's own phone, so ask first.

**TestFlight.** The app also ships through TestFlight, to internal testers only: testers are App Store
Connect users on the owner's team (at most 100), and no Beta App Review is involved. Its App Store
Connect record is for bundle ID `dev.offlinewiki.reader`, which can never be changed. The setup
copies the one the owner's Lighthouse Mobile app uses, on the same team.

- **Upload with `ios/scripts/testflight-upload.sh`** from the main checkout at `origin/main`: it
  refuses another branch, a stale checkout or uncommitted changes in `ios/`. It generates the
  project, then archives and uploads with `xcodebuild` and an App Store Connect API key, so the
  Xcode app's own sign-in is not needed. The options are in `ios/ExportOptions-TestFlight.plist`.
  Xcode raises the uploaded build's number past the last upload (`manageAppVersionAndBuildNumber`);
  raise `MARKETING_VERSION` for a new version as before.
- **The key and the team id stay outside the repository**, which is public:
  `~/.appstoreconnect/private_keys/AuthKey_<key id>.p8` (mode 600), and `ASC_KEY_ID`,
  `ASC_ISSUER_ID` and `DEVELOPMENT_TEAM` in `~/.appstoreconnect/wiki-reader.env`. It is a Team key
  with the Admin role (Users and Access, Integrations, App Store Connect API), so the same key
  serves every app on the team. Never commit either file or paste the `.p8` into a chat. The export
  options name no team: the export uses the one the archive was signed for.
- **An API key cannot create the App Store Connect record.** It is made once on the website (Apps,
  +, New App), choosing the bundle ID from the list; until then an upload is refused. Testers are added there too: TestFlight, an
  internal group with access to every build, and its members, each already a user of the team.
- **An App Group is set up by hand** on developer.apple.com. Signing with the API key
  (`-allowProvisioningUpdates`) creates a new App ID (the widget's) and turns on its App Groups
  capability, but cannot register the group or assign it, and the archive then fails with
  "Provisioning profile … doesn't match the entitlements file's value for the
  com.apple.security.application-groups entitlement". So `group.dev.offlinewiki.reader` was
  registered there (Certificates, Identifiers & Profiles, Identifiers, App Groups) and assigned
  to both `dev.offlinewiki.reader` and `dev.offlinewiki.reader.widget`, on 2026-11-29, before 1.1
  could upload. A new capability of that kind, such as an iCloud container, needs the same. It
  changes the owner's account, so ask first. Simulator builds need none of it.
- **A build stops opening 90 days after its upload.** Upload a new one before then, even with no
  change.
- **The App Store listing** (texts, age rating answers, review notes, and how its screenshots are
  taken) is `ios/AppStore.md`, with the screenshots in `ios/AppStore/screenshots/`. A build can be
  chosen for an App Store version only if its `MARKETING_VERSION` equals that version's number
  (the first release is 1.1: see `ios/AppStore.md` for why 1.0 was withdrawn and the version
  renamed), and only if it was not uploaded as internal only: the export options leave
  out `testFlightInternalTestingOnly`, which builds 4 to 7 had. App Store Connect shows the app's
  icon only once a build is chosen for the version; until then the Apps page shows a placeholder.
- **The icon** is a row of encyclopedia volumes, drawn by `ios/scripts/draw-icon.swift` into
  `ios/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png`. It replaced a serif W before the first
  review, as that looked too much like the Wikipedia app's own icon (App Review guidelines 4.1 and
  5.2.1). Keep it clear of Wikipedia's W and globe, and of Apple Books' open book. The same script
  draws the Android launcher icon (`--android`, a vector drawable), Google Play's 512 px icon and
  its feature graphic (`--feature`); the comment at its top gives each command. Play Console's
  copies are uploaded by hand.
- **The privacy manifest** is `ios/App/PrivacyInfo.xcprivacy`. App Store Connect wants a reason for
  each "required reason" API: it declares `UserDefaults` (`CA92.1`), file timestamps (`C617.1`
  for the Documents folder, `3B52.1` for a folder the reader picked), which `LibraryStore.stamp`
  and the `fstat` in `TitleIndex` use, and disk space (`E174.1`), which `Downloads.start` checks.
  Using another such API (system boot time, the active keyboards) means adding it there.
- **`ITSAppUsesNonExemptEncryption` is `NO`** (`ios/App/Info.plist`): the only encryption is the
  HTTPS of the downloads, through Apple's own `URLSession`, which is exempt. Adding encryption of
  its own means answering Apple's export questions again.
- **Not in CI.** Uploading from CI would need the API key on the runner. CI does check that the
  script parses.

```sh
cd ios && swift build -c release          # WikiCore + wikicheck; needs only the command-line tools
W=ios/.build/release/wikicheck; K=reader/indexer/build/install/indexer/bin/indexer
$W search <file.zim> <words>              # must equal `$K search ...` minus its last (timing) line
$W cat <file.zim> <Path> | shasum         # must equal `$K cat ...`
$W sections <file.zim> <Path>             # must equal `$K sections ...`
$W random <file.zim> [count]              # random picks; not comparable, but the same rule as `$K random`
$W normalize <file.zim> [step]            # re-derives the index's normalized titles in Swift

# The app and its UI tests need Xcode itself. xcode-select points at the command-line tools on
# this Mac, so name Xcode per command instead of switching it (which needs sudo):
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd ios && xcodegen generate
xcodebuild -project WikiReader.xcodeproj -scheme WikiReader -derivedDataPath DerivedData \
  -destination 'generic/platform=iOS Simulator' build
TEST_RUNNER_WIKI_DIR=$PWD/../data/zim TEST_RUNNER_SHOT_DIR=<folder for screenshots> \
  xcodebuild test -project WikiReader.xcodeproj -scheme WikiReader -derivedDataPath DerivedData \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

Things to know:

- **There are now two implementations of the index format, the search order,
  `SearchText.normalize` and `ArticleSections`.** A change to any of them in Kotlin must be mirrored
  in Swift, then checked with the commands above, or all at once with `ci/compare.sh <file.zim>`
  (`ALLOWED_NORMALIZE_DIFFERENCES=10` for the full file, `=1` for the "top" one, `=588` for the
  full Wiktionary of November 2026, and none for Wikivoyage). On the June 2026
  file both return byte-identical articles and identical results for every query tried, and the
  same sections for the 549 articles compared across both files. The rules for sections are
  written out at the top of `ArticleSections.kt`; keep to them exactly, down to which entities
  are decoded.
- `wikicheck normalize` reports ten differing titles out of 16.8 million. They are letters added to
  Unicode after the version the indexer's JVM knows; that gap cannot be closed from Swift. The
  full Wiktionary has 588 out of 12.3 million, nearly all CJK characters of the latest extensions
  in titles such as "Category:Chinese terms spelled with 𮯱": the JVM drops the character, so iOS
  cannot find those titles by it.
- The command-line tools alone cannot compile SwiftUI views: in this SDK `@State` is a macro whose
  plugin ships only with Xcode. `swift build` therefore covers WikiCore and wikicheck, not the app.
- Apple's Compression framework has no zstd, hence the `facebook/zstd` package dependency.
- The app looks for files in its Documents folder (Finder file sharing, or the Files app), in a
  folder the user chose, and in `WIKI_DIR` if that environment variable is set. Simulator apps can
  read the Mac's disk, so `WIKI_DIR` lets the UI tests run against the real 52.7 GB file in
  `data/zim` without copying it. By hand:
  `SIMCTL_CHILD_WIKI_DIR=$PWD/data/zim xcrun simctl launch booted dev.offlinewiki.reader`.
- **A web view can say a page has finished before it knows the page's title** (about one load in
  nine in the iPad simulator). `WebController` therefore watches `title` and files the article in
  the history once both have happened. Reading `webView.title` in `didFinish` blanks the title bar
  and drops the article from the history on those loads.
- **`ChooseUITests`** (`TEST_RUNNER_CHOOSE=1`) opens one of two books from the downloads screen
  and back. The two are the catalog's own files cloned into the app's Documents (`cp -c`, which
  takes no room, even of the 53 GB file), as the comment at its top shows; it needs the network
  for the catalog. Remove the clones afterwards, or the `WIKI_DIR` tests see each book twice.
- **`WikisUITests`** needs Kiwix's "top" Wikipedia, its Wikivoyage and its full Wiktionary in
  `TEST_RUNNER_WIKI_DIR` (clones of them, `cp -c`, take no room) and skips without them. It reads
  in each, then checks that each lists only its own history and names itself, and that the
  downloads screen heads each wiki (with a catalog of its own, through `WIKI_CATALOG`).
- **`ArticleIndexesUITests`** needs Wikivoyage with its words and places in `TEST_RUNNER_WIKI_DIR`
  (`indexer build`, then `indexer articles`). It searches inside articles, and opens Nearby at
  Shibuya through `-nearbyAt <lat>,<lon>`, which `Locator` reads in place of the device's
  location: a test cannot move the simulator. `xcrun simctl location <device> set <lat>,<lon>`
  does, by hand.
- **Four more UI tests use the network.** `testDownloadsListsWhatCanBeDownloaded` reads the published
  catalog. `NoticeUITests` (`TEST_RUNNER_DOWNLOAD=1`) downloads the 0.3 GB build with the app sent
  to the home screen, waits for the notification that it is ready, taps it, and deletes the book
  again. The first download makes iOS ask about notifications; the tests answer through SpringBoard
  (`allowNotifications`). `DownloadUITests` downloads the best-known articles for real (about 3 GB,
  five minutes or more), pausing, carrying on and relaunching on the way, so it runs only with
  `TEST_RUNNER_DOWNLOAD=1`, and wants a fresh app: `xcrun simctl uninstall <simulator>
  dev.offlinewiki.reader` first. `UpdateUITests` (`TEST_RUNNER_UPDATE=1`) updates an older snapshot
  of the 0.3 GB build and then deletes it; the older snapshot is the catalog's own file copied into
  the app's Documents under an earlier date, as the comment at its top shows. The downloads list
  makes only the rows on screen, so the tests scroll to a book before using it. In the Android
  emulator the same is done by hand: rename a `.zim` and its `.idx` to an earlier date to get
  Update, `fallocate` a file in `/data/local/tmp` to run short of room for Replace, and
  `truncate -s <size>` on a `.part` to see the checksum refuse a damaged file.
- **Wikipedia stays out of backups.** iOS backs up Documents and Application Support to iCloud
  and to a computer. `LibraryStore.keepOutOfBackups` marks each `.zim` and `.zim.idx` in Documents
  as excluded (`isExcludedFromBackup`) every time `reload` looks for files, and after a download
  is moved into place; `Downloads.waiting` is excluded whole. The mark is an extended attribute,
  so it changes neither the size nor the date `LibraryStore.stamp` reads (checked). A folder the
  reader chose is theirs, and left alone.
- **Article text follows the system's text size.** The stored `textSize` is a percent of the
  system's body size; `ArticleView` shows the article at that times `UIFontMetrics`' scale for
  the current Dynamic Type size (capped at 400%), and again when the setting changes. Before 0.7
  it was a percent of WebKit's own size, so `adoptSystemTextSize` converts a stored size once
  (`textSizeFollowsSystem`) to the step that looks the same. `simctl spawn defaults` writes a
  settings file the app does not read; write `<container>/Library/Preferences/dev.offlinewiki.reader`
  instead, by path.
- **Articles are shown in WebKit's mobile mode on iPad too** (`preferredContentMode = .mobile` in
  `WebController.init`). In the desktop mode an iPad gets by default, `-webkit-text-size-adjust`
  does nothing, so A- / A+ never changed an iPad's text (the size test found it), and a page with
  wide content (Paris, with its infobox) was shrunk to fit, its text smaller than other articles'.
  An iPhone is in mobile mode anyway.
- **On a wide screen the text keeps to a centred 40em column** (`ArticleServer.style`): an iPad,
  or an iPhone turned sideways. Tables and the infobox keep the whole width. The rules sit in a
  container query on `.mw-parser-output`, so where the column would not fit (a phone held upright,
  or text made large) nothing changes, side margins included. From 1120 points the skin makes
  `.mw-body` a grid, where auto margins shrink an item to its content, so the title bar (and the
  categories and licence line at the end) get a width rather than a limit. `em` follows A- / A+,
  so a line holds the same words at any text size. `testLinesStayReadableOnAWideScreen` turns the
  iPad sideways and measures the widest text outside tables; it is skipped on iPhone.
- **The article menu** (a `ToolbarItem(.primaryAction)` in `ArticleView`) holds Save (or Remove
  from Saved), Find in Article, the system's find bar (`isFindInteractionEnabled`), and Share and
  Open on Wikipedia. Save, Share and Open use `WebController.article`: the page on screen as filed
  in the history, nil for "Not found" and forwarding pages. The address is
  `https://<language>.wikipedia.org/wiki/<path>`, the language taken from the file's name and the
  path percent-encoded, "?" included. Further article actions belong in this menu: the bottom bar
  is full.
- **Saved articles live in `History`**, beside the recent ones: `History.saved(in:)`, newest first, with
  no limit, in `Application Support/saved.json` (backed up, unlike Wikipedia: it is small and
  cannot be downloaded again). Reading places are kept for the articles in either list
  (`History.save` prunes the rest), so a saved article keeps its place after it has left the 40
  recent ones. The search screen lists Saved above Recently read; a row of either is swiped away
  (`forget`, `removeSaved`), and Clear in Recently read's header asks, then empties it
  (`forgetAll`), each for the wiki open only. The Android app has neither yet.
- **Listen** (in the article menu) reads the article aloud with `AVSpeechSynthesizer`
  (`Speaker.swift`), whose voices need no network. `WebController.readableText` collects, with one
  script call, the headings, paragraphs and list items of `.mw-parser-output` in reading order,
  without tables, infoboxes, references, footnote marks, pronunciations (`.IPA`, `.ext-phonos`) or
  hidden elements, and marks each in the page (`data-wr-say`) for `showSpoken` to scroll to. The
  text is taken once, at the start, so nothing stays open while the app is out of sight; the
  `audio` background mode (`Info.plist`) keeps it reading with the screen locked, and the Lock
  Screen's controls skip by section. One utterance a part, so progress is known; a restart bumps a
  generation, so callbacks from what was stopped are ignored. It stops when the article screen
  goes. The tests launch with `-speechVolume 0`, which `Speaker` reads, or the simulator reads out
  loud.
- **A tap on a footnote mark** ([12], a link to `#cite_note-…`) shows the note in a sheet
  (`NoteView`) instead of jumping to the references; its links open as in the article. The tap is
  caught by a `WKUserScript` of ours in the `.defaultClient` content world, which calls
  `preventDefault` and posts the note's id (`NoteTaps`): WebKit scrolls to a fragment in the same
  page even when `decidePolicyFor` cancels the navigation (found in the iOS 26.2 simulator). The
  note's text and links are read with `callAsyncJavaScript` from `.reference-text`, without its
  back-link (^) or styles; if that fails, the page jumps as before. Android shows notes too, from
  the HTML (see the footnote note under Architecture).
- **A long press on a link** (`WebController`'s `WKUIDelegate` extension) previews the article
  it leads to: its title and opening paragraph (`ArticleServer.summary`: the first `<p>` with
  real text, footnote marks, styles and the ⓘ of sound files left out, a forwarding page followed
  once), read off the main thread, with Open, Save, Share and Copy Title. Tapping the preview
  opens it. A link out of Wikipedia gets Open in Browser and Copy Link; one within the page
  (a footnote, a section) gets no menu, since WebKit's own preview would try the web. The preview's
  texts reach UI tests as "other" elements, not static texts.
- **The search screen is a split view** (`NavigationSplitView`): its list selects the article
  (`SearchView.selection`), which the detail column shows in a `NavigationStack` of its own, a new
  `ArticleView` per article (`.id(reading)`). On an iPad the list is a sidebar beside the article,
  so a search leaves the article on screen (`showSearch` clears the selection only in a compact
  width); on an iPhone the two collapse into one screen after another, as before.
- **More than one window, on an iPad** (`UIApplicationSupportsMultipleScenes`): Open in New Window
  (the article menu, and a row's context menu) opens `ArticleWindow`, a second `WindowGroup` keyed
  by the article's wiki and path (`Wiki.qualified`, "wikivoyage_en/Paris"). With another book open
  since (chosen in Downloads), it says its article is in the other wiki rather than show the same
  path in this one (no test sees it: the search's window, brought forward by the switch, can
  cover it whole); a window from before had a path alone, shown in the open book. Wikipedia's files are let go only once every window is in the background
  (`HoldsFiles`, which each window's root carries, looks at `connectedScenes`), since one window
  going away must not close the files under another. Each main window keeps its own `Requests` for
  what iOS sends it (a link, Spotlight); Shortcuts and Siri go to `Requests.shared`, which the first
  window to see a request takes. A link or a Spotlight result goes to a main window and brings it
  forward (`handlesExternalEvents`): an article window has no search, so it takes none, and none
  makes one. iOS hands a Spotlight result to the window in front all the same (it has no address
  to match), so `ArticleWindow` passes it on as the app's own link (`WidgetFeed.link`, with its
  wiki).
  `testLinksReachTheSearchFromAnArticleWindow` covers both. The downloads sheet is the app's
  (`Downloads.showing`), so it shows in each main window at once.
- **Links into the app** (`Links.swift`): `wikireader://article/<path>`, `wikireader://search?q=`
  and `wikireader://open?url=<wikipedia.org address>`, declared in `Info.plist`
  (`CFBundleURLTypes`). `RootView.onOpenURL` hands a `Link` to `Requests`; `SearchView` takes it
  (in `onChange`, and in `onAppear` for one that came before a Wikipedia was open) and replaces
  whatever is on screen. `article/<path>?wiki=<id>` (`wikivoyage_en`, only a Wikimedia project's:
  `Wiki.known`) names the article's wiki, as widget taps and Spotlight results do: `RootView.take`
  first opens a book of that wiki if the open one is of another (`store.open(book:)`, as choosing
  Open in Downloads does), and the new search screen takes the link as it appears. With no book of
  that wiki on the device, the search screen says so in an alert, with Downloads. Without a wiki
  (Shortcuts, links from before) it opens in the open book. `testLinksOpenInTheirOwnWiki` covers
  this, Spotlight included; it starts without `-preferredBook`, which would hold the book for the
  whole launch, so that `store.open(book:)` could not change it. A wikipedia.org address typed or pasted into the search field is read the
  same way (`Link.page(typed:)`) and found with `Library.article(at:)`, which follows redirects and
  also tries a capital first letter, as Wikipedia does. An address in another language than the
  file's name gives, or while a Wikivoyage or Wiktionary is open, is answered with a note, not
  the article of the same name: only wikipedia.org addresses are read. What comes in is
  untrusted: only a path or words are taken from it, never an address to load.
  `testOpensItsOwnAddresses` needs `XCUIApplication.open`, from iOS 16.4. `open?title=` opens the
  article with that title (spaces as underscores) or else searches for it; `random` opens a
  random article.
- **Shortcuts, Siri and Spotlight** reach the app through the same `Requests` (`Requests.shared`,
  which the app's `@StateObject` is). `Intents.swift` holds the App Intents (Open Article, Search,
  Random, Open Article Address), each `openAppWhenRun`, and the `AppShortcutsProvider` phrases;
  Open Article Address in a share-sheet shortcut is #39's way in from Safari. `Spotlight.swift`
  keeps the device's index to the articles in Recently read and Saved (`History` calls it when
  either list is stored, a two-second debounce; the first update of a run clears the domain), each
  item's identifier its wiki and path (`Wiki.qualified`: Wikipedia and Wikivoyage can each have a
  Paris), and its description the wiki's name where that is not Wikipedia;
  `RootView.onContinueUserActivity(CSSearchableItemActionType)` opens it (`Spotlight.link`, then as
  a link of that wiki), where it was left. An item from before named the path alone, and opens in
  the open book. `spotlightResult` (UITests/SpotlightSearch.swift) drives the Home Screen's search:
  a drag down opens it (tapping its Search button does not, in the simulator); it is an app of its
  own (`com.apple.Spotlight`); and the app must be left in the background, not ended, or Spotlight
  starts it without the test's `WIKI_DIR`. The intents themselves are not run by any test.
- **The widgets** (`App/Widget`, a WidgetKit extension, `dev.offlinewiki.reader.widget`) are
  Reading (the article read last, with how far along) and Discover (a well-known article an hour),
  on the Home Screen and the Lock Screen. They never open Wikipedia: an extension has too little
  memory, and the file is the app's. The app writes `widget.json` into the App Group
  `group.dev.offlinewiki.reader` (`WidgetFeed`, in `App/Shared`, which both targets compile):
  the article read last each time the app leaves the screen (in `HoldsFiles`, once every window
  has), and 24 picks with their openings when it
  comes forward with another file or picks a day old (`WidgetUpdates`). A pick is an article
  ranked at least `Library.wellKnownRank` (150: Kiwix's selection of the most-read, long and much
  linked), never a "List of". A tap opens `wikireader://article/<path>?wiki=<id>`, in a book of the
  article's wiki (`WidgetFeed.Article.wiki`; a feed from before has none, and opens in the open
  book). The extension needs no
  privacy manifest of its own: it uses none of the APIs that want a reason. `WidgetUITests`
  (`TEST_RUNNER_WIDGET=1`) adds both to the simulator's Home Screen through SpringBoard and taps
  one; it changes that Home Screen, so it runs only when asked. Its version numbers are the
  app's: `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` are set for the whole project.
- **The search screen's last line says how old the copy is** ("Wikipedia as of June 2026", from
  the file's name). Past six months it adds that a newer copy may be out and opens Downloads. It
  never checks the catalog itself: the app uses the network only when asked.
- **The UI tests start the app with `-reading NO`**, which overrides for one launch what the app
  remembers about being inside an article. Without it every test would start where the one before
  it stopped. `testReopensWhereTheReaderLeftOff` relaunches without it. Likewise
  `-preferredBook ""` (no book chosen): `testLinksOpenInTheirOwnWiki` switches books, which is
  kept, and the "top" Wikipedia it leaves chosen would otherwise open in place of the full one in
  every test after it (`testAddressInTheSearchField` then finds no Zürich).
- **Theme and typeface** (`Look.swift`) are chosen in the article menu and kept in `@AppStorage`
  (`theme`, `typeface`). `ArticleServer.style()` ends with a style element of its own
  (`ArticleServer.lookID`) holding `Look.css`, which `WebController.setLook` rewrites on the page on
  screen (and `didFinish` again, for a page restored from the back/forward cache), so nothing is
  reloaded. Dark and Sepia force every element's colours, as the dark appearance always did; the
  skin in Kiwix's files does carry Wikipedia's own night mode (`html.skin-theme-clientpref-night`,
  and `-os` with `prefers-color-scheme`), which would keep meaningful colours but leaves light text
  on some inline-coloured cells, so it is not used. `RootView` gives the whole app the theme's
  `preferredColorScheme`. The UI tests launch with `-theme system -typeface standard`, so that one
  test's choice cannot leak into the next; `testThemeAndTypeface` relaunches without them to
  change the theme, and checks the Dark theme without the system's dark appearance.
- **Dark appearance in the simulator needs care.** `XCUIDevice.shared.appearance` fails quietly here
  (the test host runs `xcrun simctl` against the command-line tools), and
  `xcrun simctl ui <device> appearance dark` on a headless simulator only takes effect after
  `simctl shutdown` and `boot`. `testDarkAppearance` asserts on screen brightness, so it fails
  rather than passing falsely; set the appearance and restart the simulator before running it.
- **"No images" builds come in two shapes.** The full build removes pictures but leaves their frames
  and captions; the "top" build swaps each picture for a transparent placeholder. The stylesheet
  both apps inject (`ReaderScreen.STYLE` on Android, `ArticleServer.style()` on iOS) hides any
  picture frame without a real picture in it, any location map (`.locmap`) without one, whose
  place-name labels would otherwise land on the rows around it, and settlement infoboxes' flag,
  seal and coat of arms cells (`.ib-settlement-cols-cell` in `td.maptable`) without one. Check
  changes to it against both builds; only the small one fits in the Android emulator, and the iOS
  simulator can use the full one. Rules that hide whole infobox rows must not catch a row holding a
  nested infobox (`infobox-subbox`) or other data, such as the table of neighbouring places some
  `maptable` cells hold (Melbourne).

## Google Play

The Android app is on Google Play's internal testing track: testers are the people added in Play
Console (up to 100), who install it from the Play Store and get each build automatically.

- **Upload with `reader/scripts/play-upload.sh`** from the main checkout at `origin/main`, as for
  TestFlight. It builds `:app:bundlePlay` (the `play` build type: the release build, signed with the
  upload key) and puts it on the internal track through the Play Developer API. Raise
  `versionCode` (and `versionName`) in `reader/app/build.gradle.kts` for every upload: Play takes
  each version code once.
- **Outside the repository**, which is public: the upload key,
  `~/.android/wiki-reader-upload.jks`, with its password in `~/.android/wiki-reader-upload.properties`
  (both mode 600; keep a copy somewhere safe, as Play takes uploads only signed with it), and a
  Google Cloud service account's JSON key, `~/.android/wiki-reader-play.json`, which Play Console
  (Users and permissions) allows to release to testing tracks. The script makes its token with
  `openssl`, so it needs no Google tools.
- **The first build of a new app goes up by hand** in Play Console (Testing, Internal testing,
  Create new release, the `.aab` from `reader/app/build/outputs/bundle/play/`). The API takes
  every build after that.
- **What the listing needs is in `reader/play/`**: `listing.md` (the texts and the answers to the
  App content declarations), the 512 px icon and 1024x500 feature graphic (drawn by
  `ios/scripts/draw-icon.swift`, as both apps' icons are), and screenshots from the Android 16
  emulator. The privacy policy is `PRIVACY.md`.
- **No "all files access"** (see "The app finds its data by convention"): Play grants it only to
  file managers and the like.

## Conventions and constraints

- **`wiki.sh` targets macOS's bash 3.2**: no associative arrays, `mapfile`, or `${var,,}`.
- **Keep `main "$@"; exit` as the last line, on one line.** Bash reads scripts as it runs; this lets
  the file be edited while a multi-hour download is in progress.
- The script runs under `set -euo pipefail`. Pipelines that may legitimately match nothing need
  `|| true`. Do not use a bare `wait`: `stay_awake` leaves a `caffeinate` child that only exits when
  the script does (wait for a specific PID instead).
- **The script asks one question.** When no e-reader answers, `push` offers to copy the app alone
  to the Mac's Downloads folder (`app_to_downloads`), and only `y` or `yes` is a yes. It asks with
  `read -p`, which shows the question only at a terminal, so a run with nobody there prints and
  does exactly what it did before: the error, and status 1. Anything else that asks must behave
  the same, because downloads and transfers run unattended for hours. `ci/device.sh` types its
  answers (`typed=y run ...`); to see the question itself, run `push` at a terminal.
- `data/` is git-ignored. A file directly in `data/zim/` is complete and checksum-verified;
  downloads in progress live in `data/zim/partial/`. Downloaded `.zim` files are untrusted input.
- A snapshot is 53 GB and neither the Mac nor the e-reader has room for two. `update` deletes the
  old copy before fetching or sending the new one; preserve that ordering.
- `update` and `push` must act on a snapshot chosen by **name** (the date suffix), never by
  modification time. `cmd_update` sets `USE_ZIM` for this.
- **Use `./gradlew`, not the system `gradle`.** The wrapper pins Gradle 9.9.2 (with its checksum)
  for Android Gradle Plugin 9.5.2 and Kotlin 2.4.21; Homebrew's Gradle moves on without notice.
  The plugin and Gradle only work in matching major versions, so upgrade them together: Dependabot
  groups them for that reason.
- The Android Gradle Plugin compiles Kotlin itself since version 9, so `app` applies no Kotlin
  plugin and refuses `org.jetbrains.kotlin.android`. The Kotlin version everywhere is the one
  `org.jetbrains.kotlin.jvm` declares in `reader/build.gradle.kts`.
- To check a toolchain upgrade, build the indexes with the old and new indexer and `cmp` them
  (the build is deterministic, so they must be byte-identical), diff `search` and `cat` output, and
  compare emulator screenshots of the old and new APK.
- `zstd-jni` is pinned to 1.5.7-4: its native libraries are aligned for 16 KB pages, which Play
  requires, and its `.aar` asks for no particular `compileSdk`; later 1.5.7 releases ask for 37.
  `core` depends on it `compileOnly`; the app supplies the `.aar`, the indexer the plain jar.
- **The app targets Android 16 (API 36)**, as Play requires of a new app. What that changed: the
  app draws edge to edge, and `MainActivity` pads its root by the system bars and the keyboard;
  Back arrives through an `OnBackInvokedCallback` (Android 16 no longer calls `onBackPressed`);
  and Android gives a `dataSync` foreground service six hours a day, after which
  `DownloadService.onTimeout` pauses the download and Carry on resumes it.
- The sideloaded APK (`./wiki.sh app`) is signed with this Mac's Android debug key and named after
  its content hash; a build signed elsewhere cannot update the installed app. The Play build is
  signed with the upload key and installed signed with Google's, so a copy from Play and a
  sideloaded one cannot update each other: switching between them means uninstalling (the
  Wikipedia folder stays).
- **`main` is protected.** Every change needs a pull request (no approvals required), including
  from the owner; force-pushes, deletion and merge commits are blocked. Work on a branch, then
  `gh pr create` and `gh pr merge --rebase --delete-branch`. Wait to be asked before opening or
  merging one.
- **CI** (`.github/workflows/ci.yml`) runs on every pull request and on `main`. Five jobs: the
  scripts parse under macOS's own bash 3.2; the Android app and indexer build; the iOS app and its
  UI tests compile (they are not run); `ci/compare.sh` passes on a 28 MB Wikipedia about Ray
  Charles, fetched with `wiki.sh` and cached; and `ci/device.sh` passes on the same file, with
  stand-ins for the e-reader and for GitHub. It cannot show how the apps look or behave, and it never touches a
  device: a change to a screen or a stylesheet still needs the emulator and the iOS UI tests. A
  red run does not block a merge unless the checks are made required in the branch protection.
- **Dependabot** (`.github/dependabot.yml`) opens weekly pull requests for Gradle (`reader/`), Swift
  (`ios/`) and GitHub Actions. CI builds each one, which is not the whole check for a toolchain
  bump (see the note on checking an upgrade above); nothing auto-merges. `zstd-jni` is ignored
  there on purpose (see the pin above). `.github/workflows/dependency-submission.yml` reports the Gradle project's resolved
  dependencies to GitHub, which is what lets Dependabot raise security alerts for them. It reports
  shipped runtime classpaths only; widening that brings back alerts about the build plugin's own
  libraries (61 of them the first time).
- **E-ink UI rules**: pure black on white, no animation, ripple or elevation, and labels that must
  fit a fixed width go through `Ui.fitOneLine`. Check layouts at `font_scale` 1.3 as well as 1.0.
