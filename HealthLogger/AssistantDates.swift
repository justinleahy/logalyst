import Foundation

/// A message the app can show directly when a request is incomplete or ambiguous.
struct AssistantRequestError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Dates are interpreted locally from the user's message. Never trust a date computed by the model.
/// Ranges have an inclusive first day and an exclusive end, even across a daylight saving change.
enum AssistantDates {
    private static let months = ["january", "february", "march", "april", "may", "june", "july",
                                 "august", "september", "october", "november", "december"]

    private struct Day {
        var year: Int?
        var month: Int
        var day: Int
    }

    private static func date(_ day: Day, relativeTo anchor: Date, calendar: Calendar) throws -> Date {
        var year = day.year ?? calendar.component(.year, from: anchor)
        if day.year == nil, day.month > calendar.component(.month, from: anchor)
            || (day.month == calendar.component(.month, from: anchor) && day.day > calendar.component(.day, from: anchor)) {
            year -= 1
        }
        let parts = DateComponents(year: year, month: day.month, day: day.day)
        guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts), date <= anchor else {
            throw AssistantRequestError("Please use a valid date in the past or today.")
        }
        return calendar.startOfDay(for: date)
    }

    /// Calendar dates, e.g. "December 1 through December 15", "Dec 1–15", or "2026-12-01 to 2026-12-15".
    private static func dates(_ text: String, now: Date, calendar: Calendar) throws -> [Date] {
        let iso = text.matches(of: #/\b(\d{4})-(\d{1,2})-(\d{1,2})\b/#)
        var days = iso.map { Day(year: Int($0.1), month: Int($0.2) ?? 0, day: Int($0.3) ?? 0) }
        let written = text.matches(of: #/\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4})\b)?/#)
        for match in written {
            guard let month = months.firstIndex(where: { $0.hasPrefix(match.1) }) else { continue }
            days.append(Day(year: match.3.flatMap { Int($0) }, month: month + 1, day: Int(match.2) ?? 0))
        }
        if written.count == 1, let match = written.first, let first = days.first,
           let last = text[match.range.upperBound...].prefixMatch(of: #/^\s*(?:to|through|until|thru|[-–—])\s*(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4})\b)?/#) {
            days.append(Day(year: last.2.flatMap { Int($0) } ?? first.year, month: first.month, day: Int(last.1) ?? 0))
        }
        guard days.count <= 2, iso.isEmpty || written.isEmpty else {
            throw AssistantRequestError("Give one date or a start and end date in the same format.")
        }
        guard let last = days.last else { return [] }
        let end = try date(last, relativeTo: now, calendar: calendar)
        guard days.count == 2, let first = days.first else { return [end] }
        let start = try date(first, relativeTo: end, calendar: calendar)
        guard start <= end, first.month != last.month || first.day <= last.day || first.year != nil else {
            throw AssistantRequestError("The start date must come before the end date.")
        }
        return [start, end]
    }

    static func range(_ message: String, now: Date = .now, calendar: Calendar = .current) throws -> AssistantPeriod? {
        let text = message.lowercased()
        let dates = try dates(text, now: now, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        if let start = dates.first, let last = dates.last {
            return try AssistantPeriod(start: start, through: last, calendar: calendar)
        }
        if text.contains("tomorrow") || text.contains("next week") || text.contains("next month") {
            throw AssistantRequestError("Only past and current days can be read.")
        }
        if let ago = text.firstMatch(of: #/\b(\d+|[a-z]+)\s+days?\s+ago\b/#),
           let distance = AssistantLookup.numbers(in: String(ago.1)).first.flatMap({ Int(exactly: $0) }),
           (1...10000).contains(distance),
           let day = calendar.date(byAdding: .day, value: -distance, to: today) {
            return try AssistantPeriod(start: day, through: day, calendar: calendar)
        }
        if text.contains("yesterday"), let day = calendar.date(byAdding: .day, value: -1, to: today) {
            return try AssistantPeriod(start: day, through: text.contains("today") ? today : day, calendar: calendar)
        }
        for (word, unit) in [("week", Calendar.Component.weekOfYear), ("month", .month), ("year", .year)] {
            guard let interval = calendar.dateInterval(of: unit, for: today) else { continue }
            if text.contains("last \(word)") || text.contains("previous \(word)") {
                guard let start = calendar.date(byAdding: unit, value: -1, to: interval.start),
                      let last = calendar.date(byAdding: .day, value: -1, to: interval.start) else { continue }
                return try AssistantPeriod(start: start, through: last, calendar: calendar)
            }
            if word != "year", text.contains("this \(word)") {
                return try AssistantPeriod(start: interval.start, through: today, calendar: calendar)
            }
        }
        if text.contains("last night") { return AssistantPeriod(days: 1) }
        if let day = try weekdayDate(text, now: now, calendar: calendar) {
            return try AssistantPeriod(start: day, through: day, calendar: calendar)
        }
        return AssistantLookup.period(in: text, now: now)
    }

    /// "Last Tuesday" is the most recent Tuesday before today. The weekday is local.
    private static func weekdayDate(_ text: String, now: Date, calendar: Calendar) throws -> Date? {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let matches = text.matches(of: #/\b(?:(last|this|next|on)\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b/#)
        guard let match = matches.first, let index = names.firstIndex(of: String(match.2)) else { return nil }
        guard matches.count == 1, match.1 != "next" else {
            throw AssistantRequestError("Please give one day in the past or today.")
        }
        let offset = (calendar.component(.weekday, from: now) - (index + 1) + 7) % 7
        return calendar.date(byAdding: .day, value: offset == 0 && match.1 == "last" ? -7 : -offset, to: now)
    }

    /// A typed clock time in minutes after midnight. Bare readings like 120/80 are not times.
    static func clockTimes(_ message: String) throws -> [Int] {
        let text = message.lowercased().replacingOccurrences(of: "a.m.", with: "am")
            .replacingOccurrences(of: "p.m.", with: "pm")
            .replacingOccurrences(of: "noon", with: "12 pm").replacingOccurrences(of: "midnight", with: "12 am")
        let matches = text.matches(of: #/\b(\d{1,2})(?:(?::(\d{2}))\s*(am|pm)?|\s*(am|pm))\b/#)
        return try matches.map { match in
            let hour = Int(match.1) ?? -1
            let minute = match.2.flatMap { Int($0) } ?? 0
            let meridiem = match.3 ?? match.4
            guard (0..<60).contains(minute), (meridiem == nil ? 0...23 : 1...12).contains(hour) else {
                throw AssistantRequestError("Check the time and include AM or PM, or use a 24-hour time.")
            }
            return (meridiem == nil ? hour : hour % 12 + (meridiem == "pm" ? 12 : 0)) * 60 + minute
        }
    }

    /// nil keeps the ordinary log-at-confirmation behavior. A past day alone uses the current clock time.
    static func timestamp(_ message: String, now: Date = .now, calendar: Calendar = .current) throws -> Date? {
        let text = message.lowercased()
        let dates = try dates(text, now: now, calendar: calendar)
        let times = try clockTimes(text)
        guard times.count <= 1, dates.count <= 1 else {
            throw AssistantRequestError("Please log one date and time at a time.")
        }
        if text.contains("tomorrow") || text.contains("next week") || text.contains("next month") {
            throw AssistantRequestError("I can only log entries for now or a past time.")
        }
        var day = dates.first
        let yesterday = text.contains("yesterday") || text.contains("last night")
        let weekday = try weekdayDate(text, now: now, calendar: calendar)
        let ago = text.matches(of: #/\b(\d+|[a-z]+)\s+(minutes?|hours?|days?)\s+ago\b/#)
        guard (day == nil ? 0 : 1) + (weekday == nil ? 0 : 1) + (yesterday ? 1 : 0) + ago.count <= 1 else {
            throw AssistantRequestError("Please give one day or one time ago.")
        }
        if let ago = ago.first {
            guard let n = AssistantLookup.numbers(in: String(ago.1)).first,
                  let amount = Int(exactly: n), (1...10000).contains(amount) else {
                throw AssistantRequestError("Give a whole number of minutes, hours or days ago.")
            }
            let unit: Calendar.Component = ago.2.hasPrefix("hour") ? .hour : ago.2.hasPrefix("day") ? .day : .minute
            guard (times.isEmpty || unit == .day), let relative = calendar.date(byAdding: unit, value: -amount, to: now) else {
                throw AssistantRequestError("Please use one time or a single duration ago.")
            }
            if times.isEmpty { return relative }
            day = relative
        } else if yesterday {
            day = calendar.date(byAdding: .day, value: -1, to: now)
        } else if let weekday {
            day = weekday
        }
        if times.isEmpty, text.contains(#/\bat\s+\d{1,2}\b(?!\s*(?:ml|kg|lb|g|mg|oz|%|fl|\.|\/))/#) {
            throw AssistantRequestError("Please include AM or PM, or use a 24-hour time.")
        }
        guard day != nil || !times.isEmpty else { return nil }
        let selected = day ?? now
        let minute = times.first ?? (calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now))
        guard let date = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: selected,
                                       matchingPolicy: .strict), calendar.isDate(date, inSameDayAs: selected), date <= now else {
            throw AssistantRequestError("Please give a valid time that isn't in the future.")
        }
        return date
    }

    static func duration(_ text: String) throws -> TimeInterval? {
        let matches = text.lowercased().matches(of: #/\b(\d+(?:\.\d+)?|[a-z]+\b)\s*(hours?|hrs?|minutes?|mins?|days?)\b(?!\s+ago)/#)
        guard !matches.isEmpty else { return nil }
        var total: Double = 0
        for match in matches {
            let amount = ["a", "an"].contains(match.1) ? 1 : AssistantLookup.numbers(in: String(match.1)).first
            guard let amount, amount > 0 else { throw AssistantRequestError("How long did the symptom last?") }
            total += amount * (match.2.hasPrefix("d") ? 86400 : match.2.hasPrefix("h") ? 3600 : 60)
        }
        guard total.isFinite, total <= 366 * 86400 else { throw AssistantRequestError("Please check the duration.") }
        return total
    }
}

extension AssistantPeriod {
    init(start: Date, through last: Date, calendar: Calendar = .current) throws {
        let start = calendar.startOfDay(for: start), last = calendar.startOfDay(for: last)
        guard let count = calendar.dateComponents([.day], from: start, to: last).day,
              (0..<Self.longest).contains(count) else {
            throw AssistantRequestError("Choose a date range of up to \(Self.longest) days, with the earlier date first.")
        }
        self.init(days: count + 1)
        firstDay = start
    }

    func end(now: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: days, to: start(now: now, calendar: calendar)) ?? now
    }

    var datesTitle: String? {
        guard let firstDay, let last = Calendar.current.date(byAdding: .day, value: days - 1, to: firstDay) else { return nil }
        let first = firstDay.formatted(date: .abbreviated, time: .omitted)
        return days == 1 ? first : "\(first) – \(last.formatted(date: .abbreviated, time: .omitted))"
    }
}
