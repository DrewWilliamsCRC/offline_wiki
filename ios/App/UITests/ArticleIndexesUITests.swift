import XCTest

/// Searching inside articles and Nearby, which need a book with its words and places beside it
/// (`<file>.zim.words` and `.places`, from `indexer articles`).
///
///   TEST_RUNNER_WIKI_DIR=<folder> xcodebuild test -only-testing:WikiReaderUITests/ArticleIndexesUITests ...
///
/// The folder holds Kiwix's English Wikivoyage with its index, words and places (built with
/// `./wiki.sh index`, or `indexer build` then `indexer articles`). Without them the tests skip.
final class ArticleIndexesUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let folder = ProcessInfo.processInfo.environment["WIKI_DIR"] ?? ""
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        try XCTSkipUnless([".zim.words", ".zim.places"].allSatisfy { suffix in names.contains { $0.hasPrefix("wikivoyage_en_all_nopic_") && $0.hasSuffix(suffix) } },
                          "needs Wikivoyage with its words and places in TEST_RUNNER_WIKI_DIR")
        app = XCUIApplication()
        app.launchEnvironment["WIKI_DIR"] = folder
        // Near Shibuya Station, Tokyo: the simulator's own location cannot be moved from a test.
        app.launchArguments = ["-reading", "NO", "-preferredBook", "wikivoyage_en_all_nopic", "-nearbyAt", "35.658,139.7016"]
        app.launch()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15))
    }

    /// Words that are in an article's opening but not its title find it, when asked for.
    func testSearchInsideArticles() throws {
        let field = app.searchFields.firstMatch
        field.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.tap() }
        field.typeText("kyoto temples")
        let ask = app.buttons["Search inside articles for “kyoto temples”"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "no way to search inside articles")
        ask.tap()
        XCTAssertTrue(app.staticTexts["Inside articles"].exists || app.staticTexts["INSIDE ARTICLES"].exists)
        let kyoto = app.cells.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Kyoto'")).firstMatch
        XCTAssertTrue(kyoto.waitForExistence(timeout: 10), "Kyoto's articles were not found by their words")
        shot("indexes-1-inside")
    }

    /// Nearby lists the articles around the place, nearest first, with how far each is, and opens them.
    func testNearby() throws {
        app.buttons["Nearby"].tap()
        let shibuya = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tokyo/Shibuya'")).firstMatch
        XCTAssertTrue(shibuya.waitForExistence(timeout: 15), "Shibuya is not listed near Shibuya")
        shot("indexes-2-nearby")
        shibuya.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 15), "the article did not open")
    }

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
}
