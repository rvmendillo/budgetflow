import XCTest

/// Drives the real app on a simulator: imports the bundled sample Wallet export through the normal
/// copy → parse → preview → merge pipeline, then visits every main screen and saves screenshots.
final class BudgetFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testImportSampleAndVisitScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-sampleData", "-fxFixture"]
        app.launch()

        let confirm = app.buttons["confirmImport"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 60), "import preview should appear for the sample file")
        XCTAssertTrue(app.staticTexts["Local copy ready"].exists)
        snap(app, "01-import-preview")
        confirm.tap()

        XCTAssertTrue(app.staticTexts["netWorth"].waitForExistence(timeout: 30))
        snap(app, "02-home")
        XCTAssertTrue(app.staticTexts["currencyVerdict"].waitForExistence(timeout: 10), "Home shows where to keep the next pay")

        app.tabBars.buttons["Records"].tap()
        XCTAssertTrue(app.navigationBars["Records"].waitForExistence(timeout: 10))
        snap(app, "03-records")

        app.tabBars.buttons["Insights"].tap()
        XCTAssertTrue(app.staticTexts["reportVerdict"].waitForExistence(timeout: 30), "Insights opens on the money report")
        snap(app, "04-report")
        XCTAssertTrue(app.staticTexts["Where to keep your money"].waitForExistence(timeout: 10), "Report has the currency section")
        app.descendants(matching: .any)["headline.income"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["What it means"].waitForExistence(timeout: 10), "tapping a number explains it")
        snap(app, "04a-explain")
        app.buttons["Done"].tap()

        app.segmentedControls["insightsPicker"].buttons["Overview"].tap()
        XCTAssertTrue(app.staticTexts["Where your money flows"].waitForExistence(timeout: 20))
        snap(app, "04-insights")

        app.segmentedControls["insightsPicker"].buttons["Review"].tap()
        snap(app, "04b-review")
        app.segmentedControls["insightsPicker"].buttons["Overview"].tap()

        app.tabBars.buttons["Plan"].tap()
        let planPicker = app.segmentedControls["planPicker"]
        XCTAssertTrue(planPicker.waitForExistence(timeout: 10))
        planPicker.buttons["Forecast"].tap()
        XCTAssertTrue(app.staticTexts["forecastCenter"].waitForExistence(timeout: 120), "forecast should finish")
        snap(app, "05-forecast")

        let calc = app.buttons["calculationLink"]
        var swipes = 0
        while !calc.isHittable && swipes < 8 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(calc.waitForExistence(timeout: 10))
        calc.tap()
        XCTAssertTrue(app.navigationBars["Calculation"].waitForExistence(timeout: 10))
        snap(app, "06-calculation")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.tabBars.buttons["More"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("import")
        snap(app, "07a-more-search")
        let importRow = app.buttons["moreImport"]
        XCTAssertTrue(importRow.waitForExistence(timeout: 10))
        importRow.tap()
        XCTAssertTrue(app.staticTexts["BudgetFlow-sample-wallet-export.csv"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Share local copy"].exists)
        snap(app, "08-import-history")
    }
}
