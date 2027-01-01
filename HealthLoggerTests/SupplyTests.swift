import Foundation
import SwiftData
import Testing
@testable import HealthLogger

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

/// Noon, June 15, 2027, so nothing here depends on when or where it's run.
private let now = date(2027, 6, 15, 12)

private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

private func refill(_ days: Double, _ amount: Double, cost: Double? = nil) -> SupplyEvent {
    SupplyEvent(kind: .refill, date: daysAgo(days), amount: amount, cost: cost)
}

private func use(_ days: Double, _ amount: Double) -> SupplyEvent {
    SupplyEvent(kind: .use, date: daysAgo(days), amount: amount)
}

private func count(_ days: Double, _ amount: Double) -> SupplyEvent {
    SupplyEvent(kind: .count, date: daysAgo(days), amount: amount)
}

private func forecast(_ events: [SupplyEvent], tracksUse: Bool = true) -> SupplyForecast {
    SupplyForecast(events: events, tracksUse: tracksUse, now: now, calendar: utc)
}

/// Whether two numbers match, apart from floating-point noise.
private func isClose(_ value: Double?, _ expected: Double) -> Bool {
    value.map { abs($0 - expected) < 1e-6 } ?? false
}

private func daysLeft(_ forecast: SupplyForecast) -> Double? {
    forecast.runsOut.map { $0.timeIntervalSince(now) / 86_400 }
}

/// Predictions when each use is logged.
@MainActor
struct SupplyUseForecastTests {
    @Test func predictsFromLoggedUses() {
        // 20 of 40 used in 10 days: 2 a day, so the other 20 last 10 more.
        let result = forecast([refill(10, 40), use(6, 8), use(1, 12)])
        #expect(isClose(result.onHand, 20))
        #expect(isClose(result.dailyUse, 2))
        #expect(isClose(daysLeft(result), 10))
    }

    @Test func orderLoggedDoesntMatter() {
        let events = [refill(10, 40), use(6, 8), use(1, 12)]
        #expect(forecast(events.reversed()) == forecast(events))
    }

    @Test func aRefillAddsToWhatsLeft() {
        let result = forecast([refill(10, 40), use(6, 8), use(1, 12), refill(0.5, 30)])
        #expect(isClose(result.onHand, 50))
        #expect(isClose(daysLeft(result), 25))
        #expect(result.lastStocked == daysAgo(0.5))
    }

    @Test func nothingLoggedGivesNothing() {
        #expect(forecast([]) == forecast([], tracksUse: false))
        #expect(forecast([]).onHand == nil)
        #expect(forecast([]).runsOut == nil)
    }

    /// A couple of days, or a single use, says too little about a day's use.
    @Test func waitsForEnoughHistory() {
        let tooShort = [refill(2.9, 40), use(2, 5), use(1, 5)]
        let oneUse = [refill(20, 40), use(5, 5)]
        let noUses = [refill(20, 40)]
        for events in [tooShort, oneUse, noUses] {
            let result = forecast(events)
            #expect(result.onHand != nil)
            #expect(result.dailyUse == nil)
            #expect(result.runsOut == nil)
        }
    }

    @Test func predictsOnceThereAreThreeDays() {
        #expect(isClose(forecast([refill(3, 40), use(2, 3), use(1, 3)]).dailyUse, 2))
    }

    @Test func onlyTheLast90DaysSetTheRate() {
        // The 100 used before then still came out of what's left.
        let result = forecast([refill(200, 1000), use(190, 100), use(45, 90), use(10, 90)])
        #expect(isClose(result.dailyUse, 2))
        #expect(isClose(result.onHand, 720))
    }

    @Test func usingMoreThanWasLoggedRunsOutNow() {
        let result = forecast([refill(10, 5), use(5, 4), use(1, 4)])
        #expect(result.onHand == 0)
        #expect(result.runsOut == now)
        // The next refill starts from nothing, not from a debt.
        #expect(forecast([refill(10, 5), use(5, 4), use(1, 4), refill(0, 10)]).onHand == 10)
    }

    @Test func ignoresEntriesInTheFuture() {
        let events = [refill(10, 40), use(6, 8), use(1, 12)]
        #expect(forecast(events + [use(-1, 15), refill(-2, 100, cost: 9)]) == forecast(events))
    }
}

/// Setting the amount left, which makes up for uses that weren't logged.
@MainActor
struct SupplyCountTests {
    @Test func theDifferenceCountsAsUsed() {
        let result = forecast([refill(10, 100), count(0, 80)])
        #expect(isClose(result.onHand, 80))
        #expect(isClose(result.dailyUse, 2))
        #expect(isClose(daysLeft(result), 40))
    }

    @Test func addsToLoggedUses() {
        // 10 logged and 10 not, in 10 days.
        let result = forecast([refill(10, 100), use(5, 10), count(0, 80)])
        #expect(isClose(result.dailyUse, 2))
    }

    @Test func aDifferenceIsSpreadOverTheTimeItBuiltUp() {
        // 90 went missing over 180 days, so only half of it falls in the last 90.
        #expect(isClose(forecast([refill(180, 100), count(0, 10)]).dailyUse, 0.5))
    }

    @Test func findingMoreIsntUse() {
        let result = forecast([refill(10, 20), count(1, 30)])
        #expect(result.onHand == 30)
        #expect(result.dailyUse == nil)
        #expect(result.lastStocked == daysAgo(1))
    }
}

/// Predictions when only refills are logged.
@MainActor
struct SupplyRefillForecastTests {
    @Test func takesEachRefillToLastUntilTheNext() {
        // 20 lasted 20 days, so the 20 bought on June 5 last until June 25.
        let result = forecast([refill(30, 20), refill(10, 20)], tracksUse: false)
        #expect(isClose(result.dailyUse, 1))
        #expect(result.runsOut == date(2027, 6, 25))
        #expect(isClose(result.onHand, 9.5))
    }

    @Test func aBiggerRefillLastsLonger() {
        let result = forecast([refill(30, 20), refill(10, 40)], tracksUse: false)
        #expect(result.runsOut == date(2027, 7, 15))
    }

    @Test func canBeOverdue() {
        let result = forecast([refill(50, 10), refill(40, 10)], tracksUse: false)
        #expect(result.runsOut == date(2027, 5, 16))
        #expect(result.onHand == 0)
    }

    @Test func needsRefillsOnTwoDays() {
        #expect(forecast([refill(30, 20)], tracksUse: false).runsOut == nil)
        #expect(forecast([refill(30, 10), refill(30.1, 10)], tracksUse: false).runsOut == nil)
    }

    @Test func refillsOnOneDayCountTogether() {
        let split = forecast([refill(30, 12), refill(30.1, 8), refill(10, 20)], tracksUse: false)
        #expect(split.runsOut == date(2027, 6, 25))
    }

    @Test func followsTheLastSixRefills() {
        // A long gap before them doesn't slow down the rate.
        let recent = [60.0, 50, 40, 30, 20, 10].map { refill($0, 10) }
        #expect(isClose(forecast([refill(400, 10)] + recent, tracksUse: false).dailyUse, 1))
    }

    @Test func ignoresUsesAndCounts() {
        let refills = [refill(30, 20), refill(10, 20)]
        #expect(forecast(refills + [use(5, 9), count(1, 2)], tracksUse: false)
            == forecast(refills, tracksUse: false))
    }
}

@MainActor
struct SupplyCostTests {
    @Test func costsPerUnitAndMonth() {
        // $20 for 500 g is 4¢ a gram. 10 g a day for an average month of 30.4375 days is $12.175.
        let result = forecast([refill(10, 500, cost: 20), use(5, 60), use(1, 40)])
        #expect(isClose(result.unitCost, 0.04))
        #expect(isClose(result.monthlyCost, 12.175))
    }

    @Test func usesTheLastPricePaid() {
        #expect(isClose(forecast([refill(40, 500, cost: 20), refill(10, 500, cost: 30)]).unitCost, 0.06))
        // A refill without a cost keeps the price before it.
        #expect(isClose(forecast([refill(40, 500, cost: 20), refill(10, 500)]).unitCost, 0.04))
    }

    @Test func noPriceMeansNoCost() {
        let result = forecast([refill(10, 40), use(6, 8), use(1, 12)])
        #expect(result.unitCost == nil)
        #expect(result.monthlyCost == nil)
        #expect([refill(10, 40)].unitCost(at: now) == nil)
        #expect([refill(10, 0, cost: 5)].unitCost(at: now) == nil)
    }

    @Test func aFreeRefillCostsNothing() {
        #expect([refill(10, 40, cost: 0)].unitCost(at: now) == 0)
    }

    @Test func eachUseKeepsThePriceOfItsTime() {
        let events = [refill(40, 500, cost: 20), refill(10, 500, cost: 30)]
        #expect(isClose(events.unitCost(at: daysAgo(30)), 0.04))
        #expect(isClose(events.unitCost(at: daysAgo(10)), 0.06))
        #expect(isClose(events.unitCost(at: daysAgo(5)), 0.06))
        // Before any price was logged, the first one is the best guess.
        #expect(isClose(events.unitCost(at: daysAgo(50)), 0.04))
    }

    @Test func averagesOnlyUses() {
        #expect([refill(10, 500), use(5, 12.5), use(1, 7.5), count(0, 400)].averageUse == 10)
        #expect([refill(10, 500)].averageUse == nil)
    }

    @Test func addsUpSpendingByMonth() {
        let events = [
            SupplyEvent(kind: .refill, date: date(2027, 3, 31, 23), amount: 1, cost: 99),
            SupplyEvent(kind: .refill, date: date(2027, 4, 1), amount: 1, cost: 5),
            SupplyEvent(kind: .refill, date: date(2027, 4, 30, 23), amount: 1, cost: 6),
            SupplyEvent(kind: .refill, date: date(2027, 6, 1), amount: 1, cost: 7),
            SupplyEvent(kind: .refill, date: date(2027, 6, 2), amount: 1),
            SupplyEvent(kind: .use, date: date(2027, 6, 3), amount: 1, cost: 50),
        ]
        let months = MonthlySpending.recent(3, of: events, now: now, calendar: utc)
        #expect(months.map(\.month) == [date(2027, 4, 1), date(2027, 5, 1), date(2027, 6, 1)])
        #expect(months.map(\.total) == [11, 0, 7])
    }

    @Test func spendingCrossesTheYear() {
        let months = MonthlySpending.recent(3, of: [], now: date(2027, 1, 15), calendar: utc)
        #expect(months.map(\.month) == [date(2026, 11, 1), date(2026, 12, 1), date(2027, 1, 1)])
    }
}

@MainActor
struct WeighedUseTests {
    @Test(arguments: [(560.3, 547.8, 12.5), (23.2, 8.2, 15), (0.3, 0.1, 0.2), (12.5, 0, 12.5)])
    func subtractsWithoutNoise(heavier: Double, lighter: Double, used: Double) {
        #expect(UseMethod.amount(heavier: heavier, lighter: lighter) == used)
    }

    @Test(arguments: [(547.8, 560.3), (500, 500), (nil, 8.2), (23.2, nil), (23.2, -1)] as [(Double?, Double?)])
    func rejectsReadingsThatCantBeRight(heavier: Double?, lighter: Double?) {
        #expect(UseMethod.amount(heavier: heavier, lighter: lighter) == nil)
    }
}

@MainActor
struct RefillReminderPlanTests {
    private func next(runsOut: Date, leadDays: Int = 7,
                      previous: RefillReminderPlan.Scheduled? = nil) -> Date? {
        RefillReminderPlan.next(runsOut: runsOut, leadDays: leadDays, stocked: daysAgo(20), previous: previous,
                                now: now, calendar: utc)
    }

    @Test func remindsAtNineTheChosenDaysBefore() {
        #expect(next(runsOut: date(2027, 7, 5, 15)) == date(2027, 6, 28, 9))
        #expect(next(runsOut: date(2027, 7, 5, 15), leadDays: 0) == date(2027, 7, 5, 9))
    }

    @Test func remindsTheNextMorningWhenItsAlreadyLow() {
        #expect(next(runsOut: date(2027, 6, 18)) == date(2027, 6, 16, 9))
        #expect(next(runsOut: now) == date(2027, 6, 16, 9))
    }

    @Test func remindsOncePerRefill() {
        let sent = RefillReminderPlan.Scheduled(stocked: daysAgo(20), date: daysAgo(1))
        #expect(next(runsOut: date(2027, 6, 18), previous: sent) == nil)
        // Saving it can shift the date by a fraction of a second.
        let rounded = RefillReminderPlan.Scheduled(stocked: daysAgo(20).addingTimeInterval(0.4), date: daysAgo(1))
        #expect(next(runsOut: date(2027, 6, 18), previous: rounded) == nil)
    }

    @Test func remindsAgainAfterARefill() {
        let sent = RefillReminderPlan.Scheduled(stocked: daysAgo(50), date: daysAgo(25))
        #expect(next(runsOut: date(2027, 7, 5), previous: sent) == date(2027, 6, 28, 9))
    }

    @Test func aReminderStillToComeMovesWithThePrediction() {
        let pending = RefillReminderPlan.Scheduled(stocked: daysAgo(20), date: date(2027, 6, 20, 9))
        #expect(next(runsOut: date(2027, 7, 5), previous: pending) == date(2027, 6, 28, 9))
    }
}

/// The saved supplies and their logs.
@MainActor
struct SupplyModelTests {
    private let context: ModelContext
    private let supply = Supply(name: "Soap")

    init() throws {
        context = ModelContext(try ModelContainer(
            for: Supply.self, SupplyEntry.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
        supply.unit = "g"
        context.insert(supply)
    }

    @Test func keepsWhatsLogged() throws {
        supply.log(refill(10, 500, cost: 20))
        supply.log(use(1, 12.5))
        try context.save()
        #expect(supply.entries.map(\.event) == [use(1, 12.5), refill(10, 500, cost: 20)])
    }

    @Test func deletingASupplyDeletesItsLog() throws {
        supply.log(refill(10, 500))
        supply.log(use(1, 12.5))
        try context.save()
        context.delete(supply)
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<SupplyEntry>()) == 0)
    }

    @Test func theNextWeighingStartsFromTheLast() {
        #expect(supply.lastWeight == nil)
        supply.log(refill(10, 500))
        supply.log(use(5, 12.5), weightAfter: 547.8)
        #expect(supply.lastWeight == 547.8)
        // Setting the amount left doesn't change what the container weighs.
        supply.log(count(4, 480))
        #expect(supply.lastWeight == 547.8)
        // A refill does, and so does a use that wasn't weighed.
        supply.log(refill(3, 500))
        #expect(supply.lastWeight == nil)
        supply.log(use(2, 10), weightAfter: 900)
        supply.log(use(1, 10))
        #expect(supply.lastWeight == nil)
    }

    @Test func remembersHowUsesAreMeasured() {
        #expect(supply.useMethod == .same)
        for method in [UseMethod.amount, .beforeAndAfter, .measuringDevice] {
            supply.setUse(method, amount: 5)
            #expect(supply.useMethod == method)
            #expect(supply.useAmount == 0)
        }
        supply.setUse(.same, amount: 5)
        #expect(supply.useMethod == .same)
        #expect(supply.useAmount == 5)
    }

    /// A gram can cost less than a cent, which mustn't show as free.
    @Test func showsCostsUnderACent() {
        let text = supply.format(cost: 0.004)
        #expect(text.contains(0.004.formatted(.number.precision(.significantDigits(1)))))
        #expect(supply.format(cost: 0.5) == 0.5.formatted(.currency(code: supply.currency)))
    }
}
