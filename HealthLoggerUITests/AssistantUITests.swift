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

    private func openAssistant(largeText: Bool = false, nutritionSearch: Bool = false) {
        app.launchArguments = ["-StubAssistant", "YES"]
        if nutritionSearch { app.launchArguments += ["-StubNutritionSearch", "YES"] }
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

    private func captureDrink(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testBottledDrinkKeepsOneCountAndNeedsSeparateNutritionConfirmation() throws {
        openAssistant()
        say("I just had a 12fl oz angry orchard")
        let count = app.buttons["Log Alcoholic Drinks, 1 drink"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        let label = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose Angry Orchard Crisp Apple,'")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Search"].exists)
        captureDrink("Brand and portion before variety selection")
        for answer in ["12 fl oz", "1 bottle"] {
            say(answer)
            XCTAssertTrue(label.waitForExistence(timeout: 4))
            XCTAssertEqual(app.buttons.matching(identifier: "Log Alcoholic Drinks, 1 drink").count, 1)
            XCTAssertFalse(app.buttons["Log Alcoholic Drinks, 12 drinks"].exists)
        }
        label.tap()
        let food = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Angry Orchard Crisp Apple,'")).firstMatch
        XCTAssertTrue(food.waitForExistence(timeout: 4))
        XCTAssertTrue(food.label.contains("12 fl oz") && food.label.contains("180 kcal"))
        captureDrink("Separate count and nutrition confirmations")
        for _ in 0..<3 where !count.isHittable { app.swipeDown() }
        count.tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Logged'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 6))
        XCTAssertFalse(count.exists)
        for _ in 0..<3 where !food.isHittable { app.swipeUp() }
        XCTAssertTrue(food.isHittable)
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Not logged"].waitForExistence(timeout: 4))
        XCTAssertFalse(food.exists)
        XCTAssertTrue(saved.exists)
    }

    func testCiderWebLookupReviewsOnlyProductThenScalesToTheDrink() throws {
        openAssistant(nutritionSearch: true)
        say("I had two 12 fl oz bottles of Test Hard Cider for dinner yesterday")
        let lookup = app.buttons["Look up nutrition"]
        XCTAssertTrue(lookup.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Search"].exists)
        lookup.tap()
        let field = app.descendants(matching: .any).matching(identifier: "Public Search Query").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "Hard Cider nutrition facts")
        XCTAssertFalse(app.buttons["Review nutrition"].exists)
        app.buttons["Search"].tap()
        let review = app.buttons["Review nutrition"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()
        let servings = app.textFields["Web nutrition Servings"]
        XCTAssertTrue(servings.waitForExistence(timeout: 4))
        XCTAssertEqual(servings.value as? String, "2")
        XCTAssertEqual(app.textFields["Web nutrition One serving"].value as? String, "1 bottle (12 fl oz)")
        captureDrink("Reviewing two matching cider servings")
        app.buttons["Prepare log"].tap()
        let log = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Test Hard Cider,'")).firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 4))
        for value in ["340 kcal", "40 g", "Dinner", "example.org"] { XCTAssertTrue(log.label.contains(value), log.label) }
        XCTAssertFalse(app.staticTexts["Logged"].exists)
    }

    func testDrinkLabelWithoutWebSearchCanLogNutritionAlone() throws {
        openAssistant()
        say("I had a 12 fl oz test beer")
        let enter = app.buttons["Enter label"]
        XCTAssertTrue(enter.waitForExistence(timeout: 5))
        enter.tap()
        XCTAssertTrue(app.navigationBars["Drink label"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["Serving Size"].value as? String, "12 fl oz")
        let energy = app.textFields["Calories in kcal"]
        for _ in 0..<3 where !energy.isHittable { app.swipeUp() }
        energy.tap()
        energy.typeText("115")
        app.buttons["Prepare log"].tap()
        let label = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Test Beer,'")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 4))
        XCTAssertTrue(label.label.contains("115 kcal"))
        label.tap()
        XCTAssertTrue(app.staticTexts["Logged"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Log Alcoholic Drinks, 1 drink"].exists)
        XCTAssertFalse(app.buttons["Search"].exists)
    }

    func testDrinkNutritionAtLargestTextSize() throws {
        openAssistant(largeText: true)
        say("I just had a 12 fl oz Angry Orchard")
        let lookup = app.buttons["Look up nutrition"]
        for _ in 0..<6 {
            if lookup.exists && lookup.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(lookup.isHittable && app.buttons["Enter label"].isHittable)
        let label = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Choose Angry Orchard Crisp Apple,'")).firstMatch
        for _ in 0..<5 where !label.isHittable { app.swipeDown() }
        XCTAssertTrue(label.isHittable)
        captureDrink("Choose a drink label in large text")
        label.tap()
        XCTAssertTrue(label.waitForNonExistence(timeout: 3))
        let food = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Angry Orchard Crisp Apple,'")).firstMatch
        for _ in 0..<6 {
            if food.exists && food.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(food.isHittable)
        let count = app.buttons["Log Alcoholic Drinks, 1 drink"]
        for _ in 0..<6 {
            if count.exists && count.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(count.isHittable)
        captureDrink("Reviewing the standard drink count in large text")
    }

    func testDinnerQuestionAndFollowUpGiveDifferentIdeasWithoutLogging() throws {
        openAssistant()
        say("What’s a good dinner to complete my nutrition for the day")
        let ideas = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Logalyst: For dinner,'"))
        XCTAssertTrue(ideas.firstMatch.waitForExistence(timeout: 6))
        let first = ideas.firstMatch.label
        say("I want to know a good option")
        let alternative = ideas.matching(NSPredicate(format: "label != %@", first)).firstMatch
        XCTAssertTrue(alternative.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Dismiss"].exists)
        XCTAssertFalse(app.buttons["Search"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Dinner follow-up"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testMacroShortcutShowsPortionsAndTheEffectOfOneOption() throws {
        openAssistant()
        say("Log 35 g of protein")
        let save = app.buttons["Log Protein, 35 g"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let logged = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Logged'")).firstMatch
        XCTAssertTrue(logged.waitForExistence(timeout: 5))
        app.buttons["New Chat"].tap()
        app.buttons["What fits my macros today?"].tap()
        let first = app.buttons.matching(NSPredicate(format: "label CONTAINS 'kcal' AND label CONTAINS 'protein'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Options from today's macros"
        shot.lifetime = .keepAlways
        add(shot)
        first.tap()
        let projection = app.staticTexts["Estimated day after this option"]
        XCTAssertTrue(projection.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Dismiss"].exists)
        let detail = XCTAttachment(screenshot: app.screenshot())
        detail.name = "One portion compared with the day"
        detail.lifetime = .keepAlways
        add(detail)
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
        app.buttons["Web search"].firstMatch.tap()
        let field = app.descendants(matching: .any).matching(identifier: "Public Search Query").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        let search = app.buttons["Search"]
        XCTAssertFalse(search.isEnabled)
        field.tap()
        field.typeText("rolled oats")
        XCTAssertEqual(field.value as? String, "rolled oats")
        XCTAssertTrue(search.isEnabled)
        XCTAssertFalse(app.links["Open in browser"].exists)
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
        XCTAssertTrue(app.staticTexts["Review web search"].exists)
        XCTAssertTrue(app.buttons["Search"].exists)
        XCTAssertFalse(app.links["Open in browser"].exists)
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Search dismissed"].waitForExistence(timeout: 3))
        XCTAssertFalse(field.exists)
    }

    func testReviewedWebFoodCanBeComparedThenLoggedOnce() throws {
        openAssistant(nutritionSearch: true)
        say("Look up bean bowl nutrition online")
        XCTAssertFalse(app.buttons["Review nutrition"].exists)
        app.buttons["Search"].tap()
        let review = app.buttons["Review nutrition"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 4))
        review.tap()
        let use = app.buttons["Use for ideas"]
        XCTAssertTrue(use.waitForExistence(timeout: 4))
        XCTAssertTrue(use.isEnabled)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Bean bowl,'")).firstMatch.exists)
        let source = XCTAttachment(screenshot: app.screenshot())
        source.name = "Checking the selected nutrition result"
        source.lifetime = .keepAlways
        add(source)
        use.tap()
        let idea = app.buttons.matching(NSPredicate(format:
            "label CONTAINS 'Bean bowl' AND label CONTAINS '380 kcal' AND label CONTAINS '22 g protein'")).firstMatch
        XCTAssertTrue(idea.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Dismiss"].exists)
        idea.tap()
        let prepare = app.buttons["Prepare log"].firstMatch
        XCTAssertTrue(prepare.waitForExistence(timeout: 3))
        prepare.tap()
        let log = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Bean bowl,'")).firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 4))
        for part in ["1 bowl", "example.org", "380 kcal", "22 g", "55 g", "8 g", "440 mg"] {
            XCTAssertTrue(log.label.contains(part), log.label)
        }
        let confirmation = XCTAttachment(screenshot: app.screenshot())
        confirmation.name = "Web food review before Health"
        confirmation.lifetime = .keepAlways
        add(confirmation)
        log.tap()
        XCTAssertTrue(app.staticTexts["Logged"].waitForExistence(timeout: 5))
        XCTAssertFalse(log.exists)
    }

    func testWebNutritionOrdinalOpensAnEditableReviewOnly() throws {
        openAssistant(nutritionSearch: true)
        say("Search the web for bean bowl nutrition")
        app.buttons["Search"].tap()
        XCTAssertTrue(app.buttons["Review nutrition"].firstMatch.waitForExistence(timeout: 5))
        say("Log the first result for dinner")
        XCTAssertTrue(app.navigationBars["Review nutrition"].waitForExistence(timeout: 5))
        let count = app.textFields["Web nutrition Servings"]
        XCTAssertTrue(count.waitForExistence(timeout: 3))
        count.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        count.typeText(XCUIKeyboardKey.delete.rawValue + "2")
        XCTAssertEqual(count.value as? String, "2")
        app.buttons["Finish nutrition edit"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '760 kcal' AND label CONTAINS '44 g protein'")).firstMatch.waitForExistence(timeout: 3))
        app.buttons["Prepare log"].tap()
        let log = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Bean bowl,'")).firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        for part in ["2 × 1 bowl", "Dinner", "760 kcal", "44 g"] {
            XCTAssertTrue(log.label.contains(part), log.label)
        }
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertFalse(log.exists)
        XCTAssertTrue(app.staticTexts["Not logged"].waitForExistence(timeout: 3))
    }

    func testPageApprovalReplacesSnippetAndLogThatUsesReviewedServing() throws {
        openAssistant(nutritionSearch: true)
        say("Search the web for bean bowl nutrition")
        app.buttons["Search"].tap()
        XCTAssertTrue(app.buttons["Review nutrition"].firstMatch.waitForExistence(timeout: 5))
        say("Which of these results fits my macros?")
        let page = app.buttons["Read nutrition from page"]
        XCTAssertTrue(page.waitForExistence(timeout: 4))
        let food = app.textFields["Web nutrition Food"]
        XCTAssertEqual(food.value as? String, "Bean bowl")
        page.tap()
        let read = app.buttons["Read Page"]
        XCTAssertTrue(read.waitForExistence(timeout: 3))
        XCTAssertEqual(food.value as? String, "Bean bowl")
        read.tap()
        let updated = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '150 kcal' AND label CONTAINS '7 g protein'")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 4))
        XCTAssertEqual(food.value as? String, "Bean bowl from page")
        XCTAssertEqual(app.textFields["Web nutrition One serving"].value as? String, "100 g")
        app.buttons["Use for ideas"].tap()
        let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bean bowl from page' AND label CONTAINS '150 kcal'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        say("How much protein does it have?")
        let facts = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Bean bowl from page' AND label CONTAINS 'Protein · 7 g'")).firstMatch
        XCTAssertTrue(facts.waitForExistence(timeout: 4))
        say("Log that")
        let log = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Bean bowl from page,'")).firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 4))
        XCTAssertTrue(log.label.contains("150 kcal") && log.label.contains("100 g") && log.label.contains("example.org"))
        XCTAssertFalse(log.label.contains("Sodium") || log.label.contains("380 kcal"))
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Not logged"].waitForExistence(timeout: 3))
    }

    func testWebNutritionCanBeReviewedAndCancelledAtLargestTextSize() throws {
        openAssistant(largeText: true, nutritionSearch: true)
        say("Search the web for bean bowl nutrition")
        let search = app.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        for _ in 0..<4 where !search.isHittable { app.swipeUp() }
        search.tap()
        let review = app.buttons["Review nutrition"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        for _ in 0..<4 where !review.isHittable { app.swipeUp() }
        review.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        let portion = app.textFields["Web nutrition One serving"]
        for _ in 0..<6 {
            if portion.exists && portion.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(portion.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Reviewing a web serving at maximum Dynamic Type"
        shot.lifetime = .keepAlways
        add(shot)
        let use = app.buttons["Use for ideas"]
        for _ in 0..<12 {
            if use.exists && use.isHittable && app.buttons["Prepare log"].isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(use.isHittable && app.buttons["Prepare log"].isHittable)
        let controls = XCTAttachment(screenshot: app.screenshot())
        controls.name = "Review actions at maximum Dynamic Type"
        controls.lifetime = .keepAlways
        add(controls)
        cancel.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Edit reviewed nutrition"].firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log Bean bowl,'")).firstMatch.exists)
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
        XCTAssertTrue(app.staticTexts["Web search results"].exists)
        XCTAssertTrue(app.links["Open in browser"].exists)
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
