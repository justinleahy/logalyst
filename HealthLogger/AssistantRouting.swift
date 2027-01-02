import Foundation

extension AssistantCommand {
    /// Common, unambiguous requests can run without sampling. In particular, a public search never
    /// needs model context and a correction must never accidentally become a second entry.
    @MainActor static func match(_ request: String) -> Self? {
        if AssistantWebSearch.requestedQuery(request) != nil { return .webSearch }
        let text = request.lowercased().replacingOccurrences(of: "’", with: "'")
        let words = Set(AssistantLookup.words(text))
        func has(_ choices: String...) -> Bool { !words.isDisjoint(with: choices) }
        if has("presets", "preset") { return .managePresets }
        if has("remind", "reminder", "reminders", "notifications") {
            if has("disable", "enable", "delete", "remove", "off", "cancel", "change", "reschedule", "move", "update") {
                return .manageReminders
            }
            return text.contains("remind me") || has("add", "create", "set", "new") ? .createReminder : .manageReminders
        }
        if has("supplies", "supply", "refill", "refills") || text.contains("run out") || text.contains("left in stock") {
            return .supplyStatus
        }
        if AssistantMealRequest.recognizes(text) { return .suggestMeal }
        if has("macros", "macronutrients"), !has("week", "month", "compare", "set", "change", "update", "yesterday") {
            if text.contains(#/\b(?:macros|macronutrients)\s+(?:in|for)\s+(?!today\b|(?:the |this )?day\b)/#) {
                return .lookupFood
            }
            return .goalProgress
        }
        if has("goal", "goals", "target", "targets", "limit", "limits") {
            if has("set", "update", "change", "raise", "lower", "increase", "decrease") { return .setGoal }
            if has("consistency", "consistent", "days", "often", "streak", "times") { return .goalConsistency }
            return .goalProgress
        }
        if has("remaining", "left") || text.contains("how much more") {
            return has("stock", "pods", "bottles", "supplies") ? .supplyStatus : .goalProgress
        }
        if has("recipe"), has("save", "create", "make", "new", "add") { return .createRecipe }
        if has("create", "save", "add"), has("food", "with", "containing"),
           !has("log", "logged"), !text.contains("to my") { return .createFood }
        if has("repeat", "again", "same"), has("meal", "breakfast", "lunch", "dinner", "snack"),
           !AssistantLookup.isQuestion(text) { return .repeatMeal }
        if has("remove", "undo", "delete") { return .undoEntry }
        if has("edit", "correct", "change", "fix", "update", "actually", "oops") || text.contains("i meant") {
            return .editEntry
        }
        if has("breakdown", "sources", "contributed") || text.contains("come from") || text.contains("came from")
            || text.contains("which foods") { return .nutrientBreakdown }
        if (text.contains("of the week") || has("weekdays", "patterns", "pattern")) && !has("compare") {
            return .symptomPatterns
        }
        if has("highest", "lowest", "longest", "shortest", "fewest", "maximum", "minimum", "record", "records", "best"),
           !text.hasPrefix("record ") { return .personalRecords }
        if has("compare", "compared", "comparison", "versus", "vs", "correlate", "correlation", "relationship", "affect")
            || text.contains("on days") || text.contains("when i drink") || text.contains("than last") {
            return AssistantActions.subjects(in: text).count == 2 ? .compareMetrics : .comparePeriods
        }
        if has("week", "weekly"), has("report", "summary", "recap", "overview", "health") { return .weeklyReport }
        if has("entries", "logs") || text.contains("last log") || text.contains("last entry")
            || (has("last", "latest", "recent", "find", "search") && has("entry", "log", "reading"))
            || (has("find", "search") && (text.contains("my history") || text.contains("my logged")))
            || text.contains("when did") || text.contains("what did i eat") || text.contains("what did i log") || text.contains("last time")
            || text.contains("last take") || text.contains("last used") || text.contains("when was") { return .searchEntries }
        if has("lookup") || text.contains("look up") || text.contains(#/\bnutrition for (?!today\b|the day\b|this day\b)/#)
            || text.contains(#/\b(?:calories?|protein|sodium|carbs?|fiber|fat|sugar|caffeine)\s+(?:(?:are|is) )?in\b/#)
            || (AssistantLookup.isQuestion(text) && has("serving", "servings", "recipe")) { return .lookupFood }
        if !AssistantLookup.isQuestion(text) {
            if has("serving", "servings", "portion", "portions") { return .logMeal }
            if has("ate", "had", "log", "eaten", "breakfast", "lunch", "dinner", "snack"),
               has("breakfast", "lunch", "dinner", "snack", "ate", "eaten", "meal"),
               !has("glucose", "sugar", "bp", "pressure", "calories", "protein", "water", "caffeine") {
                return .logMeal
            }
        }
        return nil
    }
}

extension AssistantLookup {
    static func refusesChange(_ message: String) -> Bool {
        let input = message.lowercased().replacingOccurrences(of: "’", with: "'")
        if !input.contains("remind me if"), input.contains(#/\b(?:don't have|do not have|didn't have|no longer have|haven't had|never had|no symptoms?)\b/#) {
            return true
        }
        return input.contains(#/\b(?:don't|do not|never|didn't|did not|no longer|not to)\s+(?:want to |please )?(?:log|save|change|edit|delete|remove|add|record|take|drink|eat|undo|set|update|disable|enable|create|remind|repeat|cancel|reset)\b/#)
    }

    /// Follow-up amounts and severities may refer to the previous request. Don't reuse an old
    /// number, date, or symptom in unrelated requests, or expose search terms to a later task.
    static func context(for text: String, previous: String?) -> String {
        guard let previous, AssistantWebSearch.requestedQuery(previous) == nil,
              !isQuestion(previous), !isQuestion(text) else { return text }
        let words = Self.words(text)
        if words.count <= 3, severity(in: text) != nil || !numbers(in: text).isEmpty,
           AssistantActions.subjects(in: text).isEmpty {
            return previous + "\n" + text
        }
        return text
    }

    static func namedMetric(_ text: String) -> Metric? {
        let input = text.lowercased().replacing(#/\bweigh(?:ed)?\b/#, with: "weight")
        if case .one(let metric) = best(input, among: Metric.all, terms: AssistantActions.terms) {
            return metric
        }
        return AssistantActions.symptomMetrics.first { mentions($0, in: input) }
    }
}

extension AssistantActions {
    /// Handle well-defined inputs first. Apple's model sometimes answers that it has prepared a
    /// card without calling a tool. For any other phrasing it still chooses from a focused menu.
    func route(_ text: String, following previousMeal: AssistantMealRequest? = nil) async -> Bool {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        if AssistantWebSearch.requestedQuery(text) != nil {
            await perform(.webSearch)
            return true
        }
        if lower.contains(#/\b(?:diagnose|diagnosis|treatment|medical advice|is .* normal|is .* dangerous|should i take)\b/#)
            || (lower.contains("should i eat") && !AssistantMealRequest.recognizes(lower)) {
            tell("I can show what's recorded. Please ask a health professional for medical advice.")
            return true
        }
        if AssistantLookup.refusesChange(lower) {
            tell("I haven't prepared any changes.")
            return true
        }
        if let continuation = previousMeal?.followUp(text) {
            await suggestMeal(continuation)
            return true
        }
        if lower.contains(#/\bnutrition for (?:the day|this day|today)\b/#), !AssistantMealRequest.recognizes(lower),
           AssistantLookup.isQuestion(text) {
            _ = await todaySummary()
            return true
        }
        let command = AssistantCommand.match(text)
        // Keep reminders, goals, history and questions about drinks on their own routes.
        if command == nil || command == .logMeal {
            do {
                if let drink = try AssistantDrink.parse(text) {
                    prepareDrink(drink)
                    return true
                }
            } catch {
                tell(error.healthMessage)
                return true
            }
        }
        if let command {
            await perform(command)
            return true
        }
        if lower.contains("what can you do") || lower == "help" {
            tell("I can suggest meals based on your macros, prepare logs and settings, find entries, compare recorded data and review a web search. Tap Examples to try a request.")
            return true
        }
        if AssistantLookup.isQuestion(text) || lower.contains(#/\b(?:history|trend|trending|recently)\b/#) {
            if case .one(let subject) = AssistantLookup.best(text, among: Subject.all, terms: \.terms) {
                _ = await history(metric: subject.name, days: 1)
                return true
            }
            if lower.contains("today") || lower.contains("summary") {
                _ = await todaySummary()
                return true
            }
            return false
        }
        if case .one(let reading) = AssistantLookup.best(text, among: HealthReading.all, terms: \.terms),
           AssistantLookup.namedMetric(text) == nil {
            if lower.hasPrefix("log ") || lower.hasPrefix("record ") {
                tell("\(reading.name) is read from Apple Health. Logalyst can’t add these records.")
            } else {
                _ = await history(metric: reading.name, days: 1)
            }
            return true
        }
        return await routeLog(text)
    }

    private func routeLog(_ message: String) async -> Bool {
        let context = userText ?? message
        let phrases = context.replacing(#/(?i)\s+and\s+(?!\d+\s*(?:minutes?|mins?)\b)|,\s+(?!\d{4}\b)/#, with: "|")
            .split(separator: "|").map(String.init)
        guard !phrases.isEmpty else { return false }
        var entries: [(String, Metric)] = []
        let couldBeFood = context.lowercased().contains(#/\b(?:had|log|ate|drank)\b/#)
        let items = couldBeFood ? (try? savedItems()) ?? [] : []
        for phrase in phrases {
            let metric = AssistantLookup.namedMetric(phrase)
            // "Two protein shakes" is a count of a saved food, not two grams of protein.
            // A single shared word like "water" is still a measurement unless servings were requested.
            if case .one(let item) = AssistantLookup.best(phrase, among: items, terms: \.names),
               metric == nil || AssistantLookup.words(item.name).count > 1 {
                do { try logMeal(context) } catch { tell(error.healthMessage) }
                return true
            }
            guard let metric else { return false }
            entries.append((phrase, metric))
        }
        for (phrase, metric) in entries {
            if Task.isCancelled { return true }
            let amounts = AssistantAmount.scan(phrase)
            let response: String
            switch metric.kind {
            case .bloodPressure:
                guard amounts.count == 2 else {
                    tell("Please give both blood pressure numbers, like 120 over 80.")
                    continue
                }
                response = prepareBloodPressure(systolic: amounts[0].value, diastolic: amounts[1].value)
            case .symptom:
                let level = AssistantLookup.severity(in: phrase) ?? .present
                response = prepare(.symptom(metric, level), source: phrase)
            case .quantity:
                guard amounts.count == 1, let value = amounts.first else {
                    tell("How much \(metric.name.lowercased()) should I prepare? Please include the unit.")
                    continue
                }
                response = await prepareQuantity(metric: metric.name, amount: value.value, unit: nil, source: phrase)
            default:
                response = "Open the Log tab to record \(metric.name)."
            }
            if !response.hasPrefix("Ready to confirm") { tell(response) }
        }
        return true
    }
}
