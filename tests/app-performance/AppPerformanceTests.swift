import XCTest

/// Opt-in UI tests. See README.md for the required starting state.
final class AppPerformanceTests: XCTestCase {
    @MainActor
    func testLaunch() {
        let app = XCUIApplication()
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)]) {
            app.launch()
        }
    }

    @MainActor
    func testSettingsScroll() throws {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        guard settings.waitForExistence(timeout: 10), settings.isHittable else {
            throw XCTSkip("Use English and dismiss onboarding before measuring Settings.")
        }
        settings.tap()
        let table = app.tables.firstMatch
        guard table.waitForExistence(timeout: 5), table.cells.count > 1 else {
            XCTFail("Expected the Settings table")
            return
        }

        // Pin the original title. A fresh firstMatch after a swipe may refer
        // to another cell when UIKit recycles offscreen rows.
        let title = table.cells.firstMatch.staticTexts.firstMatch
        guard title.exists, !title.label.isEmpty else {
            XCTFail("The top Settings row needs a visible title")
            return
        }
        let first = table.staticTexts[title.label]
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric,
                          XCTMemoryMetric(application: app)], options: options) {
            guard first.isHittable else {
                XCTFail("Expected the top row before each swipe")
                return
            }
            startMeasuring()
            table.swipeUp()
            stopMeasuring()
            XCTAssertFalse(first.isHittable, "The list did not scroll past the first row")
            for _ in 0..<3 {
                if first.isHittable { break }
                table.swipeDown()
            }
            XCTAssertTrue(first.isHittable, "The next iteration needs the same starting row")
        }
    }
}
