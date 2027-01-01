import Foundation
import HealthKit

/// Only quantities actually in a message. Strip dates, times and durations before finding the number
/// so "at 9 AM yesterday" can never turn into a reading of 9.
struct AssistantAmount {
    let value: Double
    let unit: String

    static func scan(_ text: String) -> [AssistantAmount] {
        let clean = text.lowercased()
            .replacing(#/\b(?:a|an)\s+(?=(?:liters?|litres?|milliliters?|millilitres?|grams?|kilograms?|milligrams?|pounds?|ounces?|fluid ounces?|puffs?|drinks?|beers?)\b)/#, with: "1 ")
            .replacing(#/\b\d{4}-\d{1,2}-\d{1,2}\b/#, with: " ")
            .replacing(#/\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+\d{1,2}(?:st|nd|rd|th)?\b(?:,?\s+\d{4})?/#, with: " ")
            .replacing(#/\b\d{1,2}:\d{2}\s*(?:am|pm)?|\b\d{1,2}\s*(?:am|pm|a\.m\.|p\.m\.)/#, with: " ")
            .replacing(#/\b(?:\d+|[a-z]+)\s+(?:minutes?|hours?|days?)\s+ago\b/#, with: " ")
        let matches = clean.matches(of: #/(?:^|[^\p{L}\d.\-])(-?\d+(?:,\d{3})*(?:\.\d+)?)\s*(us fl oz|imperial fl oz|(?:us |imperial )?fluid ounces?|fl oz|degrees (?:celsius|fahrenheit)|mg\/dl|mmol\/l|°[fc]|%|[a-z]+\b)?/#)
        // A non-numeric word mustn't consume a number word immediately following it.
        let digits = matches.compactMap { match -> AssistantAmount? in
            guard let value = Double(match.1.replacingOccurrences(of: ",", with: "")) else { return nil }
            return AssistantAmount(value: value, unit: match.2.map(String.init) ?? "")
        }
        let words = clean.split { !$0.isLetter }.map(String.init)
        let spelled = words.indices.compactMap { index -> AssistantAmount? in
            guard let value = AssistantLookup.numbers(in: words[index]).first else { return nil }
            return AssistantAmount(value: value, unit: index + 1 < words.count ? words[index + 1] : "")
        }
        return digits + spelled
    }

    /// A number followed by a noun (e.g. "two beers") may be a count. A count of coffees
    /// cannot establish milligrams of caffeine, so ask for that amount explicitly.
    func writtenUnit(for metric: Metric) -> String? {
        if AssistantLookup.unit(unit, for: metric) != nil { return unit }
        if Self.countUnits.contains(unit) { return nil }
        let names = metric.id == "alcoholicBeverages" ? AssistantActions.terms(metric) : [metric.name]
        if names.flatMap(AssistantLookup.words).contains(where: { $0 == unit || $0 + "s" == unit }) { return nil }
        return unit
    }

    static let countUnits: Set<String> = ["", "of", "serving", "servings", "portion", "portions", "for", "at",
                                         "per", "to", "and", "in", "a", "as", "each", "daily", "preset", "goal",
                                         "before", "after", "today", "yesterday", "last", "this", "on", "with"]
}

extension AssistantActions {
    /// Check an explicit prior value ("16 oz, not 12" or "from 12 to 16 oz") against the
    /// original measurement. A bare prior number inherits the new amount's unit.
    func correction(in text: String, for metric: Metric, previous: HKQuantity) throws -> (Double, UnitOption) {
        var phrase = text.lowercased()
        var prior: String?
        if let marker = phrase.firstMatch(of: #/\s+(?:not|instead of)\s+/#) {
            prior = String(phrase[marker.range.upperBound...])
            phrase = String(phrase[..<marker.range.lowerBound])
        }
        if let marker = phrase.range(of: " to ", options: .backwards), !AssistantAmount.scan(String(phrase[marker.upperBound...])).isEmpty {
            let before = String(phrase[..<marker.lowerBound])
            if let from = before.range(of: " from ", options: .backwards), !AssistantAmount.scan(String(before[from.upperBound...])).isEmpty {
                prior = String(before[from.upperBound...])
            }
            phrase = String(phrase[marker.upperBound...])
        }
        let updated = try amount(in: phrase, for: metric)
        if let prior {
            let amounts = AssistantAmount.scan(prior)
            let mismatch = AssistantRequestError("The earlier amount doesn't match that entry. Check the amount or choose the entry in History.")
            guard amounts.count == 1, let old = amounts.first else { throw mismatch }
            let (unit, factor): (UnitOption, Double)
            if let written = old.writtenUnit(for: metric) {
                guard let match = AssistantLookup.unit(written, for: metric) else { throw mismatch }
                (unit, factor) = match
            } else {
                (unit, factor) = (updated.1, 1)
            }
            guard unit.rounded(unit.displayValue(from: previous)) == unit.rounded(old.value * factor) else { throw mismatch }
        }
        return updated
    }

    /// Reject unknown units rather than silently falling back to the device's preferred unit.
    func amount(in text: String, for metric: Metric) throws -> (Double, UnitOption) {
        let amounts = AssistantAmount.scan(text)
        guard amounts.count == 1, let amount = amounts.first, amount.value.isFinite, amount.value >= 0 else {
            throw AssistantRequestError("Give one amount and unit for \(metric.name), please.")
        }
        if let unit = AssistantLookup.unit(amount.unit, for: metric) {
            let value = unit.option.rounded(amount.value * unit.factor)
            guard value.isFinite else { throw AssistantRequestError("Please check the amount.") }
            return (value, unit.option)
        }
        let words = Set(Self.terms(metric).flatMap(AssistantLookup.words))
        guard AssistantAmount.countUnits.contains(amount.unit) || words.contains(amount.unit),
              let unit = health.unitOption(for: metric) else {
            throw AssistantRequestError("For \(metric.name), use \(metric.unitOptions.map(\.label).formatted(.list(type: .or))).")
        }
        let value = unit.rounded(amount.value)
        guard value.isFinite else { throw AssistantRequestError("Please check the amount.") }
        return (value, unit)
    }
}
