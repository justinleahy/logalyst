import Foundation
import HealthKit
import SwiftData

// The assistant's own logic, without the language model: matching what was said to a metric, preparing entries for
// the user to confirm, and summarizing what's recorded. The model (see AssistantModel) only chooses which of these
// to call and words the answer, so amounts, ranges and totals never depend on it.

/// An entry the assistant prepared. Nothing is saved to Health until the user taps Log on its card.
struct AssistantProposal: Identifiable {
    enum Entry {
        case quantity(Metric, value: Double, option: UnitOption)
        case bloodPressure(systolic: Double, diastolic: Double)
        case symptom(Metric, Severity)
        /// A saved food or recipe. It's read again when confirmed, so it's logged as it is then.
        case food(SavedFoodEntity, portion: FoodPortion, meal: Meal)
    }

    enum State: Equatable {
        case pending, saving, saved, dismissed
        case failed(String)
    }

    let id = UUID()
    let entry: Entry
    var state = State.pending
    /// Once saved, today's recorded total for an intake metric.
    var savedNote: String?

    var title: String {
        switch entry {
        case .quantity(let metric, _, _), .symptom(let metric, _): metric.name
        case .bloodPressure: "Blood Pressure"
        case .food(_, let portion, _): portion.name
        }
    }

    var detail: String {
        switch entry {
        case .quantity(_, let value, let option): option.format(value)
        case .bloodPressure(let systolic, let diastolic): "\(Int(systolic))/\(Int(diastolic)) mmHg"
        case .symptom(_, let severity): severity.title
        case .food(_, let portion, let meal): "\(portion.amountText) · \(portion.calorieSummary) · \(meal.title)"
        }
    }

    var systemImage: String {
        switch entry {
        case .quantity(let metric, _, _), .symptom(let metric, _): metric.systemImage
        case .bloodPressure: "heart.text.square"
        case .food: "fork.knife"
        }
    }
}

/// Matches the words the model passes to the app's metrics and units.
enum AssistantLookup {
    enum Match<Value> {
        case one(Value)
        case several([Value])
        case none
    }

    /// Words that say nothing about which metric is meant.
    private static let fillers: Set<String> = ["my", "the", "a", "an", "of", "some", "intake", "level", "levels",
                                               "reading", "readings", "today", "daily"]

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !fillers.contains($0) }
    }

    /// How well `text` names something called `term`: exactly, with extra words around it ("glass of water"), or
    /// as part of it ("temperature" for Body Temperature). Plurals and cut-off words count ("headaches", "carb").
    static func score(_ text: [String], against term: [String]) -> Int? {
        guard !text.isEmpty, !term.isEmpty else { return nil }
        if text == term { return 3000 }
        if term.allSatisfy({ word in text.contains { starts($0, with: word) } }) {
            return 2000 + term.joined().count
        }
        if text.allSatisfy({ word in term.contains { starts($0, with: word) } }) {
            return 1000 + text.joined().count
        }
        return nil
    }

    /// Whether `word` is `start` or begins with it. A start of three letters or fewer has to be the whole word, so
    /// "fat" isn't Fatigue and "tea" isn't a teaspoon.
    private static func starts(_ word: String, with start: String) -> Bool {
        word == start || (start.count >= 4 && word.hasPrefix(start))
    }

    /// The best-matching candidates: one, or several when they tie ("fat" is Total Fat, Saturated Fat or Body Fat).
    static func best<Value>(_ text: String, among candidates: [Value], terms: (Value) -> [String]) -> Match<Value> {
        let text = words(text)
        let scored = candidates.compactMap { candidate -> (Value, Int)? in
            terms(candidate).compactMap { score(text, against: words($0)) }.max().map { (candidate, $0) }
        }
        guard let top = scored.map(\.1).max() else { return .none }
        let winners = scored.filter { $0.1 == top }.map(\.0)
        return winners.count == 1 ? .one(winners[0]) : .several(winners)
    }

    /// How units are said, as the label the app uses and what to multiply the amount by.
    private static let units: [String: (label: String, factor: Double)] = {
        var table: [String: (String, Double)] = [:]
        let spellings: [(String, Double, [String])] = [
            ("mL", 1, ["ml", "milliliter", "milliliters", "millilitre", "millilitres"]),
            ("mL", 1000, ["l", "liter", "liters", "litre", "litres"]),
            ("fl oz", 1, ["oz", "ounce", "ounces", "fl oz", "floz", "fluid ounce", "fluid ounces"]),
            ("kg", 1, ["kg", "kgs", "kilo", "kilos", "kilogram", "kilograms"]),
            ("lb", 1, ["lb", "lbs", "pound", "pounds"]),
            ("g", 1, ["g", "gram", "grams"]),
            ("mg", 1, ["mg", "milligram", "milligrams"]),
            ("kcal", 1, ["kcal", "cal", "calorie", "calories"]),
            ("°C", 1, ["c", "°c", "celsius", "centigrade", "degrees celsius"]),
            ("°F", 1, ["f", "°f", "fahrenheit", "degrees fahrenheit"]),
            ("cm", 1, ["cm", "centimeter", "centimeters", "centimetre", "centimetres"]),
            ("in", 1, ["in", "inch", "inches"]),
            ("%", 1, ["%", "percent"]),
            ("mg/dL", 1, ["mg/dl"]),
            ("mmol/L", 1, ["mmol/l"]),
            ("drinks", 1, ["drink", "drinks"]),
            ("puffs", 1, ["puff", "puffs"]),
        ]
        for (label, factor, names) in spellings {
            for name in names { table[name] = (label, factor) }
        }
        return table
    }()

    /// The metric's unit that `text` names, and what to multiply the amount by (1,000 for liters into mL). Nil if
    /// the metric isn't logged in that unit.
    static func unit(_ text: String, for metric: Metric) -> (option: UnitOption, factor: Double)? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        let (label, factor) = units[text] ?? (text, 1)
        guard let option = metric.unitOptions.first(where: { $0.label.lowercased() == label.lowercased() }) else {
            return nil
        }
        return (option, factor)
    }

    private static let numberWords: [String: Double] = [
        "half": 0.5, "one": 1, "two": 2, "couple": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30,
        "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90, "hundred": 100,
    ]

    /// The numbers someone gave, as digits ("1,500", "38.2") or words ("two").
    static func numbers(in text: String) -> [Double] {
        let text = text.lowercased()
        let digits = text.matches(of: #/\d[\d,]*(?:\.\d+)?/#).compactMap {
            Double($0.output.replacingOccurrences(of: ",", with: ""))
        }
        return digits + text.split { !$0.isLetter }.compactMap { numberWords[String($0)] }
    }

    /// The unit said right after `amount`, when the metric is logged in it: "82 kilos", "250ml", "8 fl oz".
    static func unit(after amount: Double, in text: String, for metric: Metric) -> (option: UnitOption, factor: Double)? {
        for match in text.lowercased().matches(of: #/(\d[\d,]*(?:\.\d+)?)\s*([a-z°%\/]+(?:\s+[a-z]+)?)/#) {
            guard Double(match.output.1.replacingOccurrences(of: ",", with: "")) == amount else { continue }
            let phrase = String(match.output.2)
            let first = phrase.split(separator: " ").first.map(String.init) ?? phrase
            if let unit = unit(phrase, for: metric) ?? unit(first, for: metric) { return unit }
        }
        return nil
    }

    private static let severityWords: [(Severity, Set<String>)] = [
        (.mild, ["mild", "slight", "light", "little", "bit"]),
        (.moderate, ["moderate", "medium"]),
        (.severe, ["severe", "bad", "terrible", "awful", "intense", "horrible", "worst", "splitting", "pounding"]),
    ]

    /// Other ways people say a symptom, by its Health identifier. A word of four letters or more also stands for
    /// longer words that start with it, so "vomit" covers "vomited".
    private static let symptomWords: [HKCategoryTypeIdentifier: [String]] = [
        .headache: ["migraine", "head hurts", "head is pounding"],
        .nausea: ["nauseous", "nauseated", "queasy", "sick to my stomach", "feel sick"],
        .fatigue: ["tired", "exhausted", "worn out", "no energy"],
        .dizziness: ["dizzy", "lightheaded", "light headed"],
        .abdominalCramps: ["cramps", "cramping", "stomach ache", "stomachache", "stomach hurts", "stomach pain"],
        .bloating: ["bloat"],
        .heartburn: ["acid reflux", "reflux"],
        .coughing: ["cough"],
        .soreThroat: ["throat hurts", "scratchy throat"],
        .runnyNose: ["nose is running", "sniffles"],
        .sinusCongestion: ["congested", "stuffy", "stuffed up", "blocked nose"],
        .fever: ["feverish"],
        .chills: ["shivering", "shivers"],
        .shortnessOfBreath: ["short of breath", "breathless", "out of breath", "hard to breathe", "trouble breathing"],
        .lowerBackPain: ["back pain", "back hurts", "backache", "back ache"],
        .generalizedBodyAche: ["body ache", "body aches", "achy", "aching", "sore muscles", "muscle ache", "muscles ache"],
        .diarrhea: ["diarrhoea", "the runs"],
        .vomiting: ["vomit", "threw up", "throwing up", "thrown up", "puke", "puking"],
    ]

    /// Whether `text` mentions the symptom, by its name or another way of saying it. The model picks the symptom,
    /// but it's only prepared when the user brought it up.
    static func mentions(_ symptom: Metric, in text: String) -> Bool {
        guard case .symptom(let id) = symptom.kind else { return false }
        let text = words(text)
        return ([symptom.name] + symptom.keywords + (symptomWords[id] ?? [])).contains { term in
            let term = words(term)
            return !term.isEmpty && term.allSatisfy { word in text.contains { starts($0, with: word) } }
        }
    }

    private static let questionWords: Set<String> = ["how", "what", "did", "have", "has", "am", "is", "do", "does",
                                                      "when", "which", "show", "tell"]

    /// Whether someone is asking about what's recorded rather than giving something to log.
    static func isQuestion(_ text: String) -> Bool {
        text.contains("?") || words(text).first.map(questionWords.contains) == true
    }

    /// How far back a question looks: "this week", "this month", "yesterday", or today.
    static func days(in text: String) -> Int {
        let words = Set(words(text))
        if !words.isDisjoint(with: ["month", "monthly"]) { return 30 }
        if !words.isDisjoint(with: ["week", "weekly", "lately", "recently"]) { return 7 }
        return words.contains("yesterday") ? 2 : 1
    }

    /// How bad someone said a symptom is, or nil if they didn't say.
    static func severity(in text: String) -> Severity? {
        let words = Set(words(text))
        return severityWords.first { !$0.1.isDisjoint(with: words) }?.0
    }
}

/// What's recorded, shown as a card beside the assistant's answer so the numbers come from Health, not the model.
struct AssistantReport: Identifiable {
    struct Line: Identifiable {
        let id = UUID()
        var label: String
        var value: String
        var note: String?
    }

    let id = UUID()
    var title: String
    var systemImage: String
    /// What it comes to, in a sentence or two, shown as the assistant's reply.
    var summary: String
    var lines: [Line]
    var footnote: String?
}

enum AssistantError: LocalizedError {
    case foodGone(String)

    var errorDescription: String? {
        switch self {
        case .foodGone(let name): "\(name) isn't one of your foods any more."
        }
    }
}

/// What the assistant can do. Each action returns what to tell the model, which words the reply. Entries are only
/// prepared here: `propose` shows a card and `save` runs when the user confirms it. The model chooses the action,
/// but an amount, unit or severity has to be in what the user wrote (`userText`), so it can't invent one.
final class AssistantActions {
    private let health: HealthStore
    private let goals: NutritionGoals
    private let context: ModelContext
    /// Shows a prepared entry for the user to confirm.
    var propose: (AssistantProposal) -> Void = { _ in }
    /// Shows what was read from Health.
    var show: (AssistantReport) -> Void = { _ in }
    /// The user's latest messages. Nil skips the checks against it.
    var userText: String?

    init(health: HealthStore, goals: NutritionGoals, context: ModelContext) {
        self.health = health
        self.goals = goals
        self.context = context
    }

    /// Metrics logged as one number.
    static let quantityMetrics = Metric.all.filter {
        if case .quantity = $0.kind { true } else { false }
    }

    static let symptomMetrics = Metric.all.filter {
        if case .symptom = $0.kind { true } else { false }
    }

    private static func terms(_ metric: Metric) -> [String] { [metric.name] + metric.keywords }

    private static let confirm = "Tap Log on the card to save it."
    private static let seesCard = "The user sees the details in a card."

    private func names(_ metrics: [Metric]) -> String {
        metrics.map(\.name).formatted(.list(type: .or))
    }

    // MARK: Preparing entries

    func prepareQuantity(metric name: String, amount: Double, unit: String?) async -> String {
        let metric: Metric
        switch AssistantLookup.best(name, among: Self.quantityMetrics, terms: Self.terms) {
        case .one(let match): metric = match
        case .several(let matches): return "\"\(name)\" could be \(names(matches)). Ask the user which one."
        case .none:
            switch AssistantLookup.best(name, among: Metric.all, terms: Self.terms) {
            case .one(let other) where other.kind == .bloodPressure:
                return "Blood pressure has two numbers, so it's prepared as a blood pressure reading instead."
            case .one(let other) where Self.symptomMetrics.contains(other):
                return "\(other.name) is a symptom, so it's prepared as a symptom instead."
            case .one(let other):
                return "\(other.name) is logged in the Log tab, not here. Nothing was prepared."
            default:
                return "Logalyst has nothing called \"\(name)\" to log as a number. Nothing was prepared."
            }
        }
        if let userText, AssistantLookup.numbers(in: userText).isEmpty {
            // The model sometimes tries to log a question like "how much caffeine have I had". Answer it instead.
            if AssistantLookup.isQuestion(userText) {
                return await history(metric: metric.name, days: AssistantLookup.days(in: userText))
            }
            return "The user didn't give an amount of \(metric.name) to log, so nothing was prepared. If they "
                + "asked what is recorded, read it instead. Otherwise ask them how much."
        }
        let usual = health.unitOption(for: metric) ?? metric.unitOptions[0]
        var option = usual
        var factor = 1.0
        let said = unit?.trimmingCharacters(in: .whitespaces) ?? ""
        if let written = userText.flatMap({ AssistantLookup.unit(after: amount, in: $0, for: metric) }) {
            // The unit the user wrote beside the amount wins over the model's.
            (option, factor) = written
        } else if !said.isEmpty, !["none", "null", "unit", "default"].contains(said.lowercased()) {
            guard let match = AssistantLookup.unit(said, for: metric) else {
                let labels = metric.unitOptions.map(\.label).formatted(.list(type: .or))
                return "\(metric.name) is logged in \(labels), not \(said). Nothing was prepared."
            }
            (option, factor) = match
        } else if !usual.range.contains(usual.rounded(amount)) {
            // With no unit given, 38.2 is a temperature in °C even when the user's unit is °F.
            let fits = metric.unitOptions.filter { $0.range.contains($0.rounded(amount)) }
            if fits.count == 1 { option = fits[0] }
        }
        let value = option.rounded(amount * factor)
        guard value.isFinite, option.range.contains(value) else {
            let low = option.format(option.range.lowerBound), high = option.format(option.range.upperBound)
            return "\(metric.name) must be between \(low) and \(high). Nothing was prepared. "
                + "Ask the user to check the amount."
        }
        propose(AssistantProposal(entry: .quantity(metric, value: value, option: option)))
        return "Ready to confirm: \(metric.name), \(option.format(value)). \(Self.confirm)"
    }

    func prepareBloodPressure(systolic: Double, diastolic: Double) -> String {
        let (systolic, diastolic) = (systolic.rounded(), diastolic.rounded())
        if let userText {
            let said = AssistantLookup.numbers(in: userText)
            guard said.contains(systolic), said.contains(diastolic) else {
                return "The user didn't give a blood pressure reading to log, so nothing was prepared. If they "
                    + "asked a question, answer that instead."
            }
        }
        guard BloodPressure.systolicRange.contains(systolic), BloodPressure.diastolicRange.contains(diastolic),
              systolic > diastolic else {
            return "That isn't a blood pressure reading Logalyst can log: the first number (systolic) is 60 to 250 "
                + "and the second (diastolic) is 30 to 150 and lower than the first. Nothing was prepared. "
                + "Ask the user to check the numbers."
        }
        propose(AssistantProposal(entry: .bloodPressure(systolic: systolic, diastolic: diastolic)))
        return "Ready to confirm: Blood Pressure, \(Int(systolic))/\(Int(diastolic)) mmHg. \(Self.confirm)"
    }

    func prepareSymptom(_ name: String, severity: String?) -> String {
        let metric: Metric
        switch AssistantLookup.best(name, among: Self.symptomMetrics, terms: Self.terms) {
        case .one(let match): metric = match
        case .several(let matches): return "\"\(name)\" could be \(names(matches)). Ask the user which one."
        case .none:
            return "Logalyst has no symptom called \"\(name)\". It has \(names(Self.symptomMetrics)). "
                + "Nothing was prepared."
        }
        if let userText, !AssistantLookup.mentions(metric, in: userText) {
            return "The user didn't mention \(metric.name.lowercased()). Nothing was prepared."
        }
        // How bad it is comes from the user's own words when there are any, and is never guessed.
        let level = AssistantLookup.severity(in: userText ?? severity ?? "") ?? .present
        propose(AssistantProposal(entry: .symptom(metric, level)))
        return "Ready to confirm: \(metric.name), \(level.title). \(Self.confirm)"
    }

    /// Prepares one of the user's saved foods or recipes. Foods that aren't saved are added in the Nutrition tab.
    func prepareFood(_ name: String, servings: Double?, meal: String?) async -> String {
        let foods = (try? await SavedFoodQuery().suggestedEntities()) ?? []
        let food: SavedFoodEntity
        switch AssistantLookup.best(name, among: foods, terms: { [$0.name] }) {
        case .one(let match): food = match
        case .several(let matches):
            let list = matches.prefix(5).map(\.name).formatted(.list(type: .or))
            return "Several saved foods match \"\(name)\": \(list). Ask the user which one."
        case .none:
            return "There's no saved food or recipe called \"\(name)\". Nothing was prepared. New foods are added "
                + "in the Nutrition tab with Add Food."
        }
        // Servings the user didn't give a number for are one serving.
        var servings = servings ?? 1
        if let userText, AssistantLookup.numbers(in: userText).isEmpty { servings = 1 }
        guard servings.isFinite, servings >= 0.1, servings <= 50 else {
            return "Servings must be between 0.1 and 50. Nothing was prepared."
        }
        guard var portion = food.resolve(in: context)?.portion else {
            return "\(food.name) isn't a saved food any more. Nothing was prepared."
        }
        portion.servings = servings
        portion.enter(in: nil)
        let words = AssistantLookup.words(meal ?? "")
        let meal = Meal.allCases.first { words.contains($0.rawValue) } ?? Meal(at: .now)
        propose(AssistantProposal(entry: .food(food, portion: portion, meal: meal)))
        return "Ready to confirm: \(portion.name), \(portion.amountText), \(portion.calorieSummary), at "
            + "\(meal.title.lowercased()). \(Self.confirm)"
    }

    // MARK: Saving

    /// Saves a confirmed entry, now. Returns today's recorded total for an intake metric.
    func save(_ proposal: AssistantProposal) async throws -> String? {
        switch proposal.entry {
        case .quantity(let metric, let value, let option):
            try await health.saveQuantity(metric, value: value, option: option, date: .now)
            guard metric.category == .intake, let day = try? await health.dailyTotals(for: metric, days: 1).last,
                  day.hasRecordedData else { return nil }
            return "Today: \(option.format(day.value(in: option)))" + (day.isPartial ? " · Partial" : "")
        case .bloodPressure(let systolic, let diastolic):
            try await health.saveBloodPressure(systolic: systolic, diastolic: diastolic, date: .now)
        case .symptom(let metric, let severity):
            try await health.saveSymptom(metric, severity: severity, start: .now, end: .now)
        case .food(let food, let prepared, let meal):
            guard let saved = food.resolve(in: context) else { throw AssistantError.foodGone(food.name) }
            var portion = saved.portion
            portion.servings = prepared.servings
            portion.enter(in: nil)
            try await health.saveFoods([portion], meal: meal, date: .now)
            saved.markLogged()
            try? context.save()
        }
        return nil
    }

    // MARK: Reading

    static let coverageNote = "Totals are what's recorded in Health from every app, and may not be everything you had."

    /// Today's intake against the user's goals, and what else was logged today.
    func todaySummary(now: Date = .now) async -> String {
        let metrics = Metric.all.filter { $0.dailyGoal != nil }
        var lines: [AssistantReport.Line] = []
        var sentences: [String] = []
        do {
            let totals = try await health.dailyNutritionTotals(for: metrics, days: 1)
            for metric in metrics {
                guard let option = health.unitOption(for: metric), let day = totals[metric]?.last,
                      day.hasRecordedData else { continue }
                let goal = goals.goal(for: metric, in: option)
                sentences.append(Self.sentence(for: metric, day: day, option: option, goal: goal))
                lines.append(AssistantReport.Line(label: metric.name, value: option.format(day.value(in: option)),
                                                  note: Self.note(for: metric, day: day, option: option, goal: goal)))
            }
            let others = Metric.all.filter { $0.category != .intake }
            let entries = try await health.recentEntries(of: others, since: Calendar.current.startOfDay(for: now),
                                                         limit: 12)
            for entry in entries.reversed() {
                lines.append(AssistantReport.Line(label: entry.title, value: entry.valueText,
                                                  note: entry.date.formatted(date: .omitted, time: .shortened)))
            }
            if !entries.isEmpty {
                let list = entries.reversed().map { "\($0.title) (\($0.valueText))" }.joined(separator: ", ")
                sentences.append("Also logged today: \(list).")
            }
        } catch {
            return "Health data couldn't be read: \(error.healthMessage)"
        }
        guard !lines.isEmpty else { return "Nothing is recorded in Apple Health for today yet." }
        show(AssistantReport(title: "Today", systemImage: "calendar", summary: "Here's today so far.", lines: lines,
                             footnote: Self.coverageNote))
        return "Today so far: " + sentences.joined(separator: " ") + " Nothing else is recorded today. \(Self.seesCard)"
    }

    /// "Water 1,300 mL of the 2,000 mL daily target (65%)."
    static func sentence(for metric: Metric, day: DailyTotal, option: UnitOption, goal: Double?) -> String {
        let value = day.value(in: option)
        var line = "\(metric.name) \(option.format(value))"
        if let goal, goal > 0, let kind = metric.dailyGoal {
            let percent = (value / goal).formatted(.percent.precision(.fractionLength(0)))
            if kind.isLimit, value > goal {
                line += ", over the \(option.format(goal)) daily limit by \(option.format(option.rounded(value - goal)))"
            } else {
                line += " of the \(option.format(goal)) daily \(kind.isLimit ? "limit" : "target") (\(percent))"
            }
        }
        if day.isPartial {
            let count = day.missingIngredientCount
            line += ", partial: unavailable for \(count) ingredient\(count == 1 ? "" : "s")"
        }
        return line + "."
    }

    /// "65% of 2,000 mL target", "Over 400 mg limit by 50 mg · Partial".
    static func note(for metric: Metric, day: DailyTotal, option: UnitOption, goal: Double?) -> String? {
        var parts: [String] = []
        let value = day.value(in: option)
        if let goal, goal > 0, let kind = metric.dailyGoal {
            if kind.isLimit, value > goal {
                parts.append("Over \(option.format(goal)) limit by \(option.format(option.rounded(value - goal)))")
            } else {
                let percent = (value / goal).formatted(.percent.precision(.fractionLength(0)))
                parts.append("\(percent) of \(option.format(goal)) \(kind.isLimit ? "limit" : "target")")
            }
        }
        if day.isPartial { parts.append("Partial") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A metric over the last days: daily totals for intake, or the readings themselves for measurements.
    func history(metric name: String, days: Int, now: Date = .now) async -> String {
        let metric: Metric
        switch AssistantLookup.best(name, among: Metric.all, terms: Self.terms) {
        case .one(let match): metric = match
        case .several(let matches): return "\"\(name)\" could be \(names(matches)). Ask the user which one."
        case .none: return "Logalyst has no metric called \"\(name)\", so there's nothing to read for it."
        }
        let days = min(max(days, 1), 30)
        do {
            if case .quantity(let id, _) = metric.kind, HKQuantityType(id).aggregationStyle == .cumulative,
               let option = health.unitOption(for: metric) {
                let totals = try await health.dailyTotals(for: metric, days: days)
                let result = Self.totalsReport(of: metric, totals: totals, option: option,
                                               goal: goals.goal(for: metric, in: option), now: now)
                if let report = result.report { show(report) }
                return result.summary
            }
            let start = Calendar.current.date(byAdding: .day, value: 1 - days,
                                              to: Calendar.current.startOfDay(for: now)) ?? now
            let samples = try await health.samples(of: metric, since: start, limit: 200)
            guard !samples.isEmpty else {
                let none = "No \(metric.name) is recorded in Apple Health in the last \(Self.span(days))."
                guard let latest = try await health.latestSample(of: metric), let text = reading(latest, of: metric)
                else { return none }
                return "\(none) The most recent is \(text) on "
                    + "\(latest.startDate.formatted(date: .abbreviated, time: .omitted))."
            }
            return readings(of: metric, samples: samples, days: days)
        } catch {
            return "Health data couldn't be read: \(error.healthMessage)"
        }
    }

    private static func span(_ days: Int) -> String { days == 1 ? "day" : "\(days) days" }

    /// Daily totals with the arithmetic done, since the model shouldn't be trusted to add or average.
    static func totalsReport(of metric: Metric, totals: [DailyTotal], option: UnitOption, goal: Double?,
                             now: Date = .now) -> (summary: String, report: AssistantReport?) {
        let recorded = totals.filter(\.hasRecordedData)
        guard !recorded.isEmpty else {
            return ("No \(metric.name) is recorded in Apple Health in the last \(span(totals.count)).", nil)
        }
        let values = recorded.map { $0.value(in: option) }
        let sum = option.rounded(values.reduce(0, +))
        var summary = "\(metric.name) in the last \(span(totals.count)): recorded on \(recorded.count) "
            + "day\(recorded.count == 1 ? "" : "s"), \(option.format(sum)) in all."
        if recorded.count > 1 {
            let average = option.rounded(sum / Double(values.count))
            summary += " On those days the average is \(option.format(average)) a day, highest "
                + "\(option.format(values.max()!)), lowest \(option.format(values.min()!))."
        }
        if let today = recorded.last, Calendar.current.isDate(today.day, inSameDayAs: now), totals.count > 1 {
            summary += " Today so far: \(option.format(today.value(in: option)))."
        }
        if let goal, let kind = metric.dailyGoal {
            summary += " Daily \(kind.isLimit ? "limit" : "target"): \(option.format(goal))."
        }
        if recorded.contains(where: \.isPartial) { summary += " Some days are partial." }
        let lines = recorded.suffix(14).reversed().map { day in
            let isToday = Calendar.current.isDate(day.day, inSameDayAs: now)
            let notes = [isToday ? "Today so far" : nil, day.isPartial ? "Partial" : nil].compactMap(\.self)
            return AssistantReport.Line(
                label: day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                value: option.format(day.value(in: option)), note: notes.isEmpty ? nil : notes.joined(separator: " · "))
        }
        let report = AssistantReport(title: "\(metric.name) · Last \(span(totals.count).capitalized)",
                                     systemImage: metric.systemImage, summary: summary, lines: lines,
                                     footnote: coverageNote)
        return ("\(summary) \(seesCard)", report)
    }

    /// The newest readings, and for numbers how they moved over the period.
    private func readings(of metric: Metric, samples: [HKSample], days: Int) -> String {
        var summary = "\(metric.name) in the last \(Self.span(days)): \(samples.count) "
            + (samples.count == 1 ? "entry." : "entries.")
        if let newest = samples.first, let text = reading(newest, of: metric) {
            summary += " Latest: \(text) on \(newest.startDate.formatted(date: .abbreviated, time: .omitted))."
        }
        if let option = health.unitOption(for: metric), samples.count > 1 {
            let values = samples.compactMap { ($0 as? HKQuantitySample).map { option.displayValue(from: $0.quantity) } }
            if values.count == samples.count, let newest = values.first, let oldest = values.last {
                let average = option.rounded(values.reduce(0, +) / Double(values.count))
                let change = option.rounded(newest - oldest)
                let moved = change == 0 ? "No change" : "\(change > 0 ? "Up" : "Down") \(option.format(abs(change)))"
                summary += " Average \(option.format(average)), highest \(option.format(values.max()!)), lowest "
                    + "\(option.format(values.min()!)). \(moved) from the first entry to the latest."
            }
        }
        let lines = samples.prefix(10).compactMap { sample in
            reading(sample, of: metric).map {
                AssistantReport.Line(label: sample.startDate.formatted(date: .abbreviated, time: .shortened), value: $0)
            }
        }
        show(AssistantReport(title: "\(metric.name) · Last \(Self.span(days).capitalized)",
                             systemImage: metric.systemImage, summary: summary, lines: lines,
                             footnote: samples.count > lines.count ? "Showing the latest \(lines.count) of \(samples.count)." : nil))
        return "\(summary) \(Self.seesCard)"
    }

    /// How one sample reads, from any app: "182.4 lb", "120/80 mmHg" or "Moderate".
    private func reading(_ sample: HKSample, of metric: Metric) -> String? {
        switch sample {
        case let quantity as HKQuantitySample:
            health.unitOption(for: metric).map { $0.format($0.displayValue(from: quantity.quantity)) }
        case let correlation as HKCorrelation:
            health.bloodPressureValues(correlation).map { "\(Int($0.systolic))/\(Int($0.diastolic)) mmHg" }
        case let category as HKCategorySample:
            metric.summary(of: category)
        default:
            nil
        }
    }
}
