import XCTest

/// Drives the assistant's conversation in a simulator. `-StubAssistant` answers by rule instead of with Apple
/// Intelligence, so this checks the screen and its cards rather than what the model says. Entries are logged to the
/// simulator's Health store.
@MainActor
final class AssistantUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func openAssistant() {
        app.launchArguments = ["-StubAssistant", "YES"]
        app.launch()
        // A simulator new to the app starts with onboarding.
        if app.staticTexts["Welcome to Logalyst"].waitForExistence(timeout: 2) { app.buttons["Skip"].tap() }
        allowHealthAccessIfAsked()
        let ask = app.buttons["Ask Logalyst"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        ask.tap()
        XCTAssertTrue(app.navigationBars["Ask Logalyst"].waitForExistence(timeout: 3))
    }

    /// Ready when: what's said becomes a card, and it's in Health only after Log is tapped.
    func testAPreparedEntryIsLoggedWhenConfirmed() throws {
        openAssistant()
        say("log 300 ml of water")
        let log = app.buttons["Log Water, 300 mL"]
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Logalyst: Here's what I prepared. Tap Log to save it."].exists)
        log.tap()
        let logged = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Logged · Today: '")).firstMatch
        XCTAssertTrue(logged.waitForExistence(timeout: 5))
        XCTAssertFalse(log.exists)

        // Today's totals now include it, in a card of what Health has.
        say("how am I doing today")
        XCTAssertTrue(app.staticTexts["Logalyst: Here's today so far."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Today"].exists)
    }

    /// Ready when: a dismissed card can't be logged, an amount out of range makes no card, and New Chat clears
    /// the conversation.
    func testDismissingAndStartingOver() throws {
        openAssistant()
        say("blood pressure 120 over 80")
        XCTAssertTrue(app.buttons["Log Blood Pressure, 120/80 mmHg"].waitForExistence(timeout: 5))
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Not logged"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Log Blood Pressure, 120/80 mmHg"].exists)

        say("log 90000 ml of water")
        let refusal = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Water must be between'")).firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Log Water, 90,000 mL"].exists)

        app.buttons["New Chat"].tap()
        XCTAssertTrue(app.staticTexts["Ask about what you've logged, or say what to log."].waitForExistence(timeout: 3))
    }

    private func say(_ text: String) {
        let field = app.descendants(matching: .any).matching(identifier: "Assistant Message").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText(text)
        app.buttons["Assistant Send"].tap()
    }

    /// Approves the Health permission sheet if this simulator hasn't yet.
    private func allowHealthAccessIfAsked() {
        let selectAll = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Select All' OR label == 'Turn On All'")).firstMatch
        guard selectAll.waitForExistence(timeout: 3) else { return }
        selectAll.tap()
        for label in ["Continue", "All Recorded Data and Future Data", "Allow"] {
            let button = app.buttons[label].firstMatch
            if button.waitForExistence(timeout: 3) { button.tap() }
        }
    }
}
