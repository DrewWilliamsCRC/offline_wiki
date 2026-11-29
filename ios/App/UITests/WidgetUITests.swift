import XCTest

/// The widgets, end to end: the app writes down what was read as it leaves the screen, both
/// widgets go onto the Home Screen through SpringBoard and show it, a tap on one opens its
/// article in the app, and with no Wikipedia they say so. Changes the simulator's Home Screen, so it runs only when asked:
///   TEST_RUNNER_WIKI_DIR=<folder> TEST_RUNNER_WIDGET=1 xcodebuild test ... \
///     -only-testing:WikiReaderUITests/WidgetUITests
/// Set TEST_RUNNER_SHOT_DIR as well to have screenshots written to a folder on the Mac.
final class WidgetUITests: XCTestCase {
    private var app: XCUIApplication!
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let folder = env["WIKI_DIR"] ?? ""
        try XCTSkipIf(folder.isEmpty || env["WIDGET"] != "1", "set TEST_RUNNER_WIKI_DIR and TEST_RUNNER_WIDGET=1")
        app = XCUIApplication()
        app.launchEnvironment["WIKI_DIR"] = folder
        app.launchArguments = ["-reading", "NO"]
        app.launch()
    }

    func testWidgetsShowWhatWasReadAndOpenIt() throws {
        // Read some way into an article, then leave the app: it writes the article down.
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("photosyn")
        app.staticTexts["Photosynthesis"].firstMatch.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Photosynthesis"].firstMatch.waitForExistence(timeout: 20), "the article did not load")
        web.swipeUp(); web.swipeUp()
        sleep(3) // the place is noted a moment after the page stops moving; Discover's picks are being chosen
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(springboard.wait(for: .runningForeground, timeout: 10))
        sleep(2)

        addWidget(named: "Reading")
        XCTAssertTrue(widgetText(containing: "Photosynthesis").waitForExistence(timeout: 20), "Reading does not show the article")
        XCTAssertTrue(widgetText(containing: "% read").exists, "Reading does not say how far along")
        addWidget(named: "Discover")
        XCTAssertTrue(widgetText(containing: "Discover").waitForExistence(timeout: 20), "Discover is not on the Home Screen")
        shot("widget-home")

        // A tap on Reading opens its article in the app.
        widgetText(containing: "Photosynthesis").tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "the app did not open")
        XCTAssertTrue(app.navigationBars["Photosynthesis"].waitForExistence(timeout: 20), "the widget did not open its article")
        shot("widget-opened")

        // Started without the test's folder, this app has no Wikipedia, and the widgets say so.
        app.terminate()
        app.launchEnvironment["WIKI_DIR"] = nil
        app.launch()
        XCTAssertTrue(app.buttons["Download Wikipedia…"].waitForExistence(timeout: 15), "the app found a Wikipedia")
        XCUIDevice.shared.press(.home)
        // The Home Screen can come back on another page than the widgets'.
        let none = widgetText(containing: "No Wikipedia")
        for _ in 0..<2 where !none.waitForExistence(timeout: 10) || !none.isHittable { springboard.swipeRight() }
        XCTAssertTrue(none.waitForExistence(timeout: 10), "the widgets do not say there is no Wikipedia")
        shot("widget-no-wikipedia")
    }

    /// Adds Wiki Reader's widget called `name` to the Home Screen, in its first size.
    private func addWidget(named name: String) {
        // Holding an icon offers to edit the Home Screen; its Edit menu has Add Widget.
        XCTAssertTrue(springboard.icons.firstMatch.waitForExistence(timeout: 10))
        guard let icon = springboard.icons.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            return XCTFail("no icon on the Home Screen to hold")
        }
        icon.press(forDuration: 1.5)
        let editHome = springboard.buttons["Edit Home Screen"]
        if editHome.waitForExistence(timeout: 5) { editHome.tap() }
        let edit = springboard.buttons["Edit"]
        if edit.waitForExistence(timeout: 5) {
            edit.tap()
        }
        let add = labelled("Add Widget")
        XCTAssertTrue(add.waitForExistence(timeout: 5), "no Add Widget")
        add.tap()
        let search = springboard.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "no widget gallery")
        search.tap()
        if search.buttons["Clear text"].exists { search.buttons["Clear text"].tap() } // what was typed last time
        search.typeText("Wiki Reader")
        // The result, not the field's own text: the gallery's rows are cells or buttons.
        let row = springboard.descendants(matching: .any).matching(NSPredicate(
            format: "label == 'Wiki Reader' AND (elementType == %d OR elementType == %d)",
            XCUIElement.ElementType.cell.rawValue, XCUIElement.ElementType.button.rawValue)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the gallery does not list Wiki Reader")
        row.tap()
        XCTAssertTrue(springboard.staticTexts["Reading"].waitForExistence(timeout: 10)
                      || springboard.staticTexts["Discover"].exists, "the gallery did not open Wiki Reader's widgets")
        // The app's widgets come as pages, one per size of each; the title names the widget.
        for _ in 0..<8 where !springboard.staticTexts[name].exists {
            springboard.swipeLeft()
            sleep(1)
        }
        shot("gallery-\(name)")
        labelled("Add Widget").tap()
        sleep(2)
        let done = springboard.buttons["Done"]
        if done.waitForExistence(timeout: 5) { done.tap() }
        sleep(2)
    }

    /// SpringBoard's controls, found by how their labels end: the gallery's Add Widget button is
    /// labelled " Add Widget", the space standing for its plus sign.
    private func labelled(_ label: String) -> XCUIElement {
        springboard.buttons.matching(NSPredicate(format: "label ENDSWITH %@", label)).firstMatch
    }

    /// Text in a widget, in any case: the widgets' captions are shown in capitals.
    private func widgetText(containing text: String) -> XCUIElement {
        springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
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
