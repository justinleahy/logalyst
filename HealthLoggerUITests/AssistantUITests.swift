import XCTest

/// Drives the assistant's conversation in a simulator. `-StubAssistant` answers by rule instead of with Apple
/// Intelligence, so this checks the screen and its cards rather than what the model says. Entries are logged to the
/// simulator's Health store.
@MainActor
final class AssistantUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func openAssistant(largeText: Bool = false) {
        app.launchArguments = ["-StubAssistant", "YES"]
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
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
        XCTAssertFalse(app.staticTexts["Logalyst: Here's what I prepared. Tap Log to save it."].exists)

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

    func testSearchReviewAtLargestTextSize() throws {
        openAssistant(largeText: true)
        say("Search the web for oats")
        let dismiss = app.buttons["Dismiss"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        for _ in 0..<4 where !dismiss.isHittable { app.swipeUp() }
        XCTAssertTrue(dismiss.isHittable)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "Public Search Query").firstMatch.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Web search review at maximum Dynamic Type"
        shot.lifetime = .keepAlways
        add(shot)
        dismiss.tap()
        XCTAssertTrue(app.staticTexts["Search dismissed"].waitForExistence(timeout: 4))
    }

    func testWebShortcutCanBeEditedWithoutSubmitting() throws {
        openAssistant()
        app.buttons["Search the web"].firstMatch.tap()
        let field = app.descendants(matching: .any).matching(identifier: "Public Search Query").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        let search = app.buttons["Search"]
        XCTAssertFalse(search.isEnabled)
        field.tap()
        field.typeText("rolled oats")
        XCTAssertEqual(field.value as? String, "rolled oats")
        XCTAssertTrue(search.isEnabled)
        XCTAssertFalse(app.links["Open DuckDuckGo"].exists)
        app.buttons["New Chat"].tap()
        XCTAssertFalse(field.exists)
    }

    func testWebSearchRequiresReviewAndCanBeDismissed() throws {
        openAssistant()
        say("Search the web for USDA oats nutrition")
        let field = app.descendants(matching: .any).matching(identifier: "Public Search Query").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "USDA oats nutrition")
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'IP address'")).firstMatch
        XCTAssertTrue(message.exists)
        XCTAssertTrue(app.buttons["Search"].exists)
        XCTAssertFalse(app.links["Open DuckDuckGo"].exists)
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Search dismissed"].waitForExistence(timeout: 3))
        XCTAssertFalse(field.exists)
    }

    func testExamplesPrepareAnEditableDraft() throws {
        openAssistant()
        app.buttons["Examples"].tap()
        app.buttons["Goals & reminders"].firstMatch.tap()
        let example = "Change my daily protein target to 160 grams"
        app.buttons[example].firstMatch.tap()
        let draft = app.descendants(matching: .any).matching(identifier: "Assistant Message").firstMatch
        XCTAssertEqual(draft.value as? String, example)
        XCTAssertFalse(app.buttons["Dismiss"].exists)
        app.buttons["Assistant Send"].tap()
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Save Protein goal'")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Dismissed"].waitForExistence(timeout: 3))
        XCTAssertFalse(save.exists)
        draft.tap()
        draft.typeText("unsent message")
        app.buttons["New Chat"].tap()
        XCTAssertNotEqual(draft.value as? String, "unsent message")
    }

    func testSaveLookUpAndMeasureAFood() throws {
        openAssistant()
        let name = "Cocoa " + String(UUID().uuidString.filter(\.isLetter).prefix(6))
        say("Save a food named \(name) with 130 calories and 8 g protein per 250 mL")
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save New food · \(name)")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.label.contains("130 kcal") && save.label.contains("8 g"))
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 5))
        say("How many calories are in 125 mL of \(name)?")
        let lookup = app.staticTexts.matching(NSPredicate(format:
            "label BEGINSWITH 'Logalyst:' AND label CONTAINS '65 kcal'")).firstMatch
        XCTAssertTrue(lookup.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Dismiss"].exists)
        say("Log 125 mL of \(name) for breakfast")
        let log = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Log \(name),")).firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        XCTAssertTrue(log.label.contains("125 mL") && log.label.contains("65 kcal") && log.label.contains("Breakfast"))
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Not logged"].waitForExistence(timeout: 3))
    }

    func testCorrectAndUndoOnlyAfterReview() throws {
        openAssistant()
        say("log 12 oz of water")
        app.buttons["Log Water, 12 fl oz"].tap()
        let logged = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Logged · Today: '")).firstMatch
        XCTAssertTrue(logged.waitForExistence(timeout: 5))
        say("Actually, that was 16 oz of water, not 12.")
        let edit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Update Water,'")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        XCTAssertTrue(edit.label.contains("16 fl oz"))
        edit.tap()
        let updated = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Updated · Today: '")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 5))
        say("undo my last log")
        let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete Water,'")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        // A saved entry in History is displayed in the preferred unit, even after logging in ounces.
        XCTAssertTrue(remove.label.contains("16 fl oz") || remove.label.contains("473 mL"), remove.label)
        remove.tap()
        XCTAssertTrue(app.staticTexts["Deleted"].waitForExistence(timeout: 5))
        XCTAssertFalse(remove.exists)
    }

    func testReminderRequiresReviewAndCanBeManaged() throws {
        openAssistant()
        say("Remind me to log weight at 8:15 AM on weekends")
        func review(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label + " Weight reminder,")).firstMatch
        }
        let add = review("Save")
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertTrue(add.label.contains("8:15"))
        add.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = system.alerts.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 6))
        say("Disable my weekend weight reminders")
        let update = review("Update")
        XCTAssertTrue(update.waitForExistence(timeout: 5))
        XCTAssertTrue(update.label.contains("Off"))
        update.tap()
        XCTAssertTrue(app.staticTexts["Updated"].waitForExistence(timeout: 5))
        say("Delete my weekend weight reminder")
        let deletion = review("Delete")
        XCTAssertTrue(deletion.waitForExistence(timeout: 5))
        deletion.tap()
        XCTAssertTrue(app.staticTexts["Deleted"].waitForExistence(timeout: 5))
    }

    func testLiveWebSearchAfterExplicitApproval() throws {
        guard ProcessInfo.processInfo.environment["LIVE_ASSISTANT_SEARCH"] == "1" else {
            throw XCTSkip("Opt into an external test query with TEST_RUNNER_LIVE_ASSISTANT_SEARCH=1.")
        }
        openAssistant()
        say("Search the web for USDA oats nutrition")
        app.buttons["Search"].tap()
        let link = app.descendants(matching: .any).matching(identifier: "Public Search Result").firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 21))
        XCTAssertTrue(app.links["Open DuckDuckGo"].exists)
        app.buttons["Edit search"].tap()
        let query = app.descendants(matching: .any).matching(identifier: "Public Search Query").firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 3))
        XCTAssertEqual(query.value as? String, "USDA oats nutrition")
    }

    private func say(_ text: String) {
        let field = app.descendants(matching: .any).matching(identifier: "Assistant Message").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText(text)
        app.buttons["Assistant Send"].tap()
    }

    func testReadOnlyHistoryCanRequestAccess() throws {
        openAssistant()
        say("How were my steps this week?")
        allowHealthAccessIfAsked()
        let result = app.staticTexts.matching(NSPredicate(format:
            "label CONTAINS[c] 'steps' AND (label CONTAINS 'Apple Health' OR label CONTAINS 'recorded')")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Dismiss"].exists)
        say("Give me a weekly report")
        let weekly = app.staticTexts.matching(NSPredicate(format:
            "label BEGINSWITH 'Weekly report' OR label CONTAINS 'No comparable data'")).firstMatch
        XCTAssertTrue(weekly.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Dismiss"].exists)
    }

    /// Approves the Health permission sheet if this simulator hasn't yet.
    private func allowHealthAccessIfAsked() {
        let service = XCUIApplication(bundleIdentifier: "com.apple.HealthPrivacyService")
        let predicate = NSPredicate(format: "label BEGINSWITH 'Select All' OR label == 'Turn On All'")
        let allTopics = service.cells["UIA.Health.AuthSheet.AllCategoryButton"]
        let sheet = allTopics.waitForExistence(timeout: 2) ? service : app!
        let selectAll = sheet === service ? allTopics : sheet.buttons.matching(predicate).firstMatch
        guard selectAll.waitForExistence(timeout: 2) else { return }
        selectAll.tap()
        if sheet === service {
            let next = service.buttons["UIA.Health.Allow.Button"]
            for _ in 0..<10 {
                if next.exists && next.isHittable { break }
                service.swipeUp(velocity: .fast)
            }
        }
        for label in ["Continue", "All Recorded Data and Future Data", "Allow"] {
            let button = sheet.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
            if button.waitForExistence(timeout: 3) {
                // The final permission options can scroll under the bottom bar on an iPhone SE.
                if !button.isHittable, sheet === service { sheet.swipeUp() }
                if button.isHittable && button.isEnabled { button.tap() }
            }
        }
    }
}
