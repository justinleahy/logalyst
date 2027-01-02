import Foundation

/// Untrusted text is only ever a source of editable fields. It is never a prompt, a tool
/// argument, or authority to create a log. Keep one result and one serving basis together.
nonisolated struct WebNutritionFacts: Equatable, Sendable {
    var name = ""
    var serving = ""
    var nutrients: [String: Double] = [:]

    private static let fields = [
        "calories": "dietaryEnergyConsumed", "proteinContent": "dietaryProtein",
        "carbohydrateContent": "dietaryCarbohydrates", "fatContent": "dietaryFatTotal",
        "saturatedFatContent": "dietaryFatSaturated", "fiberContent": "dietaryFiber",
        "sugarContent": "dietarySugar", "sodiumContent": "dietarySodium",
        "cholesterolContent": "dietaryCholesterol"
    ]

    private static func valid(_ value: Double, unit: String, for id: String) -> Bool {
        guard NutrientBounds.isWithinCeiling(perServing: value, of: id) else { return false }
        switch id {
        case "dietaryEnergyConsumed": return ["calories", "calorie", "kcal", "cal"].contains(unit)
        case "dietarySodium", "dietaryCholesterol", "dietaryCaffeine":
            return ["mg", "milligram", "milligrams"].contains(unit)
        default: return ["g", "gram", "grams"].contains(unit)
        }
    }

    static func plain(_ text: String, limit: Int) -> String {
        let cleaned = text.replacing(#/[\p{Cc}\p{Cf}\s]+/#, with: " ")
        return String(cleaned.trimmingCharacters(in: .whitespaces).prefix(limit))
    }

    /// Explicitly labeled amounts in a search snippet. Percentages, ranges and conflicting
    /// values aren't measurements. Never combine a partial snippet with a different document.
    static func snippet(_ result: WebResult) -> Self {
        var facts = Self(name: plain(result.title, limit: 100))
        let text = String(result.snippet.prefix(500)).lowercased().replacing(#/\s+/#, with: " ")
        let basis = #/
            \b(?:per|in|serving\ssize:?|serving\sof|for)\s+
            (\d+(?:\.\d+)?\s*(?:g|grams?|ml|oz|(?:us\s|imperial\s)?(?:fl\.?\s*oz|fluid\sounces?)|
            cups?|bowls?|slices?|pieces?|servings?|bars?|bottles?|cans?|containers?|sandwich(?:es)?)\b
            (?:\s*\(\d+(?:\.\d+)?\s*(?:fl\.?\s*oz\.?|fluid\sounces?|ml)\))?)
            /#
        let servings = text.matches(of: basis)
        guard servings.count <= 1 else { return facts }
        if let match = servings.first { facts.serving = String(match.1) }
        let input = text.replacing(basis, with: " ")
        let labels = [
            "protein": "dietaryProtein", "total fat": "dietaryFatTotal", "fat": "dietaryFatTotal",
            "saturated fat": "dietaryFatSaturated", "sat fat": "dietaryFatSaturated",
            "carbs": "dietaryCarbohydrates", "carbohydrate": "dietaryCarbohydrates",
            "carbohydrates": "dietaryCarbohydrates", "fiber": "dietaryFiber", "fibre": "dietaryFiber",
            "sugar": "dietarySugar", "sugars": "dietarySugar", "cholesterol": "dietaryCholesterol",
            "sodium": "dietarySodium", "caffeine": "dietaryCaffeine"
        ]
        // Read adjacent fields left to right. A unit following a number belongs to that number.
        let pair = #/
            \b(?:
                (?<label> calories? | kcal | (?:total\s)?carbohydrates? | carbs | protein |
                    total\sfat | saturated\sfat | sat\sfat | fat | (?:dietary\s)?fib(?:er|re) |
                    (?:total\s)?sugars? | sodium | cholesterol | caffeine )
                \s*[:=]?\s* (?<amount> \d+(?:\.\d+)? ) \s*
                (?<unit> kcal | calories? | cal | milligrams? | mg | grams? | g )?
              |
                (?<quantity> \d+(?:\.\d+)? ) \s*
                (?:
                    (?<energy> kcal | calories? | cal )
                  |
                    (?<weight> milligrams? | mg | grams? | g ) \s+ (?:of\s)?
                    (?<nutrient> (?:total\s)?carbohydrates? | carbs | protein |
                        total\sfat | saturated\sfat | sat\sfat | fat | (?:dietary\s)?fib(?:er|re) |
                        (?:total\s)?sugars? | sodium | cholesterol | caffeine )
                )
            )\b
            /#
        for match in input.matches(of: pair) {
            let before = input[..<match.range.lowerBound], after = input[match.range.upperBound...]
            if match.output.quantity != nil && before.contains(#/[.,]$/#) { continue }
            if before.contains(#/(?:[<>≤≥~≈−–—+\/-]|\b(?:less than|more than|up to|at least|under|over|trans|unsaturated|polyunsaturated|monounsaturated|added|net))\s*$/#)
                || after.contains(#/^\s*(?:%|\/|[-–—]|or less\b|or more\b|to\s+\d|[.,]\d|from fat\b|a day\b|per day\b|kj\b)/#) { continue }
            guard let digits = match.output.amount ?? match.output.quantity,
                  let number = Double(digits) else { continue }
            let unit = String(match.output.unit ?? match.output.energy ?? match.output.weight ?? "")
            var label = String(match.output.label ?? match.output.nutrient ?? "")
            if label != "total fat" { label = label.replacing(#/^(?:total|dietary) /#, with: "") }
            let id: String
            if ["calories", "calorie", "kcal"].contains(label) || label.isEmpty {
                guard !unit.isEmpty || !label.isEmpty else { continue }
                id = "dietaryEnergyConsumed"
            } else if let key = labels[label] { id = key }
            else { continue }
            guard valid(number, unit: unit.isEmpty ? label : unit, for: id) else { continue }
            if let old = facts.nutrients[id], old != number { return Self(name: facts.name) }
            facts.nutrients[id] = number
        }
        return facts
    }

    /// Only read one unambiguous schema.org NutritionInformation object. No JS, linked
    /// contexts, external objects, markup rendering, or text generation. Bound parsing too.
    static func structured(in html: String) -> Self? {
        guard html.utf8.count <= 2_000_000 else { return nil }
        var found: Self?
        var rest = html[...]
        for _ in 0..<80 {
            guard let start = rest.range(of: "<script", options: .caseInsensitive),
                  let close = rest[start.upperBound...].range(of: "</script>", options: .caseInsensitive) else { break }
            let script = rest[start.upperBound..<close.lowerBound]
            rest = rest[close.upperBound...]
            guard let end = script.prefix(1024).firstIndex(of: ">"),
                  script[..<end].contains(#/(?i)\stype\s*=\s*["']application\/ld\+json["']/#),
                  script.utf8.count <= 300_000,
                  let object = try? JSONSerialization.jsonObject(with: Data(script[script.index(after: end)...].utf8))
            else { continue }
            typealias Item = [String: Any]
            let roots = object as? [Item] ?? [object as? Item ?? [:]]
            for root in roots.prefix(64) {
                let items = root["@graph"] as? [Item] ?? [root]
                for item in items.prefix(64) {
                    let info = item["nutrition"] as? Item ?? item
                    guard let type = info["@type"] as? String,
                          ["NutritionInformation", "https://schema.org/NutritionInformation",
                           "http://schema.org/NutritionInformation"].contains(type) else { continue }
                    var facts = Self(name: plain(item["name"] as? String ?? "", limit: 100),
                                     serving: plain(info["servingSize"] as? String ?? "", limit: 80))
                    for (field, id) in fields {
                        guard let raw = info[field] as? String,
                              let pair = raw.lowercased().wholeMatch(of: #/\s*(\d+(?:\.\d+)?)\s*([a-z]+)\s*/#),
                              let value = Double(pair.1), valid(value, unit: String(pair.2), for: id) else { continue }
                        facts.nutrients[id] = value
                    }
                    guard !facts.nutrients.isEmpty else { continue }
                    if let found, facts != found { return nil }
                    found = facts
                }
            }
        }
        return found
    }
}
