import XCTest

@MainActor
final class LibraryNavigationTests: XCTestCase {
    func testSidebarSwitchesBetweenLibraryAndContinueLearning() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-offline"]
        app.launch()

        let sidebar = app.descendants(matching: .any)
            .matching(identifier: "library.sidebar")
            .firstMatch
        let libraryRow = app.descendants(matching: .any)
            .matching(identifier: "library.sidebar.library")
            .firstMatch
        let continueRow = app.descendants(matching: .any)
            .matching(identifier: "library.sidebar.continue-learning")
            .firstMatch

        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        XCTAssertTrue(libraryRow.exists)
        XCTAssertTrue(continueRow.exists)

        libraryRow.click()
        XCTAssertEqual(sidebar.value as? String, "Library")

        continueRow.click()
        XCTAssertEqual(sidebar.value as? String, "Continue Learning")
    }

    func testSearchAndServerMenuRemainAvailableInBothLibraryDestinations() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-offline"]
        app.launch()

        let search = app.descendants(matching: .any)
            .matching(identifier: "library.global-search")
            .firstMatch
        let serverMenu = app.descendants(matching: .any)
            .matching(identifier: "library.server-menu")
            .firstMatch
        let continueRow = app.descendants(matching: .any)
            .matching(identifier: "library.sidebar.continue-learning")
            .firstMatch

        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(serverMenu.exists)
        continueRow.click()
        XCTAssertTrue(search.exists)
        XCTAssertTrue(serverMenu.exists)
    }

    func testContinueLearningShowsOfflineStateWithoutClaimingHistoryIsEmpty() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-offline"]
        app.launch()

        app.descendants(matching: .any)
            .matching(identifier: "library.sidebar.continue-learning")
            .firstMatch
            .click()

        let offlineState = app.descendants(matching: .any)
            .matching(identifier: "continue.offline")
            .firstMatch
        let emptyState = app.descendants(matching: .any)
            .matching(identifier: "continue.empty")
            .firstMatch
        XCTAssertTrue(offlineState.waitForExistence(timeout: 5))
        XCTAssertFalse(emptyState.exists)
    }
}
