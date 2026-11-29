import XCTest

/// Drives the app in the simulator against a real Wikipedia file.
///
/// The simulator can read the Mac's disk, so the tests point the app at a folder there:
///   TEST_RUNNER_WIKI_DIR=<folder with the .zim and .zim.idx> xcodebuild test ...
/// Set TEST_RUNNER_SHOT_DIR as well to have screenshots written to a folder on the Mac.
/// The expectations below hold for the full English Wikipedia and for Kiwix's "top" build.
final class WikiReaderUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let folder = ProcessInfo.processInfo.environment["WIKI_DIR"] ?? ""
        try XCTSkipIf(folder.isEmpty, "set TEST_RUNNER_WIKI_DIR to a folder holding a .zim and its .zim.idx")
        app = XCUIApplication()
        app.launchEnvironment["WIKI_DIR"] = folder
        // The app opens where it was left, which for most of these tests is inside an article.
        // This overrides what it remembers for one launch, so that each test starts at the search
        // screen whatever the one before it did.
        // And the theme and typeface the article menu chooses are the standard ones for one launch,
        // whatever an earlier test chose.
        app.launchArguments = ["-reading", "NO", "-theme", "system", "-typeface", "standard"]
        app.launch()
    }

    func testSearchReadAndNavigate() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the search screen did not appear")
        shot("01-start")

        // Typing part of a title lists the article, well-known ones first.
        field.tap()
        field.typeText("photosyn")
        let result = listRow("Photosynthesis")
        XCTAssertTrue(result.waitForExistence(timeout: 10), "no Photosynthesis result")
        shot("02-results")

        // Opening it shows the article, served from the Wikipedia file.
        result.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Photosynthesis"].waitForExistence(timeout: 20), "the article did not load")
        shot("03-article")

        // A link inside the article opens the next article in the same view.
        let link = web.links["algae"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "no link to follow")
        link.tap()
        XCTAssertTrue(app.navigationBars["Algae"].waitForExistence(timeout: 20), "the linked article did not open")
        shot("04-linked-article")

        // The toolbar goes back to the previous article.
        app.buttons["Previous article"].tap()
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "going back did not return")

        app.buttons["Larger text"].tap()
        app.buttons["Larger text"].tap()
        shot("05-larger-text")
        app.buttons["Smaller text"].tap()
        app.buttons["Smaller text"].tap()

        // Leaving the article returns to the search screen, which now remembers both articles.
        backToSearch()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.buttons["Clear text"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Recently read"].waitForExistence(timeout: 10), "no reading history")
        XCTAssertTrue(listRow("Algae").exists)
        shot("06-recently-read")
    }

    func testOtherNamesLeadToTheArticle() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("usa")
        // "USA" is another name for the United States article; the list says which name matched.
        XCTAssertTrue(listRow("United States").waitForExistence(timeout: 10), "USA did not find United States")
        XCTAssertTrue(app.staticTexts["also: USA"].exists)
        shot("07-other-name")
        listRow("United States").tap()
        XCTAssertTrue(app.navigationBars["United States"].waitForExistence(timeout: 30), "the article did not open")
        shot("08-large-article")
    }

    func testLeftoversOfMissingPicturesAreHidden() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("paris")
        let result = listRow("Paris")
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        // The infobox is shown...
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Country"].waitForExistence(timeout: 20), "the infobox did not load")
        shot("10-infobox")
        web.swipeUp()
        shot("11-infobox-scrolled")
        // ...but not what is left of the pictures "no images" builds leave out: a location map's
        // place-name labels, which land on top of the rows around it, and its caption...
        XCTAssertFalse(web.staticTexts["Location of Paris"].exists, "a location map without its picture is shown")
        // ...nor the captions of the flag, coat of arms and logo, a link in one build and text in the other.
        XCTAssertFalse(web.staticTexts["Coat of arms"].exists || web.links["Coat of arms"].exists,
                       "a coat of arms caption without its picture is shown")
    }

    func testSectionsMenuJumpsToASection() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("photosyn")
        let result = listRow("Photosynthesis")
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Photosynthesis"].waitForExistence(timeout: 20), "the article did not load")

        // A section well down the article: its heading is in the page but not on the screen.
        let name = "Light-dependent reactions"
        let heading = web.staticTexts.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10), "the article has no such heading")
        XCTAssertFalse(heading.isHittable, "the heading is on screen before any jump")

        // The menu lists the article's sections; choosing one brings its heading onto the screen,
        // clear of the bars at the top and bottom.
        app.buttons["Sections"].tap()
        let row = app.buttons[name]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the menu does not list the section")
        XCTAssertTrue(app.buttons["(Top)"].exists)
        shot("12-sections")
        row.tap()
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: heading)
        waitForExpectations(timeout: 10)
        // The article's name leaves the title bar while the menu is up and returns as it closes.
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 10), "the title bar lost the article's name")
        shot("13-section")

        // The first row goes back to the top of the article.
        app.buttons["Sections"].tap()
        XCTAssertTrue(app.buttons["(Top)"].waitForExistence(timeout: 10))
        app.buttons["(Top)"].tap()
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: heading)
        waitForExpectations(timeout: 10)
    }

    func testReopensWhereTheReaderLeftOff() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("photosyn")
        let result = listRow("Photosynthesis")
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Photosynthesis"].waitForExistence(timeout: 20), "the article did not load")

        // Read on to a section well down the article.
        let name = "Light-dependent reactions"
        func heading() -> XCUIElement {
            app.webViews.firstMatch.staticTexts.matching(NSPredicate(format: "label == %@", name)).firstMatch
        }
        func waitUntilOnScreen(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 20), "the article has no such heading")
            expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: element)
            waitForExpectations(timeout: 10)
        }
        app.buttons["Sections"].tap()
        let row = app.buttons[name]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the menu does not list the section")
        row.tap()
        waitUntilOnScreen(heading())
        sleep(3) // the place is kept a moment after the page stops moving

        // Started again, the app is back in the article and at that section, not at its top.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "the app did not reopen the article")
        waitUntilOnScreen(heading())
        shot("14-reopened")

        // The list of recent articles says how far each was read, and opens one at that place.
        backToSearch()
        XCTAssertTrue(app.staticTexts["Recently read"].waitForExistence(timeout: 10), "no reading history")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "% read")).firstMatch.exists,
                      "the list does not say how far the article was read")
        shot("15-how-far")
        listRow("Photosynthesis").tap()
        waitUntilOnScreen(heading())
        // The title bar still names the article once the page has loaded. (The web view sometimes
        // reports a page finished before it knows its title, which used to blank the bar.)
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "the title bar lost the article's name")

        // Left at the search screen, the app starts there. (On an iPad the search is beside the
        // article, so there is no such state.)
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
        backToSearch()
        XCTAssertTrue(app.staticTexts["Recently read"].waitForExistence(timeout: 10))
        sleep(1)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Recently read"].waitForExistence(timeout: 20), "the app did not start at the search screen")
        XCTAssertFalse(app.buttons["Sections"].exists, "an article is showing")
    }

    /// The list of what can be downloaded comes from this repository's GitHub release, so this one
    /// needs the network. DownloadUITests downloads for real.
    func testDownloadsListsWhatCanBeDownloaded() throws {
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15))
        app.buttons["Downloads"].tap()
        XCTAssertTrue(app.staticTexts["All of English Wikipedia"].waitForExistence(timeout: 30), "the list of downloads did not load")
        XCTAssertTrue(app.staticTexts["Best-known articles"].exists)
        // The smallest is last, and on a phone below the fold.
        for _ in 0..<6 where !app.staticTexts["Best-known articles, introductions only"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Best-known articles, introductions only"].exists, "the sizes are not all offered")
        // WIKI_DIR is not where downloads go, so neither counts as on this device unless downloaded.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " GB")).count >= 2, "no sizes shown")
        shot("16-downloads")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "Done did not return to the search screen")
    }

    /// The article's menu finds a word far down it with the system's find bar, offers to share it,
    /// and opens it at its own address on wikipedia.org in Safari. (Safari shows the address it was
    /// given whether or not it can load it.)
    func testFindShareAndOpenOnWikipedia() throws {
        let heading = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        XCTAssertTrue(heading.isHittable, "the article's heading is not on screen at first")

        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Find in Article"].waitForExistence(timeout: 10), "the menu has no Find")
        XCTAssertTrue(app.buttons["Share"].exists, "the menu has no Share")
        XCTAssertTrue(app.buttons["Open on Wikipedia"].exists, "the menu has no Open on Wikipedia")
        shot("17-article-menu")
        app.buttons["Find in Article"].tap()
        sleep(1)
        app.typeText("Ingenhousz") // in the article's history, far below its top
        expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: heading)
        waitForExpectations(timeout: 10)
        shot("18-found")
        app.typeText("\n")

        app.buttons["More"].tap()
        app.buttons["Open on Wikipedia"].tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20), "Safari did not open")
        let address = safari.descendants(matching: .any)
            .matching(NSPredicate(format: "value CONTAINS 'en.wikipedia.org' OR label CONTAINS 'en.wikipedia.org'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 20), "Safari was not given the article's address on en.wikipedia.org")
        app.activate()
    }

    /// Articles start at the system's text size, as the rest of the app does.
    func testArticlesFollowTheSystemTextSize() throws {
        let standard = openArticle(typing: "photosyn", choosing: "Photosynthesis").frame.height
        app.terminate()
        app.launchArguments = ["-reading", "NO", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        app.launch()
        let larger = openArticle(typing: "photosyn", choosing: "Photosynthesis").frame.height
        shot("19-larger-system-text")
        // The largest standard size makes body text about a third bigger.
        XCTAssertGreaterThan(larger, standard * 1.2, "the article's text did not grow with the system's")
    }

    /// The search screen says when this copy of Wikipedia was made, and only while its field is empty.
    func testSaysHowOldTheCopyIs() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        let age = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Wikipedia as of '")).firstMatch
        XCTAssertTrue(age.waitForExistence(timeout: 10), "the search screen does not say how old the copy is")
        field.tap()
        field.typeText("paris")
        XCTAssertTrue(listRow("Paris").waitForExistence(timeout: 10))
        XCTAssertFalse(age.exists, "the age shows over search results")
    }

    /// On a wide screen, an iPad's in landscape, an article's lines stop at a readable length
    /// rather than running across the whole screen.
    func testLinesStayReadableOnAWideScreen() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "only an iPad's screen is that wide")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait } // also after a failure, unlike defer
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        shot("13-wide-screen")
        // The widest piece of text outside tables, which may use the whole width: a paragraph's,
        // or the licence line at the end. The page's text can take a moment to be listed.
        let screen = app.windows.firstMatch.frame.width
        var widest: CGFloat = 0
        var text = ""
        func walk(_ element: XCUIElementSnapshot) {
            guard element.elementType != .table else { return }
            if element.elementType == .staticText, element.frame.width > widest {
                widest = element.frame.width
                text = element.label
            }
            element.children.forEach(walk)
        }
        for _ in 0..<10 where widest < screen * 0.3 {
            sleep(1)
            walk(try app.webViews.firstMatch.snapshot())
        }
        XCTAssertGreaterThan(widest, screen * 0.3, "no paragraph found")
        XCTAssertLessThan(widest, screen * 0.7, "\"\(text.prefix(80))\" runs \(Int(widest)) points across a screen of \(Int(screen))")
    }

    /// An article saved from its menu is listed under Saved and keeps its place there after
    /// Recently read is cleared; a row of either list is removed by swiping it.
    func testSaveClearAndRemove() throws {
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        // Read on to a section well down the article.
        let name = "Light-dependent reactions"
        let heading = app.webViews.firstMatch.staticTexts.matching(NSPredicate(format: "label == %@", name)).firstMatch
        app.buttons["Sections"].tap()
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 10), "the menu does not list the section")
        app.buttons[name].tap()
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: heading)
        waitForExpectations(timeout: 10)
        sleep(2) // the place is noted a moment after the page stops moving

        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 10), "the menu has no Save")
        app.buttons["Save"].tap()
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Remove from Saved"].waitForExistence(timeout: 10), "the menu does not say the article is saved")
        app.buttons["Remove from Saved"].tap() // and saved again: the menu works both ways
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 10), "Remove from Saved did not remove it")
        app.buttons["Save"].tap()

        // Back at the search screen with its field empty, both lists show it.
        backToSearch()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.buttons["Clear text"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 10), "no Saved list")
        XCTAssertTrue(app.staticTexts["Recently read"].exists)
        shot("20-saved")

        // Clearing Recently read asks first, and leaves the saved article with its place.
        app.buttons["Clear"].tap()
        XCTAssertTrue(app.buttons["Clear the List"].waitForExistence(timeout: 10), "clearing did not ask first")
        app.buttons["Clear the List"].tap()
        XCTAssertFalse(app.staticTexts["Recently read"].waitForExistence(timeout: 3), "Recently read was not cleared")
        XCTAssertTrue(app.staticTexts["Saved"].exists, "clearing Recently read removed the saved article")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "% read")).firstMatch.exists,
                      "the saved article lost how far it was read")
        shot("21-cleared")
        listRow("Photosynthesis").tap()
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: heading)
        waitForExpectations(timeout: 20)

        // Opened again, it is a recent one too. Swiping removes it from each list in turn.
        backToSearch()
        XCTAssertTrue(app.staticTexts["Recently read"].waitForExistence(timeout: 10))
        func swipeAway() {
            listRow("Photosynthesis").swipeLeft()
            XCTAssertTrue(app.buttons["Remove"].waitForExistence(timeout: 10), "a row cannot be swiped away")
            app.buttons["Remove"].tap()
        }
        swipeAway() // the first row is the saved one
        XCTAssertFalse(app.staticTexts["Saved"].waitForExistence(timeout: 3), "the saved article was not removed")
        XCTAssertTrue(app.staticTexts["Recently read"].exists, "removing a saved article emptied Recently read")
        swipeAway()
        XCTAssertFalse(app.staticTexts["Recently read"].waitForExistence(timeout: 3), "the recent article was not removed")
        XCTAssertFalse(listRow("Photosynthesis").exists)
    }

    /// With more than one copy of Wikipedia on the device, the biggest is read unless the reader
    /// chose another, and the search screen says which is open. (Choosing one on the downloads
    /// screen is ChooseUITests; here the choice is made for one launch by an argument.)
    func testSaysWhichCopyIsOpen() throws {
        let folder = ProcessInfo.processInfo.environment["WIKI_DIR"] ?? ""
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        try XCTSkipUnless(["wikipedia_en_all_nopic_", "wikipedia_en_top_nopic_"].allSatisfy { prefix in names.contains { $0.hasPrefix(prefix) } },
                          "needs both the full and the \"top\" Wikipedia in TEST_RUNNER_WIKI_DIR")
        func footer(_ kind: String) -> XCUIElement {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH 'Wikipedia as of ' AND label CONTAINS %@", kind)).firstMatch
        }
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(footer("every article, without pictures").waitForExistence(timeout: 10), "the biggest copy is not the one open, or not named")
        shot("22-which-copy")
        app.terminate()
        app.launchArguments = ["-reading", "NO", "-preferredBook", "wikipedia_en_top_nopic"]
        app.launch()
        XCTAssertTrue(footer("the best-known articles, without pictures").waitForExistence(timeout: 15), "the chosen copy was not opened")
    }

    /// A wikipedia.org address typed or pasted into the search field finds its article; one for
    /// another language says so.
    func testAddressInTheSearchField() throws {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("https://en.m.wikipedia.org/wiki/USA")
        // A redirect: the list says which name the address used, as for a search.
        XCTAssertTrue(listRow("United States").waitForExistence(timeout: 10), "the address did not find its article")
        XCTAssertTrue(app.staticTexts["also: USA"].exists)
        shot("23-address")
        listRow("United States").tap()
        XCTAssertTrue(app.navigationBars["United States"].waitForExistence(timeout: 30), "the article did not open")

        backToSearch()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.buttons["Clear text"].firstMatch.tap()
        field.tap() // on an iPad, Clear text leaves the field without the keyboard's focus
        // Letters outside ASCII, as an address copied from a page's text can have them.
        field.typeText("https://en.wikipedia.org/wiki/Zürich")
        // English Wikipedia calls it Zurich; "Zürich" is another name for it.
        XCTAssertTrue(listRow("Zurich").waitForExistence(timeout: 10), "an address with an accented letter did not find its article")
        XCTAssertTrue(app.staticTexts["also: Zürich"].exists)
        field.buttons["Clear text"].firstMatch.tap()
        field.tap()
        field.typeText("https://fr.wikipedia.org/wiki/Paris")
        let note = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'That address is for the French Wikipedia'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "an address in another language was not explained")
    }

    /// Other apps and shortcuts open an article, a search or a wikipedia.org address through the
    /// app's own wikireader:// addresses, over whatever is on screen.
    func testOpensItsOwnAddresses() throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("opening an address from a test needs iOS 16.4") }
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15))
        app.open(URL(string: "wikireader://article/Photosynthesis")!)
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "an article address did not open it")

        // From inside an article, a search replaces it.
        app.open(URL(string: "wikireader://search?q=algae")!)
        XCTAssertTrue(listRow("Algae").waitForExistence(timeout: 15), "a search address did not search")
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "algae")

        let address = "https://en.wikipedia.org/wiki/Capital_city".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        app.open(URL(string: "wikireader://open?url=\(address)")!)
        XCTAssertTrue(app.navigationBars["Capital city"].waitForExistence(timeout: 20), "a wikipedia.org address did not open its article")
        shot("24-opened-from-outside")
    }

    /// A long press on a link shows the article it leads to, with its opening paragraph, and what
    /// can be done with it; Open goes there.
    func testLongPressOnALinkPreviewsIt() throws {
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        // "proton gradient" leads to a page that only forwards to a section of Electrochemical
        // gradient, so the preview is of that article, and Save would save it.
        let forwarding = app.webViews.firstMatch.links["proton gradient"].firstMatch
        XCTAssertTrue(forwarding.waitForExistence(timeout: 10), "no link to a forwarding page")
        forwarding.press(forDuration: 1.2)
        XCTAssertTrue(app.otherElements["Electrochemical gradient"].waitForExistence(timeout: 10),
                      "a link to a forwarding page does not preview the article it forwards to")
        app.buttons["Copy Title"].tap() // closes the menu
        let link = app.webViews.firstMatch.links["algae"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "no link to press")
        link.press(forDuration: 1.2)
        // The preview's texts are "other" elements inside the menu, not static texts.
        let summary = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH 'Algae ('")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "no preview of the linked article's opening paragraph")
        XCTAssertFalse(summary.label.contains("\u{24D8}"), "the preview keeps the marks of the pronunciation links")
        for action in ["Open", "Save", "Share", "Copy Title"] {
            XCTAssertTrue(app.buttons[action].exists, "the menu has no \(action)")
        }
        shot("25-link-preview")
        app.buttons["Open"].tap()
        XCTAssertTrue(app.navigationBars["Algae"].waitForExistence(timeout: 20), "Open did not open the linked article")
    }

    /// A tap on a footnote mark shows the note over the article instead of jumping to the list of
    /// references, so the reader stays where they were.
    func testFootnoteShowsWhereItIsTapped() throws {
        let heading = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        // [2] is in the opening paragraphs, on screen; the first [1] is in a note at the end, and
        // tapping it would scroll the page there first.
        let mark = app.webViews.firstMatch.links["[2]"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 10), "no footnote mark")
        XCTAssertTrue(mark.isHittable && heading.isHittable, "the mark and the heading are not both on screen")
        mark.tap()
        XCTAssertTrue(app.navigationBars["Note 2"].waitForExistence(timeout: 10), "the note was not shown")
        let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Prokaryotic photosynthesis'")).firstMatch
        XCTAssertTrue(text.exists, "the note's text is not shown")
        XCTAssertFalse(text.label.hasPrefix("^"), "the note's back-link is shown")
        shot("26-footnote")
        app.buttons["Done"].tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertTrue(heading.isHittable, "the article jumped away from where the reader was")
    }

    /// The app's addresses for a title (the article if one has that title, else a search for it)
    /// and for a random article: what Shortcuts and Siri ask for through the app's intents.
    func testOpensByTitleAndAtRandom() throws {
        guard #available(iOS 16.4, *) else { throw XCTSkip("opening an address from a test needs iOS 16.4") }
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15))
        app.open(URL(string: "wikireader://open?title=Capital%20city")!)
        XCTAssertTrue(app.navigationBars["Capital city"].waitForExistence(timeout: 20), "a title did not open its article")

        // No article is called this, so the search shows what there is.
        app.open(URL(string: "wikireader://open?title=photosyn")!)
        XCTAssertTrue(listRow("Photosynthesis").waitForExistence(timeout: 15), "a title with no article did not search")
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "photosyn")

        app.open(URL(string: "wikireader://random")!)
        XCTAssertTrue(app.buttons["Sections"].waitForExistence(timeout: 20), "no random article opened")
    }

    /// An article read in the app can be found from the Home Screen's search, and opens in the app.
    func testSpotlightFindsARecentArticle() throws {
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        sleep(5) // the device's index is brought in step a moment after the lists change
        // Left in the background rather than ended: started again from the search, it would not
        // have the test's WIKI_DIR, and so no Wikipedia to show.
        backToSearch()
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // The Home Screen is up once its icons are. (An iPhone's also has a Search button; an iPad's not.)
        XCTAssertTrue(springboard.icons.firstMatch.waitForExistence(timeout: 10), "the Home Screen did not appear")
        sleep(1)
        // A drag down from the middle of the Home Screen opens its search, as for a person. (Tapping
        // the Search button does not, in the simulator.)
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        from.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        // The search is an app of its own on recent iOS, SpringBoard's on older.
        let spotlight = XCUIApplication(bundleIdentifier: "com.apple.Spotlight")
        let results = spotlight.wait(for: .runningForeground, timeout: 5) ? spotlight : springboard
        sleep(2)
        results.typeText("Photosynthesis")
        // Wiki Reader's own result, not Safari's history or a web suggestion of the same name.
        let result = results.cells.matching(NSPredicate(format: "label == %@", "Photosynthesis, Wiki Reader")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), "the search found no article from Wiki Reader")
        if !result.isHittable { results.swipeUp() } // out from under the keyboard
        shot("27-spotlight")
        result.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "the app did not open")
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "the article did not open")
    }

    /// The article menu's theme and typeface change the page on screen at once, whatever the
    /// system's appearance, and stay for the next launch.
    func testThemeAndTypeface() throws {
        // Started without the arguments that hold the theme and typeface for one launch, which
        // would keep the menu's choices from taking effect.
        app.terminate()
        app.launchArguments = ["-reading", "NO"]
        app.launch()
        _ = openArticle(typing: "nvidia", choosing: "Nvidia")
        defer { choose("Theme", "Match System"); choose("Typeface", "Sans Serif") } // left as found

        choose("Theme", "Dark")
        XCTAssertLessThan(brightness(of: XCUIScreen.main.screenshot().image), 0.3, "the Dark theme is not dark")
        shot("28-dark-theme")

        choose("Theme", "Sepia")
        choose("Typeface", "Serif")
        shot("29-sepia-serif")
        let sepia = averageColor(of: XCUIScreen.main.screenshot().image)
        XCTAssertGreaterThan(sepia.red - sepia.blue, 0.06, "the Sepia theme is not sepia")
        XCTAssertGreaterThan(brightness(of: XCUIScreen.main.screenshot().image), 0.6, "the Sepia theme is not light")

        // Kept: the next launch opens the article in the same theme.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.navigationBars["Nvidia"].waitForExistence(timeout: 20), "the app did not reopen the article")
        sleep(2)
        let again = averageColor(of: XCUIScreen.main.screenshot().image)
        XCTAssertGreaterThan(again.red - again.blue, 0.06, "the theme was not kept")
    }

    /// Picks `option` from the article menu's `picker` (Theme or Typeface).
    private func choose(_ picker: String, _ option: String) {
        app.buttons["More"].tap()
        let submenu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", picker)).firstMatch
        XCTAssertTrue(submenu.waitForExistence(timeout: 10), "the menu has no \(picker)")
        submenu.tap()
        let item = app.buttons[option].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(picker) has no \(option)")
        item.tap()
        sleep(1)
    }

    /// Average colour of an image, each part 0 to 1, from a small scaled-down copy.
    private func averageColor(of image: UIImage) -> (red: Double, green: Double, blue: Double) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image.cgImage!, in: CGRect(x: 0, y: 0, width: side, height: side))
        var total = (0, 0, 0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            total.0 += Int(pixels[i]); total.1 += Int(pixels[i + 1]); total.2 += Int(pixels[i + 2])
        }
        let count = Double(side * side * 255)
        return (Double(total.0) / count, Double(total.1) / count, Double(total.2) / count)
    }

    /// Listen reads the article aloud from its title, a section at a time to skip by, with the page
    /// following along, and can be paused and stopped.
    func testListenToAnArticle() throws {
        // At no volume: the simulator would otherwise read out loud.
        app.terminate()
        app.launchArguments = ["-reading", "NO", "-speechVolume", "0"]
        app.launch()
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Listen"].waitForExistence(timeout: 10), "the menu has no Listen")
        app.buttons["Listen"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 15), "listening did not start")
        let section = app.staticTexts["listening-section"]
        XCTAssertEqual(section.label, "Photosynthesis", "it does not start with the title")
        shot("30-listening")

        // The next section starts at its heading, which the page brings on screen.
        app.buttons["Next Section"].tap()
        expectation(for: NSPredicate(format: "label == 'Overview'"), evaluatedWith: section)
        waitForExpectations(timeout: 10)
        let heading = app.webViews.firstMatch.staticTexts.matching(NSPredicate(format: "label == 'Overview'")).firstMatch
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: heading)
        waitForExpectations(timeout: 10)

        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5), "pausing did not pause")
        app.buttons["Play"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5), "playing did not carry on")
        app.buttons["Stop Listening"].tap()
        XCTAssertFalse(app.buttons["Pause"].waitForExistence(timeout: 3), "stopping left the controls up")
    }

    /// On an iPad the search is a sidebar beside the article: a new search lists its results without
    /// taking the article off the screen.
    func testSidebarKeepsTheArticleWhileSearching() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "only an iPad has the sidebar")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.isHittable, "the search is not beside the article")
        field.tap()
        field.buttons["Clear text"].firstMatch.tap()
        field.tap()
        field.typeText("algae")
        XCTAssertTrue(listRow("Algae").waitForExistence(timeout: 10), "the search found nothing")
        XCTAssertTrue(app.navigationBars["Photosynthesis"].exists, "searching took the article off the screen")
        shot("31-sidebar")
        listRow("Algae").tap()
        XCTAssertTrue(app.navigationBars["Algae"].waitForExistence(timeout: 20), "the result did not open beside the search")
    }

    /// On an iPad an article can have a window of its own.
    func testOpenInNewWindow() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "only an iPad has more than one window")
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        let before = app.windows.count
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Open in New Window"].waitForExistence(timeout: 10), "the menu has no Open in New Window")
        app.buttons["Open in New Window"].tap()
        sleep(3)
        shot("32-new-window")
        print("WINDOWS before \(before) after \(app.windows.count)")
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "the new window does not show the article")
        XCTAssertFalse(app.searchFields.firstMatch.isHittable, "the article did not open in a window of its own")
        // Closed again, or iPadOS would bring it back in front at the next launch.
        app.buttons["Close Window"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15), "closing the window did not go back to the search")
    }

    /// A link from outside (a widget's tap, another app) and an article chosen in Spotlight still
    /// open while an article window is in front: they go to the search's window and bring it
    /// forward, as the article window has nothing to search with. Each asks for an article that
    /// only the search's window could be showing (iPadOS 26 can show both windows at once).
    func testLinksReachTheSearchFromAnArticleWindow() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "only an iPad has more than one window")
        guard #available(iOS 16.4, *) else { throw XCTSkip("opening an address from a test needs iOS 16.4") }
        // Oxygen read first, for Spotlight to find below.
        app.open(URL(string: "wikireader://article/Oxygen")!)
        XCTAssertTrue(app.navigationBars["Oxygen"].waitForExistence(timeout: 20), "the link did not open")
        _ = openArticle(typing: "photosyn", choosing: "Photosynthesis")
        app.buttons["More"].tap()
        XCTAssertTrue(app.buttons["Open in New Window"].waitForExistence(timeout: 10))
        app.buttons["Open in New Window"].tap()
        XCTAssertTrue(app.buttons["Close Window"].waitForExistence(timeout: 20), "no article window")

        app.open(URL(string: "wikireader://article/Algae")!)
        XCTAssertTrue(app.navigationBars["Algae"].waitForExistence(timeout: 20), "the link was lost in the article window")
        waitUntilHittable(app.searchFields.firstMatch)
        shot("36-link-from-article-window")

        // The article window in front again: opening the same article brings it back, not a second one.
        bringBackArticleWindow()
        sleep(3) // for Spotlight, which is told of the articles read a moment after

        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(springboard.icons.firstMatch.waitForExistence(timeout: 10), "the Home Screen did not appear")
        sleep(1)
        let from = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        from.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let spotlight = XCUIApplication(bundleIdentifier: "com.apple.Spotlight")
        let results = spotlight.wait(for: .runningForeground, timeout: 5) ? spotlight : springboard
        sleep(2)
        results.typeText("Oxygen")
        let result = results.cells.matching(NSPredicate(format: "label == %@", "Oxygen, Wiki Reader")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 20), "the search found no article from Wiki Reader")
        if !result.isHittable { results.swipeUp() }
        result.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "the app did not open")
        let oxygen = app.navigationBars["Oxygen"].waitForExistence(timeout: 20)
        sleep(1)
        shot("37-spotlight-from-article-window")
        XCTAssertTrue(oxygen, "Spotlight's article was lost in the article window")

        // Closed, or iPadOS would bring it back at the next launch.
        bringBackArticleWindow()
        app.buttons["Close Window"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 15), "closing the window did not go back to the search")
    }

    /// Waits for a window that has just come forward to be drawn and take taps: its elements are
    /// there a moment before that.
    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval = 30) {
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
        _ = XCTWaiter().wait(for: [hittable], timeout: timeout)
    }

    /// Brings Photosynthesis's article window in front, from its row in Recently read.
    private func bringBackArticleWindow() {
        backToSearch()
        waitUntilHittable(app.searchFields.firstMatch)
        // The one that can be tapped: with both windows on screen, the article window's title is
        // a button of the same name.
        let rows = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "Photosynthesis", "Photosynthesis, "))
        var row: XCUIElement?
        for _ in 0..<20 where row == nil {
            row = rows.allElementsBoundByIndex.first { $0.isHittable }
            if row == nil { sleep(1) }
        }
        guard let row else { return XCTFail("Photosynthesis is not in Recently read") }
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Open in New Window"].waitForExistence(timeout: 10), "the row has no Open in New Window")
        app.buttons["Open in New Window"].tap()
        XCTAssertTrue(app.buttons["Close Window"].waitForExistence(timeout: 20), "the article window did not come back")
        XCTAssertTrue(app.navigationBars["Photosynthesis"].exists)
        sleep(1)
        shot("38-article-window-again")
    }

    /// See ListRows.swift: the lists' rows are buttons, and on an iPad the search is a sidebar.
    private func backToSearch() { app.backToSearch() }
    private func listRow(_ title: String) -> XCUIElement { app.listRow(title) }

    /// Searches for `query`, opens the result titled `title`, and returns the article's heading.
    private func openArticle(typing query: String, choosing title: String) -> XCUIElement {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText(query)
        let result = listRow(title)
        XCTAssertTrue(result.waitForExistence(timeout: 10), "no \(title) result")
        result.tap()
        let heading = app.webViews.firstMatch.staticTexts[title].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 20), "the article did not load")
        return heading
    }

    func testDarkAppearance() throws {
        // The appearance is read when the app starts, so set it and start again.
        app.terminate()
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = .light }
        app.launch()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("nvidia")
        let result = listRow("Nvidia")
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        result.tap()
        XCTAssertTrue(app.navigationBars["Nvidia"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Nvidia"].waitForExistence(timeout: 20))
        sleep(1)
        shot("09-dark")
        // An article is mostly background, so a dark page has a low average brightness.
        XCTAssertLessThan(brightness(of: XCUIScreen.main.screenshot().image), 0.3, "the article is not dark")
    }

    /// Average brightness of an image, 0 (black) to 1 (white), from a small scaled-down copy.
    private func brightness(of image: UIImage) -> Double {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image.cgImage!, in: CGRect(x: 0, y: 0, width: side, height: side))
        var total = 0
        for i in stride(from: 0, to: pixels.count, by: 4) { total += Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2]) }
        return Double(total) / Double(side * side * 3 * 255)
    }

    /// Keeps a screenshot with the test results and, if asked, writes it to a folder on the Mac.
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
