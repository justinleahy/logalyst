import Foundation

/// Something that happened to a supply, as the forecast sees it.
struct SupplyEvent: Hashable {
    enum Kind: String, CaseIterable {
        /// More was bought.
        case refill
        /// Some was used.
        case use
        /// The amount left was checked and set, correcting any uses that weren't logged.
        case count
    }

    var kind: Kind
    var date: Date
    var amount: Double
    /// What a refill cost in total.
    var cost: Double?
}

/// How the amount of each use is entered.
enum UseMethod: String, CaseIterable {
    case same, amount, beforeAndAfter, measuringDevice

    /// What was used, from two scale readings, or nil if the first isn't heavier.
    static func amount(heavier: Double?, lighter: Double?) -> Double? {
        guard let heavier, let lighter, lighter >= 0 else { return nil }
        // Subtracting decimals leaves noise, like 12.499999999999943.
        let amount = ((heavier - lighter) * 10_000).rounded() / 10_000
        return amount > 0 ? amount : nil
    }
}

extension [SupplyEvent] {
    /// What one unit cost at a time: the price of the last refill by then, or the first one after it if the cost
    /// wasn't logged until later.
    func unitCost(at date: Date) -> Double? {
        let priced = filter { $0.kind == .refill && $0.amount > 0 && $0.cost != nil }.sorted { $0.date < $1.date }
        guard let refill = priced.last(where: { $0.date <= date }) ?? priced.first, let cost = refill.cost else {
            return nil
        }
        return cost / refill.amount
    }

    /// The average amount of a logged use.
    var averageUse: Double? {
        let uses = filter { $0.kind == .use }
        return uses.isEmpty ? nil : uses.reduce(0) { $0 + $1.amount } / Double(uses.count)
    }
}

/// How much of a supply is left, how fast it goes, what it costs and when it runs out, worked out from its log.
struct SupplyForecast: Equatable {
    /// How much is left now. An estimate when only refills are logged, and nil if there's nothing to base it on.
    private(set) var onHand: Double?
    /// Average amount used per day, once there's enough logged to tell.
    private(set) var dailyUse: Double?
    /// When it runs out at that rate. Can be in the past when only refills are logged.
    private(set) var runsOut: Date?
    /// Cost of one unit at the last price paid.
    private(set) var unitCost: Double?
    /// When a refill was last logged or the amount left was last set.
    private(set) var lastStocked: Date?

    /// How far back uses count toward the average, so it follows changes in habits.
    private static let window: TimeInterval = 90 * day
    /// Less history than this says too little about a day's use.
    private static let minimumHistory: TimeInterval = 3 * day
    /// When only refills are logged, how many of the latest count toward the average.
    private static let refillsCounted = 6
    private static let day: TimeInterval = 86_400
    private static let daysPerMonth = 365.25 / 12

    init(events: [SupplyEvent], tracksUse: Bool, now: Date = .now, calendar: Calendar = .current) {
        let events = events.filter { $0.date <= now }.sorted { $0.date < $1.date }
        let priced = events.last { $0.kind == .refill && $0.amount > 0 && $0.cost != nil }
        unitCost = priced.flatMap { refill in refill.cost.map { $0 / refill.amount } }
        lastStocked = events.last { $0.kind == .refill || (tracksUse && $0.kind == .count) }?.date
        if tracksUse {
            forecastFromUses(events, now: now)
        } else {
            forecastFromRefills(events.filter { $0.kind == .refill }, now: now, calendar: calendar)
        }
    }

    /// What a month's use costs.
    var monthlyCost: Double? {
        guard let dailyUse, let unitCost else { return nil }
        return dailyUse * Self.daysPerMonth * unitCost
    }

    /// Follows the amount left through each entry, and averages what was used over the last few months.
    private mutating func forecastFromUses(_ events: [SupplyEvent], now: Date) {
        guard let first = events.first?.date else { return }
        let start = max(first, now.addingTimeInterval(-Self.window))
        var left = 0.0
        var used = 0.0
        var uses = 0
        var counted = false
        // Uses that weren't logged happened some time since the amount left was last known.
        var known = first
        for event in events {
            switch event.kind {
            case .refill:
                left += event.amount
            case .use:
                // More can be used than was logged as bought, so this doesn't go below nothing.
                left = max(0, left - event.amount)
                if event.date >= start {
                    used += event.amount
                    uses += 1
                }
            case .count:
                let missing = left - event.amount
                let span = event.date.timeIntervalSince(known)
                if missing > 0, span > 0, event.date > start {
                    used += missing * event.date.timeIntervalSince(max(known, start)) / span
                    counted = true
                }
                left = event.amount
                known = event.date
            }
        }
        onHand = left
        let elapsed = now.timeIntervalSince(start)
        if used > 0, elapsed >= Self.minimumHistory, uses >= 2 || counted {
            dailyUse = used / (elapsed / Self.day)
        }
        if left <= 0 {
            runsOut = now
        } else if let dailyUse {
            runsOut = now.addingTimeInterval(left / dailyUse * Self.day)
        }
    }

    /// Takes each refill to have lasted until the next. Refills on the same day count as one.
    private mutating func forecastFromRefills(_ refills: [SupplyEvent], now: Date, calendar: Calendar) {
        let byDay = Dictionary(grouping: refills) { calendar.startOfDay(for: $0.date) }
        let days = byDay.keys.sorted().suffix(Self.refillsCounted)
        guard days.count >= 2, let first = days.first, let last = days.last else { return }
        let amount = { (day: Date) in byDay[day]!.reduce(0) { $0 + $1.amount } }
        let used = days.dropLast().reduce(0) { $0 + amount($1) }
        guard used > 0 else { return }
        let rate = used / (last.timeIntervalSince(first) / Self.day)
        let end = last.addingTimeInterval(amount(last) / rate * Self.day)
        dailyUse = rate
        runsOut = end
        onHand = max(0, end.timeIntervalSince(now) / Self.day * rate)
    }
}

/// When to remind about a refill.
enum RefillReminderPlan {
    /// The time of day reminders come, in hours.
    static let hour = 9

    /// A reminder that was scheduled, and the refill or count its prediction was based on.
    struct Scheduled: Codable, Equatable {
        var stocked: Date
        var date: Date
    }

    /// When to remind about a supply that runs out at `runsOut`, or nil if it's already been done since it was last
    /// stocked: the prediction shifts a little every day, so without that it would remind again and again.
    static func next(runsOut: Date, leadDays: Int, stocked: Date, previous: Scheduled?, now: Date = .now,
                     calendar: Calendar = .current) -> Date? {
        // Dates lose a little precision when saved.
        if let previous, abs(previous.stocked.timeIntervalSince(stocked)) < 1, previous.date <= now { return nil }
        if let day = calendar.date(byAdding: .day, value: -leadDays, to: runsOut),
           let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day), date > now {
            return date
        }
        return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: 0),
                                 matchingPolicy: .nextTime)
    }
}

/// What was spent on refills in one month.
struct MonthlySpending: Identifiable, Equatable {
    let month: Date
    let total: Double
    var id: Date { month }

    /// The last `count` months, oldest first, including ones where nothing was bought.
    static func recent(_ count: Int, of events: [SupplyEvent], now: Date = .now,
                       calendar: Calendar = .current) -> [MonthlySpending] {
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap { offset in
            guard let month = calendar.date(byAdding: .month, value: -offset, to: thisMonth),
                  let next = calendar.date(byAdding: .month, value: 1, to: month) else { return nil }
            let refills = events.filter { $0.kind == .refill && $0.date >= month && $0.date < next }
            return MonthlySpending(month: month, total: refills.reduce(0) { $0 + ($1.cost ?? 0) })
        }
    }
}
