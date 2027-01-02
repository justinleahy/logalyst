import Foundation

/// A package count, the volume of each package and a Health standard-drink count
/// are separate measurements. Only a label supplies nutrients.
struct AssistantDrink {
    struct Volume: Equatable {
        let value: Double
        /// nil is an unqualified fluid ounce. Compare like labels without choosing a country.
        let unit: VolumeUnit?

        var description: String { "\(value.formatted()) \(unit?.label ?? "fl oz")" }
        var milliliters: Double? { unit?.milliliters(from: value) }

        static func extract(from text: inout String) throws -> Volume? {
            let pattern = #/
                (?:^|[\s(])(-?\d+(?:\.\d+)?)\s*-?\s*
                ((?:(?:u\.?s\.?|imperial|u\.?k\.?)\s+)?(?:fl\.?\s*oz\.?|fluid[\s-]+ounces?|oz|ounces?)|
                ml|millili(?:ter|tre)s?|l|li(?:ter|tre)s?)(?!\p{L})
                /#
            let found = text.matches(of: pattern)
            guard let match = found.first else { return nil }
            let unit = match.2.replacingOccurrences(of: ".", with: "")
            guard found.count == 1, let number = Double(match.1), number.isFinite, number > 0 else {
                throw AssistantRequestError("Use one positive size per bottle or can.")
            }
            let volume: Volume
            if unit.hasPrefix("m") || unit.hasPrefix("l") {
                volume = Volume(value: unit.hasPrefix("l") ? number * 1000 : number, unit: .milliliters)
            } else {
                let system: VolumeUnit? = unit.hasPrefix("us") ? .usFluidOunces
                    : unit.hasPrefix("uk") || unit.hasPrefix("imperial") ? .imperialFluidOunces : nil
                volume = Volume(value: number, unit: system)
            }
            guard (volume.milliliters ?? VolumeUnit.usFluidOunces.milliliters(from: number)) <= NutrientBounds.maxServingMilliliters else {
                throw AssistantRequestError("Check the size of one bottle or can.")
            }
            text.replaceSubrange(match.range, with: match.0.first == "(" ? " (" : " ")
            return volume
        }

        /// An mL equivalent printed on a label can coexist with a fluid-ounce declaration.
        /// Never compare a bare fl oz with a weight or silently choose US vs Imperial.
        func servings(for basis: String, millilitersPerServing: Double?, market: String?) -> Double? {
            let label = basis.lowercased()
            if unit == nil || (unit == .usFluidOunces && market == "US") {
                let matches = label.matches(of: #/(?:^|[\s(])(\d+(?:\.\d+)?)\s*(?:fl\.?\s*oz|fluid\s+ounces?)\b/#)
                if matches.count == 1, let match = matches.first, let ounces = Double(match.1), ounces > 0,
                   !label.contains(#/\d\s*(?:[-–—×x*]|to)\s*\d/#) { return value / ounces }
                if unit == nil { return nil }
            }
            guard let milliliters, let perServing = millilitersPerServing ?? ServingVolume.milliliters(in: label),
                  perServing > 0 else { return nil }
            return milliliters / perServing
        }
    }

    let id = UUID()
    var name: String
    var packages: Int?
    var container: String?
    var volume: Volume?
    var standardDrinks: Int?
    let date: Date?
    let meal: Meal
    var choices: [AssistantPortion] = []
    var selection: AssistantPortion?
    var hasWebCard = false

    var labelDraft: FoodDraft {
        FoodDraft(name: name, servingSize: volume?.description ?? container.map { "1 \($0)" } ?? "1 serving",
                  millilitersPerServing: volume?.milliliters)
    }

    var summary: String {
        let package = packages.map { count in
            if let container { return "\(count) \(container)\(count == 1 ? "" : container == "glass" ? "es" : "s")" }
            return count > 1 ? (volume == nil ? "\(count) drinks" : "\(count) ×") : ""
        }
        let size = volume.map { $0.description + (container != nil && (packages ?? 0) > 1 ? " each" : "") }
        let detail = [package, size].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: container == nil ? " " : " · ")
        return detail.isEmpty ? name : "\(name) · \(detail)"
    }

    /// Only offer a starting count for a stated count of individual drinks. A volume,
    /// large container or bottle of wine/spirits alone doesn't establish a standard count.
    var count: Int? {
        guard Self.isAlcoholic(name) else { return nil }
        if let standardDrinks { return standardDrinks }
        guard let packages, !name.lowercased().contains(#/\b(?:wine|vodka|whisk(?:e)?y|bourbon|rum|tequila|gin|spirits?|imperial|strong|double)\b/#)
        else { return nil }
        if let volume, (volume.milliliters ?? VolumeUnit.usFluidOunces.milliliters(from: volume.value)) > 500 { return nil }
        return packages
    }

    private static func excludesAlcohol(_ name: String) -> Bool {
        name.lowercased().contains(#/
            \b(?:(?:non|no|zero)[\s-]?alc(?:ohol(?:ic)?)?|alcohol[\s-]?(?:free|removed)|zero\sproof|
            (?:root|ginger|birch)[\s-]?beer|near\sbeer|n\/?a\sbeer|mocktails?|beer\s(?:bread|batter|cheese)|
            wine\s(?:vinegar|sauce)|0(?:\.0+)?\s*%)
            /#)
    }

    /// This allowlist doubles as the vocabulary for a proposed public search.
    /// Free text around the product (including who, where and when) never enters it.
    private static func product(in name: String) -> String? {
        let match = name.lowercased().firstMatch(of: #/
            \b(?:angry\sorchards?(?:\scrisp\s(?:apple|light|imperial)|\speach(?:\srush)?)?|hard\s(?:apple\s)?ciders?|
            hard\sseltzers?|white\sclaws?|truly\shard\sseltzers?|beers?|lagers?|ipas?|stouts?|
            bud\slights?|budweisers?|coors\slights?|michelob\sultras?|guinness|wine|vodka|whisk(?:e)?y|
            bourbon|rum|tequila|gin)\b
            /#)
        return match.map { String($0.output).capitalized }
    }

    static func isAlcoholic(_ name: String) -> Bool {
        !excludesAlcohol(name) && product(in: name) != nil
    }

    var searchTerms: String {
        if Self.excludesAlcohol(name) {
            let nonalcoholic = name.lowercased().firstMatch(of: #/\b(?:root|ginger|birch)[ -]?beer\b/#)
            return (nonalcoholic.map { String($0.output).capitalized } ?? "Non-alcoholic drink") + " nutrition facts"
        }
        return (Self.product(in: name) ?? "") + " nutrition facts"
    }

    private static func clean(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/[!.]+$/#, with: "")
    }

    /// Read a package count only from a complete token, after removing the serving size.
    private static func amount(_ text: inout String) throws -> (count: Int?, container: String?, volume: Volume?) {
        let volume = try Volume.extract(from: &text)
        text = clean(text).replacing(#/^\(\s*\)\s*|\s*\(\s*\)$/#, with: "")
        let tokens = text.split(separator: " ").map(String.init)
        var words = tokens[...]
        var count: Int?
        if let first = words.first {
            if ["a", "an"].contains(first) { count = 1 }
            else if first.wholeMatch(of: #/\d+|[a-z]+/#) != nil, let n = AssistantLookup.numbers(in: first).first {
                guard let value = Int(exactly: n), (1...20).contains(value) else {
                    throw AssistantRequestError("Check the number of drinks. Use a whole number from 1 to 20.")
                }
                count = value
            }
            if count != nil { words = words.dropFirst() }
        }
        let containers = ["can", "cans", "bottle", "bottles", "glass", "glasses"]
        var container: String?
        if let word = words.first, containers.contains(word) {
            container = word
            words = words.dropFirst()
        } else if let word = words.last, containers.contains(word) {
            container = word
            words = words.dropLast()
        }
        if let word = container {
            if ["bottle", "can", "glass"].contains(word), count == nil { count = 1 }
            container = word.hasPrefix("glass") ? "glass" : String(word.dropLast(word.hasSuffix("s") ? 1 : 0))
        }
        if words.first == "of" { words = words.dropFirst() }
        text = words.joined(separator: " ")
        return (count, container, volume)
    }

    static func parse(_ message: String) throws -> Self? {
        let input = clean(message)
        guard !AssistantLookup.isQuestion(input), !AssistantLookup.refusesChange(input),
              let start = input.prefixMatch(of: #/^(?:(?:i )?(?:just )?(?:had|drank|finished|consumed)|(?:(?:could|can|would) you )?(?:please )?(?:log|record|add))\s+/#)
        else { return nil }
        var subject = String(input[start.range.upperBound...])
        guard product(in: subject) != nil else { return nil }
        let date = try AssistantDates.timestamp(input)
        let meal = AssistantActions.meal(in: input) ?? Meal(at: date ?? .now)
        subject = subject.replacing(#/
            \s+(?:(?:(?:at|on)\s)?(?:\d{1,2}:\d{2}\s*(?:am|pm)?|\d{1,2}\s*(?:am|pm)|noon|midnight|\d{4}-\d{1,2}-\d{1,2})|
            today|yesterday|last\snight|(?:\d+|[a-z]+)\s(?:minutes?|hours?|days?)\sago|
            (?:for|with|at)\s(?:lunch|breakfast|dinner|snack))\b
            /#, with: "")
        let amount = try amount(&subject)
        // Leave the ordinary count-only command and other explicitly named metrics alone.
        if ["beer", "beers"].contains(subject), amount.volume == nil, amount.container == nil { return nil }
        let productName = subject.replacing(#/^0(?:\.0+)?%\s+/#, with: "")
        guard productName.wholeMatch(of: #/[a-z][a-z' -]{0,69}/#) != nil, product(in: productName) != nil,
              !productName.contains(#/
                \b(?:plus|and|with|or|not|no|never|without|but|instead|before|after|if|tomorrow|next|last|at|on|for|
                ago|per|pack|servings?|half|quarter|sips?|taste|only|should|would|could|my|water|coffee|reminders?)\b
                /#),
              AssistantLookup.numbers(in: productName).isEmpty
        else { throw AssistantRequestError("Please give one drink at a time, like “I had a 12 fl oz bottle of hard cider.”") }
        let name = subject.replacing(#/^angry orchards\b/#, with: "angry orchard").capitalized
        return Self(name: name, packages: amount.count, container: amount.container, volume: amount.volume, date: date, meal: meal)
    }

    /// Only a complete short answer immediately after this review can refine it.
    /// “1 bottle” describes the same 12 fl oz, not a second consumption event.
    func followUp(_ message: String) throws -> Self? {
        var input = Self.clean(message).replacing(#/^(?:actually|i meant|it was|that was),?\s+/#, with: "")
        var next = self
        let matches = choices.filter { choice in
            let label = choice.portion.name.lowercased()
            return label == input || label == name.lowercased() + " " + input
        }
        if matches.count == 1 {
            next.selection = matches.first
            return next
        }
        let variant = name + " " + input.capitalized
        if Self.product(in: variant) == variant {
            next.name = variant
            next.selection = nil
            return next
        }
        if Self.isAlcoholic(name), let match = input.wholeMatch(of: #/(\d+|[a-z]+)( (?:standard )?drinks?)?/#),
           match.2 != nil || count == nil,
           let n = AssistantLookup.numbers(in: String(match.1)).first, let value = Int(exactly: n), (1...20).contains(value) {
            next.standardDrinks = value
            return next
        }
        guard input.contains(#/\b(?:bottles?|cans?|glasses?|glass)\b|(?:oz\.?|ounces?|ml|liters?|litres?|l)$/#),
              !input.contains(#/\b(?:log|record|add|had|drank|water|ate|search|for)\b/#) else { return nil }
        let answer = try Self.amount(&input)
        guard input.isEmpty, answer.volume != nil || answer.container != nil else { return nil }
        next.packages = answer.count ?? packages
        next.container = answer.container ?? container
        next.volume = answer.volume ?? volume
        return next
    }
}

extension AssistantDrink {
    /// Match the printed basis, not an assumed serving size. A stated number of
    /// containers multiplies a per-container volume exactly once.
    func servings(for basis: String, millilitersPerServing: Double? = nil, market: String? = nil) -> Double? {
        let multiplier = Double(packages ?? 1)
        if let volume, let ratio = volume.servings(for: basis, millilitersPerServing: millilitersPerServing, market: market) {
            return ratio * multiplier
        }
        guard packages != nil else { return nil }
        let label = basis.lowercased()
        if let container, label.wholeMatch(of: #/(?:1 |a )?(?:bottle|can|glass)/#) != nil, label.hasSuffix(container) {
            return multiplier
        }
        if volume == nil, let container, label.hasPrefix("1 \(container) (") { return multiplier }
        if volume == nil, container == nil, label == "1 serving", packages != nil { return multiplier }
        return nil
    }

    func scaled(_ item: AssistantPortion) -> AssistantPortion? {
        let base = item.portion
        guard let count = servings(for: base.servingSize, millilitersPerServing: base.millilitersPerServing, market: base.source?.market),
              let portion = try? AssistantActions.portion(base, amount: AssistantAmount(value: count, unit: "servings")),
              portion.nutrients.keys.allSatisfy({ NutrientBounds.isWithinCeiling(perServing: portion.amount(of: $0), of: $0) })
        else { return nil }
        return AssistantPortion(food: item.food, portion: portion)
    }

    /// Package label reproduced in Nutrition Action, March/April 2026, p. 8.
    /// A brand alone never selects this variety. Missing nutrients stay absent.
    private static var crispApple: AssistantPortion {
        let basis = "12 fl oz (355 mL)"
        let source = NutritionSource(title: "Crisp Apple package label · Nutrition Action, March/April 2026, p. 8",
            url: URL(string: "https://www.cspi.org/sites/default/files/2026-03/marchapril2026.pdf#page=8")!,
            retrieved: Date(timeIntervalSince1970: 1798848000), market: "US", servingBasis: basis, provider: "Nutrition Action, p. 8")
        let portion = FoodPortion(name: "Angry Orchard Crisp Apple", servingSize: basis,
            nutrients: ["dietaryEnergyConsumed": 180, "dietaryProtein": 0, "dietaryCarbohydrates": 22,
                        "dietaryFatTotal": 0, "dietaryFatSaturated": 0, "dietarySugar": 18, "dietaryFiber": 0,
                        "dietarySodium": 20, "dietaryCholesterol": 0], millilitersPerServing: 355, source: source)
        return AssistantPortion(food: nil, portion: portion)
    }

    mutating func match(in saved: [AssistantSavedItem]) {
        let key = name.lowercased()
        var exact: [AssistantPortion] = []
        choices = []
        for item in saved {
            guard case .food = item else { continue }
            let names = item.names.map { $0.lowercased() }
            let matches = names.contains(key)
            guard matches || names.contains(where: { $0.hasPrefix(key + " ") }),
                  let scaled = scaled(AssistantPortion(food: item, portion: item.portion)) else { continue }
            choices.append(scaled)
            if matches { exact.append(scaled) }
        }
        if ["angry orchard", "angry orchard hard cider", "angry orchard crisp apple", "angry orchard crisp apple hard cider"].contains(key),
           let label = scaled(Self.crispApple) {
            choices.append(label)
            if key.contains("crisp apple"), exact.isEmpty { exact.append(label) }
        }
        if let selection {
            self.selection = scaled(selection)
        } else if exact.count == 1 {
            selection = exact.first
        }
    }

    func mealProposal(_ item: AssistantPortion) -> AssistantProposal {
        var item = item
        item.isDrinkLabel = item.food == nil
        return AssistantProposal(entry: .meal([item], meal), date: date)
    }
}

extension AssistantActions {
    func prepareDrink(_ request: AssistantDrink) {
        var drink = request
        drink.match(in: (try? savedItems()) ?? [])
        var summary = drink.summary
        if let value = drink.count, let metric = Metric.metric(id: "alcoholicBeverages"),
           let unit = metric.unitOptions.first, unit.range.contains(Double(value)) {
            propose(AssistantProposal(entry: .quantity(metric, value: Double(value), option: unit), date: drink.date))
        } else if AssistantDrink.isAlcoholic(drink.name) {
            summary += "\nHow many standard drinks was that? Reply with a count like “1 drink”."
        }
        if let item = drink.selection, !drink.hasWebCard { propose(drink.mealProposal(item)) }
        var report = AssistantReport.notice(summary)
        report.drink = drink
        show(report)
    }
}
