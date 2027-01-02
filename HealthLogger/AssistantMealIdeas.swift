import Foundation

/// The comparison uses exactly the totals and goal types on the Nutrition screen.
/// Unknown and partial values can be displayed but never count as room for another meal.
struct AssistantMacroBalance {
    let macro: MealMacro
    let goal: Double
    let recorded: Double?
    let partial: Bool

    var remaining: Double? {
        guard let recorded, !partial, recorded.isFinite, goal.isFinite, goal > 0 else { return nil }
        return goal - recorded
    }

    func difference(after option: MealIdea? = nil) -> String {
        guard let remaining else { return partial ? "Partial" : "Unavailable" }
        let difference = macro.unit.rounded(remaining - (option?.amount(macro) ?? 0))
        let kind = macro.isLimit ? "limit" : "target"
        if difference == 0 { return macro.isLimit ? "At limit" : "At target" }
        let direction = difference < 0 ? "over" : macro.isLimit ? "below" : "to"
        return "\(macro.unit.format(abs(difference))) \(direction) \(kind)"
    }

    var line: AssistantReport.Line {
        let target = "\(macro.unit.format(goal)) \(macro.isLimit ? "limit" : "target")"
        let note = recorded.map { "\(macro.unit.format($0)) of \(target)" } ?? target
        return AssistantReport.Line(label: macro.label, value: difference(), note: note)
    }
}

struct AssistantMealIdeas {
    let request: AssistantMealRequest
    let options: [MealIdea]
    let balances: [AssistantMacroBalance]

    init(request: AssistantMealRequest, balances: [AssistantMacroBalance],
         reviewed: [AssistantWebFood] = [], now: Date = .now) {
        self.balances = balances
        // "For today" includes both meals and snacks. A named breakfast is always available,
        // even in the evening, but don't offer breakfast-only dishes after noon by default.
        let skipBreakfast = request.meal == nil && Calendar.current.component(.hour, from: now) >= 12
        let candidatesFromWeb = reviewed.compactMap(MealIdea.init(reviewed:))
        let choicesForDay = candidatesFromWeb + (request.reviewedOnly ? [] : MealIdea.all)
        let eligible = choicesForDay.filter { idea in
            request.includes(idea) && !(skipBreakfast && idea.reviewed == nil && idea.meals == [.breakfast])
        }
        let unseen = eligible.filter { !request.shown.contains($0.id) }
        let candidates = unseen.isEmpty ? eligible : unseen
        // Stable ties keep the general options in catalog order if Health has no usable data.
        let scored = candidates.map { ($0, Self.score($0, balances: balances, focus: request.focus)) }
        let choices = scored.sorted { $0.1 < $1.1 }.prefix(3).map(\.0)
        var next = request
        if unseen.isEmpty { next.shown = [] }
        next.shown.formUnion(choices.map(\.id))
        self.request = next
        options = choices
    }

    /// Compare the projected distance to each target as a fraction of that goal. Prefer portions
    /// within the calorie target and fat limit first, even when more protein was requested.
    private static func score(_ idea: MealIdea, balances: [AssistantMacroBalance],
                              focus: AssistantMealRequest.Focus?) -> (Int, Double) {
        var crossings = 0
        var distance = 0.0
        for balance in balances {
            guard let remaining = balance.remaining else { continue }
            let macro = balance.macro
            let amount = idea.amount(macro)
            let room = max(0, remaining)
            let excess = max(0, amount - room)
            if (macro.isLimit || macro == .calories) && macro.unit.rounded(remaining - amount) < 0 {
                crossings += 1
            }
            // Penalize only excess for a limit. For targets, a near match is better than
            // overshooting by a lot, even when both portions would fill the gap.
            distance += (macro.isLimit ? excess : abs(room - amount)) / balance.goal
        }
        switch focus {
        case .protein: distance -= idea.amount(.protein) / 50
        case .carbs: distance -= idea.amount(.carbs) / 100
        case .lessCarb: distance += idea.amount(.carbs) / 50
        case .lessFat: distance += idea.amount(.fat) / 20
        case nil: break
        }
        return (crossings, distance)
    }

    func exceeds(_ option: MealIdea) -> [String] {
        balances.compactMap { balance in
            guard let room = balance.remaining, balance.macro.unit.rounded(room - option.amount(balance.macro)) < 0 else {
                return nil
            }
            if balance.macro.isLimit { return "fat limit" }
            return balance.macro == .calories ? "calorie target" : nil
        }
    }

    func report(healthUnavailable: Bool = false) -> AssistantReport {
        let meal = request.reviewedOnly ? "Reviewed web" : request.meal?.title ?? "Meal"
        let timing = request.meal.map { "For \($0.rawValue)" } ?? "For today"
        guard let first = options.first else {
            if request.reviewedOnly {
                return .notice("Choose Review nutrition under a search result. Check the serving, calories and macros, then tap Use for ideas.")
            }
            return .notice("I couldn’t find a matching option. Try a different meal or preference.")
        }
        let dish = first.name.replacingOccurrences(of: " & ", with: " and ")
        var summary = "\(timing), try \(dish.prefix(1).lowercased() + dish.dropFirst())."
        if let food = first.reviewed {
            summary = "\(food.portion.name) · \(food.portion.amountText) · about \(MealMacro.calories.unit.format(first.amount(.calories)))."
        }
        let known = balances.filter { $0.remaining != nil }
        if healthUnavailable {
            summary += " I couldn’t read Health, so these are general ideas."
        } else if known.isEmpty {
            summary += " I don’t have complete macro totals for today, so these are general ideas."
        } else if let gap = known.filter({ !$0.macro.isLimit && $0.macro.unit.rounded($0.remaining ?? 0) > 0 })
            .max(by: { ($0.remaining ?? 0) / $0.goal < ($1.remaining ?? 0) / $1.goal }),
                  let remaining = gap.remaining {
            let unit = gap.macro.unit
            let nutrient = gap.macro == .calories ? "" : " of \(gap.macro.label.lowercased())"
            summary += " Your log is \(unit.format(remaining)) short of your \(gap.macro.label.lowercased()) target."
            summary += " This portion adds about \(unit.format(first.amount(gap.macro)))\(nutrient)."
        } else {
            summary += " Check how each option compares with today’s recorded totals."
        }
        var note = options.allSatisfy { $0.reviewed != nil } ? "Uses the servings and values you reviewed."
            : options.allSatisfy { $0.reviewed == nil } ? "USDA FoodData Central estimates for the listed portions."
            : "Reviewed web foods show their source. Other estimates use USDA FoodData Central."
        if !known.isEmpty {
            note += known.count < balances.count ? " Missing and partial totals don’t affect ranking."
                : " Health totals may be incomplete."
        }
        return AssistantReport(title: "\(meal) options", systemImage: request.meal?.systemImage ?? "fork.knife",
                               summary: summary, lines: balances.map(\.line), footnote: note, mealIdeas: self)
    }
}

extension AssistantActions {
    func macroBalances() async throws -> [AssistantMacroBalance] {
        let totals = try await health.dailyNutritionTotals(for: MealMacro.allCases.map(\.metric), days: 1)
        return MealMacro.allCases.compactMap { macro in
            guard let goal = goals.goal(for: macro.metric, in: macro.unit), goal.isFinite, goal > 0 else { return nil }
            let day = totals[macro.metric]?.last
            let recorded = day.flatMap { $0.hasRecordedData ? $0.value(in: macro.unit) : nil }
            return AssistantMacroBalance(macro: macro, goal: goal, recorded: recorded, partial: day?.isPartial == true)
        }
    }

    func suggestMeal(_ request: AssistantMealRequest) async {
        let balances = try? await macroBalances()
        guard !Task.isCancelled else { return }
        show(AssistantMealIdeas(request: request, balances: balances ?? [], reviewed: reviewedWebFoods())
            .report(healthUnavailable: balances == nil))
    }
}
