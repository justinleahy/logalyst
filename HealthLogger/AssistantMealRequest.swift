import Foundation

/// A read-only request for alternatives. Only meal preferences and previously shown names
/// survive into a follow-up. Health readings always come from the new query.
struct AssistantMealRequest {
    enum Focus {
        case protein, carbs, lessCarb, lessFat
    }

    var meal: Meal?
    var diet: MealIdea.Diet = .omnivore
    var focus: Focus?
    var reviewedOnly = false
    var shown: Set<String> = []
    private var filters: [Filter] = []

    /// Explicit per-option bounds are independent of daily goals. Quantities without a comparator
    /// might describe earlier intake, so they don't become hard constraints on the next meal.
    private struct Filter {
        let macro: MealMacro
        let comparison: String
        let amount: Double
        var isUpperBound: Bool { ["under", "less than", "fewer than", "at most", "no more than", "up to"].contains(comparison) }

        func accepts(_ idea: MealIdea) -> Bool {
            let value = idea.amount(macro)
            switch comparison {
            case "under", "less than", "fewer than": return value < amount
            case "at most", "no more than", "up to": return value <= amount
            case "over", "more than": return value > amount
            case "at least", "no less than": return value >= amount
            default: return false
            }
        }
    }

    func includes(_ idea: MealIdea) -> Bool {
        (meal.map(idea.meals.contains) ?? true) && idea.allows(diet) && filters.allSatisfy { $0.accepts(idea) }
    }

    private static let bound = #/\b(under|over|no more than|at most|no less than|at least|more than|less than|fewer than|up to) (\d+(?:,\d{3})*(?:\.\d+)?)\s*(?:(?:g|grams?)\s*(?:of )?(protein|carbs?|carbohydrates?|(?:total )?fat)|kcal|cal|calories?)\b/#

    static func recognizes(_ text: String) -> Bool {
        let input = normalize(text)
        if asksAboutResults(input) { return true }
        let mentionsMeal = input.contains(#/\b(?:breakfast|lunch|dinner|supper|snacks?|meals?|food|recipes?)\b/#)
        let mentionsMacros = input.contains(#/\b(?:macros?|macronutrients?|nutrition|calories?|protein|carbs?|carbohydrates?|fat)\b/#)
        let asksToEat = input.contains(#/\b(?:what (?:should|can|could|would) (?:i|we) eat|what to eat|something to eat)\b/#)
        guard mentionsMeal || mentionsMacros || asksToEat else { return false }

        // "I ate a good dinner", named lookups and commands to save a recipe are separate actions.
        if input.contains(#/^(?:(?:can|could|would) you )?(?:please )?(?:save|log|record|repeat|create|add|look up|lookup|remind|set|change|delete|edit|undo)\b/#) {
            return false
        }
        if asksToEat || input.contains(#/\bwhat (?:should|can|could|would) (?:i|we) (?:have|make|cook)\b/#) { return true }
        if input.contains(#/^i (?:had|ate|logged)\b/#) { return false }
        if input.contains(#/\b(?:recommend(?:ation)?s?|suggest(?:ion)?s?|ideas?|options?|alternatives?|meal plan|plan my meals)\b/#) {
            return true
        }
        if mentionsMeal && input.contains(#/\b(?:what(?:'?s| is| are| would be)|which|give me|want|looking for|need|any)\b.*\b(?:good|best|healthy|balanced|quick|easy|ideal|high protein|low fat|low carb|vegan|vegetarian)\b/#) {
            return true
        }
        if mentionsMeal && input.contains(#/\b(?:fits?|to (?:hit|reach|meet|finish|complete|round out)|based on|with my remaining)\b/#) {
            return true
        }
        if mentionsMeal && (input.contains(bound) || input.contains(#/\b(?:what's for|suggested|recommended)\b/#)) { return true }
        return mentionsMacros && input.contains(#/\b(?:what (?:would |could |can )?fits?|(?:how (?:can|could|do) i|help me) (?:hit|meet|finish|complete|round out))\b/#)
    }

    private static func asksAboutResults(_ input: String) -> Bool {
        input.contains(#/\b(?:reviewed (?:web )?foods?|web foods?|(?:these|those|search|web) results)\b/#)
            && input.contains(#/\b(?:compare|rank|fits?|macros?|recommend|suggest|ideas?|options?)\b/#)
    }

    /// A comparison against the user's existing goals can't decide medical suitability or
    /// verify ingredients for an allergy. Keep those out of the ordinary meal-idea path.
    static func limitation(_ text: String) -> String? {
        let input = normalize(text)
        if input.contains(#/\b(?:allerg\w*|intoleran\w*|celiac|gluten free|diabet\w*|insulin|blood (?:sugar|glucose|pressure)|glucose|hypertension|kidney|renal|heart disease|cholesterol|pregnan\w*|medicat\w*|diagnos\w*|treat\w*|medical|eating disorder|anorexi\w*|bulimi\w*|(?:lose|gain|losing|gaining) weight|weight loss|fasting|safe for|cure|sick)\b/#)
            || AssistantActions.symptomMetrics.contains(where: { AssistantLookup.mentions($0, in: input) }) {
            return "I can compare today’s recorded macros with your goals. Please ask a health professional about medical diets, allergies or symptoms."
        }
        if input.contains(#/\b(?:tomorrow|yesterday|next week|last week|last night|this week|next month)\b/#) {
            return "I can match meal ideas to today’s macros. Ask what fits today or name a meal for today."
        }
        return nil
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacing(#/[-‑\s]+/#, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(_ text: String) {
        let input = Self.normalize(text)
        reviewedOnly = Self.asksAboutResults(input)
        update(input)
    }

    private mutating func update(_ input: String, refining: Bool = false) {
        if input.contains(#/\bsupper\b/#) { meal = .dinner }
        else if input.contains(#/\bsnacks?\b/#) { meal = .snack }
        else if let named = AssistantActions.meal(in: input) { meal = named }
        if input.contains(#/\b(?:vegan|plant based)\b/#) { diet = .vegan }
        else if input.contains(#/\b(?:vegetarian|meatless|no meat)\b/#) { diet = .vegetarian }
        if input.contains(#/\b(?:less|fewer|low|lower) (?:in )?(?:carbs?|carbohydrates?)\b/#) { focus = .lessCarb }
        else if input.contains(#/\b(?:less|low|lower) (?:in )?fat\b/#) { focus = .lessFat }
        else if input.contains(#/\b(?:more|high|higher|extra) (?:in )?protein\b/#) { focus = .protein }
        else if input.contains(#/\b(?:more|high|higher) (?:in )?(?:carbs?|carbohydrates?)\b/#) { focus = .carbs }
        for match in input.matches(of: Self.bound) {
            guard let amount = Double(match.2.replacingOccurrences(of: ",", with: "")), amount.isFinite else { continue }
            let macro: MealMacro
            switch match.3 {
            case "protein": macro = .protein
            case "fat", "total fat": macro = .fat
            case nil: macro = .calories
            default: macro = .carbs
            }
            let filter = Filter(macro: macro, comparison: String(match.1), amount: amount)
            if refining {
                filters.removeAll { $0.macro == filter.macro && $0.isUpperBound == filter.isUpperBound }
            }
            filters.append(filter)
        }
    }

    /// Only accept short, self-contained continuations of an actual meal reply. A log, search,
    /// change of subject or new chat cannot inherit the request, even if it mentions an option.
    func followUp(_ text: String) -> Self? {
        let input = Self.normalize(text).trimmingCharacters(in: .punctuationCharacters)
        let more = input.wholeMatch(of: #/(?:(?:i (?:just )?want(?: to know)?|give me|show me|how about|what about|what's|what is|can i get|can you suggest) )?(?:a |an |some )?(?:good|different|another|other|more|better|next|one more)(?: (?:good )?(?:one|options?|ideas?|meals?|suggestions?))?(?: please)?/#)
        let refinement = input.wholeMatch(of: #/(?:(?:how about|what about|something|make it|can it be|one|a) )?(?:with )?(?:vegan|plant based|vegetarian|meatless|no meat|(?:more|higher|high) (?:in )?protein|(?:low|lower|high|higher|more|less|fewer) (?:in )?(?:fat|carbs?)|(?:for )?(?:breakfast|lunch|dinner|supper|a snack|snack))(?: (?:one|option|idea|instead|please))?/#)
        guard more != nil || refinement != nil || input.wholeMatch(of: Self.bound) != nil
            || ["what else", "anything else", "something else"].contains(input) else { return nil }
        var result = self
        result.update(input, refining: true)
        return result
    }
}
