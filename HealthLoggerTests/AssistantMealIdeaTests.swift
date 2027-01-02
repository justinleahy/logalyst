import Foundation
import Testing
@testable import HealthLogger

@MainActor
struct AssistantMealIdeaTests {
    private let question = "What’s a good dinner to complete my nutrition for the day"
    private let clarification = "I want to know a good option"

    @Test func differentiatesIdeasFromLookupsLogsAndProgress() {
        for prompt in [question, "What's a good dinner?", "What should I eat for lunch?",
                       "Recommend options for the day based on macros", "What fits my macros today?",
                       "Any good breakfast ideas?", "What could I cook for dinner with my remaining calories?",
                       "How can I hit my macros?", "What should I have for a snack?",
                       "Give me dinner options to reach my protein goal", "Which meal fits my macros?",
                       "Recommend a vegan dinner", "What’s a good high-protein snack?"] {
            #expect(AssistantCommand.match(prompt) == .suggestMeal, "\(prompt)")
        }
        #expect(!AssistantCommand.suggestMeal.canProposeChanges)
        #expect(AssistantCommand.candidates(for: "What fits my macros today?").contains(.suggestMeal))
        #expect(AssistantCommand.match(clarification) == nil)
        #expect(AssistantCommand.match("Look up nutrition for brown rice") == .lookupFood)
        #expect(AssistantCommand.match("What is the nutrition for my oatmeal?") == .lookupFood)
        #expect(AssistantCommand.match("How much fat is in my dinner recipe?") == .lookupFood)
        #expect(AssistantCommand.match("How many calories are left today?") == .goalProgress)
        #expect(AssistantCommand.match("How much more protein do I need to reach my goal?") == .goalProgress)
        #expect(AssistantCommand.match("Show my macros for the day") == .goalProgress)
        #expect(AssistantCommand.match("How many macros do I have left today?") == .goalProgress)
        #expect(AssistantCommand.match("What did I eat for dinner?") == .searchEntries)
        #expect(AssistantCommand.match("I ate a good dinner") == .logMeal)
        #expect(AssistantCommand.match("Repeat yesterday's dinner") == .repeatMeal)
        #expect(AssistantCommand.match("Save today's dinner as a recipe") == .createRecipe)
        #expect(AssistantCommand.match("Remind me to log dinner at 7 PM") == .createReminder)
        #expect(AssistantCommand.match("Search the web for dinner ideas") == .webSearch)
        #expect(AssistantCommand.match("Look up nutrition for chicken online") == .webSearch)
    }

    @Test func twoTurnsWithAndWithoutSavedFoodsNeverPrepareAnEntry() async throws {
        let h = try AssistantHarness()
        for saved in [false, true] {
            if saved { h.food("Dinner", calories: 400) }
            await h.send(question)
            let first = try #require(h.reports.first?.mealIdeas)
            #expect(h.reports.count == 1 && first.options.count == 3)
            #expect(h.reports[0].summary.hasPrefix("For dinner,"))
            #expect(h.proposals.isEmpty && h.search == nil)
            h.actions.currentMessage = clarification
            #expect(await h.actions.route(clarification, following: first.request))
            let second = try #require(h.reports.last?.mealIdeas)
            #expect(second.request.meal == .dinner)
            #expect(second.options.allSatisfy { $0.meals.contains(.dinner) })
            #expect(Set(first.options.map(\.name)).isDisjoint(with: second.options.map(\.name)))
            #expect(h.proposals.isEmpty && h.search == nil)
        }
        await h.send("Look up nutrition for Dinner")
        #expect(h.reports.first?.title == "Saved nutrition")
        #expect(h.reports.first?.lines.first?.value == "400 kcal")
        await h.send("What’s my nutrition for the day?")
        #expect(h.reports.first?.summary.contains("saved food") == false)
        await h.send("What are my macros today?")
        #expect(h.reports.first?.lines.map(\.label) == ["Calories", "Protein", "Carbs", "Total Fat"])
        #expect(h.reports.first?.mealIdeas == nil)
    }

    @Test func onlyAnImmediateMealFollowUpCanReusePreferences() throws {
        let request = AssistantMealRequest("Suggest a vegan dinner with more protein")
        for text in [clarification, "Another one?", "What else?", "I just want a different option",
                     "Something with less fat", "One more please"] {
            let next = try #require(request.followUp(text), "\(text)")
            #expect(next.meal == .dinner && next.diet == .vegan)
        }
        #expect(request.followUp("Something with less fat")?.focus == .lessFat)
        #expect(request.followUp("How about breakfast?")?.meal == .breakfast)
        for text in ["Log two eggs", "Log 300 mL water", "20 g", "Search the web for another option",
                     "What was my last entry?", "Change my fat limit", "I have a mild headache", "Thanks"] {
            #expect(request.followUp(text) == nil)
        }
    }

    @Test func noMealRecommendationForMedicalOrUnrelatedRequests() async throws {
        let h = try AssistantHarness()
        for text in ["What should I eat to lose weight?", "Should I eat more sugar?",
                     "What should I eat for dinner with diabetes?", "Suggest a snack for my nut allergy",
                     "What should I eat for nausea?", "Suggest a lunch for tomorrow"] {
            await h.send(text)
            #expect(h.reports.first?.isNotice == true, "Expected a limitation for \(text)")
            #expect(h.reports.first?.mealIdeas == nil && h.proposals.isEmpty && h.search == nil)
        }
        h.actions.currentMessage = "hello"
        await h.actions.perform(.suggestMeal)
        #expect(h.reports.last?.mealIdeas == nil)
    }

    @Test func catalogUsesPortionWeightsAndWholeMealRounding() throws {
        #expect(Set(MealIdea.all.map(\.id)).count == MealIdea.all.count)
        for meal in Meal.allCases {
            #expect(MealIdea.all.filter { $0.meals.contains(meal) && $0.allows(.vegan) }.count >= 3)
        }
        for idea in MealIdea.all {
            #expect(!idea.meals.isEmpty && idea.portions.allSatisfy { $0.grams > 0 })
            #expect(Set(idea.portions.map(\.ingredient.name)).count == idea.portions.count)
            #expect(MealMacro.allCases.allSatisfy { idea.amount($0).isFinite && idea.amount($0) >= 0 })
        }
        // 170 g plain nonfat Greek yogurt (FDC 170894), 100 g strawberries (167762).
        let berries = try #require(MealIdea.all.first { $0.name == "Greek yogurt & berries" })
        #expect(abs(berries.amount(.calories) - 132.3) < 0.001)
        #expect(abs(berries.amount(.protein) - 17.993) < 0.001)
        #expect(abs(berries.amount(.carbs) - 13.8) < 0.001)
        #expect(abs(berries.amount(.fat) - 0.963) < 0.001)
        #expect(berries.allows(.vegetarian) && !berries.allows(.vegan))
    }

    private func balance(_ macro: MealMacro, _ goal: Double, _ recorded: Double?,
                         partial: Bool = false) -> AssistantMacroBalance {
        AssistantMacroBalance(macro: macro, goal: goal, recorded: recorded, partial: partial)
    }

    @Test func proteinAndCarbGapsProduceDifferentFirstChoices() throws {
        let dinner = AssistantMealRequest(question)
        let protein = AssistantMealIdeas(request: dinner,
            balances: [balance(.protein, 140, 70), balance(.carbs, 200, 200)])
        let carbs = AssistantMealIdeas(request: dinner,
            balances: [balance(.protein, 140, 140), balance(.carbs, 200, 100)])
        let first = try #require(protein.options.first)
        let second = try #require(carbs.options.first)
        #expect(first.amount(.protein) > second.amount(.protein))
        #expect(first.amount(.carbs) < second.amount(.carbs))
        #expect(protein.report().summary.contains("70 g"))
        #expect(carbs.report().summary.contains("100 g"))
    }

    @Test func fatIsACeilingAndOptionsAreComparedIndependently() throws {
        let balances = [balance(.calories, 2000, 1550), balance(.protein, 125, 90),
                        balance(.carbs, 220, 150), balance(.fat, 65, 60)]
        let dinner = AssistantMealIdeas(request: AssistantMealRequest(question), balances: balances)
        #expect(dinner.options.count == 3)
        #expect(dinner.options.allSatisfy { dinner.exceeds($0).isEmpty })
        #expect(dinner.report().lines.map(\.value) == ["450 kcal to target", "35 g to target",
                                                      "70 g to target", "5 g below limit"])
        let salmon = try #require(MealIdea.all.first { $0.name == "Salmon & quinoa bowl" })
        #expect(dinner.exceeds(salmon) == ["fat limit"])
        let potato = try #require(MealIdea.all.first { $0.name == "Salmon & sweet potato" })
        #expect(dinner.exceeds(potato) == ["calorie target", "fat limit"])
        let yogurt = try #require(MealIdea.all.first { $0.name == "Greek yogurt & berries" })
        #expect(balances[1].difference(after: yogurt) == "17 g to target")
        #expect(balances[3].difference(after: yogurt) == "4 g below limit")
        #expect(balances[3].difference() == "5 g below limit")
        let over = AssistantMealIdeas(request: AssistantMealRequest(question), balances: [balance(.fat, 65, 75)])
        #expect(over.options.allSatisfy { over.exceeds($0) == ["fat limit"] })
        #expect(over.report().lines.first?.value == "10 g over limit")
        #expect(!over.report().summary.contains("short"))
    }

    @Test func prefersACloserPortionWhenSeveralReachTheTarget() throws {
        let morning = Calendar.current.startOfDay(for: Date.now)
        let options = AssistantMealIdeas(request: AssistantMealRequest("What fits my macros today?"),
                                         balances: [balance(.protein, 50, 35)], now: morning)
        let first = try #require(options.options.first)
        let closest = try #require(MealIdea.all.map { abs(15 - $0.amount(.protein)) }.min())
        #expect(abs(15 - first.amount(.protein)) == closest)
        let evening = try #require(Calendar.current.date(bySettingHour: 18, minute: 30, second: 0, of: morning))
        let tonight = AssistantMealIdeas(request: AssistantMealRequest("What fits my macros today?"),
                                         balances: options.balances, now: evening)
        #expect(tonight.options.allSatisfy { $0.meals != [.breakfast] })
        let breakfast = AssistantMealIdeas(request: AssistantMealRequest("Suggest breakfast"),
                                            balances: options.balances, now: evening)
        #expect(breakfast.options.allSatisfy { $0.meals.contains(.breakfast) })
    }

    @Test func explicitPortionBoundsApplyBeforeRankingAndCannotBecomeLogs() async throws {
        let h = try AssistantHarness()
        let prompt = "Dinner under 500 calories with at least 30 g of protein"
        await h.send(prompt)
        let result = try #require(h.reports.first?.mealIdeas)
        #expect(result.options.count == 3)
        #expect(result.options.allSatisfy { $0.amount(.calories) < 500 && $0.amount(.protein) >= 30 })
        #expect(h.search == nil && h.proposals.isEmpty)
        let refined = try #require(result.request.followUp("Under 20g carbs"))
        let filtered = MealIdea.all.filter(refined.includes)
        #expect(!filtered.isEmpty)
        #expect(filtered.allSatisfy { $0.amount(.carbs) < 20 && $0.amount(.protein) >= 30 && $0.amount(.calories) < 500 })
        await h.send("Suggest dinner under 120 kcal with more than 60 grams protein")
        #expect(h.reports.first?.summary.contains("couldn’t find") == true)
        #expect(h.search == nil && h.proposals.isEmpty)
    }

    @Test func incompleteTotalsAreNotTreatedAsZeroOrUsedInRanking() throws {
        let request = AssistantMealRequest(question)
        let none = AssistantMealIdeas(request: request, balances: [])
        let known = [balance(.protein, 100, 0)]
        let unknown = [balance(.protein, 100, nil), balance(.fat, 60, 58, partial: true)]
        let limited = AssistantMealIdeas(request: request, balances: unknown)
        #expect(limited.options.map(\.id) == none.options.map(\.id))
        #expect(limited.options.allSatisfy { limited.exceeds($0).isEmpty })
        #expect(limited.report().lines.map(\.value) == ["Unavailable", "Partial"])
        #expect(limited.report().summary.contains("general ideas"))
        #expect(none.report(healthUnavailable: true).summary.contains("couldn’t read Health"))
        #expect(!none.report(healthUnavailable: true).isNotice)
        #expect(AssistantMealIdeas(request: request, balances: known).report().summary.contains("100 g"))
        let vegan = AssistantMealIdeas(request: AssistantMealRequest("What’s a vegan snack?"), balances: known)
        #expect(vegan.options.count == 3)
        #expect(vegan.options.allSatisfy { $0.meals.contains(.snack) && $0.allows(.vegan) })
    }
}
