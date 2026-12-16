import XCTest

final class BookFlowAppUITests: XCTestCase {
    @MainActor
    func testReadingRhythmLongPressTogglesAndPersists() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BOOKFLOW_UI_TESTING"] = "1"
        app.launchEnvironment["BOOKFLOW_RESET_TEST_DATA"] = "1"
        app.launch()
        app.buttons["Continue"].tap()
        let today = app.buttons["reading-today"]
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertEqual(today.value as? String, "Not completed")
        today.press(forDuration: 0.6)
        XCTAssertEqual(today.value as? String, "Reading completed")
        app.terminate()
        app.launchEnvironment["BOOKFLOW_RESET_TEST_DATA"] = "0"
        app.launch()
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertEqual(today.value as? String, "Reading completed")
        today.press(forDuration: 0.6)
        XCTAssertEqual(today.value as? String, "Not completed")
    }

    @MainActor
    func testOnboardingLibraryProgressSettingsAndRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BOOKFLOW_UI_TESTING"] = "1"
        app.launchEnvironment["BOOKFLOW_RESET_TEST_DATA"] = "1"
        app.launch()

        app.buttons["Fantasy"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.tabButton("Home").waitForExistence(timeout: 5))
        app.tabButton("Library").tap()
        app.buttons["Reading"].firstMatch.tap()
        let book = app.buttons["library-book-book_left_hand"]
        XCTAssertTrue(book.waitForExistence(timeout: 5))
        book.tap()
        XCTAssertEqual(app.textFields["readingProgress"].value as? String, "128")
        let progress = app.textFields["readingProgress"]
        progress.tap()
        progress.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "150")
        // Close the number pad first: on iPad its popover covers the button.
        app.closeNumberPad()
        app.buttons["Update Progress"].tap()
        XCTAssertTrue(app.staticTexts["Progress updated"].waitForExistence(timeout: 3))
        app.goBack()
        XCTAssertTrue(app.staticTexts["Page 150"].waitForExistence(timeout: 3))

        app.tabButton("Profile").tap()
        app.buttons["Settings"].tap()
        let rhythm = app.switches["showReadingRhythm"]
        XCTAssertTrue(rhythm.waitForExistence(timeout: 3), app.debugDescription)
        rhythm.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -40, dy: 0)).tap()
        XCTAssertTrue(NSPredicate(format: "value == '0'").evaluate(with: rhythm))

        app.terminate()
        app.launchEnvironment["BOOKFLOW_RESET_TEST_DATA"] = "0"
        app.launch()
        XCTAssertTrue(app.tabButton("Home").waitForExistence(timeout: 5))
        app.tabButton("Library").tap()
        app.buttons["library-book-book_left_hand"].tap()
        XCTAssertEqual(app.textFields["readingProgress"].value as? String, "150")
        app.tabButton("Profile").tap()
        app.buttons["Settings"].tap()
        XCTAssertEqual(app.switches["showReadingRhythm"].value as? String, "0")
    }

    @MainActor
    func testBookDetailClosesNumberPadAndKeepsDraftAcrossTabs() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BOOKFLOW_UI_TESTING"] = "1"
        app.launchEnvironment["BOOKFLOW_RESET_TEST_DATA"] = "1"
        app.launch()
        app.buttons["Continue"].tap()
        app.tabButton("Library").tap()
        let book = app.buttons["library-book-book_left_hand"]
        XCTAssertTrue(book.waitForExistence(timeout: 5))
        book.tap()

        let updateShelf = app.buttons["Update Shelf"]
        XCTAssertTrue(updateShelf.waitForExistence(timeout: 3))
        XCTAssertFalse(updateShelf.isEnabled, "An unchanged shelf has nothing to save.")

        let progress = app.textFields["readingProgress"]
        progress.tap()
        progress.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "200")
        app.closeNumberPad()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))

        app.tabButton("Home").tap()
        app.tabButton("Library").tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(progress.value as? String, "200")
    }

    @MainActor
    func testSearchOpensBookAndSavesToLibrary() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["BOOKFLOW_UI_TESTING"] = "1"
        app.launchEnvironment["BOOKFLOW_RESET_TEST_DATA"] = "1"
        app.launch()
        app.buttons["Continue"].tap()
        app.tabButton("Search").tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Life of Pi")
        let result = app.buttons["search-book-book_life_of_pi"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        app.buttons["Save to Library"].tap()
        XCTAssertTrue(app.staticTexts["Saved to Want to Read"].waitForExistence(timeout: 3))
        app.tabButton("Library").tap()
        XCTAssertTrue(app.buttons["library-book-book_life_of_pi"].waitForExistence(timeout: 3))
    }
}
