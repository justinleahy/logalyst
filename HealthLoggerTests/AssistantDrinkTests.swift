import Foundation
import Testing
@testable import HealthLogger

@MainActor
struct AssistantDrinkTests {
    private let first = "I just had a 12fl oz angry orchard"
    private let energy = "dietaryEnergyConsumed"

    private func send(_ text: String, to conversation: AssistantConversation) async throws -> AssistantConversation.Message {
        conversation.send(text)
        while conversation.isResponding { try await Task.sleep(for: .milliseconds(20)) }
        return try #require(conversation.messages.last)
    }

    @Test(.enabled { await MainActor.run { Assistant.isAvailable } })
    func beverageAndVolumeSurviveTheThreeTurnConversation() async throws {
        let h = try AssistantHarness()
        let chat = AssistantConversation(actions: h.actions)
        var id: UUID?
        for turn in [first, "12 fl oz", "1 bottle"] {
            let reply = try await send(turn, to: chat)
            let drink = try #require(reply.drink)
            if let id { #expect(id == drink.id) }
            id = drink.id
            let pending = chat.messages.flatMap(\.proposals).filter { $0.state == .pending }
            #expect(pending.map(\.title) == ["Alcoholic Drinks"])
            #expect(pending.map(\.detail) == ["1 drink"])
            #expect(drink.name == "Angry Orchard" && drink.volume?.description == "12 fl oz")
            #expect(drink.packages == 1 && drink.selection == nil)
            #expect(drink.choices.map { $0.portion.name } == ["Angry Orchard Crisp Apple"])
            #expect(reply.search == nil && !reply.text.contains("?"))
        }
        let last = try #require(chat.messages.last)
        #expect(last.drink?.container == "bottle")
        let label = try #require(last.drink?.choices.first)
        chat.chooseNutrition(label, in: last.id)
        chat.chooseNutrition(label, in: last.id)
        let pair = chat.messages.flatMap(\.proposals)
        #expect(pair.count == 2 && pair.first?.state == .pending && pair.last?.state == .pending)
        #expect(pair.last?.detail.contains("180 kcal") == true)
        chat.dismiss(try #require(pair.first))
        let repeated = try await send("1 bottle", to: chat)
        #expect(repeated.proposals.filter { $0.state == .pending }.map(\.title) == ["Angry Orchard Crisp Apple"])
        #expect(repeated.proposals.filter { $0.state == .dismissed }.count == 1)
        chat.reset()
        chat.chooseNutrition(label, in: last.id)
        #expect(chat.messages.isEmpty)
    }

    @Test func sizeSpellingsAndExplicitContainers() async throws {
        let h = try AssistantHarness()
        for input in ["12fl oz", "12 fl oz", "12 fl. oz.", "12floz", "12 oz", "12-fluid-ounce", "12 fluid ounces"] {
            await h.send("I just had a \(input) Angry Orchard")
            #expect(h.proposals.map(\.detail) == ["1 drink"], "Unexpected amount for \(input)")
            #expect(h.reports.first?.drink?.volume?.value == 12)
            #expect(h.search == nil)
        }
        await h.send("Log two 12 fl oz cans of Angry Orchard Crisp Apple with dinner yesterday")
        #expect(h.proposals.count == 2)
        let date = try #require(h.proposals.first?.date)
        #expect(Calendar.current.isDateInYesterday(date) && date == h.proposals.last?.date)
        #expect(h.proposals.first?.detail.hasPrefix("2 drinks") == true)
        guard case .meal(let items, .dinner, _) = h.proposals.last?.entry else { Issue.record("Missing dinner"); return }
        let food = try #require(items.first?.portion)
        #expect(food.servings == 2 && food.calories == 360)
        #expect(food.knownAmount(of: "dietaryCarbohydrates") == 44)
        #expect(food.knownAmount(of: "dietarySodium") == 40)
        #expect(food.knownAmount(of: "dietarySugar") == 36)
        #expect(food.knownAmount(of: "dietaryCaffeine") == nil)
        #expect(food.source?.servingBasis == food.servingSize)
    }

    @Test func savedLabelsScaleAndStayLinkedToTheirOriginalFood() async throws {
        let h = try AssistantHarness()
        let brand = h.food("Sample Hard Cider", calories: 50, ml: 100)
        brand.servingSize = "100 mL"
        await h.send("I drank two 330ml bottles of sample hard cider")
        #expect(h.proposals.first?.detail == "2 drinks")
        let meal = try #require(h.proposals.last)
        guard case .meal(let items, _, _) = meal.entry else { Issue.record("Missing nutrition"); return }
        let item = try #require(items.first)
        #expect(item.portion.calories == 330 && item.portion.servings == 6.6)
        #expect(brand.lastLogged == nil)
        brand.nutrients[energy] = 65
        #expect(throws: AssistantRequestError.self) { try item.checked(in: h.actions.context) }
        await h.send("I drank a 12 fl oz sample hard cider")
        #expect(h.proposals.map(\.title) == ["Alcoholic Drinks"])
        await h.send("I drank a 12 US fl oz sample hard cider")
        #expect(h.proposals.count == 2)
        await h.send("I drank a 12 Imperial fl oz sample hard cider")
        #expect(h.proposals.count == 2)
        brand.servingSize = "1 bottle (12 fl oz)"
        brand.millilitersPerServing = nil
        await h.send("I just had a 12 fl oz sample hard cider")
        #expect(h.proposals.last?.detail.contains("65 kcal") == true)
        await h.send("I had one bottle of sample hard cider")
        #expect(h.proposals.last?.detail.contains("65 kcal") == true)
    }

    @Test func ambiguousSavedLabelsNeedAnExplicitChoice() async throws {
        let h = try AssistantHarness()
        for variant in ["Crisp Light", "Crisp Imperial"] {
            let saved = h.food(variant, calories: 90)
            saved.brand = "Angry Orchard"
            saved.servingSize = "1 bottle (12 fl oz)"
        }
        await h.send(first)
        #expect(h.proposals.map(\.title) == ["Alcoholic Drinks"])
        #expect(h.reports.first?.drink?.choices.count == 3)
        await h.send("I just had a 12 fl oz Angry Orchard Crisp Light")
        #expect(h.proposals.map(\.title) == ["Alcoholic Drinks", "Crisp Light"])
        await h.send("I had a 12 fl oz Angry Orchard Peach")
        #expect(h.reports.first?.drink?.choices.isEmpty == true)
        #expect(h.proposals.map(\.title) == ["Alcoholic Drinks"])
    }

    @Test func neverTreatAFluidQuantityAsTheCount() async throws {
        let h = try AssistantHarness()
        for text in ["I drank 12 fl oz of Angry Orchard", "I had a 750 mL bottle of wine",
                     "I had a bottle of vodka", "I had 1 L of hard cider", "I had a 24 oz can of beer"] {
            await h.send(text)
            let drink = try #require(h.reports.first?.drink)
            #expect(drink.count == nil && h.proposals.isEmpty)
            #expect(h.reports.first?.summary.contains("standard drinks") == true)
            let answer = try #require(try drink.followUp("2 standard drinks"))
            #expect(answer.count == 2 && answer.volume == drink.volume && answer.packages == drink.packages)
        }
        await h.send("I had two beers")
        #expect(h.proposals.map(\.detail) == ["2 drinks"])
        await h.send("I drank 500 mL water")
        #expect(h.proposals.map(\.detail) == ["500 mL"])
    }

    @Test func noAlcoholForNegationNonAlcoholOrQuestions() async throws {
        let h = try AssistantHarness()
        for text in ["I drank 1 root beer", "I had a 12 fl oz ginger beer", "I had a non-alcoholic beer",
                     "I had a 0.0% beer", "I had an alcohol-free wine", "I didn't have a beer",
                     "I just had a 0 fl oz Angry Orchard", "I had 21 cans of beer", "I had a -12 oz beer",
                     "Log a 12 oz Angry Orchard tomorrow", "I had a beer and a 12 oz cider"] {
            await h.send(text)
            #expect(h.proposals.isEmpty && h.search == nil, "Unexpected change for \(text)")
        }
        for text in ["Did I have a 12 oz Angry Orchard?", "What is in a 12 oz beer?", "I might drink a beer",
                     "I just had a 12 fl oz apple cider", "Search the web for Angry Orchard", "I had a 12 oz water",
                     "I had a coffee", "I need a reminder to log a beer", "I had a banana", "I had a 0% fat yogurt"] {
            #expect(try AssistantDrink.parse(text) == nil, "Unexpected drink for \(text)")
        }
    }

    @Test(.enabled { await MainActor.run { Assistant.isAvailable } })
    func standardDrinkCorrectionDoesNotChangeServingOrReactivateDismissedLabel() async throws {
        let chat = AssistantConversation(actions: try AssistantHarness().actions)
        let request = try await send(first, to: chat)
        chat.adjustDrinks(2, in: request.id)
        let selected = try await send("Crisp Apple", to: chat)
        #expect(selected.proposals.first?.detail == "2 drinks")
        #expect(selected.proposals.last?.detail.contains("180 kcal") == true)
        let food = try #require(selected.proposals.last { $0.isMeal })
        chat.dismiss(food)
        let next = try await send("Actually, 1 drink", to: chat)
        #expect(next.proposals.first?.detail == "1 drink")
        #expect(next.proposals.filter { $0.isMeal }.map(\.state) == [.dismissed])
        let water = try await send("Log 500 ml water", to: chat)
        #expect(water.drink == nil && water.proposals.map(\.title) == ["Water"])
        chat.reset()
        #expect(chat.messages.isEmpty && chat.nutritionReview == nil)
    }

    @Test(.enabled { await MainActor.run { Assistant.isAvailable } })
    func drinkLookupRequiresApprovalAndNeverSendsQuantitiesOrDates() async throws {
        let chat = AssistantConversation(actions: try AssistantHarness().actions)
        let reply = try await send("I had two 12 fl oz bottles of Angry Orchard yesterday at 5 PM", to: chat)
        #expect(reply.search == nil && chat.reviewedFoods.isEmpty)
        chat.searchNutrition(in: reply.id)
        let search = try #require(chat.messages.last?.search)
        chat.searchNutrition(in: reply.id)
        #expect(chat.messages.compactMap(\.search).count == 1)
        #expect(search.query == "Angry Orchard nutrition facts")
        #expect(search.submitted == nil && search.results.isEmpty)
        chat.reset()
        if case .dismissed = search.state {} else { Issue.record("Reset did not cancel the search.") }
        chat.searchNutrition(in: reply.id)
        #expect(chat.messages.isEmpty)
    }

    @Test func webDrinkReviewKeepsOneBasisAndRejectsContradictoryNutrition() throws {
        let drink = try #require(try AssistantDrink.parse("I drank two 12 fl oz bottles of hard cider for dinner"))
        let result = WebResult(url: URL(string: "https://example.org/beverage")!, title: "Test Hard Cider",
            snippet: "Per 1 bottle (12 fl oz): 180 calories, 0 g protein, 22 g carbs, 0 g fat and 20 mg sodium.")
        var draft = AssistantWebNutritionDraft(result: result, drink: drink)
        let checked = try draft.checked()
        #expect(checked.meal == .dinner && checked.hasMacros && checked.portion.calories == 360)
        #expect(checked.portion.servings == 2 && checked.portion.knownAmount(of: "dietaryCarbohydrates") == 44)
        #expect(checked.portion.knownAmount(of: "dietarySodium") == 40)
        #expect(checked.portion.knownAmount(of: "dietarySugar") == nil)
        for label in ["Apple juice", "Nonalcoholic beer", "Root Beer", "Apple cider"] {
            draft.name = label
            #expect(throws: AssistantRequestError.self) { try draft.checked() }
        }
        draft.name = result.title
        for calories in ["900", "5"] {
            draft.amounts[energy] = calories
            #expect(throws: AssistantRequestError.self) { try draft.checked() }
        }
        let updated = WebNutritionFacts(name: "Test Hard Cider", serving: "6 fl oz",
            nutrients: [energy: 90, "dietaryProtein": 0, "dietaryCarbohydrates": 11, "dietaryFatTotal": 0])
        try draft.replaceWithPage(updated)
        let page = try draft.checked()
        #expect(page.portion.servings == 4 && page.portion.calories == 360)
        #expect(page.portion.knownAmount(of: "dietarySodium") == nil)
        try draft.replaceWithPage(WebNutritionFacts(name: "Test Hard Cider", serving: "100 mL", nutrients: [energy: 50]))
        #expect(draft.servings == "")
        #expect(throws: AssistantRequestError.self) { try draft.checked() }
    }

    @Test func volumeAndSourceMustMatchBeforeApplyingServings() throws {
        var result = WebResult(url: URL(string: "https://example.org/beverage")!, title: "Hard cider", snippet: "")
        for basis in ["12 fl oz", "12 fl. oz.", "12 fluid ounces", "1 can (12 fl oz)", "12 fl oz (355 ml)"] {
            result.snippet = "Serving size: \(basis). Calories 170."
            let draft = AssistantWebNutritionDraft(result: result, drink: try AssistantDrink.parse(first))
            #expect(try draft.checked().portion.calories == 170, "Lost the basis for \(basis)")
        }
        result.snippet = "Per 12 fl oz: 170 calories. Per 100 mL: 48 calories."
        #expect(WebNutritionFacts.snippet(result).nutrients.isEmpty)
        let drink = try #require(try AssistantDrink.parse(first))
        for basis in ["12 oz", "2 x 12 fl oz", "1 bottle (12-16 fl oz)", "12 fl oz or 16 fl oz", "100 mL"] {
            #expect(drink.servings(for: basis) == nil)
        }
    }

    @Test func editedAndUnsubmittedSearchDoNotInheritDrinkContext() async throws {
        let request = try #require(try AssistantDrink.parse("I drank a 12 oz hard cider yesterday"))
        var calls: [String] = []
        let search = AssistantWebSearch(query: request.searchTerms, drink: request) { query in
            calls.append(query)
            return []
        }
        #expect(search.drink == nil && calls.isEmpty)
        search.submit()
        for _ in 0..<50 where calls.isEmpty { await Task.yield() }
        #expect(calls == ["Hard Cider nutrition facts"] && search.drink?.id == request.id)
        search.review()
        search.query = "Oats"
        search.submit()
        for _ in 0..<50 where calls.count < 2 { await Task.yield() }
        #expect(calls.last == "Oats" && search.drink == nil)
    }

    @Test func packageSizeVariantAndCountCanArriveSeparately() async throws {
        let h = try AssistantHarness()
        await h.send("I had one bottle of Angry Orchard")
        let bottle = try #require(h.reports.first?.drink)
        #expect(bottle.count == 1 && bottle.volume == nil)
        let sized = try #require(try bottle.followUp("12 fl oz"))
        let light = try #require(try sized.followUp("It was Crisp Light"))
        #expect(light.searchTerms == "Angry Orchard Crisp Light nutrition facts")
        #expect(light.packages == 1 && light.volume?.value == 12)
        h.actions.prepareDrink(light)
        #expect(h.reports.last?.drink?.choices.isEmpty == true)
        let large = try #require(try bottle.followUp("750 ml"))
        #expect(large.count == nil)
        #expect(try large.followUp("two")?.count == 2)
        #expect(try large.followUp("Log 1 bottle of wine") == nil)
        await h.send("I had a 12 US fl oz Angry Orchard Crisp Apple")
        #expect(h.reports.first?.drink?.selection?.portion.servings == 1)
        await h.send("Add a reminder to log a beer at 5 PM")
        #expect(!h.proposals.contains(where: { $0.title == "Alcoholic Drinks" }) && h.reports.first?.drink == nil)
    }

    @Test(.enabled { await MainActor.run { Assistant.isAvailable } })
    func choosingALabelWhileLookingUpADrinkCannotPrepareTwoFoodCards() async throws {
        let h = try AssistantHarness()
        let chat = AssistantConversation(actions: h.actions)
        let reply = try await send(first, to: chat)
        let drink = try #require(reply.drink)
        let url = try #require(URL(string: "https://example.org/test-cider"))
        let result = WebResult(url: url, title: "Sample hard cider", snippet: "Per 12 fl oz: 160 calories.")
        let search = AssistantWebSearch(query: drink.searchTerms, drink: drink) { _ in [result] }
        h.actions.reviewSearch(search)
        search.submit()
        for _ in 0..<50 where search.results.isEmpty { await Task.yield() }
        chat.chooseNutrition(try #require(drink.choices.first), in: reply.id)
        chat.reviewNutrition(result)
        let draft = try #require(chat.nutritionReview)
        #expect(throws: AssistantRequestError.self) { try chat.finishReview(draft, action: .prepare) }
        #expect(chat.messages.flatMap(\.proposals).filter(\.isMeal).count == 1)
        #expect(chat.messages.last?.proposals.last?.title == "Angry Orchard Crisp Apple")
    }
}
