import Foundation
import HealthKit

/// All calculations happen in Swift, on non-missing days. Never impute zero for days without records.
struct AssistantSeries {
    let name: String
    let symbol: String
    let unit: UnitOption?
    let days: [AssistantDayValue]
    var isSleep = false

    var complete: [AssistantDayValue] { days.filter { !$0.isPartial && $0.value.isFinite } }

    func format(_ value: Double) -> String {
        if isSleep { return AssistantActions.duration(value) }
        return unit?.format(value) ?? value.formatted(.number.precision(.fractionLength(0...1)))
    }

    var average: Double? {
        let values = complete.map(\.value)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// Compare relatively low and high days without splitting tied values across both groups.
    /// Sleep goes with the day leading into that night, not the following day's intake.
    func comparison(with factor: AssistantSeries, calendar: Calendar = .current) throws -> [AssistantReport.Line] {
        let values = Dictionary(complete.map { ($0.day, $0.value) }, uniquingKeysWith: { old, _ in old })
        let pairs = factor.complete.compactMap { item -> (amount: Double, value: Double)? in
            let key = isSleep ? calendar.date(byAdding: .day, value: 1, to: item.day) : item.day
            guard let key, let value = values[key] else { return nil }
            return (item.value, value)
        }.sorted { $0.amount < $1.amount }
        guard pairs.count >= 4,
              let split = (2...pairs.count - 2).filter({ pairs[$0 - 1].amount < pairs[$0].amount })
                .min(by: { abs(2 * $0 - pairs.count) < abs(2 * $1 - pairs.count) }) else {
            throw AssistantRequestError("I need at least four paired days, with at least two in each distinct group, to compare these.")
        }
        return [pairs.prefix(split), pairs.suffix(from: split)].map { group in
            let mean = group.reduce(0) { $0 + $1.value } / Double(group.count)
            let low = factor.format(group.first!.amount), high = factor.format(group.last!.amount)
            let label = low == high ? low : "\(low) – \(high)"
            return AssistantReport.Line(label: label, value: format(mean), note: "\(group.count) days")
        }
    }
}

extension AssistantActions {
    static func subjects(in text: String) -> [Subject] {
        // Prefer whole, longer names (resting heart rate vs heart rate). "Drink more caffeine"
        // isn't a request to compare water, so avoid the generic "drink" alias here.
        let words = AssistantLookup.words(text)
        var hits: [(index: Int, length: Int, subject: Subject)] = []
        for subject in Subject.all {
            for term in subject.terms {
                let tokens = AssistantLookup.words(term)
                guard !tokens.isEmpty, tokens != ["drink"], tokens.count <= words.count else { continue }
                for i in 0...(words.count - tokens.count) {
                    let chunk = Array(words[i..<(i + tokens.count)])
                    if zip(chunk, tokens).allSatisfy({ word, token in
                        word == token || word == token + "s" || word + "s" == token
                    }) {
                        hits.append((i, tokens.count, subject))
                    }
                }
            }
        }
        var result: [(Int, Subject)] = []
        var occupied = Set<Int>()
        for hit in hits.sorted(by: { $0.length == $1.length ? $0.index < $1.index : $0.length > $1.length }) {
            let range = hit.index..<(hit.index + hit.length)
            guard occupied.isDisjoint(with: range) else { continue }
            occupied.formUnion(range)
            if !result.contains(where: { $0.1.name == hit.subject.name }) { result.append((hit.index, hit.subject)) }
        }
        return result.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private func subject(in text: String) throws -> Subject {
        guard case .one(let subject) = AssistantLookup.best(text, among: Subject.all, terms: \.terms) else {
            throw AssistantRequestError("Name one metric, like steps, weight or sleep.")
        }
        return subject
    }

    /// Convert each kind of data to a series of recorded days, using Health's own statistics for
    /// cumulative quantities and frequent measurements. Do not average pre-averaged values within a day.
    func series(_ subject: Subject, period: AssistantPeriod, now: Date = .now,
                readAccessRequested: Bool = false) async throws -> AssistantSeries {
        let start = period.start(now: now), end = period.end(now: now)
        let day = DateComponents(day: 1)
        let calendar = Calendar.current
        switch subject {
        case .logged(let metric):
            if case .quantity(let id, _) = metric.kind, let unit = health.unitOption(for: metric) {
                let days: [AssistantDayValue]
                if HKQuantityType(id).aggregationStyle == .cumulative {
                    let totals = try await health.dailyTotals(for: metric, days: period.days, endingBefore: end)
                    days = totals.filter(\.hasRecordedData).map {
                        AssistantDayValue(day: $0.day, value: $0.value(in: unit), isPartial: $0.isPartial)
                    }
                } else {
                    days = try await health.statistics(of: id, from: start, to: end, every: day).map {
                        AssistantDayValue(day: $0.start, value: unit.displayValue(from: $0.value))
                    }
                }
                return AssistantSeries(name: metric.name, symbol: metric.systemImage, unit: unit, days: days)
            }
            guard metric.kind != .bloodPressure else {
                throw AssistantRequestError("Ask for blood pressure history to see both numbers together.")
            }
            let samples = try await health.samples(of: metric, since: start, before: end, limit: nil)
            let groups = Dictionary(grouping: samples) { calendar.startOfDay(for: $0.startDate) }
            let counts = groups.keys.sorted().map { AssistantDayValue(day: $0, value: Double(groups[$0]!.count)) }
            return AssistantSeries(name: "\(metric.name) entries", symbol: metric.systemImage, unit: nil, days: counts)
        case .health(let reading):
            if !readAccessRequested { try await health.requestReadAuthorization(for: HealthReading.readTypes) }
            switch reading.kind {
            case .total(let id), .measurement(let id):
                guard let unit = reading.option else { throw AssistantRequestError("No display unit is available.") }
                let stats = try await health.statistics(of: id, from: start, to: end, every: day)
                let days = stats.map { AssistantDayValue(day: $0.start, value: unit.displayValue(from: $0.value)) }
                return AssistantSeries(name: reading.name, symbol: reading.systemImage, unit: unit, days: days)
            case .sleep:
                let intervals = try await health.sleepIntervals(from: start.addingTimeInterval(-Self.nightShift), to: min(now, end))
                let nights = Self.sleepNights(intervals).filter { $0.day >= start && $0.day < end }
                return AssistantSeries(name: reading.name, symbol: reading.systemImage, unit: nil, days: nights, isSleep: true)
            }
        }
    }

    func compareMetrics(_ text: String) async throws {
        var subjects = Self.subjects(in: text)
        guard subjects.count == 2 else {
            throw AssistantRequestError("Name two different metrics to compare, like caffeine and sleep.")
        }
        if subjects[1].name == "Sleep" { subjects.swapAt(0, 1) }
        let period = try AssistantDates.range(text) ?? AssistantPeriod(days: 30)
        let response = try await series(subjects[0], period: period)
        // Wake dates are in the requested window. Include the day before its first night and
        // exclude the last evening, whose sleep belongs to the following window.
        var factorPeriod = period
        if response.isSleep {
            factorPeriod.firstDay = Calendar.current.date(byAdding: .day, value: -1, to: period.start())
        }
        let factor = try await series(subjects[1], period: factorPeriod, readAccessRequested: response.isSleep)
        let rows = try response.comparison(with: factor)
        let timing = response.isSleep ? "Sleep is paired with the preceding day's \(factor.name.lowercased()). " : ""
        show(AssistantReport(title: "\(response.name) by \(factor.name) · \(period.title)",
                             systemImage: "chart.xyaxis.line",
                             summary: "Average \(response.name.lowercased()) on lower and higher \(factor.name.lowercased()) days.",
                             lines: rows, footnote: timing + "Only paired days with data, excluding known partial totals. "
                                + "A difference doesn't establish cause."))
    }

    static func comparisonPeriods(_ text: String, now: Date = .now, calendar: Calendar = .current) throws
        -> (AssistantPeriod, AssistantPeriod) {
        let input = text.lowercased()
        let sides = input.replacing(#/\s+(?:versus|vs\.?|compared? (?:to|with)|with)\s+/#, with: "|").split(separator: "|")
        if sides.count == 2, let first = try AssistantDates.range(String(sides[0]), now: now, calendar: calendar),
           let second = try AssistantDates.range(String(sides[1]), now: now, calendar: calendar) {
            guard first.start(now: now, calendar: calendar) != second.start(now: now, calendar: calendar) else {
                throw AssistantRequestError("Please specify two different periods to compare.")
            }
            return first.start(now: now, calendar: calendar) < second.start(now: now, calendar: calendar)
                ? (first, second) : (second, first)
        }
        for word in ["week", "month", "year"] where input.contains("this \(word)")
            && (input.contains("last \(word)") || input.contains("previous \(word)")) {
            if let current = try AssistantDates.range("this \(word)", now: now, calendar: calendar),
               let previous = try AssistantDates.range("last \(word)", now: now, calendar: calendar) {
                return (previous, current)
            }
        }
        if input.contains("today") && input.contains("yesterday"),
           let yesterday = try AssistantDates.range("yesterday", now: now, calendar: calendar) {
            return (yesterday, AssistantPeriod(days: 1))
        }
        let current = try AssistantDates.range(input, now: now, calendar: calendar) ?? AssistantPeriod(days: 7)
        let boundary = current.start(now: now, calendar: calendar)
        guard let start = calendar.date(byAdding: .day, value: -current.days, to: boundary),
              let last = calendar.date(byAdding: .day, value: -1, to: boundary) else {
            throw AssistantRequestError("Please check the comparison dates.")
        }
        return (try AssistantPeriod(start: start, through: last, calendar: calendar), current)
    }

    func comparePeriods(_ text: String) async throws {
        let subject = try subject(in: text)
        let (before, current) = try Self.comparisonPeriods(text)
        let first = try await series(subject, period: before)
        let second = try await series(subject, period: current)
        let lines = [(first, before), (second, current)].map { series, period in
            AssistantReport.Line(label: period.title, value: series.average.map(series.format) ?? "Unavailable",
                                 note: "\(series.complete.count) of \(period.days) days")
        }
        var summary = "Averages for recorded days. I couldn't calculate a difference for both periods."
        if let a = first.average, let b = second.average {
            let difference = second.format(abs(b - a))
            summary = first.format(a) == second.format(b) ? "The daily averages match at the displayed precision."
                : "\(second.name) averaged \(difference) \(b > a ? "more" : "less") per recorded day in the later period."
        }
        show(AssistantReport(title: "\(second.name) · Daily averages", systemImage: second.symbol, summary: summary,
                             lines: lines, footnote: Self.comparisonNote))
    }

    private static let comparisonNote = "Missing days and known partial totals are excluded. Today is still in progress. "
        + "Only data shared with Logalyst is available."

    func personalRecords(_ text: String) async throws {
        let subject = try subject(in: text)
        let period = try AssistantDates.range(text) ?? AssistantPeriod(days: 366)
        let lowest = text.lowercased().contains(#/\b(lowest|least|shortest|minimum|fewest)\b/#)
        // A record weight or heart rate is the extreme reading. A record step count, like
        // other cumulative measurements, is a daily sum.
        let measurement: (HKQuantityTypeIdentifier, UnitOption)?
        switch subject {
        case .health(let reading):
            if case .measurement(let id) = reading.kind, let unit = reading.option {
                try await health.requestReadAuthorization(for: HealthReading.readTypes)
                measurement = (id, unit)
            } else { measurement = nil }
        case .logged(let metric):
            if case .quantity(let id, _) = metric.kind, HKQuantityType(id).aggregationStyle != .cumulative,
               let unit = health.unitOption(for: metric) {
                measurement = (id, unit)
            } else { measurement = nil }
        }
        let values: AssistantSeries
        if let (id, unit) = measurement {
            let stats = try await health.statistics(of: id, from: period.start(), to: period.end(), every: DateComponents(day: 1))
            let records = stats.compactMap { stat -> AssistantDayValue? in
                guard let quantity = lowest ? stat.lowest : stat.highest else { return nil }
                return AssistantDayValue(day: stat.start, value: unit.displayValue(from: quantity))
            }
            values = AssistantSeries(name: subject.name, symbol: "trophy", unit: unit, days: records)
        } else {
            values = try await series(subject, period: period)
        }
        guard let record = values.complete.max(by: { lowest ? $0.value > $1.value : $0.value < $1.value }) else {
            throw AssistantRequestError("No comparable \(subject.name.lowercased()) days are available \(period.phrase).")
        }
        let line = AssistantReport.Line(label: record.day.formatted(date: .long, time: .omitted), value: values.format(record.value))
        show(AssistantReport(title: "\(values.name) · \(period.title)", systemImage: "trophy",
                             summary: "\(lowest ? "Lowest" : "Highest") recorded \(measurement == nil ? "daily value" : "reading").",
                             lines: [line], footnote: Self.comparisonNote))
    }

    func symptomPatterns(_ text: String) async throws {
        guard case .one(let metric) = AssistantLookup.best(text, among: Self.symptomMetrics, terms: Self.terms) else {
            throw AssistantRequestError("Which symptom should I count by weekday?")
        }
        // "Which day of the week" describes the grouping, not a seven-day lookback.
        let query = text.lowercased().replacing(#/days? of the week/#, with: "")
        let period = try AssistantDates.range(query) ?? AssistantPeriod(days: 90)
        let values = try await series(.logged(metric), period: period)
        guard !values.days.isEmpty else { throw AssistantRequestError("No \(metric.name.lowercased()) entries came back.") }
        let calendar = Calendar.current
        let groups = Dictionary(grouping: values.days) { calendar.component(.weekday, from: $0.day) }
        var rows: [(Int, Int, Int)] = []
        for (weekday, days) in groups {
            let count = days.reduce(0) { $0 + Int($1.value) }
            rows.append((weekday, days.count, count))
        }
        rows.sort { left, right in
            left.1 == right.1 ? left.0 < right.0 : left.1 > right.1
        }
        let lines = rows.map { weekday, days, count in
            AssistantReport.Line(label: calendar.weekdaySymbols[weekday - 1],
                                 value: "\(days) \(days == 1 ? "day" : "days")",
                                 note: "\(count) \(count == 1 ? "entry" : "entries")")
        }
        show(AssistantReport(title: "\(metric.name) · \(period.title)", systemImage: "calendar",
                             summary: "Days with a recorded symptom, grouped by weekday.", lines: lines,
                             footnote: "Multiple logs on one day count once. Missing days don't mean you were symptom-free."))
    }

    func weeklyReport(_ text: String) async throws {
        let period = try AssistantDates.range(text) ?? AssistantPeriod(days: 7)
        let metrics = Metric.all.filter { $0.dailyGoal != nil }
        let totals = try await health.dailyNutritionTotals(for: metrics, days: period.days, endingBefore: period.end())
        var lines: [AssistantReport.Line] = []
        func append(_ values: AssistantSeries) {
            guard let mean = values.average else { return }
            lines.append(AssistantReport.Line(label: values.name, value: values.format(mean),
                                              note: "\(values.complete.count) of \(period.days) days"))
        }
        for metric in metrics {
            guard let unit = health.unitOption(for: metric) else { continue }
            let days = (totals[metric] ?? []).filter(\.hasRecordedData).map {
                AssistantDayValue(day: $0.day, value: $0.value(in: unit), isPartial: $0.isPartial)
            }
            append(AssistantSeries(name: metric.name, symbol: metric.systemImage, unit: unit, days: days))
        }
        // One permission sheet for the report. Keep the nutrition rows available if Health
        // can't provide the extra read-only types.
        var unavailable: [String] = []
        do {
            try await health.requestReadAuthorization(for: HealthReading.readTypes)
            for item in HealthReading.all where ["stepCount", "sleepAnalysis", "appleExerciseTime", "restingHeartRate"].contains(item.id) {
                try Task.checkCancellation()
                do {
                    let values = try await series(.health(item), period: period, readAccessRequested: true)
                    if values.average == nil { unavailable.append(item.name) }
                    append(values)
                } catch is CancellationError { throw CancellationError() }
                catch { unavailable.append(item.name) }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { unavailable.append("additional Apple Health data") }
        guard !lines.isEmpty else { throw AssistantRequestError("No comparable data was available \(period.phrase).") }
        var note = Self.comparisonNote
        if !unavailable.isEmpty { note += " Unavailable: \(unavailable.formatted(.list(type: .and)))." }
        show(AssistantReport(title: "Weekly report · \(period.title)", systemImage: "calendar",
                             summary: "Daily averages from Apple Health.", lines: lines, footnote: note))
    }
}
