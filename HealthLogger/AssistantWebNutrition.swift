import Foundation

/// A snapshot the user has checked. The source text never becomes a model message, and
/// the model can't supply a food name, URL, serving, or value for a web food.
struct AssistantWebFood {
    let result: WebResult
    let portion: FoodPortion
    let meal: Meal
    let fromPage: Bool

    var hasMacros: Bool {
        MealMacro.allCases.allSatisfy { portion.knownAmount(of: $0.rawValue) != nil }
    }

    var proposal: AssistantProposal {
        let item = AssistantPortion(food: nil, portion: portion, fromWebReview: true)
        return AssistantProposal(entry: .meal([item], meal))
    }

    /// Four decimal places per serving times a two-decimal count. Show the amount
    /// the user confirmed even when it would round to zero on a summary card.
    static func format(_ amount: Double, in unit: UnitOption) -> String {
        let total = amount.formatted(.number.precision(.fractionLength(0...6)))
        return "\(total) \(unit.label(for: amount))"
    }
}

/// Keep text until submission. Clearing a field removes it, and an invalid edit must never
/// silently fall back to the value previously displayed in that field.
struct AssistantWebNutritionDraft: Identifiable {
    let id = UUID()
    let result: WebResult
    private(set) var drink: AssistantDrink?
    var name = ""
    var serving = ""
    var servings = "1"
    var meal: Meal
    var amounts: [String: String] = [:]
    private(set) var retrieved: Date
    private(set) var fromPage = false

    init(result: WebResult, meal: Meal? = nil, now: Date = .now, drink: AssistantDrink? = nil) {
        self.result = result
        self.drink = drink
        self.meal = meal ?? drink?.meal ?? Meal(at: now)
        retrieved = now
        let facts = WebNutritionFacts.snippet(result)
        name = facts.name
        serving = facts.serving
        applyDrinkServing()
        if Self.agrees(facts.nutrients, for: name) {
            amounts = facts.nutrients.mapValues(Self.display)
        }
    }

    init(reviewed food: AssistantWebFood, meal: Meal? = nil) {
        result = food.result
        self.meal = meal ?? food.meal
        name = food.portion.name
        serving = food.portion.servingSize
        servings = Self.display(food.portion.servings)
        amounts = food.portion.nutrients.mapValues(Self.display)
        retrieved = food.portion.source?.retrieved ?? .now
        fromPage = food.fromPage
    }

    /// Never fill holes in a page's values from a snippet with a possibly different basis.
    mutating func replaceWithPage(_ facts: WebNutritionFacts, now: Date = .now) throws {
        let pageName = facts.name.isEmpty ? WebNutritionFacts.plain(result.title, limit: 100) : facts.name
        guard !facts.nutrients.isEmpty, Self.agrees(facts.nutrients, for: pageName) else {
            throw AssistantRequestError("The page’s nutrition values don’t agree. Check the source and enter the values yourself.")
        }
        name = pageName
        serving = facts.serving
        servings = "1"
        applyDrinkServing()
        amounts = facts.nutrients.mapValues(Self.display)
        retrieved = now
        fromPage = true
    }

    /// Alcohol adds energy outside the three macros. Allow a bounded surplus
    /// on a named alcoholic beverage, never a deficit or a generic food.
    private static func agrees(_ values: [String: Double], for name: String) -> Bool {
        if ModelRowExtractor.addsUp(values) { return true }
        guard AssistantDrink.isAlcoholic(name), let calories = values["dietaryEnergyConsumed"],
              let fat = values["dietaryFatTotal"], let carbs = values["dietaryCarbohydrates"],
              let protein = values["dietaryProtein"] else { return false }
        return (0...200).contains(calories - (9 * fat + 4 * carbs + 4 * protein))
    }

    private mutating func applyDrinkServing() {
        guard let drink else { return }
        guard let count = drink.servings(for: serving), (0.01...50).contains(count) else {
            // Unmatched units or an absent label need a deliberate serving decision.
            servings = ""
            return
        }
        servings = Self.display((count * 100).rounded() / 100)
    }

    private static func display(_ value: Double) -> String {
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...4)))
    }

    private static func number(_ text: String) -> Double? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard input.wholeMatch(of: #/\d{1,6}(?:\.\d{1,4})?/#) != nil else { return nil }
        return Double(input)
    }

    func checked() throws -> AssistantWebFood {
        let foodName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let basis = serving.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !foodName.isEmpty, foodName == WebNutritionFacts.plain(foodName, limit: 100) else {
            throw AssistantRequestError("Check the food name. Use up to 100 characters.")
        }
        guard !basis.isEmpty, basis == WebNutritionFacts.plain(basis, limit: 80),
              !basis.contains(#/^(?:[-−]|0+(?:[.,]0+)?(?:\s|$))|\d\s*(?:[-–—]|to)\s*\d/#),
              ServingWeight.reading(of: basis) != .ambiguous else {
            throw AssistantRequestError("Enter what one serving means, like 1 bowl or 100 g.")
        }
        guard let count = Self.number(servings), count > 0, count <= 50, (count * 100).rounded() / 100 == count else {
            throw AssistantRequestError("Use 0.01 to 50 servings with at most two decimal places.")
        }
        var values: [String: Double] = [:]
        for (key, text) in amounts where !text.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let metric = FoodNutrient.metrics.first(where: { $0.id == key }), let unit = metric.unitOptions.first,
                  let value = Self.number(text), value <= unit.range.upperBound,
                  NutrientBounds.isWithinCeiling(perServing: value * count, of: key) else {
                throw AssistantRequestError("Check the amounts and units. Leave unavailable nutrients blank.")
            }
            values[key] = value
        }
        guard !values.isEmpty else { throw AssistantRequestError("Enter at least one value from the source.") }
        guard Self.agrees(values, for: foodName) else {
            throw AssistantRequestError("Calories and macros don’t agree. Check the serving and values.")
        }
        guard PublicSearch.destination(result.url.absoluteString) == result.url, let host = result.url.host(),
              var parts = URLComponents(url: result.url, resolvingAgainstBaseURL: false) else {
            throw AssistantRequestError("Check the source link.")
        }
        // Query parameters and fragments can contain search terms and tracking identifiers.
        parts.query = nil
        parts.fragment = nil
        guard let sourceURL = parts.url, sourceURL.absoluteString.utf8.count <= 2048 else {
            throw AssistantRequestError("The source link is unavailable.")
        }
        let source = NutritionSource(title: "Reviewed web nutrition · \(foodName)", url: sourceURL,
                                     retrieved: retrieved, servingBasis: basis, provider: host)
        let grams = ServingWeight.grams(in: basis)
        let ml = ServingVolume.milliliters(in: basis)
        guard grams.map(NutrientBounds.isPlausibleServing(grams:)) ?? true,
              ml.map(NutrientBounds.isPlausibleServing(milliliters:)) ?? true else {
            throw AssistantRequestError("Check the size of one serving.")
        }
        let portion = FoodPortion(name: foodName, servingSize: basis, nutrients: values, servings: count,
                                  gramsPerServing: grams, millilitersPerServing: ml, source: source)
        return AssistantWebFood(result: result, portion: portion, meal: meal, fromPage: fromPage)
    }
}
