import XCTest

/// The search screen's lists, as the UI tests see them. The list selects the article for a split
/// view (on an iPad, a sidebar beside the article), so each row reaches the tests as one button,
/// labelled with its title and, if it has a second line, that too ("United States, also: USA").
extension XCUIApplication {
    /// A row of the search screen's lists, by its title.
    func listRow(_ title: String) -> XCUIElement {
        buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ", ")).firstMatch
    }

    /// The first row whose title begins with `prefix`.
    func listRow(beginningWith prefix: String) -> XCUIElement {
        buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    /// From an article back to the search: on an iPhone, Back. On an iPad, where the search sits
    /// beside the article, its sidebar is shown if it is hidden, as it is in portrait.
    func backToSearch() {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            navigationBars.buttons.firstMatch.tap()
            return
        }
        let field = searchFields.firstMatch
        guard !(field.exists && field.isHittable) else { return }
        let show = buttons["Show Sidebar"].firstMatch
        if show.exists { show.tap() } else { navigationBars.buttons.firstMatch.tap() }
        _ = field.waitForExistence(timeout: 5)
    }
}
