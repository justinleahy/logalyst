import Foundation
import SwiftData

/// Keep the selected object on the card. A read-only question must not migrate legacy IDs,
/// touch the "last logged" date or resolve a different food with the same name.
enum AssistantSavedItem {
    case food(Food), recipe(Recipe)

    var name: String {
        switch self {
        case .food(let food): food.name
        case .recipe(let recipe): recipe.name
        }
    }

    var portion: FoodPortion {
        switch self {
        case .food(let food): food.portion
        case .recipe(let recipe): recipe.portion
        }
    }

    var names: [String] {
        if case .food(let food) = self, !food.brand.isEmpty { return [food.name, "\(food.brand) \(food.name)"] }
        return [name]
    }

    /// Numbers in a label such as “2% milk” are part of the name, not a second serving amount.
    func amounts(in text: String) -> [AssistantAmount] {
        for label in names.reversed() where !AssistantAmount.scan(label).isEmpty {
            if let range = text.range(of: label, options: [.caseInsensitive, .diacriticInsensitive, .backwards]) {
                return AssistantAmount.scan(text.replacingCharacters(in: range, with: " "))
            }
        }
        return AssistantAmount.scan(text)
    }

    func isAvailable(in context: ModelContext) -> Bool {
        switch self {
        case .food(let food): food.modelContext === context && !food.isDeleted
        case .recipe(let recipe): recipe.modelContext === context && !recipe.isDeleted
        }
    }

    func markLogged() {
        switch self {
        case .food(let food): food.lastLogged = .now
        case .recipe(let recipe): recipe.lastLogged = .now
        }
    }
}

extension AssistantActions {
    func savedItems() throws -> [AssistantSavedItem] {
        try context.fetch(FetchDescriptor<Food>()).map(AssistantSavedItem.food)
            + context.fetch(FetchDescriptor<Recipe>()).map(AssistantSavedItem.recipe)
    }

    private func savedItem(_ text: String, from items: [AssistantSavedItem]) throws -> AssistantSavedItem {
        let input = text.lowercased()
        var name = input
        if AssistantLookup.isQuestion(input), let marker = input.firstMatch(of: #/\bin\b/#) {
            name = String(input[marker.range.upperBound...])
        }
        // Prefer the full saved name. If it isn't present, strip the command so “150 g of
        // chicken” can match a single Chicken Breast without guessing between two kinds.
        var match = AssistantLookup.best(name, among: items, terms: \.names)
        if case .none = match {
            let ignore: Set<String> = ["log", "i", "ate", "had", "serving", "servings", "portion", "portions", "please",
                "in", "for", "breakfast", "lunch", "dinner", "snack", "at", "on", "am", "pm", "yesterday", "look", "up",
                "lookup", "g", "grams", "gram", "oz", "ounces", "ounce", "ml", "us", "fl", "imperial", "fluid", "saved"]
            let words = AssistantLookup.words(name).filter { !ignore.contains($0) && AssistantLookup.numbers(in: $0).isEmpty }
            if !words.isEmpty {
                name = words.joined(separator: " ")
                match = AssistantLookup.best(name, among: items, terms: \.names)
            }
        }
        switch match {
        case .one(let item): return item
        case .several(let matches):
            // “2 servings of 1% milk” contains both numbers. Only one occurs in the actual name.
            let literal = matches.filter { item in item.names.contains { name.localizedCaseInsensitiveContains($0) } }
            if literal.count == 1, let item = literal.first { return item }
            let list = matches.prefix(5).map { $0.names.last ?? $0.name }.formatted(.list(type: .or))
            throw AssistantRequestError("Several saved foods match. Which one do you mean, \(list)?")
        case .none:
            throw AssistantRequestError("There's no saved food or recipe called “\(name)”. Add it in Nutrition, give me the nutrition per serving, or ask “Search the web for” followed by the food name.")
        }
    }

    /// Always keep mass, volume and servings distinct. The conversions themselves are the food editor's.
    static func portion(_ base: FoodPortion, amount: AssistantAmount) throws -> FoodPortion {
        var portion = base
        let value = amount.value
        guard value.isFinite, value > 0 else { throw AssistantRequestError("Please give a positive portion.") }
        switch amount.unit.lowercased() {
        case "g", "gram", "grams", "oz", "ounce", "ounces":
            guard portion.canWeigh else {
                throw AssistantRequestError("\(base.name) has no serving weight. Give servings or add its weight in Nutrition.")
            }
            portion.enter(in: amount.unit.hasPrefix("g") ? .grams : .ounces)
        case "ml", "milliliters", "millilitres", "milliliter", "millilitre", "us fl oz", "imperial fl oz",
             "us fluid ounces", "imperial fluid ounces", "us fluid ounce", "imperial fluid ounce":
            guard portion.canMeasureVolume else {
                throw AssistantRequestError("\(base.name) has no serving volume. Give servings or add its volume in Nutrition.")
            }
            let unit: VolumeUnit = amount.unit.hasPrefix("us") ? .usFluidOunces :
                amount.unit.hasPrefix("imperial") ? .imperialFluidOunces : .milliliters
            portion.enter(volumeUnit: unit)
        case "fl oz", "fluid ounce", "fluid ounces", "floz":
            throw AssistantRequestError("Please specify US fl oz or Imperial fl oz for this food.")
        default:
            guard AssistantAmount.countUnits.contains(amount.unit) || AssistantLookup.words(base.name).contains(amount.unit)
                || AssistantLookup.words(base.name).contains(where: { $0 + "s" == amount.unit || amount.unit + "s" == $0 })
            else { throw AssistantRequestError("Give servings, grams, ounces by weight, mL, US fl oz or Imperial fl oz.") }
            portion.enter(in: nil)
        }
        portion.enteredAmount = value
        guard portion.servings.isFinite, portion.servings > 0, portion.servings <= 50, portion.hasKnownNutrition,
              portion.nutrients.keys.allSatisfy({ portion.knownAmount(of: $0) != nil }) else {
            throw AssistantRequestError("Check the nutrition and portion for \(base.name). Use at most 50 servings.")
        }
        return portion
    }

    func prepareFood(_ name: String, servings: Double?, meal: String?) async -> String {
        do {
            if let message = latestMessage, AssistantLookup.isQuestion(message) {
                return try lookupFood(message)
            }
            // The model can suggest a name, but only the user's own words can identify a food.
            let item = try savedItem(latestMessage ?? name, from: savedItems())
            let given = item.amounts(in: latestMessage ?? "")
            guard given.count <= 1, !AssistantLookup.refusesChange(latestMessage ?? "") else {
                return tell("Please give one saved food and amount, or name a meal with its ingredients.")
            }
            let count = latestMessage == nil ? (servings ?? 1) : 1
            let portion = try Self.portion(item.portion, amount: given.first ?? AssistantAmount(value: count, unit: ""))
            let date = try AssistantDates.timestamp(latestMessage ?? "")
            let selected = Self.meal(in: latestMessage ?? "") ?? Self.meal(in: meal ?? "") ?? Meal(at: date ?? .now)
            return prepare(.meal([AssistantPortion(food: item, portion: portion)], selected))
        } catch { return tell(error.localizedDescription) }
    }

    static func meal(in text: String) -> Meal? {
        let words = AssistantLookup.words(text)
        return Meal.allCases.first { words.contains($0.rawValue) }
    }

    /// Split a list before matching individual foods. One unknown or ambiguous item stops the whole proposal.
    private func portions(in text: String) throws -> [AssistantPortion] {
        let items = try savedItems()
        let list = text.replacing(#/(?i),?\s+(?:and|plus)\s+|\s*\+\s*|,\s+(?!\d{4}\b)/#, with: "\n")
        let phrases = list.split(separator: "\n").map(String.init)
        guard !phrases.isEmpty, phrases.count <= 20 else { throw AssistantRequestError("Please give up to 20 saved foods.") }
        return try phrases.map { phrase in
            let item = try savedItem(phrase, from: items)
            let amounts = item.amounts(in: phrase)
            guard amounts.count <= 1 else { throw AssistantRequestError("How much \(item.name) should I use?") }
            let portion = try Self.portion(item.portion, amount: amounts.first ?? AssistantAmount(value: 1, unit: ""))
            return AssistantPortion(food: item, portion: portion)
        }
    }

    func logMeal(_ text: String) throws {
        let items = try portions(in: text)
        let date = try AssistantDates.timestamp(text)
        let meal = Self.meal(in: text) ?? Meal(at: date ?? .now)
        _ = prepare(.meal(items, meal))
    }

    @discardableResult func lookupFood(_ text: String) throws -> String {
        let item = try savedItem(text, from: savedItems())
        let amounts = item.amounts(in: text)
        guard amounts.count <= 1 else { throw AssistantRequestError("Which portion should I look up?") }
        let portion = try Self.portion(item.portion, amount: amounts.first ?? AssistantAmount(value: 1, unit: ""))
        return showNutrition(portion, for: text)
    }

    @discardableResult func showNutrition(_ portion: FoodPortion, for text: String,
                                          reviewed: AssistantWebFood? = nil) -> String {
        let lines: [AssistantReport.Line] = FoodNutrient.metrics.compactMap { metric in
            guard let unit = metric.unitOptions.first else { return nil }
            let coverage = portion.coverage(of: metric.id)
            let value = portion.knownAmount(of: metric.id).map { amount in
                reviewed == nil ? unit.format(amount) : AssistantWebFood.format(amount, in: unit)
            } ?? "Unavailable"
            return AssistantReport.Line(label: metric.name, value: value,
                                        note: coverage.isPartial ? "Partial" : coverage.isUncertain ? "Coverage unknown" : nil)
        }
        var summary = "\(portion.name) · \(portion.amountText)"
        if case .one(let metric) = AssistantLookup.best(text, among: FoodNutrient.metrics, terms: Self.terms),
           let row = lines.first(where: { $0.label == metric.name }) {
            summary += "\n\(row.label) · \(row.value)" + (row.note.map { " · \($0)" } ?? "")
        }
        show(AssistantReport(title: reviewed == nil ? "Saved nutrition" : "Reviewed nutrition",
                             systemImage: "fork.knife", summary: summary, lines: lines,
                             footnote: reviewed?.portion.source.map { "Uses the values you reviewed from \($0.provider)." },
                             reviewedFood: reviewed))
        return summary
    }

    /// A named day is exact. "Yesterday's breakfast" must never silently become Monday's breakfast.
    private func mealSnapshot(_ text: String, defaultToday: Bool) async throws -> RecentMeal {
        guard let meal = Self.meal(in: text) else {
            throw AssistantRequestError("Which meal, breakfast, lunch, dinner or snack?")
        }
        let range = try AssistantDates.range(text)
        let recent: RecentMeal?
        if let range = range ?? (defaultToday ? AssistantPeriod(days: 1) : nil) {
            guard range.days == 1 else { throw AssistantRequestError("Give one day for the meal.") }
            let start = range.start(), end = range.end()
            let entries = try await health.recentEntries(of: [], since: start, before: end, limit: nil)
                .filter { $0.date >= start && $0.date < end && $0.meal == meal }
            recent = Recents.meals(in: entries, limit: 1, minimumFoods: 1).first
        } else {
            recent = try await Recents.lastMeal(meal, in: health)
        }
        guard let recent else {
            throw AssistantRequestError("I couldn't find a matching \(meal.title.lowercased()) in Logalyst.")
        }
        return recent
    }

    func repeatMeal(_ text: String) async throws {
        let source = try await mealSnapshot(text, defaultToday: false)
        let foods = source.foods.map { AssistantPortion(food: nil, portion: $0) }
        propose(AssistantProposal(entry: .meal(foods, source.meal, repeatedFrom: source.day)))
    }

    func createRecipe(_ text: String) async throws {
        let name = text.firstMatch(of: #/(?i)\b(?:named|called)\s+["“]?(.+?)(?:["”]|,|\s+with\b|\s+from\b|\s+making\b|$)/#)
            .map { String($0.1).trimmingCharacters(in: .whitespacesAndNewlines) }
        var yield = 1.0
        if let count = text.firstMatch(of: #/(?i)\b(?:makes?|making|yields?)\s+(\S+)\s+servings?\b/#) {
            yield = Double(count.1) ?? AssistantLookup.numbers(in: String(count.1)).first ?? 0
        }
        guard (1...50).contains(yield) else { throw AssistantRequestError("Use a recipe yield of 1 to 50 servings.") }
        let ingredients: [FoodPortion]
        let recipeName: String
        if let list = text.firstMatch(of: #/(?i)\bwith\s+(.+?)(?:,?\s+(?:making|makes|yields|called|named)\s+|$)/#) {
            guard let name, !name.isEmpty else { throw AssistantRequestError("What should I call this recipe?") }
            ingredients = try portions(in: String(list.1)).map(\.portion)
            recipeName = name
        } else {
            let source = try await mealSnapshot(text, defaultToday: true)
            ingredients = source.foods
            recipeName = name ?? "\(source.meal.title) \(source.day.formatted(date: .abbreviated, time: .omitted))"
        }
        change(.recipe(name: recipeName, servings: yield, ingredients: ingredients))
    }

    /// Parse only printed amounts and nutrient names. Missing fields stay unknown, including when another
    /// nutrient on the same label is explicitly zero.
    func createFood(_ text: String) throws {
        let prefix = #/(?i)^.*?\b(?:save|create|add)\s+(?:(?:a|an|my|new|food|named|called)\s+)*["“]?(.+?)(?:["”]|,|:|\s+with\b|\s+containing\b)/#
        guard let foodName = text.firstMatch(of: prefix), !foodName.1.isEmpty else {
            throw AssistantRequestError("Give a food name and values per serving, like “Save a protein shake with 200 calories and 30 g protein.”")
        }
        var draft = FoodDraft(name: String(foodName.1))
        let details = text[foodName.range.upperBound...].lowercased()
        let nutrientValue = #/(-?\d+(?:,\d{3})*(?:\.\d+)?)\s*(milligrams?|grams?|mg|g|kcal)?\s*(?:of\s+)?(calories?|kcal|protein|carbs?|carbohydrates?|saturated fat|total fat|fat|sugar|fiber|fibre|cholesterol|sodium|caffeine)\b/#
        let serving = #/\bper\s+(\d+(?:\.\d+)?)\s*(g|ml)\b/#
        let unparsed = details.replacing(nutrientValue, with: "").replacing(serving, with: "")
        guard !unparsed.contains(where: \.isNumber), details.matches(of: serving).count <= 1 else {
            throw AssistantRequestError("Please check every amount. Use a number and unit before each nutrient, like 30 g protein.")
        }
        for match in details.matches(of: nutrientValue) {
            let nutrient = String(match.3)
            let label = ["fat": "total fat", "calorie": "calories", "carb": "carbs", "fibre": "fiber"][nutrient] ?? nutrient
            guard let value = Double(match.1.replacingOccurrences(of: ",", with: "")),
                  case .one(let metric) = AssistantLookup.best(label, among: FoodNutrient.metrics, terms: Self.terms),
                  let unit = metric.unitOptions.first, draft.nutrients[metric.id] == nil else {
                throw AssistantRequestError("Please give one value per nutrient.")
            }
            let entered = match.2.map(String.init) ?? unit.label
            guard AssistantLookup.unit(entered, for: metric) != nil,
                  (value == 0 || unit.range.contains(value)), unit.rounded(value) == value else {
                throw AssistantRequestError("Check the amount of \(metric.name) in \(unit.label).")
            }
            draft.nutrients[metric.id] = value
        }
        if let basis = details.firstMatch(of: serving), let value = Double(basis.1) {
            guard value > 0, value <= 10000 else { throw AssistantRequestError("Check the serving size.") }
            draft.servingSize = "\(basis.1) " + (basis.2 == "ml" ? "mL" : "g")
            if basis.2.lowercased() == "g" { draft.gramsPerServing = value } else { draft.millilitersPerServing = value }
        }
        guard draft.isValid else { throw AssistantRequestError("Give at least one nutrient per serving, like 200 calories.") }
        change(.food(draft))
    }
}
