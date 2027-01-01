import Foundation
import FoundationModels
import HealthKit
import SwiftData
import Testing
@testable import HealthLogger

/// A real tool invocation without depending on a specific version of the on-device model.
@MainActor
final class AssistantHarness {
    let actions: AssistantActions
    var proposals: [AssistantProposal] = []
    var reports: [AssistantReport] = []
    var search: AssistantWebSearch?

    init() throws {
        let container = try ModelContainer(for: Food.self, Recipe.self, Supply.self, SupplyEntry.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        actions = AssistantActions(health: HealthStore(syncs: false), goals: NutritionGoals(), context: ModelContext(container))
        actions.propose = { [weak self] in self?.proposals.append($0) }
        actions.show = { [weak self] in self?.reports.append($0) }
        actions.reviewSearch = { [weak self] in self?.search = $0 }
    }

    func send(_ text: String, previous: String? = nil) async {
        proposals = []
        reports = []
        search = nil
        actions.currentMessage = text
        actions.userText = AssistantLookup.context(for: text, previous: previous)
        #expect(await actions.route(text), "Did not recognize \(text)")
    }

    func proposal(_ text: String) async throws -> AssistantProposal {
        await send(text)
        try #require(proposals.count == 1, "For \(text) got \(proposals.map(\.detail)) and \(reports.map(\.summary))")
        return try #require(proposals.first)
    }

    @discardableResult
    func food(_ name: String, calories: Double, grams: Double? = nil, ml: Double? = nil) -> Food {
        let food = Food(FoodDraft(name: name, servingSize: "1 serving", gramsPerServing: grams, millilitersPerServing: ml,
                                  nutrients: ["dietaryEnergyConsumed": calories]))
        actions.context.insert(food)
        return food
    }
}

@MainActor
struct AssistantCommandTests {
    @Test func distinctToolsAndDiscoverableExamples() throws {
        let commands = AssistantCommand.allCases
        #expect(commands.count == 22)
        for command in commands {
            #expect(AssistantCommand.match(command.example) == command, "Example for \(command)")
        }
        guard #available(iOS 26.0, *) else { return }
        let harness = try AssistantHarness()
        let names = ModelResponder.tools(harness.actions, menu: commands).map(\.name)
        #expect(Set(names).count == 28)
        #expect(Set(names) == Set(["logNumber", "logBloodPressure", "logSymptom", "logFood", "todaySummary", "history"] + commands.map(\.rawValue)))
    }

    @Test func handlesRicherLoggingFromTheTypedMessage() async throws {
        let harness = try AssistantHarness()
        let water = try await harness.proposal("I drank 500 mL of water at 9 AM yesterday.")
        let date = try #require(water.date)
        #expect(Calendar.current.isDateInYesterday(date))
        #expect(Calendar.current.component(.hour, from: date) == 9)
        #expect(water.detail.hasPrefix("500 mL"))
        let symptom = try await harness.proposal("I've had a bad headache for three hours.")
        #expect(symptom.duration == 10800)
        #expect(symptom.detail.contains("Severe"))
        let glucose = try await harness.proposal("My blood sugar was 110 before breakfast.")
        #expect(glucose.glucose == .beforeMeal)
        #expect(glucose.detail.contains("110 mg/dL"))
        let post = try await harness.proposal("My glucose was 5.6 mmol/L after dinner")
        #expect(post.glucose == .afterMeal)
        let bp = try await harness.proposal("Log 120/80 blood pressure yesterday at 12:30 PM")
        #expect(bp.detail.hasPrefix("120/80 mmHg"))
        #expect(Calendar.current.component(.hour, from: try #require(bp.date)) == 12)
        let temp = try await harness.proposal("My temperature is 38.2")
        #expect(temp.detail == "38.2 °C")
        await harness.send("Log some water at 9 AM yesterday")
        #expect(harness.proposals.isEmpty)
        await harness.send("Log 500 mL of water tomorrow")
        #expect(harness.proposals.isEmpty)
        await harness.send("Log -150 mL water")
        #expect(harness.proposals.isEmpty)
        await harness.send("Log 5000 steps")
        #expect(harness.proposals.isEmpty)
    }

    @Test func unitsStayAttachedToTheMatchingAmount() async throws {
        let h = try AssistantHarness()
        await h.send("I drank two coffees")
        #expect(h.proposals.isEmpty)
        #expect(h.reports.first?.summary.contains("mg") == true)
        await h.send("Log 100 mg of caffeine and 100 mL water")
        #expect(h.proposals.map(\.detail) == ["100 mg", "100 mL"])
        await h.send("I had 120 mg of caffeine and a liter of water")
        #expect(h.proposals.map(\.detail) == ["120 mg", "1,000 mL"])
        h.proposals = []
        h.actions.userText = "Log 200 g of water"
        h.actions.currentMessage = h.actions.userText
        _ = await h.actions.prepareQuantity(metric: "water", amount: 200, unit: "mL")
        #expect(h.proposals.isEmpty)
    }

    @Test func separatesSymptomDetailsAndBindsQuantitiesToTheirMetric() async throws {
        let h = try AssistantHarness()
        await h.send("I have a mild headache for 1 hour and 30 minutes and severe nausea")
        #expect(h.proposals.map(\.duration) == [5400.0, 0])
        #expect(h.proposals.first?.detail.hasPrefix("Mild") == true)
        #expect(h.proposals.last?.detail == "Severe")
        await h.send("I don't have a headache")
        #expect(h.proposals.isEmpty)
        h.actions.userText = "Log 90 mg of caffeine"
        h.actions.currentMessage = h.actions.userText
        _ = await h.actions.prepareQuantity(metric: "weight", amount: 90, unit: "kg")
        #expect(h.proposals.isEmpty)
    }

    @Test func checksThePreviousValueBeforeProposingACorrection() throws {
        let h = try AssistantHarness()
        let ounces = try #require(AssistantLookup.unit("oz", for: .water)?.option)
        let prior = ounces.quantity(fromDisplay: 12)
        for text in ["Actually, that was 16 oz, not 12.", "Change that from 12 oz to 16 oz", "16 oz instead of 12 oz"] {
            let (value, unit) = try h.actions.correction(in: text, for: .water, previous: prior)
            #expect(unit == ounces && value == 16)
        }
        for text in ["Actually, that was 16 oz, not 9 oz", "Change water from 12 mL to 16 oz"] {
            #expect(throws: AssistantRequestError.self) { try h.actions.correction(in: text, for: .water, previous: prior) }
        }
    }

    @Test func pendingCorrectionsNeverTargetASavedEntry() async throws {
        guard Assistant.isAvailable else { return }
        let h = try AssistantHarness()
        let chat = AssistantConversation(actions: h.actions)
        func send(_ text: String) async throws {
            chat.send(text)
            while chat.isResponding { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await send("Log 12 oz of water")
        try await send("Actually, that was 16 oz of water, not 12.")
        #expect(chat.messages[1].proposals.first?.state == .dismissed)
        let updated = try #require(chat.messages.last?.proposals.first)
        #expect(updated.button == "Log" && updated.detail == "16 fl oz")
        #expect(updated.original == nil)
        try await send("Undo that")
        #expect(chat.messages.last?.proposals.isEmpty == true)
        #expect(chat.messages.last?.text.contains("Dismiss") == true)
        try await send("Search the web for black tea")
        let search = try #require(chat.messages.last?.search)
        #expect(search.query == "black tea" && search.submitted == nil)
        chat.reset()
        #expect(chat.messages.isEmpty)
        guard case .dismissed = search.state else { Issue.record("Reset should cancel open searches"); return }
    }

    @Test func toolsExecuteWithTheLatestMessageAndReportBeforeAnyChange() async throws {
        guard #available(iOS 26.0, *) else { return }
        let h = try AssistantHarness()
        h.actions.currentMessage = AssistantCommand.goalProgress.example
        let progress = AssistantCommandTool(command: .goalProgress, actions: h.actions)
        _ = try await progress.call(arguments: .init())
        #expect(h.reports.first?.title == "Protein")
        #expect(h.reports.first?.lines.first?.label == "Daily target")
        h.actions.currentMessage = "Web search: French toast"
        let web = AssistantCommandTool(command: .webSearch, actions: h.actions)
        _ = try await web.call(arguments: .init())
        #expect(h.search?.query == "French toast")
        #expect(h.search?.submitted == nil)
        #expect(h.proposals.isEmpty)
        h.actions.currentMessage = "Create a weekday reminder to log weight at 7:45 AM"
        let create = AssistantCommandTool(command: .createReminder, actions: h.actions)
        _ = try await create.call(arguments: .init())
        #expect(h.proposals.last?.title == "Weight reminder")
        #expect(h.proposals.last?.state == .pending)
    }

    @Test func mutationAndWebToolsCannotBeInventedByTheModel() async throws {
        let harness = try AssistantHarness()
        for text in ["Hello", "How do I delete my last entry?", "Don't undo my last log", "Don’t change my goal to 200 g protein",
                     "What happens if I reset my water presets?", "How can I add a 24 oz water preset?", "Don't remind me to weigh myself at 8 AM"] {
            harness.actions.userText = text
            for command in AssistantCommand.allCases where command.canProposeChanges || command == .webSearch {
                await harness.actions.perform(command)
                #expect(harness.proposals.isEmpty, "Unexpected card for \(text) via \(command)")
                #expect(harness.search == nil)
            }
        }
        await harness.send("Search the web for USDA oats nutrition", previous: "My glucose was 100")
        #expect(harness.search?.query == "USDA oats nutrition")
        #expect(harness.search?.submitted == nil)
        #expect(harness.proposals.isEmpty)
        #expect(harness.reports.isEmpty)
    }

    @Test func mealsUseTheSavedServingBasisAndRequireEveryIngredient() async throws {
        let harness = try AssistantHarness()
        let chicken = harness.food("Chicken", calories: 200, grams: 100)
        harness.food("Oatmeal", calories: 210)
        harness.food("Yogurt", calories: 100, ml: 250)
        harness.food("Egg", calories: 70)
        try harness.actions.context.save()
        let measured = try await harness.proposal("I ate 150 grams of chicken")
        guard case .meal(let items, _, _) = measured.entry else { Issue.record("Expected a meal"); return }
        #expect(items.first?.portion.servings == 1.5)
        #expect(items.first?.portion.knownAmount(of: "dietaryEnergyConsumed") == 300)
        #expect(try items.first?.checked(in: harness.actions.context) != nil)
        #expect(chicken.lastLogged == nil)
        chicken.gramsPerServing = 200
        #expect(throws: AssistantRequestError.self) { try items[0].checked(in: harness.actions.context) }
        let meal = try await harness.proposal(AssistantCommand.logMeal.example)
        guard case .meal(let portions, .breakfast, _) = meal.entry else { Issue.record("Expected breakfast"); return }
        #expect(portions.map(\.portion.name) == ["Oatmeal", "Yogurt", "Egg"])
        #expect(portions.map(\.portion.servings) == [1, 1, 2])
        #expect(meal.detail.contains("140 kcal"))
        let volume = try await harness.proposal("I ate 125 mL of yogurt")
        #expect(volume.detail.contains("50 kcal"))
        await harness.send(AssistantCommand.lookupFood.example)
        #expect(harness.proposals.isEmpty)
        #expect(harness.reports.first?.lines.first(where: { $0.label == "Calories" })?.value == "420 kcal")
        #expect(harness.reports.first?.lines.first(where: { $0.label == "Protein" })?.value == "Unavailable")
        for bad in ["I ate 100 g of oatmeal", "I ate oatmeal and unknown fruit", "I ate 15 fl oz of yogurt",
                    "I ate 0 eggs", "I ate 90 servings of oatmeal", "I ate 500 mL of chicken"] {
            await harness.send(bad)
            #expect(harness.proposals.isEmpty, "Must not log \(bad)")
            #expect(!harness.reports.isEmpty)
        }
    }

    @Test func numbersInSavedFoodNamesDoNotChangePortions() async throws {
        let h = try AssistantHarness()
        h.food("1% Milk", calories: 100, ml: 250)
        h.food("2% Milk", calories: 130, ml: 250)
        let first = try await h.proposal("I had 2 servings of 1% milk for breakfast")
        #expect(first.title == "1% Milk" && first.detail.contains("200 kcal"))
        let second = try await h.proposal("Log 1 serving of 2% Milk")
        #expect(second.title == "2% Milk" && second.detail.contains("130 kcal"))
        await h.send("How many calories are in 125 mL of 2% milk?")
        #expect(h.reports.first?.summary.contains("65 kcal") == true)
    }

    @Test func shortFoodNamesAskWhenSeveralMatchAndRejectUnclearLabels() async throws {
        let h = try AssistantHarness()
        h.food("Chicken breast", calories: 150, grams: 100)
        let chicken = try await h.proposal("I ate 150 grams of chicken")
        #expect(chicken.title == "Chicken breast")
        h.food("Steel Cut Oatmeal", calories: 210)
        await h.send("How many calories are in two servings of oatmeal?")
        #expect(h.reports.first?.summary.contains("420 kcal") == true)
        h.food("Chicken thigh", calories: 200, grams: 100)
        await h.send("I ate 150 grams of chicken")
        #expect(h.proposals.isEmpty)
        #expect(h.reports.last?.summary.contains("Several saved foods") == true)
        for invalid in ["Save a shake with 200 calories and 25 kg protein", "Save a shake with -2 g protein",
                        "Save a shake with 100 calories and 90 calories", "Save a shake with 100 calories per 0 ml"] {
            await h.send(invalid)
            #expect(h.proposals.isEmpty, "Check all label values in \(invalid)")
        }
    }

    @Test func creatingFoodsAndRecipesChangesNothingUntilConfirmed() async throws {
        let h = try AssistantHarness()
        let create = try await h.proposal(AssistantCommand.createFood.example)
        #expect(try h.actions.savedItems().isEmpty)
        #expect(create.button == "Save")
        _ = try await h.actions.save(create)
        let shake = try #require(try h.actions.context.fetch(FetchDescriptor<Food>()).first)
        #expect(shake.name == "protein shake")
        #expect(shake.nutrients == ["dietaryProtein": 30, "dietaryEnergyConsumed": 200])
        await #expect(throws: AssistantRequestError.self) { try await h.actions.save(create) }
        for text in ["Log two servings of protein shake for breakfast", "I had two protein shakes"] {
            let card = try await h.proposal(text)
            #expect(card.title == "protein shake" && card.detail.contains("400 kcal"))
        }
        await h.send("I had 30 g protein and 400 calories")
        #expect(h.proposals.map(\.detail) == ["30 g", "400 kcal"])
        let drink = try await h.proposal("Create a food named Milk with 50 calories and 0 g fat per 100 mL")
        _ = try await h.actions.save(drink)
        let recipe = try await h.proposal("Create a recipe named Smoothie with 2 servings of protein shake and 100 mL milk, making 2 servings")
        #expect(try h.actions.context.fetchCount(FetchDescriptor<Recipe>()) == 0)
        _ = try await h.actions.save(recipe)
        let saved = try #require(try h.actions.context.fetch(FetchDescriptor<Recipe>()).first)
        #expect(saved.name == "Smoothie")
        #expect(saved.portion.knownAmount(of: "dietaryEnergyConsumed") == 225)
        #expect(saved.portion.coverage(of: "dietaryProtein").isPartial)
        await h.send("How many calories are in two servings of Smoothie?")
        #expect(h.reports.first?.lines.first(where: { $0.label == "Calories" })?.value == "450 kcal")
        #expect(h.proposals.isEmpty)
        #expect(shake.lastLogged == nil)
    }

    @Test func reviewsSettingsAndReadsSupplyForecast() async throws {
        let harness = try AssistantHarness()
        let goal = try await harness.proposal(AssistantCommand.setGoal.example)
        guard case .change(.goal(let metric, let unit, let old, let new)) = goal.entry else {
            Issue.record("Expected a goal"); return
        }
        #expect(metric.id == "dietaryProtein" && unit.label == "g" && new == 160)
        #expect(harness.actions.goals.goal(for: metric, in: unit) == old)
        let preset = try await harness.proposal(AssistantCommand.managePresets.example)
        guard case .change(.preset(_, let label, let presets, .add(let amount))) = preset.entry else {
            Issue.record("Expected a preset"); return
        }
        #expect(label.label == "fl oz" && amount == 24)
        #expect(harness.actions.health.presets(for: .water, in: label) == presets)
        let reminder = try await harness.proposal(AssistantCommand.createReminder.example)
        guard case .change(.reminder(nil, let next?)) = reminder.entry else {
            Issue.record("Expected a reminder"); return
        }
        #expect(next.mode == .notLogged && next.intervalMinutes == 180 && next.metric == .water)
        let weekend = try AssistantLookup.reminder("Remind me at 9 AM and 5:15 PM on weekends", metric: .water)
        #expect(weekend.mode == .times && weekend.times == [540, 1035])
        #expect(weekend.recurrence.weekdays == [1, 7])
        #expect(AssistantLookup.weekdays("Monday through Friday") == [2, 3, 4, 5, 6])
        #expect(AssistantLookup.weekdays("Friday to Monday") == [6, 7, 1, 2])
        #expect(throws: AssistantRequestError.self) { try AssistantLookup.reminder("Tomorrow at 8 AM", metric: .water) }
        let supply = Supply(name: "Coffee pods")
        harness.actions.context.insert(supply)
        supply.log(SupplyEvent(kind: .refill, date: Date.now.addingTimeInterval(-864000), amount: 50))
        supply.log(SupplyEvent(kind: .use, date: Date.now.addingTimeInterval(-432000), amount: 10))
        await harness.send(AssistantCommand.supplyStatus.example)
        #expect(harness.reports.first?.lines.first?.note?.contains("More history needed") == true)
        supply.log(SupplyEvent(kind: .use, date: Date.now.addingTimeInterval(-86400), amount: 5))
        await harness.send(AssistantCommand.supplyStatus.example)
        #expect(harness.reports.first?.lines.first?.value == "35 left")
        #expect(harness.reports.first?.lines.first?.note?.contains("Estimated to run out") == true)
        #expect(harness.proposals.isEmpty)
    }
}

@MainActor
@Suite(.serialized)
struct AssistantSettingsTests {
    @Test func savesOnlyTheReviewedGoalAndPresetVersion() async throws {
        let defaults = AppGroup.defaults
        let originalGoals = defaults.dictionary(forKey: "nutritionGoals")
        let originalPresets = defaults.dictionary(forKey: "customPresets")
        defer {
            defaults.set(originalGoals, forKey: "nutritionGoals")
            defaults.set(originalPresets, forKey: "customPresets")
        }
        let h = try AssistantHarness()
        let protein = try #require(Metric.metric(id: "dietaryProtein"))
        let grams = try #require(protein.unitOptions.first)
        let goal = h.actions.goals.goal(for: protein, in: grams) == 161 ? 162 : 161
        let first = try await h.proposal("Set my daily protein goal to \(goal) grams")
        let obsolete = try await h.proposal("Set my daily protein goal to \(goal + 10) grams")
        _ = try await h.actions.save(first)
        let relative = try await h.proposal("Raise my protein goal by 5 grams")
        #expect(relative.detail.hasSuffix("\(goal + 5) g per day"))
        #expect(NutritionGoals().goal(for: protein, in: grams) == Double(goal))
        await #expect(throws: AssistantRequestError.self) { try await h.actions.save(obsolete) }

        let water = Metric.water
        let ounces = try #require(AssistantLookup.unit("oz", for: water)?.option)
        h.actions.health.resetPresets(for: water, in: ounces)
        let preset = try await h.proposal("Add a 24 oz water preset")
        let stale = try await h.proposal("Remove my 8 oz water preset")
        #expect(h.actions.health.presets(for: water, in: ounces) == [8, 16])
        _ = try await h.actions.save(preset)
        #expect(h.actions.health.presets(for: water, in: ounces) == [8, 16, 24])
        await #expect(throws: AssistantRequestError.self) { try await h.actions.save(stale) }
        let remove = try await h.proposal("Remove my 24 oz water preset")
        _ = try await h.actions.save(remove)
        #expect(h.actions.health.presets(for: water, in: ounces) == [8, 16])
    }
}
