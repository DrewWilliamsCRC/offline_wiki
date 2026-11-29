import XCTest

/// Wikivoyage and Wiktionary beside Wikipedia: each is named on screen as what it is, and each
/// keeps its own reading history, since two wikis can have an article of the same name.
///
///   TEST_RUNNER_WIKI_DIR=<folder> xcodebuild test -only-testing:WikiReaderUITests/WikisUITests ...
///
/// The folder holds Kiwix's "top" Wikipedia, its Wikivoyage and its Wiktionary, each with its
/// index (clones take no room: `cp -c`). Without them the tests that need them are skipped.
final class WikisUITests: XCTestCase {
    private var app: XCUIApplication!
    private var folder = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        folder = ProcessInfo.processInfo.environment["WIKI_DIR"] ?? ""
        try XCTSkipIf(folder.isEmpty, "set TEST_RUNNER_WIKI_DIR to a folder holding a Wikipedia, a Wikivoyage and a Wiktionary")
        app = XCUIApplication()
        app.launchEnvironment["WIKI_DIR"] = folder
    }

    private func needs(_ prefixes: [String]) throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        try XCTSkipUnless(prefixes.allSatisfy { prefix in names.contains { $0.hasPrefix(prefix) && $0.hasSuffix(".zim") } },
                          "needs \(prefixes.joined(separator: ", ")) in TEST_RUNNER_WIKI_DIR")
    }

    /// Starts the app on the search screen with `book` open, or the default one for nil, whichever
    /// an earlier test switched to.
    private func launch(_ book: String?) {
        app.terminate()
        app.launchArguments = ["-reading", "NO", "-preferredBook", book ?? ""]
        app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15))
    }

    private func open(typing text: String, choosing title: String) {
        let field = app.searchFields.firstMatch
        field.tap()
        // Just after a launch the first tap can land before the field takes it.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        field.typeText(text)
        let row = app.listRow(title)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no result \(title) for \(text)")
        row.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 15))
        sleep(2) // filed in the history once the page and its title are both there
    }

    /// Back to the search screen, its field emptied, where the two lists are.
    private func backToLists() {
        app.backToSearch()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        if field.buttons["Clear text"].exists { field.buttons["Clear text"].tap() }
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
    }

    private func listed(_ title: String) -> Bool { app.listRow(title).waitForExistence(timeout: 3) }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SHOT_DIR"], !folder.isEmpty {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    /// With a Wikipedia beside them, Wikipedia opens unless another was chosen. Each wiki says
    /// what it is, lists only what was read in it, and leads to its own site.
    func testEachWikiKeepsItsOwnHistory() throws {
        try needs(["wikipedia_en_top_nopic_", "wikivoyage_en_all_nopic_", "wiktionary_en_all_nopic_"])
        launch(nil)
        XCTAssertTrue(app.navigationBars["Wikipedia"].exists, "Wikipedia did not open first, though Wiktionary is bigger")
        open(typing: "photosynth", choosing: "Photosynthesis")
        backToLists()
        XCTAssertTrue(listed("Photosynthesis"))

        launch("wikivoyage_en_all_nopic")
        XCTAssertTrue(app.navigationBars["Wikivoyage"].exists, "the search screen does not say Wikivoyage")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Wikivoyage as of '")).firstMatch.exists,
                      "the last line does not say Wikivoyage")
        XCTAssertFalse(listed("Photosynthesis"), "Wikivoyage lists what was read in Wikipedia")
        open(typing: "italian phr", choosing: "Italian phrasebook")
        backToLists()
        open(typing: "Paris", choosing: "Paris")
        shot("wikis-1-wikivoyage-article")
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Open on Wikivoyage"].waitForExistence(timeout: 10), "the menu does not lead to Wikivoyage")
        if app.buttons["Remove from Saved"].exists { // left saved by a run that stopped before tidying up
            app.buttons["Remove from Saved"].tap()
            app.buttons["More"].tap()
        }
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 10))
        app.buttons["Save"].tap()
        backToLists()
        XCTAssertTrue(listed("Paris"))
        XCTAssertTrue(app.staticTexts["Saved"].exists, "Wikivoyage has no Saved list")
        shot("wikis-2-wikivoyage-lists")

        launch("wiktionary_en_all_nopic")
        XCTAssertTrue(app.navigationBars["Wiktionary"].exists, "the search screen does not say Wiktionary")
        XCTAssertFalse(listed("Paris"), "Wiktionary lists what was read in Wikivoyage")
        open(typing: "serendip", choosing: "serendipity")
        shot("wikis-3-wiktionary-article")
        backToLists()
        XCTAssertTrue(listed("serendipity"))

        // Back in Wikipedia, its own history is there, and the others' are not. Its own Paris is
        // not saved because Wikivoyage's is.
        launch("wikipedia_en_top_nopic")
        XCTAssertTrue(app.navigationBars["Wikipedia"].exists)
        XCTAssertTrue(listed("Photosynthesis"), "Wikipedia lost what was read in it")
        XCTAssertFalse(listed("serendipity"), "Wikipedia lists what was read in Wiktionary")
        XCTAssertFalse(listed("Italian phrasebook"), "Wikipedia lists what was read in Wikivoyage")
        open(typing: "Paris", choosing: "Paris")
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Open on Wikipedia"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Save"].exists, "Wikipedia's Paris counts as saved because Wikivoyage's is")

        // Tidy up: Wikivoyage's saved Paris, so that the next run starts as this one did.
        launch("wikivoyage_en_all_nopic")
        app.listRow("Paris").swipeLeft()
        XCTAssertTrue(app.buttons["Remove"].waitForExistence(timeout: 10))
        app.buttons["Remove"].tap()
    }

    /// A link (as a widget's tap is) or a Spotlight result names its article's wiki: it opens in a
    /// book of that wiki, which is opened first if another is, and a wiki that is not on the
    /// device is said to be missing rather than the same path shown in another.
    func testLinksOpenInTheirOwnWiki() throws {
        try needs(["wikipedia_en_top_nopic_", "wikivoyage_en_all_nopic_"])
        guard #available(iOS 16.4, *) else { throw XCTSkip("opening an address from a test needs iOS 16.4") }
        // Not launch(nil): its -preferredBook would hold the book for the whole launch, and the
        // links could not switch it. Whichever book an earlier run left chosen opens.
        app.terminate()
        app.launchArguments = ["-reading", "NO"]
        app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15))

        app.open(URL(string: "wikireader://article/Paris?wiki=wikivoyage_en")!)
        XCTAssertTrue(app.navigationBars["Paris"].waitForExistence(timeout: 20), "the link did not open")
        backToLists()
        XCTAssertTrue(app.navigationBars["Wikivoyage"].waitForExistence(timeout: 10), "Wikivoyage was not opened for its article")

        app.open(URL(string: "wikireader://article/Photosynthesis?wiki=wikipedia_en")!)
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "the link did not open")
        backToLists()
        XCTAssertTrue(app.navigationBars["Wikipedia"].waitForExistence(timeout: 10), "Wikipedia was not opened for its article")

        // Wikivoyage's Paris, read above, from Spotlight while Wikipedia is open.
        sleep(3) // Spotlight is told of the articles read a moment after
        let result = spotlightResult(typing: "Paris", matching: NSPredicate(format: "label BEGINSWITH 'Paris' AND label CONTAINS 'Wiki Reader'"))
        XCTAssertTrue(result.exists, "the search found no Paris from Wiki Reader")
        shot("wikis-5-spotlight")
        result.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "the app did not open")
        XCTAssertTrue(app.navigationBars["Paris"].waitForExistence(timeout: 20), "Spotlight's article did not open")
        backToLists()
        XCTAssertTrue(app.navigationBars["Wikivoyage"].waitForExistence(timeout: 10), "Spotlight's Paris opened in Wikipedia")

        // Wiktionary is not here.
        app.open(URL(string: "wikireader://article/serendipity?wiki=wiktionary_en")!)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "nothing was said of a wiki not on the device")
        XCTAssertTrue(alert.staticTexts["That article is in Wiktionary, which is not on this device."].exists)
        shot("wikis-6-not-here")
        alert.buttons["OK"].tap()

        // Left with Wikipedia chosen, as the other tests expect to find it.
        app.open(URL(string: "wikireader://article/Photosynthesis?wiki=wikipedia_en")!)
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20))
    }

    /// A Wikipedia address pasted while Wikivoyage is open is answered with a note, not with
    /// Wikivoyage's article of the same name.
    func testWikipediaAddressInWikivoyage() throws {
        try needs(["wikivoyage_en_all_nopic_"])
        launch("wikivoyage_en_all_nopic")
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("https://en.wikipedia.org/wiki/Paris")
        XCTAssertTrue(app.staticTexts["That address is on Wikipedia; this is Wikivoyage."].waitForExistence(timeout: 10))
    }

    /// The downloads screen puts each wiki's books under a heading, from both of the catalog's lists.
    func testDownloadsHeadsEachWiki() throws {
        try needs(["wikipedia_en_top_nopic_"])
        let catalog = FileManager.default.temporaryDirectory.appendingPathComponent("catalog.json")
        func book(_ id: String, _ title: String, _ host: String, _ name: String) -> String {
            let sum = String(repeating: "0", count: 64)
            return """
            {"id": "\(id)", "title": "\(title)", "about": "For the test.", "files": [
              {"name": "\(name).idx", "url": "https://example.org/\(name).idx", "size": 1000, "sha256": "\(sum)"},
              {"name": "\(name)", "url": "https://\(host)/\(name)", "size": 2000000, "sha256": "\(sum)"}]}
            """
        }
        let json = """
        {"format": 1,
         "books": [\(book("wikipedia_en_top_nopic", "Best-known articles", "example.org", "wikipedia_en_top_nopic_2099-01.zim"))],
         "more_books": [\(book("wikivoyage_en_all_nopic", "All of English Wikivoyage", "example.org", "wikivoyage_en_all_nopic_2099-01.zim")),
                        \(book("wiktionary_en_all_nopic", "All of English Wiktionary", "example.org", "wiktionary_en_all_nopic_2099-01.zim"))]}
        """
        try json.write(to: catalog, atomically: true, encoding: .utf8)
        app.launchEnvironment["WIKI_CATALOG"] = catalog.path
        launch(nil)
        app.buttons["Downloads"].tap()
        for heading in ["Wikipedia, the encyclopedia", "Wikivoyage, the travel guide", "Wiktionary, the dictionary"] {
            let found = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", heading)).firstMatch
            for _ in 0..<4 where !found.exists { app.swipeUp() }
            XCTAssertTrue(found.waitForExistence(timeout: 10), "no heading \(heading)")
        }
        // The last heading can be at the sheet's bottom edge with its book still below it, unmade
        // (an iPad's sheet is short; the list makes only the rows on screen).
        let wiktionary = app.staticTexts["All of English Wiktionary"]
        for _ in 0..<4 where !wiktionary.exists { app.swipeUp() }
        XCTAssertTrue(wiktionary.exists, "no Wiktionary under its heading")
        shot("wikis-4-downloads")
    }
}
