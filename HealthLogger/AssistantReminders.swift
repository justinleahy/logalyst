import Foundation

extension AssistantLookup {
    /// Sunday is 1, as in Recurrence and Calendar.
    static func weekdays(_ text: String) -> Set<Int> {
        let words = Set(words(text))
        if !words.isDisjoint(with: ["weekend", "weekends"]) { return [1, 7] }
        if !words.isDisjoint(with: ["weekday", "weekdays"]) { return [2, 3, 4, 5, 6] }
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let range = text.lowercased().firstMatch(of: #/\b(\w+day)\s*(?:through|to|[-–])\s*(\w+day)\b/#),
           let first = names.firstIndex(of: String(range.1)), let last = names.firstIndex(of: String(range.2)) {
            return Set((0...((last - first + 7) % 7)).map { (first + $0) % 7 + 1 })
        }
        return Set(names.enumerated().compactMap { index, name in
            words.contains(name) || words.contains(name + "s") ? index + 1 : nil
        })
    }

    static func reminder(_ text: String, metric: Metric) throws -> LogReminder {
        var draft = LogReminder(metric: metric)
        let days = weekdays(text)
        if !days.isEmpty {
            draft.recurrence.frequency = .weekly
            draft.recurrence.weekdays = days
        }
        let times = try AssistantDates.clockTimes(text)
        let input = text.lowercased()
        if input.contains(#/\b(?:once|tomorrow|tonight|monthly|next|every other|(?:every|in) (?:\d+|[a-z]+) (?:days?|weeks?))\b/#) {
            throw AssistantRequestError("I can prepare daily or weekday reminders. Choose other schedules in Log Reminders.")
        }
        if let interval = input.firstMatch(of: #/\b(\d+(?:\.\d+)?|[a-z]+)\s*(hours?|hrs?|minutes?|mins?)\b/#) {
            let n = ["a", "an"].contains(interval.1) ? 1 : numbers(in: String(interval.1)).first
            guard let n, let minutes = Int(exactly: n * (interval.2.hasPrefix("h") ? 60 : 1)),
                  LogReminder.intervalChoices.contains(minutes) else {
                throw AssistantRequestError("Use a reminder interval of 1, 1½, 2, 3, 4, 6, 8 or 12 hours.")
            }
            draft.mode = .notLogged
            draft.intervalMinutes = minutes
            if !times.isEmpty {
                guard times.count == 2, times[0] <= times[1] else {
                    throw AssistantRequestError("Give a start and end time in order, like 9 AM to 8 PM.")
                }
                draft.startMinute = times[0]
                draft.endMinute = times[1]
            }
        } else {
            guard !times.isEmpty else {
                throw AssistantRequestError("When should I remind you? Include the metric and a time, or a time without logging.")
            }
            draft.mode = .times
            draft.times = Array(Set(times)).sorted()
        }
        return draft
    }
}

extension AssistantActions {
    func createReminder(_ text: String) throws {
        guard case .one(let metric) = AssistantLookup.best(text, among: Metric.all, terms: Self.terms) else {
            throw AssistantRequestError("Which metric should the reminder be for?")
        }
        let next = try AssistantLookup.reminder(text, metric: metric)
        change(.reminder(previous: nil, next: next))
    }

    func manageReminders(_ text: String) throws {
        guard let reminders else { throw AssistantRequestError("Open Log Reminders in Options.") }
        let input = text.lowercased()
        let words = Set(AssistantLookup.words(input))
        let days = AssistantLookup.weekdays(input)
        var matches = reminders.reminders
        let remove = !words.isDisjoint(with: ["remove", "delete", "cancel"])
        let disable = !words.isDisjoint(with: ["off", "disable", "pause", "stop"])
        let enable = !words.isDisjoint(with: ["on", "enable", "resume", "start"]) &&
            (input.contains("turn") || !words.isDisjoint(with: ["enable", "resume", "start"]))
        let edit = !words.isDisjoint(with: ["move", "update", "change", "reschedule"])
        let modifying = !AssistantLookup.isQuestion(text) && (remove || disable || enable || edit)
        switch AssistantLookup.best(text, among: Metric.all, terms: Self.terms) {
        case .one(let metric): matches = matches.filter { $0.metricID == metric.id }
        case .several: throw AssistantRequestError("Which reminder metric do you mean?")
        case .none:
            if modifying { throw AssistantRequestError("Name the metric whose reminder you want to change.") }
        }
        if !days.isEmpty {
            matches = matches.filter { $0.recurrence.frequency == .weekly && $0.recurrence.weekdays == days }
        }
        let times = try AssistantDates.clockTimes(input)
        if !(edit && modifying), !times.isEmpty {
            matches = matches.filter { $0.mode == .times && Set(times).isSubset(of: $0.times) }
        }
        guard !matches.isEmpty else { throw AssistantRequestError("No matching reminders in Log Reminders.") }
        if !modifying || (matches.count > 1 && !words.contains("all") && !words.contains("reminders")) {
            let lines = matches.map { AssistantReport.Line(label: $0.metric?.name ?? "Reminder", value: $0.reviewSummary) }
            let summary = modifying ? "More than one matches. Specify a day or time." : "Here are your reminders."
            show(AssistantReport(title: "Log Reminders", systemImage: "bell", summary: summary, lines: lines))
            return
        }
        if edit, times.count != 1 || matches.contains(where: { $0.mode != .times || $0.times.count > 1 }) {
            throw AssistantRequestError("Give one new time for a reminder that has a single fixed time.")
        }
        var changed = false
        for previous in matches {
            var next = previous
            if edit { next.times = times }
            if enable || disable { next.isEnabled = !disable }
            if remove || next != previous {
                change(.reminder(previous: previous, next: remove ? nil : next))
                changed = true
            }
        }
        if !changed { tell("The matching reminders already have those settings.") }
    }
}
