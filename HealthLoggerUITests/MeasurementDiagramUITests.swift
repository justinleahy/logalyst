import XCTest

@MainActor
final class MeasurementDiagramUITests: XCTestCase {
    func testWaistEntryCanBrowseWithoutChangingTheMetric() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SkipHealthAuthorization", "YES", "-onboardingFinished", "YES"]
        app.launch()
        app.buttons["Waist Circumference"].firstMatch.tap()
        XCTAssertTrue(app.buttons["View Waist diagram"].waitForExistence(timeout: 3))
        app.buttons["View Waist diagram"].tap()
        XCTAssertTrue(app.buttons["Waist"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Waist"].isSelected)
        app.buttons["Abdomen"].tap()
        XCTAssertTrue(app.buttons["Abdomen"].isSelected)
        XCTAssertFalse(app.buttons["Measure Abdomen"].exists)
        app.navigationBars.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["View Waist diagram"].waitForExistence(timeout: 3))
    }

    private func openTape(largeText: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SkipHealthAuthorization", "YES", "-onboardingFinished", "YES"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tape Measurements'")).firstMatch
        if largeText {
            for _ in 0..<8 {
                if row.exists && row.isHittable { break }
                app.swipeUp(velocity: .slow)
            }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.buttons["View Neck diagram"].waitForExistence(timeout: 3))
        return app
    }

    func testLargeTextUsesBodyPartMenu() {
        let app = openTape(largeText: true)
        app.buttons["View Neck diagram"].tap()
        let picker = app.buttons["MeasurementGuidePartPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        picker.tap()
        app.buttons["Chest"].tap()
        let measure = app.buttons["Measure Chest"]
        XCTAssertTrue(measure.waitForExistence(timeout: 3))
        if !measure.isHittable { app.swipeUp() }
        measure.tap()
        XCTAssertTrue(app.buttons["View Chest diagram"].waitForExistence(timeout: 3))
    }

    func testExploreAllLocationsAndChooseASide() {
        let app = openTape()
        app.buttons["View Neck diagram"].tap()
        XCTAssertTrue(app.navigationBars["Measurement Guide"].waitForExistence(timeout: 3))
        for name in ["Neck", "Shoulders", "Chest", "Waist", "Abdomen", "Hips", "Left Upper Arm",
                     "Right Upper Arm", "Left Thigh", "Right Thigh", "Right Calf", "Left Calf"] {
            let label = app.buttons[name]
            XCTAssertTrue(label.isHittable, name)
            label.tap()
            XCTAssertTrue(label.isSelected, name)
            XCTAssertTrue(app.buttons["Measure \(name)"].waitForExistence(timeout: 2))
        }
        app.buttons["Measure Left Calf"].tap()
        XCTAssertTrue(app.buttons["View Left Calf diagram"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.navigationBars.buttons["Save"].isEnabled)
    }

    func testBrowsingWhileEnteringAValueDoesNotChangeTheEntry() {
        let app = openTape()
        let field = app.textFields["Measurement"]
        field.tap()
        field.typeText("38")
        if app.keyboards.firstMatch.exists {
            app.buttons["Done"].tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        }
        app.buttons["View Neck diagram"].tap()
        XCTAssertTrue(app.buttons["Chest"].waitForExistence(timeout: 3))
        app.buttons["Chest"].tap()
        XCTAssertTrue(app.buttons["Chest"].isSelected)
        XCTAssertFalse(app.buttons["Measure Chest"].exists)
        app.navigationBars.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["View Neck diagram"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "38")
        XCTAssertTrue(app.navigationBars.buttons["Save"].isEnabled)
    }
}
