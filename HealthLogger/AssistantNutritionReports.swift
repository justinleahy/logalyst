import Foundation
import HealthKit

extension AssistantActions {
    private func target(_ text: String) throws -> (Metric, UnitOption, Double) {
        let metric = try quantityMetric(text)
        guard let unit = health.unitOption(for: metric), let goal = goals.goal(for: metric, in: unit) else {
            throw AssistantRequestError("There isn't a daily target or limit for \(metric.name).")
        }
        return (metric, unit, goal)
    }

    func goalProgress(_ text: String) async throws {
        if text.lowercased().contains(#/\b(?:macros|macronutrients)\b/#) {
            let balances = try await macroBalances()
            let summary = balances.contains { $0.remaining != nil }
                ? "Here’s how today’s recorded macros compare with your goals."
                : "I don’t have complete macro totals for today."
            show(AssistantReport(title: "Today’s macros", systemImage: "target", summary: summary,
                                 lines: balances.map(\.line), footnote: Self.coverageNote))
            return
        }
        let (metric, unit, goal) = try target(text)
        let day = try await health.dailyTotals(for: metric, days: 1).last
        let isLimit = metric.dailyGoal?.isLimit == true
        let goalName = isLimit ? "limit" : "target"
        var lines = [AssistantReport.Line(label: "Daily \(goalName)", value: unit.format(goal))]
        let summary: String
        if let day, day.hasRecordedData {
            let value = day.value(in: unit)
            let distance = unit.rounded(goal - value)
            lines.append(AssistantReport.Line(label: "Recorded today", value: unit.format(value),
                                              note: day.isPartial ? day.coverageText : nil))
            if day.isPartial {
                summary = "Today's \(metric.name.lowercased()) total is partial. I can't give an exact amount remaining."
            } else if distance < 0 {
                summary = "Recorded \(metric.name.lowercased()) is \(unit.format(-distance)) over your \(goalName)."
            } else if distance == 0 {
                summary = "Recorded \(metric.name.lowercased()) matches your daily \(goalName)."
            } else {
                summary = "\(unit.format(distance)) between your recorded \(metric.name.lowercased()) and your daily \(goalName)."
            }
        } else {
            summary = "No \(metric.name.lowercased()) total is available for today."
        }
        show(AssistantReport(title: metric.name, systemImage: metric.systemImage, summary: summary,
                             lines: lines, footnote: Self.coverageNote))
    }

    static func consistency(metric: Metric, unit: UnitOption, goal: Double, totals: [DailyTotal],
                            period: AssistantPeriod, now: Date = .now) -> AssistantReport {
        let limit = metric.dailyGoal?.isLimit == true
        let partial = totals.filter(\.isPartial).count
        let known = totals.filter { $0.hasRecordedData && !$0.isPartial }
        // An ongoing day below a limit cannot be counted as a day that stayed within it.
        let eligible = known.filter { !limit || !Calendar.current.isDate($0.day, inSameDayAs: now) }
        let met = eligible.filter { limit ? $0.value(in: unit) <= goal : $0.value(in: unit) >= goal }.count
        let label = limit ? "Within limit" : "Target reached"
        let lines = [
            AssistantReport.Line(label: label, value: "\(met) of \(eligible.count) days"),
            AssistantReport.Line(label: "Current daily \(limit ? "limit" : "target")", value: unit.format(goal)),
            AssistantReport.Line(label: "Missing or partial", value: "\(max(0, period.days - known.count)) days",
                                 note: partial > 0 ? "\(partial) partial" : nil),
        ]
        let summary = eligible.isEmpty ? "There are no comparable days with recorded \(metric.name.lowercased())."
            : "\(label) on \(met) of \(eligible.count) comparable days."
        return AssistantReport(title: "\(metric.name) · \(period.title)", systemImage: "target", summary: summary,
                               lines: lines, footnote: "Uses today's goal for the whole period. Missing and partial days are excluded."
                                    + (limit ? " Today's limit is still in progress." : "") + " " + coverageNote)
    }

    func goalConsistency(_ text: String) async throws {
        let (metric, unit, goal) = try target(text)
        let period = try AssistantDates.range(text) ?? AssistantPeriod(days: 30)
        let days = try await health.dailyTotals(for: metric, days: period.days, endingBefore: period.end())
        show(Self.consistency(metric: metric, unit: unit, goal: goal, totals: days, period: period))
    }

    /// Food entries are correlations. Only the parent has Logalyst's entry marker, so direct
    /// nutrient entries and a food's own nutrients are counted exactly once here.
    func nutrientBreakdown(_ text: String) async throws {
        let metric = try quantityMetric(text)
        guard metric.category == .intake, let unit = health.unitOption(for: metric) else {
            throw AssistantRequestError("Choose an intake metric like protein, sodium or calories.")
        }
        let period = try AssistantDates.range(text) ?? AssistantPeriod(days: 1)
        let start = period.start(), end = period.end()
        let entries = try await health.recentEntries(of: [metric], includingFoods: FoodNutrient.metrics.contains(metric),
                                                     since: start, before: end, limit: nil)
        var amounts: [String: Double] = [:]
        var incomplete = Set<String>()
        for entry in entries where entry.date >= start && entry.date < end {
            if let food = entry.food {
                let name = [food.brand, food.name].filter { !$0.isEmpty }.joined(separator: " ")
                let coverage = food.coverage(of: metric.id)
                if let value = food.knownAmount(of: metric.id) { amounts[name, default: 0] += value }
                if coverage.missing > 0 || coverage.isUncertain { incomplete.insert(name) }
            } else if let sample = entry.sample as? HKQuantitySample {
                amounts["Logged directly", default: 0] += unit.displayValue(from: sample.quantity)
            }
        }
        guard !amounts.isEmpty else {
            throw AssistantRequestError("No known \(metric.name.lowercased()) amounts in Logalyst for this period.")
        }
        let ordered = amounts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        let lines = ordered.prefix(12).map { name, value in
            AssistantReport.Line(label: name, value: unit.format(value), note: incomplete.contains(name) ? "Partial or uncertain" : nil)
        }
        let subtotal = unit.format(amounts.values.reduce(0, +))
        var note = "Up to 12 sources from Logalyst. Other apps aren't included."
        if !incomplete.isEmpty { note += " \(incomplete.count) foods have missing or uncertain nutrition." }
        show(AssistantReport(title: "\(metric.name) · \(period.title)", systemImage: "list.number",
                             summary: "Known \(metric.name.lowercased()) subtotal in Logalyst is \(subtotal).",
                             lines: lines, footnote: note))
    }
}
