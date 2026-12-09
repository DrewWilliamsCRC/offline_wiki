import XCTest

extension XCTestCase {
    /// Searches the Home Screen's search (Spotlight) for `text`, as a person does, and gives the
    /// first result that `matching` picks, once it is there (or after 20 seconds, when it is not).
    /// The app is left in the background before, not ended: started again from Spotlight, it
    /// would not have the test's WIKI_DIR, and so no Wikipedia to show.
    func spotlightResult(typing text: String, matching: NSPredicate) -> XCUIElement {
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
        results.typeText(text)
        let result = results.cells.matching(matching).firstMatch
        if result.waitForExistence(timeout: 20), !result.isHittable { results.swipeUp() } // out from under the keyboard
        return result
    }
}
