import XCTest

extension XCUIApplication {
    /// A main tab's button: in the tab bar on iPhone, or in the top tab bar or sidebar on iPad,
    /// where the sidebar-adaptable `TabView` doesn't expose a `TabBar`.
    func tabButton(_ title: String) -> XCUIElement {
        let inTabBar = tabBars.buttons[title]
        if inTabBar.exists { return inTabBar }
        let tab = tabs[title]
        if tab.exists { return tab }
        let button = buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
        if button.exists { return button }
        // Nothing yet (still launching): wait on the iPhone tab bar, then try the others once.
        if inTabBar.waitForExistence(timeout: 5) { return inTabBar }
        return tab.exists ? tab : button
    }
}

extension XCUIApplication {
    /// Closes the number pad with the navigation bar's Done. On iPad the pad is a popover, so the
    /// first tap outside it only dismisses the popover; tap again until Done goes away.
    func closeNumberPad() {
        let done = navigationBars.buttons["Done"]
        for _ in 0..<3 where done.exists {
            done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = done.waitForNonExistence(timeout: 1)
        }
    }

    /// The navigation bar's back button. On iPad the first navigation-bar button can belong to the
    /// top tab bar, so look for the back button by identifier first.
    func goBack() {
        let back = navigationBars.buttons["BackButton"]
        if back.exists {
            back.tap()
        } else {
            navigationBars.buttons.firstMatch.tap()
        }
    }
}
