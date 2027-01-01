import Foundation
import HealthKit

extension AssistantActions {
    /// Unlike aggregate questions, a search for "my logs" only returns Logalyst's own entries,
    /// i.e. the exact subset for which the app can offer corrections.
    private func matchingEntries(_ text: String, changing: Bool) async throws -> [LoggedEntry] {
        let input = text.lowercased()
        let period = try AssistantDates.range(input)
        let words = Set(AssistantLookup.words(input))
        let meal = Self.meal(in: input)
        let food = !words.isDisjoint(with: ["ate", "eat", "eaten", "food", "foods", "meal", "meals"])
        let metric: Metric?
        if food {
            metric = nil
        } else {
            switch AssistantLookup.best(text, among: Metric.all, terms: Self.terms) {
            case .one(let match): metric = match
            case .several: throw AssistantRequestError("Which metric should I look for?")
            case .none: metric = nil
            }
        }
        if changing {
            guard words.isDisjoint(with: ["all", "every", "both", "everything", "entries", "logs"]),
                  Self.subjects(in: input).count <= 1 else {
                throw AssistantRequestError("I can change only one Logalyst entry at a time. Please name one entry.")
            }
        }
        // A bare "undo" can target the most recent log. If a name is present, match that
        // name even with a food verb, as in "When did I last eat oatmeal?".
        let name = metric == nil ? Self.entryName(in: input) : []
        let generic = name.isEmpty && !food && meal == nil
        let needsFoodName = !name.isEmpty
        let start = period?.start()
        let end = period?.end()
        let candidates = try await health.recentEntries(
            of: metric.map { [$0] } ?? (food || meal != nil || needsFoodName ? [] : Metric.all),
            includingFoods: metric == nil, since: start, before: end,
            limit: (meal != nil || needsFoodName || period != nil) ? nil : 15)
            .filter { entry in
                guard entry.date >= (start ?? .distantPast), entry.date < (end ?? .distantFuture) else { return false }
                if let meal, metric == nil, entry.meal != meal { return false }
                if !needsFoodName { return true }
                let label = AssistantLookup.words((entry.food?.brand ?? "") + " " + entry.title)
                return name.allSatisfy { word in
                    label.contains { $0 == word || $0 + "s" == word || $0 == word + "s" }
                }
            }
        guard let newest = candidates.first else {
            throw AssistantRequestError("I couldn't find a matching entry in Logalyst.")
        }
        if changing {
            let recent = input.contains(#/\b(?:last|latest|most recent|previous)\b(?!\s+(?:week|month|year|\d+))/#)
                || !words.isDisjoint(with: ["actually", "oops", "that"]) || (generic && words.contains("undo"))
            if candidates.count > 1, !recent || candidates[1].date == newest.date {
                throw AssistantRequestError("Several entries match. Specify the most recent one or choose it in History.")
            }
        }
        return candidates
    }

    /// Discard the instruction and date, retaining the food or brand to search for in
    /// the *logged snapshot*. The item may have been renamed or removed from My Foods.
    private static func entryName(in input: String) -> [String] {
        let request = input.components(separatedBy: " to ").first ?? input
        let name = request
            .replacing(#/\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+\d{1,2}(?:st|nd|rd|th)?\b/#, with: " ")
            .replacing(#/\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\b/#, with: " ")
            .replacing(#/\b(?:last|past|this|previous)\s+(?:(?:\d+|[a-z]+)\s+)?(?:days?|weeks?|months?|years?)\b/#, with: " ")
        let ignore: Set<String> = [
            "undo", "delete", "remove", "correct", "edit", "change", "fix", "update", "please", "can", "could",
            "would", "you", "that", "this", "it", "when", "did", "i", "was", "is", "are", "what", "have", "me",
            "show", "find", "list", "search", "most", "last", "recent", "latest", "previous", "time", "all",
            "entry", "entries", "log", "logs", "logged", "history", "eat", "ate", "eaten", "had", "for", "on",
            "today", "yesterday", "s", "at", "am", "pm", "from", "through", "in", "ago", "days", "day", "food",
            "foods", "meal", "meals", "breakfast", "lunch", "dinner", "snack",
        ]
        if name.contains(#/^(?:actually|oops|i meant)\b/#), !AssistantAmount.scan(name).isEmpty {
            let amounts = AssistantAmount.scan(name)
            let units = Set(amounts.map(\.unit))
            return AssistantLookup.words(name).filter {
                !ignore.contains($0) && !["actually", "oops", "meant", "not"].contains($0)
                    && !units.contains($0) && Int($0) == nil
            }
        }
        return AssistantLookup.words(name).filter { !ignore.contains($0) && Int($0) == nil }
    }

    func searchEntries(_ text: String) async throws {
        let entries = try await matchingEntries(text, changing: false)
        let limit = text.lowercased().contains(#/\b(?:last|latest|most recent)\b(?!\s+(?:week|month|year|\d+))/#) ? 1 : 12
        let lines = entries.prefix(limit).map { entry in
            AssistantReport.Line(label: entry.title, value: entry.food?.amountText ?? entry.reviewValue,
                                 note: entry.date.formatted() + (entry.meal.map { " · \($0.title)" } ?? ""))
        }
        show(AssistantReport(title: "Logalyst entries", systemImage: "clock",
                             summary: limit == 1 ? "Here's the most recent match." : "Here are the latest matching entries.",
                             lines: lines, footnote: "Only entries saved with Logalyst are shown."))
    }

    func undoEntry(_ text: String) async throws {
        guard text.lowercased().contains(#/^(?:please |(?:can|could|would) you (?:please )?)?(?:undo|delete|remove)\b/#) else {
            throw AssistantRequestError("Ask me to undo or delete a single log to review it first.")
        }
        guard let entry = try await matchingEntries(text, changing: true).first else { return }
        propose(AssistantProposal(entry: .delete(entry)))
    }

    func editEntry(_ text: String) async throws {
        guard let original = try await matchingEntries(text, changing: true).first else { return }
        let entry: AssistantProposal.Entry
        var glucose = BloodGlucoseMealTime.unspecified
        var duration: TimeInterval = 0
        // A day in a correction selects the original. Keep its exact timestamp unless the user
        // gives a new clock time. This also preserves a symptom's end across midnight.
        let times = try AssistantDates.clockTimes(text)
        guard times.count <= 1 else { throw AssistantRequestError("Give one time for the corrected entry.") }
        var date = original.sample.endDate
        if let time = times.first {
            let calendar = Calendar.current
            guard let adjusted = calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0,
                                                of: date, matchingPolicy: .strict),
                  calendar.isDate(adjusted, inSameDayAs: date), adjusted <= .now else {
                throw AssistantRequestError("Please give a valid time that isn't in the future.")
            }
            date = adjusted
        }
        if let metric = original.metric {
            switch metric.kind {
            case .quantity:
                guard let sample = original.sample as? HKQuantitySample else {
                    throw AssistantRequestError("Open History to check this measurement.")
                }
                let (value, unit) = try correction(in: text, for: metric, previous: sample.quantity)
                guard value.isFinite, unit.range.contains(value) else {
                    throw AssistantRequestError("Please check the new \(metric.name) amount in \(unit.label).")
                }
                entry = .quantity(metric, value: value, option: unit)
                if metric.id == "bloodGlucose" {
                    glucose = AssistantLookup.glucoseTime(text)
                    if glucose == .unspecified, let stored = original.sample.metadata?[HKMetadataKeyBloodGlucoseMealTime] as? Int {
                        glucose = BloodGlucoseMealTime.allCases.first { $0.healthKitValue?.rawValue == stored } ?? .unspecified
                    }
                }
            case .bloodPressure:
                let numbers = AssistantAmount.scan(text).map(\.value)
                guard numbers.count == 2, BloodPressure.systolicRange.contains(numbers[0]),
                      BloodPressure.diastolicRange.contains(numbers[1]), numbers[0] > numbers[1] else {
                    throw AssistantRequestError("Please provide the new systolic and diastolic readings.")
                }
                entry = .bloodPressure(systolic: numbers[0].rounded(), diastolic: numbers[1].rounded())
            case .symptom:
                let current = (original.sample as? HKCategorySample).flatMap { Severity(healthKitValue: $0.value) }
                duration = try AssistantDates.duration(text) ?? original.sample.endDate.timeIntervalSince(original.date)
                entry = .symptom(metric, AssistantLookup.severity(in: text) ?? current ?? .present)
            default:
                throw AssistantRequestError("Open History to edit this event.")
            }
        } else if let food = original.food, let meal = original.meal {
            let amounts = AssistantAmount.scan(text)
            guard amounts.count == 1, let amount = amounts.first else {
                throw AssistantRequestError("Please give the new meal portion.")
            }
            let portion = try Self.portion(food, amount: amount)
            entry = .meal([AssistantPortion(food: nil, portion: portion)], Self.meal(in: text) ?? meal)
        } else { throw AssistantRequestError("Open History to edit this entry.") }
        propose(AssistantProposal(entry: entry, date: date, duration: duration,
                                  glucose: glucose, replacing: original))
    }
}
