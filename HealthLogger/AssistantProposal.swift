import Foundation
import HealthKit
import SwiftData

/// A portion is either a snapshot of a logged food or a specific record from My Foods.
/// Confirming a measured amount must never silently switch to a different serving weight.
struct AssistantPortion {
    let food: AssistantSavedItem?
    let portion: FoodPortion
    var fromWebReview = false
    var isDrinkLabel = false

    func checked(in context: ModelContext) throws -> (() -> Void)? {
        guard let food else { return nil }
        guard food.isAvailable(in: context) else { throw AssistantError.foodGone(portion.name) }
        var check = food.portion
        check.id = portion.id
        check.servings = portion.servings
        check.volumeUnit = portion.volumeUnit
        check.weightUnit = portion.weightUnit
        guard check == portion else {
            throw AssistantRequestError("\(food.name) changed since this card was prepared. Ask me to prepare it again.")
        }
        return food.markLogged
    }
}

/// A review card. The model has no tool for confirming it.
struct AssistantProposal: Identifiable {
    enum Entry {
        case quantity(Metric, value: Double, option: UnitOption)
        case bloodPressure(systolic: Double, diastolic: Double)
        case symptom(Metric, Severity)
        case meal([AssistantPortion], Meal, repeatedFrom: Date? = nil)
        case delete(LoggedEntry)
        case change(AssistantChange)
    }

    enum State: Equatable {
        case pending, saving, saved, dismissed
        case failed(String)
        case unfinished(String)
    }

    let id = UUID()
    var entry: Entry
    /// nil means the moment the user confirms.
    var date: Date?
    var duration: TimeInterval = 0
    var glucose: BloodGlucoseMealTime = .unspecified
    var replacing: LoggedEntry?
    var state = State.pending
    var savedNote: String?

    var title: String {
        switch entry {
        case .quantity(let metric, _, _), .symptom(let metric, _): metric.name
        case .bloodPressure: "Blood Pressure"
        case .meal(let items, let meal, _): items.count == 1 ? items[0].portion.name : meal.title
        case .delete(let old): old.title
        case .change(let change): change.title
        }
    }

    private var value: String {
        switch entry {
        case .quantity(_, let value, let option):
            return option.format(value) + (glucose == .unspecified ? "" : " · \(glucose.title)")
        case .bloodPressure(let systolic, let diastolic): return "\(Int(systolic))/\(Int(diastolic)) mmHg"
        case .symptom(_, let severity):
            return severity.title + (duration > 0 ? " · \(AssistantActions.duration(duration))" : "")
        case .meal(let items, let meal, let source):
            let label = items.count == 1 ? meal.title : "\(items.count) foods"
            let origin = source.map { " · Repeating \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
            let foods = items.map { item in
                let portion = item.portion
                if item.fromWebReview, let source = portion.source {
                    let totals = FoodNutrient.metrics.compactMap { metric -> String? in
                        guard let amount = portion.knownAmount(of: metric.id), let unit = metric.unitOptions.first else { return nil }
                        return "\(metric.name) \(AssistantWebFood.format(amount, in: unit))"
                    }
                    return "\(portion.amountText) · \(source.provider)\n" + totals.joined(separator: " · ")
                }
                let name = items.count > 1 ? "\(portion.name) · " : ""
                return "\(name)\(portion.amountText) · \(portion.calorieSummary)"
            }.joined(separator: "\n")
            return "\(foods) · \(label)\(origin)"
        case .delete(let old): return "\(old.reviewValue) · \(old.date.formatted())\nRemove this entry from Apple Health?"
        case .change(let change): return change.detail
        }
    }

    var detail: String {
        let time = date.map { (duration > 0 ? " · Ended " : " · ") + $0.formatted() } ?? ""
        let before = replacing.map { original in
            var previous = original.reviewValue
            if case .quantity(_, _, let unit) = entry, let sample = original.sample as? HKQuantitySample {
                previous = unit.format(unit.displayValue(from: sample.quantity))
            }
            if case .quantity = entry { previous += AssistantLookup.glucoseDescription(original.sample) }
            return "Was \(previous) · \(original.date.formatted())\nChange to "
        } ?? ""
        return before + value + time
    }

    var systemImage: String {
        switch entry {
        case .quantity(let metric, _, _), .symptom(let metric, _): metric.systemImage
        case .bloodPressure: "heart.text.square"
        case .meal: "fork.knife"
        case .delete: "trash"
        case .change(let change): change.symbol
        }
    }

    var button: String {
        if replacing != nil { return "Update" }
        switch entry {
        case .delete: return "Delete"
        case .change(let change): return change.button
        default: return "Log"
        }
    }

    var success: String {
        switch button {
        case "Log": "Logged"
        case "Delete": "Deleted"
        case "Remove": "Removed"
        case "Update": "Updated"
        default: "Saved"
        }
    }

    var isDestructive: Bool { ["Delete", "Remove", "Reset"].contains(button) }
    var original: LoggedEntry? {
        if case .delete(let original) = entry { return original }
        return replacing
    }
}

extension LoggedEntry {
    var reviewValue: String {
        if let food {
            return [food.brand, food.amountText, valueText, meal?.title ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if let metric, case .symptom = metric.kind, sample.endDate > date {
            return valueText + " · " + AssistantActions.duration(sample.endDate.timeIntervalSince(date))
        }
        return valueText + AssistantLookup.glucoseDescription(sample)
    }
}

extension AssistantActions {
    /// Parse the timestamp and context from the user, even when the model omits them.
    func prepare(_ entry: AssistantProposal.Entry, source: String? = nil) -> String {
        do {
            var proposal = AssistantProposal(entry: entry)
            let text = source ?? latestMessage ?? ""
            proposal.date = try AssistantDates.timestamp(text)
            switch entry {
            case .quantity(let metric, _, _) where metric.id == "bloodGlucose":
                proposal.glucose = AssistantLookup.glucoseTime(text)
            case .symptom:
                proposal.duration = try AssistantDates.duration(text) ?? 0
            default: break
            }
            propose(proposal)
            return "Ready to confirm: \(proposal.title), \(proposal.detail). Tap Log on the card to save it."
        } catch { return tell(error.localizedDescription) }
    }

    /// Called only from a card. Once Health has saved the replacement, an unfinished edit must be
    /// resolved in History instead of offering a second save.
    func save(_ proposal: AssistantProposal) async throws -> String? {
        let date = proposal.date ?? Date.now
        guard date <= .now else { throw AssistantRequestError("The time on this card is in the future.") }
        if let original = proposal.original {
            guard HealthStore.isOwn(original.sample),
                  try await health.sample(of: original.sample.sampleType, id: original.id) != nil else {
                throw AssistantRequestError("This entry is no longer available in Logalyst. Check History.")
            }
        }
        switch proposal.entry {
        case .quantity(let metric, let value, let option):
            try await health.saveQuantity(metric, value: value, option: option, date: date,
                                          mealTime: proposal.glucose, replacing: proposal.replacing)
            guard metric.category == .intake, Calendar.current.isDateInToday(date),
                  let day = try? await health.dailyTotals(for: metric, days: 1).last,
                  day.hasRecordedData else { return nil }
            return "Today: \(option.format(day.value(in: option)))" + (day.isPartial ? " · Partial" : "")
        case .bloodPressure(let systolic, let diastolic):
            try await health.saveBloodPressure(systolic: systolic, diastolic: diastolic,
                                               date: date, replacing: proposal.replacing)
        case .symptom(let metric, let severity):
            try await health.saveSymptom(metric, severity: severity, start: date.addingTimeInterval(-proposal.duration),
                                         end: date, replacing: proposal.replacing)
        case .meal(let items, let meal, _):
            let markLogged = try items.compactMap { try $0.checked(in: context) }
            let portions = items.map(\.portion)
            try await health.saveFoods(portions, meal: meal, date: date, replacing: proposal.replacing)
            if proposal.replacing == nil {
                for mark in markLogged { mark() }
                if markLogged.isEmpty && !items.contains(where: { $0.fromWebReview || $0.isDrinkLabel }) {
                    Food.markLogged(portions, among: (try? context.fetch(FetchDescriptor<Food>())) ?? [])
                }
                try? context.save()
            }
        case .delete(let original):
            try await health.delete(original)
        case .change(let change):
            return try await saveChange(change)
        }
        return nil
    }
}

extension AssistantLookup {
    static func glucoseDescription(_ sample: HKSample) -> String {
        guard let stored = sample.metadata?[HKMetadataKeyBloodGlucoseMealTime] as? Int,
              let context = BloodGlucoseMealTime.allCases.first(where: { $0.healthKitValue?.rawValue == stored })
        else { return "" }
        return " · " + context.title
    }

    static func glucoseTime(_ text: String) -> BloodGlucoseMealTime {
        let text = text.lowercased()
        if text.contains(#/\b(before (?:a |my |the )?(?:meal|breakfast|lunch|dinner|eating)|pre[- ]?meal|preprandial)\b/#) {
            return .beforeMeal
        }
        if text.contains(#/\b(after (?:a |my |the )?(?:meal|breakfast|lunch|dinner|eating)|post[- ]?meal|postprandial)\b/#) {
            return .afterMeal
        }
        return .unspecified
    }
}
