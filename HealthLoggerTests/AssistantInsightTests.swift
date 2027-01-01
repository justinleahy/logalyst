import Foundation
import HealthKit
import Testing
@testable import HealthLogger

@MainActor
struct AssistantInsightTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func dateRangesUseInclusiveCalendarDays() throws {
        let now = date(2027, 1, 5, 17)
        for spelling in ["December 1 through December 15", "Dec 1–15, 2026", "2026-12-01 to 2026-12-15"] {
            let range = try #require(try AssistantDates.range("Show my weight from " + spelling, now: now, calendar: calendar))
            #expect(range.days == 15)
            #expect(range.start(now: now, calendar: calendar) == date(2026, 12, 1))
            #expect(range.end(now: now, calendar: calendar) == date(2026, 12, 16))
        }
        let nearNewYear = try #require(try AssistantDates.range("Dec 30 through Jan 4", now: now, calendar: calendar))
        #expect(nearNewYear.days == 6)
        let transition = try #require(try AssistantDates.range("March 7 to March 9, 2026", now: now, calendar: calendar))
        #expect(transition.days == 3)
        #expect(transition.end(now: now, calendar: calendar).timeIntervalSince(transition.start()) == 71 * 3600)
        for invalid in ["Feb 30", "Oct 9 to Oct 1", "2026-13-04", "2026-01-01 through 2027-01-03", "2027-01-22"] {
            #expect(throws: AssistantRequestError.self) { try AssistantDates.range(invalid, now: now, calendar: calendar) }
        }
    }

    @Test func timestampsAreLocalAndUnambiguous() throws {
        let now = date(2027, 1, 5, 17)
        #expect(try AssistantDates.timestamp("Yesterday at 9 AM", now: now, calendar: calendar) == date(2027, 1, 4, 9))
        #expect(try AssistantDates.timestamp("two days ago at 9 AM", now: now, calendar: calendar) == date(2027, 1, 3, 9))
        #expect(try AssistantDates.timestamp("last Tuesday at 10:00", now: now, calendar: calendar) == date(2026, 12, 29, 10))
        #expect(try AssistantDates.timestamp("120/80 at noon", now: now, calendar: calendar) == date(2027, 1, 5, 12))
        #expect(try AssistantDates.timestamp("2 hours ago", now: now, calendar: calendar) == date(2027, 1, 5, 15))
        #expect(try AssistantDates.timestamp("Log 1 liter of water", now: now, calendar: calendar) == nil)
        #expect(try AssistantDates.duration("a headache for 1 hour 30 minutes") == 5400)
        #expect(try AssistantDates.duration("logged two hours ago") == nil)
        for bad in ["tomorrow", "at 9", "today at 23:25", "at 13 pm", "at 11:63", "at 9 AM and 2 PM",
                    "yesterday at 2:30 AM on 2026-03-08"] {
            #expect(throws: AssistantRequestError.self) { try AssistantDates.timestamp(bad, now: now, calendar: calendar) }
        }
    }

    @Test func differentPeriodsNeverOverlap() throws {
        let now = date(2027, 1, 5, 17)
        let (last, current) = try AssistantActions.comparisonPeriods(AssistantCommand.comparePeriods.example, now: now, calendar: calendar)
        #expect(last.start(now: now, calendar: calendar) == date(2026, 12, 28))
        #expect(last.end(now: now, calendar: calendar) == date(2027, 1, 4))
        #expect(current.start(now: now, calendar: calendar) == date(2027, 1, 4))
        #expect(current.end(now: now, calendar: calendar) == date(2027, 1, 6))
        let (prior, recent) = try AssistantActions.comparisonPeriods("Compare the past 10 days", now: now, calendar: calendar)
        #expect(prior.days == 10 && recent.days == 10)
        #expect(prior.end(now: now, calendar: calendar) == recent.start(now: now, calendar: calendar))
        let (december, january) = try AssistantActions.comparisonPeriods(
            "Compare steps Jan 1–4 2027 vs Dec 10–14 2026", now: now, calendar: calendar)
        #expect(december.start() == date(2026, 12, 10) && december.days == 5)
        #expect(january.start() == date(2027, 1, 1) && january.days == 4)
        let (first, second) = try AssistantActions.comparisonPeriods(
            "How does my sleep on Dec 1 compare to Dec 3?", now: now, calendar: calendar)
        #expect(first.start() == date(2026, 12, 1) && first.days == 1)
        #expect(second.start() == date(2026, 12, 3) && second.days == 1)
        let (early, late) = try AssistantActions.comparisonPeriods(
            "Compare water Dec 1 to Dec 7 with Dec 8 to Dec 14", now: now, calendar: calendar)
        #expect(early.start() == date(2026, 12, 1) && late.start() == date(2026, 12, 8))
        #expect(early.days == 7 && late.days == 7)
    }

    @Test func pairedComparisonsExcludeMissingPartialAndOverlappingSubjects() throws {
        #expect(AssistantActions.subjects(in: AssistantCommand.compareMetrics.example).map(\.name) == ["Sleep", "Caffeine"])
        #expect(AssistantActions.subjects(in: "Compare steps and resting heart rate").map(\.name) == ["Steps", "Resting Heart Rate"])
        func days(_ amounts: [Double], offset: Int = 0) -> [AssistantDayValue] {
            amounts.enumerated().map { AssistantDayValue(day: date(2026, 3, 6 + offset + $0.offset), value: $0.element) }
        }
        let caffeine = AssistantSeries(name: "Caffeine", symbol: "cup", unit: nil, days: days([10, 100, 10, 100, 30]))
        var nights = days([8, 5, 8, 7, 10].map { Double($0 * 3600) }, offset: 1)
        nights[4].isPartial = true
        let sleep = AssistantSeries(name: "Sleep", symbol: "bed", unit: nil, days: nights, isSleep: true)
        #expect(try #require(sleep.average) == 25200.0)
        let rows = try sleep.comparison(with: caffeine, calendar: calendar)
        #expect(rows.map(\.label) == ["10", "100"])
        #expect(rows.map(\.value) == [AssistantActions.duration(8 * 3600), AssistantActions.duration(6 * 3600)])
        let tied = AssistantSeries(name: "Same", symbol: "", unit: nil, days: days([1, 1, 1, 1]))
        #expect(throws: AssistantRequestError.self) { try sleep.comparison(with: tied, calendar: calendar) }
        nights[2].isPartial = true
        let sparse = AssistantSeries(name: "Sleep", symbol: "bed", unit: nil, days: nights, isSleep: true)
        #expect(throws: AssistantRequestError.self) { try sparse.comparison(with: caffeine, calendar: calendar) }
    }

    @Test func countsTargetsAndLimitsWithMissingDays() throws {
        let now = date(2026, 5, 18, 12)
        let water = Metric.water
        let ml = try #require(water.unitOptions.first)
        let caffeine = try #require(Metric.metric(id: "dietaryCaffeine"))
        let mg = try #require(caffeine.unitOptions.first)
        func totals(_ unit: UnitOption) -> [DailyTotal] {
            [DailyTotal(day: date(2026, 5, 14), sum: nil),
             DailyTotal(day: date(2026, 5, 15), sum: unit.quantity(fromDisplay: 130)),
             DailyTotal(day: date(2026, 5, 16), sum: unit.quantity(fromDisplay: 100)),
             DailyTotal(day: date(2026, 5, 17), sum: unit.quantity(fromDisplay: 150), missingIngredientCount: 1),
             DailyTotal(day: date(2026, 5, 18), sum: unit.quantity(fromDisplay: 90))]
        }
        let target = AssistantActions.consistency(metric: water, unit: ml, goal: 100, totals: totals(ml),
                                                  period: AssistantPeriod(days: 5), now: now)
        #expect(target.lines.first?.value == "2 of 3 days")
        #expect(target.lines.last?.value == "2 days")
        let limit = AssistantActions.consistency(metric: caffeine, unit: mg, goal: 100, totals: totals(mg),
                                                 period: AssistantPeriod(days: 5), now: now)
        #expect(limit.lines.first?.value == "1 of 2 days")
        #expect(limit.lines.last?.note == "1 partial")
    }
}
