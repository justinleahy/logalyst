import Foundation
import SwiftData

/// A snapshot of every value the person is asked to approve. Recheck the old value at confirmation
/// so a second card or an iCloud change can't silently undo a more recent decision.
enum AssistantChange {
    case goal(Metric, UnitOption, old: Double, new: Double)
    case preset(Metric, UnitOption, old: [Double], operation: PresetOperation)
    case reminder(previous: LogReminder?, next: LogReminder?)
    case food(FoodDraft)
    case recipe(name: String, servings: Double, ingredients: [FoodPortion])

    enum PresetOperation {
        case add(Double), remove(Double), reset
    }

    var title: String {
        switch self {
        case .goal(let metric, _, _, _): "\(metric.name) \(metric.dailyGoal?.isLimit == true ? "limit" : "goal")"
        case .preset(let metric, _, _, _): "\(metric.name) presets"
        case .reminder(let previous, let next): "\((next ?? previous)?.metric?.name ?? "Log") reminder"
        case .food(let draft): "New food · \(draft.name)"
        case .recipe(let name, _, _): "New recipe · \(name)"
        }
    }

    var symbol: String {
        switch self {
        case .goal: "target"
        case .preset: "star"
        case .reminder: "bell"
        case .food: "fork.knife"
        case .recipe: "book"
        }
    }

    var button: String {
        switch self {
        case .preset(_, _, _, .remove): "Remove"
        case .preset(_, _, _, .reset): "Reset"
        case .reminder(_, nil): "Delete"
        case .reminder(.some, .some): "Update"
        default: "Save"
        }
    }

    var detail: String {
        switch self {
        case .goal(_, let unit, let old, let new): return "\(unit.format(old)) → \(unit.format(new)) per day"
        case .preset(_, let unit, let old, let operation):
            switch operation {
            case .add(let n): return "Add \(unit.format(n))"
            case .remove(let n): return "Remove \(unit.format(n))"
            case .reset:
                let amounts = unit.presets.map(unit.format).joined(separator: ", ")
                return "Reset \(old.count) presets in \(unit.label) to \(amounts.isEmpty ? "none" : amounts)"
            }
        case .reminder(let previous, let next):
            let before = previous.map { $0.reviewSummary + "\n" } ?? ""
            return before + (next?.reviewSummary ?? "Delete this reminder?")
        case .food(let draft):
            let amounts = FoodNutrient.metrics.compactMap { metric -> String? in
                guard let value = draft.nutrients[metric.id], let unit = metric.unitOptions.first else { return nil }
                return "\(metric.name) \(unit.format(value))"
            }
            return (["Per \(draft.servingSize.isEmpty ? "serving" : draft.servingSize)"] + amounts).joined(separator: "\n")
        case .recipe(_, let servings, let ingredients):
            let portions = ingredients.map { "\($0.name) · \($0.amountText)" }
            return (["Makes \(servings.formatted()) \(servings == 1 ? "serving" : "servings")"] + portions).joined(separator: "\n")
        }
    }
}

extension LogReminder {
    var reviewSummary: String {
        var result = (isEnabled ? "On · " : "Off · ") + summary
        if mode == .notLogged {
            result += " · \(todayAt(startMinute).formatted(date: .omitted, time: .shortened))–"
                + todayAt(endMinute).formatted(date: .omitted, time: .shortened)
        } else if skipsIfLogged { result += " · Skip if logged" }
        if stopsAtGoal, metric?.hasDailyTarget == true { result += " · Stop at goal" }
        return result
    }
}

extension AssistantActions {
    func saveChange(_ change: AssistantChange) async throws -> String? {
        let outdated = AssistantRequestError("This changed since the card was prepared. Ask me to prepare it again.")
        switch change {
        case .goal(let metric, let unit, let old, let new):
            guard goals.goal(for: metric, in: unit) == old else { throw outdated }
            goals.setGoal(new, for: metric, in: unit)
        case .preset(let metric, let unit, let old, let operation):
            guard health.presets(for: metric, in: unit) == old else { throw outdated }
            switch operation {
            case .add(let n):
                guard health.canAddPreset(n, for: metric, in: unit) else { throw outdated }
                health.addPreset(n, for: metric, in: unit)
            case .remove(let n): health.removePreset(n, for: metric, in: unit)
            case .reset: health.resetPresets(for: metric, in: unit)
            }
        case .reminder(let previous, let next):
            guard let reminders else { throw AssistantRequestError("Open Log Reminders in Options.") }
            if let previous, !reminders.reminders.contains(previous) { throw outdated }
            if let next {
                guard next.isValid,
                      !reminders.reminders.contains(where: { $0.id != next.id && $0.metricID == next.metricID
                          && $0.reviewSummary == next.reviewSummary }) else {
                    throw AssistantRequestError("You already have this reminder. Check Log Reminders in Options.")
                }
                await reminders.save(next)
                if next.isEnabled, reminders.isDenied { return "Turn on notifications in Settings to get reminders." }
            } else if let previous {
                reminders.delete(previous)
            }
        case .food(let draft):
            guard draft.isValid else { throw AssistantRequestError("Please check the food's name and nutrition.") }
            try insertFoodRecord(Food(draft), name: draft.name)
        case .recipe(let name, let servings, let ingredients):
            try insertFoodRecord(Recipe(name: name, servings: servings, ingredients: ingredients), name: name)
        }
        return nil
    }

    private func insertFoodRecord<T: PersistentModel>(_ record: T, name: String) throws {
        guard try !savedItems().contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw AssistantRequestError("You already have a food or recipe named \(name). Choose a different name.")
        }
        context.insert(record)
        do { try context.save() } catch {
            context.delete(record)
            throw error
        }
    }

    func change(_ change: AssistantChange) {
        propose(AssistantProposal(entry: .change(change)))
    }

    func quantityMetric(_ name: String) throws -> Metric {
        guard case .one(let metric) = AssistantLookup.best(name, among: Self.quantityMetrics, terms: Self.terms) else {
            throw AssistantRequestError("Which single measurement or nutrient do you mean?")
        }
        return metric
    }

    /// A goal can be larger than one logged portion, but must still be positive and in a compatible unit.
    func setGoal(_ text: String) throws {
        let metric = try quantityMetric(text)
        let (requested, unit) = try amount(in: text, for: metric)
        guard let old = goals.goal(for: metric, in: unit) else {
            throw AssistantRequestError("\(metric.name) doesn't have a daily target or limit.")
        }
        var amount = requested
        let input = text.lowercased()
        if input.contains(#/\bby\b/#) {
            if input.contains(#/\b(?:raise|increase)\b/#) { amount = unit.rounded(old + requested) }
            else if input.contains(#/\b(?:lower|decrease)\b/#) { amount = unit.rounded(old - requested) }
            else { throw AssistantRequestError("What should the new daily amount be?") }
        }
        guard amount.isFinite, amount > 0, amount != old else { throw AssistantRequestError("Please give a new positive goal.") }
        change(.goal(metric, unit, old: old, new: amount))
    }

    func managePresets(_ text: String) throws {
        let metric = try quantityMetric(text)
        let words = Set(AssistantLookup.words(text))
        let selected = AssistantLookup.words(text).compactMap { AssistantLookup.unit($0, for: metric)?.option }
            .first(where: { $0.label != "in" })
        guard let unit = selected ?? health.unitOption(for: metric) else {
            throw AssistantRequestError("Which unit should I use?")
        }
        let old = health.presets(for: metric, in: unit)
        let modifying = !AssistantLookup.isQuestion(text)
        if modifying, !words.isDisjoint(with: ["restore", "reset"]) {
            change(.preset(metric, unit, old: old, operation: .reset))
        } else if modifying, !words.isDisjoint(with: ["add", "save", "set", "create", "remove", "delete"]) {
            let (amount, selected) = try amount(in: text, for: metric)
            let current = health.presets(for: metric, in: selected)
            let removing = !words.isDisjoint(with: ["remove", "delete"])
            guard removing ? current.contains(amount) : health.canAddPreset(amount, for: metric, in: selected) else {
                throw AssistantRequestError(removing ? "That amount isn't a preset in \(selected.label)."
                    : "Choose a new amount in range. You can have up to \(HealthStore.maxPresets) presets per unit.")
            }
            change(.preset(metric, selected, old: current, operation: removing ? .remove(amount) : .add(amount)))
        } else {
            tell(old.isEmpty ? "No \(metric.name) presets in \(unit.label)." :
                    "\(metric.name) presets: \(old.map(unit.format).formatted(.list(type: .and))).")
        }
    }

    func supplyStatus(_ text: String) throws {
        let items = try context.fetch(FetchDescriptor<Supply>(sortBy: [SortDescriptor(\.name)]))
        let matches: [Supply]
        switch AssistantLookup.best(text, among: items, terms: { [$0.name] }) {
        case .one(let item): matches = [item]
        case .several(let list): matches = list
        case .none:
            guard text.lowercased().contains("supplies") else {
                throw AssistantRequestError("I couldn't find that item in Supplies. Try its saved name.")
            }
            matches = items
        }
        guard !matches.isEmpty else { throw AssistantRequestError("No supplies are saved yet.") }
        let lines = matches.map { item in
            let forecast = item.forecast
            let left = forecast.onHand.map { item.format($0) + (item.tracksUse ? " left" : " estimated") }
            let rate = forecast.dailyUse.map { item.format(dailyUse: $0) }
            let date = forecast.runsOut.map { $0 <= .now ? "Estimated out" :
                "Estimated to run out \($0.formatted(date: .abbreviated, time: .omitted))" }
            return AssistantReport.Line(label: item.name, value: left ?? "Unknown",
                                        note: [rate, date ?? "More history needed"].compactMap { $0 }.joined(separator: " · "))
        }
        show(AssistantReport(title: "Supplies", systemImage: "shippingbox",
                             summary: "Here's what your supply log shows.", lines: lines))
    }
}
