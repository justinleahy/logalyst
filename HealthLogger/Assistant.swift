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

    private static let periodLengths: [String: Int] = ["day": 1, "days": 1, "week": 7, "weeks": 7, "month": 30,
                                                       "months": 30, "year": 365, "years": 365]

    /// The period someone named: "this week", "the last 3 months", "this year", "yesterday" or "today". Nil if
    /// they didn't name one.
    static func period(in text: String, now: Date = .now) -> AssistantPeriod? {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        for (index, word) in words.enumerated().dropFirst() {
            guard let length = periodLengths[word] else { continue }
            let before = words[index - 1]
            if let count = Double(before) ?? numberWords[before], count >= 1 {
                return AssistantPeriod(days: Int(min(count * Double(length), 1000)))
            }
        }
        if let year = words.firstIndex(where: { ["year", "yearly", "annual"].contains($0) }) {
            // "The last year" is twelve months back. "This year" and "for the year" start on January 1.
            if year > 0, ["last", "past", "previous", "a"].contains(words[year - 1]) {
                return AssistantPeriod(days: 365)
            }
            return AssistantPeriod(days: Calendar.current.ordinality(of: .day, in: .year, for: now) ?? 365,
                                   isYearToDate: true)
        }
        let said = Set(words)
        if said.contains("ytd") {
            return AssistantPeriod(days: Calendar.current.ordinality(of: .day, in: .year, for: now) ?? 365,
                                   isYearToDate: true)
        }
        if !said.isDisjoint(with: ["month", "monthly"]) { return AssistantPeriod(days: 30) }
        if !said.isDisjoint(with: ["week", "weekly", "lately", "recently"]) { return AssistantPeriod(days: 7) }
        if said.contains("yesterday") { return AssistantPeriod(days: 2) }
        if !said.isDisjoint(with: ["today", "tonight"]) { return AssistantPeriod(days: 1) }
        return nil
    }

    /// How far back a question looks, or today if it doesn't say.
    static func days(in text: String) -> Int {
        period(in: text)?.days ?? 1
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

    /// Something to tell the user in the app's own words, without a card: that nothing is recorded, or that
    /// something can't be read.
    static func notice(_ text: String) -> AssistantReport {
        AssistantReport(title: "", systemImage: "", summary: text, lines: [])
    }

    var isNotice: Bool { lines.isEmpty }
}

/// One day's value in a report: a total, or for sleep how long.
struct AssistantDayValue {
    var day: Date
    var value: Double
    var isPartial = false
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
                guard case .one(let reading) = AssistantLookup.best(name, among: HealthReading.all, terms: \.terms)
                else { return "Logalyst has nothing called \"\(name)\" to log as a number. Nothing was prepared." }
                if let userText, AssistantLookup.isQuestion(userText) {
                    return await history(metric: reading.name, days: 1)
                }
                return tell("\(reading.name) is read from Apple Health, not logged in Logalyst, so nothing was "
                    + "prepared. You can ask me how much is recorded.")
            }
        }
        if let userText, AssistantLookup.numbers(in: userText).isEmpty {
            // The model sometimes tries to log a question like "how much caffeine have I had". Answer it instead.
            if AssistantLookup.isQuestion(userText) {
                return await history(metric: metric.name, days: 1)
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

    /// Something the assistant can read: a metric Logalyst logs, or other Health data like steps.
    private enum Subject {
        case logged(Metric)
        case health(HealthReading)

        var name: String {
            switch self {
            case .logged(let metric): metric.name
            case .health(let reading): reading.name
            }
        }

        var terms: [String] {
            switch self {
            case .logged(let metric): AssistantActions.terms(metric)
            case .health(let reading): reading.terms
            }
        }

        static let all = Metric.all.map(Subject.logged) + HealthReading.all.map(Subject.health)
    }

    /// The user's latest message, which says what period they mean.
    private var latestMessage: String? {
        userText?.split(separator: "\n").last.map(String.init)
    }

    /// Tells the user something in the app's words, so it doesn't depend on how the model relays it.
    private func tell(_ text: String) -> String {
        show(.notice(text))
        return text
    }

    private static let accessHint = "To check what Logalyst may read, open the Health app, tap your profile "
        + "picture, then Apps › Logalyst."

    /// A metric or other Health data over a period: daily totals for what adds up, like water or steps, daily
    /// averages for what's measured all day, like heart rate, or the readings themselves for the rest. The period
    /// is the one the user named, if they did, since the model often gets it wrong.
    func history(metric name: String, days: Int, now: Date = .now) async -> String {
        let period = latestMessage.flatMap { AssistantLookup.period(in: $0, now: now) } ?? AssistantPeriod(days: days)
        var match = AssistantLookup.best(name, among: Subject.all, terms: \.terms)
        if case .none = match, let latestMessage {
            // The model may have reworded it. What the user wrote may still name something.
            match = AssistantLookup.best(latestMessage, among: Subject.all, terms: \.terms)
        }
        do {
            switch match {
            case .one(.logged(let metric)):
                return try await history(of: metric, period: period, now: now)
            case .one(.health(let reading)):
                return try await history(of: reading, period: period, now: now)
            case .several(let matches):
                let names = matches.map(\.name).formatted(.list(type: .or))
                return "\"\(name)\" could be \(names). Ask the user which one."
            case .none:
                return tell("Logalyst can't read \"\(name)\" from Apple Health. Besides what you log here, it can "
                    + "read \(HealthReading.list).")
            }
        } catch {
            return tell("Health data couldn't be read: \(error.healthMessage)")
        }
    }

    private func history(of metric: Metric, period: AssistantPeriod, now: Date) async throws -> String {
        if case .quantity(let id, _) = metric.kind, HKQuantityType(id).aggregationStyle == .cumulative,
           let option = health.unitOption(for: metric) {
            let totals = try await health.dailyTotals(for: metric, days: period.days)
            let result = Self.totalsReport(of: metric, totals: totals, option: option,
                                           goal: goals.goal(for: metric, in: option), period: period, now: now)
            return shown(result)
        }
        let samples = try await health.samples(of: metric, since: period.start(now: now), limit: 1000)
        guard !samples.isEmpty else {
            let none = "No \(metric.name) is recorded in Apple Health \(period.phrase)."
            guard let latest = try await health.latestSample(of: metric), let text = reading(latest, of: metric)
            else { return tell(none) }
            return tell("\(none) The most recent is \(text) on "
                + "\(latest.startDate.formatted(date: .abbreviated, time: .omitted)).")
        }
        return readings(of: metric, samples: samples, period: period)
    }

    /// Health data Logalyst doesn't log. Health asks for permission the first time, and never says whether it
    /// was given, so nothing recorded and not allowed look the same.
    private func history(of reading: HealthReading, period: AssistantPeriod, now: Date) async throws -> String {
        try await health.requestReadAuthorization(for: HealthReading.readTypes)
        let calendar = Calendar.current
        let start = period.start(now: now, calendar: calendar)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        var result: (summary: String, report: AssistantReport?)
        switch reading.kind {
        case .total(let id):
            guard let option = reading.option else { return "" }
            let days = try await health.statistics(of: id, from: start, to: end, every: DateComponents(day: 1))
                .map { AssistantDayValue(day: $0.start, value: option.displayValue(from: $0.value)) }
            result = Self.dailyReport(name: reading.name, systemImage: reading.systemImage, days: days, period: period,
                                      format: option.format, round: option.rounded,
                                      footnote: Self.sourcesNote(for: period), now: now)
        case .measurement(let id):
            guard let option = reading.option else { return "" }
            // One bucket for the whole period gives the true average, which the average of daily averages isn't.
            let overall = try await health.statistics(of: id, from: start, to: end,
                                                      every: DateComponents(day: period.days)).first
            let byMonth = period.isListedByMonth
            let anchor = byMonth ? calendar.dateInterval(of: .month, for: start)?.start ?? start : start
            let buckets = try await health.statistics(of: id, from: anchor, to: end,
                                                      every: byMonth ? DateComponents(month: 1) : DateComponents(day: 1))
            result = Self.measurementReport(name: reading.name, systemImage: reading.systemImage, overall: overall,
                                            buckets: buckets, byMonth: byMonth, option: option, period: period)
            if period.days > 30 {
                result.report?.footnote? += " Only as far back as you've let Logalyst read."
            }
        case .sleep:
            let intervals = try await health.sleepIntervals(from: start.addingTimeInterval(-Self.nightShift), to: now)
            let nights = Self.sleepNights(intervals, calendar: calendar).filter { $0.day >= start }
            result = Self.dailyReport(name: reading.name, systemImage: reading.systemImage, days: nights,
                                      period: period, adds: false, noun: "night", format: Self.duration,
                                      footnote: "Time asleep recorded in Health, counted on the day you woke up."
                                          + (period.days > 30 ? " Only as far back as you've let Logalyst read." : ""),
                                      now: now)
        }
        guard result.report != nil else {
            return tell("No \(reading.name.lowercased()) data came back from Apple Health \(period.phrase). Either "
                + "none is recorded, or Logalyst isn't allowed to read it. \(Self.accessHint)")
        }
        return shown(result)
    }

    private func shown(_ result: (summary: String, report: AssistantReport?)) -> String {
        show(result.report ?? .notice(result.summary))
        return result.summary
    }

    private static let sourcesNote = "Read from Apple Health, from every app and device."

    /// Health lets someone share only the last 30 days with an app, and doesn't say which they chose.
    private static func sourcesNote(for period: AssistantPeriod) -> String {
        period.days > 30 ? "\(sourcesNote) Only as far back as you've let Logalyst read." : sourcesNote
    }

    /// Daily totals of a logged metric, with its goal.
    static func totalsReport(of metric: Metric, totals: [DailyTotal], option: UnitOption, goal: Double?,
                             period: AssistantPeriod? = nil, now: Date = .now) -> (summary: String, report: AssistantReport?) {
        let days = totals.filter(\.hasRecordedData).map {
            AssistantDayValue(day: $0.day, value: $0.value(in: option), isPartial: $0.isPartial)
        }
        let target = goal.flatMap { goal in
            metric.dailyGoal.map { "Daily \($0.isLimit ? "limit" : "target"): \(option.format(goal))." }
        }
        return dailyReport(name: metric.name, systemImage: metric.systemImage, days: days,
                           period: period ?? AssistantPeriod(days: totals.count), format: option.format,
                           round: option.rounded, goal: target, footnote: coverageNote, now: now)
    }

    /// One value a day with the arithmetic done, since the model shouldn't be trusted to add or average. `days`
    /// holds only days with something recorded, oldest first. `adds` is false for sleep, where a total over the
    /// period says little and the average a night is the answer.
    static func dailyReport(name: String, systemImage: String, days: [AssistantDayValue], period: AssistantPeriod,
                            adds: Bool = true, noun: String = "day", format: (Double) -> String,
                            round: (Double) -> Double = { $0 }, goal: String? = nil, footnote: String?,
                            now: Date = .now) -> (summary: String, report: AssistantReport?) {
        guard !days.isEmpty else { return ("No \(name) is recorded in Apple Health \(period.phrase).", nil) }
        let calendar = Calendar.current
        let values = days.map(\.value)
        let sum = round(values.reduce(0, +))
        var summary = "\(name) \(period.phrase): recorded on \(days.count) \(noun)\(days.count == 1 ? "" : "s")"
            + (adds ? ", \(format(sum)) in all." : ".")
        if days.count > 1 {
            let average = round(sum / Double(values.count))
            summary += " On those \(noun)s the average is \(format(average)) a \(noun), "
                + "\(adds ? "highest" : "longest") \(format(values.max()!)), "
                + "\(adds ? "lowest" : "shortest") \(format(values.min()!))."
        } else if !adds {
            summary += " It was \(format(values[0]))."
        }
        if adds, let today = days.last, calendar.isDate(today.day, inSameDayAs: now), period.days > 1 {
            summary += " Today so far: \(format(today.value))."
        }
        if let goal { summary += " \(goal)" }
        if days.contains(where: \.isPartial) { summary += " Some days are partial." }
        let lines: [AssistantReport.Line]
        if period.isListedByMonth {
            let months = Dictionary(grouping: days) { calendar.dateInterval(of: .month, for: $0.day)?.start ?? $0.day }
            lines = months.keys.sorted().reversed().map { month in
                let values = months[month]!.map(\.value)
                let total = values.reduce(0, +)
                let average = format(round(total / Double(values.count)))
                let count = "\(values.count) \(noun)\(values.count == 1 ? "" : "s")"
                return AssistantReport.Line(label: month.formatted(.dateTime.month(.abbreviated).year()),
                                            value: adds ? format(round(total)) : average,
                                            note: adds ? "\(count) · \(average) a \(noun)" : count)
            }
        } else {
            lines = days.suffix(14).reversed().map { day in
                let isToday = adds && calendar.isDate(day.day, inSameDayAs: now)
                let notes = [isToday ? "Today so far" : nil, day.isPartial ? "Partial" : nil].compactMap(\.self)
                return AssistantReport.Line(
                    label: day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                    value: format(day.value), note: notes.isEmpty ? nil : notes.joined(separator: " · "))
            }
        }
        let report = AssistantReport(title: "\(name) · \(period.title)", systemImage: systemImage, summary: summary,
                                     lines: lines, footnote: footnote)
        return ("\(summary) \(seesCard)", report)
    }

    /// Something measured all day, like heart rate: the average, lowest and highest over the period, then by day
    /// or by month.
    static func measurementReport(name: String, systemImage: String, overall: PeriodStatistics?,
                                  buckets: [PeriodStatistics], byMonth: Bool, option: UnitOption,
                                  period: AssistantPeriod) -> (summary: String, report: AssistantReport?) {
        guard let overall, !buckets.isEmpty else {
            return ("No \(name) is recorded in Apple Health \(period.phrase).", nil)
        }
        func text(_ quantity: HKQuantity) -> String { option.format(option.rounded(option.displayValue(from: quantity))) }
        func number(_ quantity: HKQuantity) -> String {
            option.formatNumber(option.rounded(option.displayValue(from: quantity)))
        }
        var summary = "\(name) \(period.phrase): average \(text(overall.value))"
        if let lowest = overall.lowest, let highest = overall.highest {
            summary += ", lowest \(text(lowest)), highest \(text(highest))"
        }
        summary += "."
        if !byMonth {
            summary += " Recorded on \(buckets.count) day\(buckets.count == 1 ? "" : "s")."
        }
        let lines = buckets.suffix(14).reversed().map { bucket in
            let label = byMonth ? bucket.start.formatted(.dateTime.month(.abbreviated).year())
                : bucket.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            var range: String?
            if let lowest = bucket.lowest, let highest = bucket.highest, number(lowest) != number(highest) {
                range = "\(number(lowest))–\(number(highest))"
            }
            return AssistantReport.Line(label: label, value: text(bucket.value), note: range)
        }
        let report = AssistantReport(title: "\(name) · \(period.title)", systemImage: systemImage, summary: summary,
                                     lines: lines,
                                     footnote: "\(byMonth ? "Monthly" : "Daily") averages with the range. \(sourcesNote)")
        return ("\(summary) \(seesCard)", report)
    }

    /// A night is counted on the day it ends, and the day turns over at 6 PM so a night broken by time awake
    /// around midnight stays one night.
    private static let nightShift: TimeInterval = 6 * 3600

    /// Time asleep each night in seconds, oldest first. Stretches from different sources overlap (a watch and a
    /// phone both record the same night), so they're merged before they're added up.
    static func sleepNights(_ intervals: [DateInterval], calendar: Calendar = .current) -> [AssistantDayValue] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        var nights: [Date: TimeInterval] = [:]
        for interval in merged {
            nights[calendar.startOfDay(for: interval.end.addingTimeInterval(nightShift)), default: 0] += interval.duration
        }
        return nights.keys.sorted().map { AssistantDayValue(day: $0, value: nights[$0]!) }
    }

    /// "7h 12m".
    static func duration(_ seconds: Double) -> String {
        Duration.seconds((seconds / 60).rounded() * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    /// The newest readings, and for numbers how they moved over the period.
    private func readings(of metric: Metric, samples: [HKSample], period: AssistantPeriod) -> String {
        var summary = "\(metric.name) \(period.phrase): \(samples.count) "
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
        show(AssistantReport(title: "\(metric.name) · \(period.title)",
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
