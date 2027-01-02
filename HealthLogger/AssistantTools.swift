import Foundation
import FoundationModels

/// Each operation has a stable name for Foundation Models and an example for the in-app menu.
/// Short tool lists keep the on-device model's context available for the conversation.
nonisolated enum AssistantCommand: String, CaseIterable, Sendable {
    case repeatMeal, searchEntries, comparePeriods, goalProgress, lookupFood, nutrientBreakdown
    case editEntry, undoEntry, createReminder, manageReminders, setGoal, createFood, createRecipe
    case managePresets, supplyStatus, compareMetrics, goalConsistency, symptomPatterns, personalRecords
    case weeklyReport, logMeal, suggestMeal, webSearch

    enum Group: String, CaseIterable, Sendable {
        case entries = "Entries", nutrition = "Food & meals", reports = "Reports"
        case options = "Goals & reminders", other = "Supplies & web"

        var examples: [String] {
            var examples = AssistantCommand.allCases.filter { $0.group == self }.map(\.example)
            switch self {
            case .entries:
                examples += ["I drank 500 mL of water at 9 AM yesterday", "Log blood pressure 120 over 80",
                             "I've had a headache for three hours", "My blood sugar was 110 before breakfast"]
            case .nutrition:
                examples.append("I ate 150 grams of chicken")
            case .reports:
                examples.append("Show my weight from December 1 through December 15")
            default: break
            }
            return examples
        }
    }

    var group: Group {
        switch self {
        case .searchEntries, .editEntry, .undoEntry: .entries
        case .logMeal, .repeatMeal, .lookupFood, .createFood, .createRecipe, .nutrientBreakdown, .suggestMeal: .nutrition
        case .comparePeriods, .compareMetrics, .symptomPatterns, .personalRecords, .weeklyReport, .goalConsistency: .reports
        case .createReminder, .manageReminders, .managePresets, .setGoal, .goalProgress: .options
        case .supplyStatus, .webSearch: .other
        }
    }

    var canProposeChanges: Bool {
        switch self {
        case .repeatMeal, .logMeal, .editEntry, .undoEntry, .createReminder, .manageReminders, .setGoal,
             .createFood, .createRecipe, .managePresets: true
        default: false
        }
    }

    var purpose: String {
        switch self {
        case .repeatMeal: "Prepare a previously logged meal to log again"
        case .searchEntries: "Find individual entries saved by Logalyst"
        case .comparePeriods: "Compare one metric over two periods"
        case .goalProgress: "Check today's progress and remaining amount"
        case .lookupFood: "Look up nutrition for a saved food or recipe"
        case .suggestMeal: "Show meal or snack options based on today's recorded macros and goals"
        case .nutrientBreakdown: "Rank logged sources of a nutrient"
        case .editEntry: "Prepare a correction to a logged entry"
        case .undoEntry: "Review a single entry for deletion"
        case .createReminder: "Prepare a new recurring reminder"
        case .manageReminders: "View or change existing reminders"
        case .setGoal: "Prepare a new daily target or limit"
        case .createFood: "Prepare a new saved food with stated nutrients"
        case .createRecipe: "Prepare a recipe from a meal or saved foods"
        case .managePresets: "View or change quick-log presets"
        case .supplyStatus: "Check supplies and estimated run-out dates"
        case .compareMetrics: "Compare paired days for two metrics"
        case .goalConsistency: "Count days meeting the current goal"
        case .symptomPatterns: "Group symptom logs by weekday"
        case .personalRecords: "Find the highest or lowest recorded day"
        case .weeklyReport: "Summarize the week's recorded data"
        case .logMeal: "Prepare measured portions or several saved foods together"
        case .webSearch: "Review a public web search before sending it"
        }
    }

    var example: String {
        switch self {
        case .repeatMeal: "Log the same breakfast I had yesterday"
        case .searchEntries: "When did I last take my inhaler?"
        case .comparePeriods: "How does my sleep this week compare to last week?"
        case .goalProgress: "How much more protein do I need to reach my goal?"
        case .lookupFood: "How many calories are in two servings of my oatmeal?"
        case .suggestMeal: "What’s a good dinner to fit my remaining macros?"
        case .nutrientBreakdown: "Where did most of my sodium come from today?"
        case .editEntry: "Change my last water entry to 16 oz"
        case .undoEntry: "Undo my last log"
        case .createReminder: "Remind me if I haven't logged water in three hours"
        case .manageReminders: "Disable my weekend weight reminders"
        case .setGoal: "Change my daily protein target to 160 grams"
        case .createFood: "Save a protein shake with 200 calories and 30 g of protein"
        case .createRecipe: "Save today's breakfast as a recipe"
        case .managePresets: "Add a 24 oz water preset"
        case .supplyStatus: "When will I run out of coffee pods?"
        case .compareMetrics: "Do I sleep less on days I drink more caffeine?"
        case .goalConsistency: "How many days this month did I hit my water goal?"
        case .symptomPatterns: "What days of the week do I get the most headaches?"
        case .personalRecords: "What was my highest step count this year?"
        case .weeklyReport: "Give me a summary of my health and nutrition this week"
        case .logMeal: "For breakfast I had oatmeal, yogurt and two eggs"
        case .webSearch: "Search the web for USDA oats nutrition"
        }
    }

    /// Used only for choosing a small menu of tools, never as authority to change data.
    static func candidates(for text: String) -> [Self] {
        let lower = text.lowercased()
        let group: Group
        if lower.contains(#/\b(?:food|eat|ate|servings?|recipes?|meals?|breakfast|lunch|dinner|supper|snacks?|nutrition|macros?|macronutrients?)\b/#) {
            group = .nutrition
        } else if lower.contains(#/\b(?:goals?|limits?|target|remind|reminders?|presets?|notifications?)\b/#) {
            group = .options
        } else if lower.contains(#/\b(?:supplies|refill|stock|pods|web|online|internet)\b/#) {
            group = .other
        } else if lower.contains(#/\b(?:compare|averages?|trend|pattern|week|month|year|record|highest|lowest)\b/#) {
            group = .reports
        } else { group = .entries }
        return allCases.filter { $0.group == group }
    }
}

/// These tools operate on the current request. They deliberately take no free-form argument for a
/// query, date, ID or amount. Those are resolved on the device from what the user actually typed.
@available(iOS 26.0, *)
nonisolated struct AssistantCommandTool: Tool {
    let command: AssistantCommand
    let actions: AssistantActions
    var name: String { command.rawValue }
    var description: String { command.purpose }

    @Generable nonisolated struct Arguments {}

    @concurrent func call(arguments: Arguments) async throws -> String {
        try Task.checkCancellation()
        return await actions.perform(command)
    }
}

extension AssistantActions {
    /// Direct commands and model-selected tools share the same implementation and review requirements.
    @discardableResult func perform(_ command: AssistantCommand) async -> String {
        guard let text = latestMessage, !Task.isCancelled else { return "" }
        if command.canProposeChanges {
            let listing = command == .manageReminders || command == .managePresets
            guard !AssistantLookup.refusesChange(text), AssistantCommand.match(text) == command,
                  !AssistantLookup.isQuestion(text) || listing else {
                return tell("I haven’t prepared a change. To make one, ask me directly or choose a request in Examples.")
            }
        }
        do {
            switch command {
            case .repeatMeal: try await repeatMeal(text)
            case .searchEntries: try await searchEntries(text)
            case .comparePeriods: try await comparePeriods(text)
            case .goalProgress: try await goalProgress(text)
            case .lookupFood: try lookupFood(text)
            case .suggestMeal:
                guard AssistantCommand.match(text) == command else {
                    return tell("Ask for a meal or snack idea, or ask what fits your macros today.")
                }
                if let limitation = AssistantMealRequest.limitation(text) { return tell(limitation) }
                await suggestMeal(AssistantMealRequest(text))
            case .nutrientBreakdown: try await nutrientBreakdown(text)
            case .editEntry: try await editEntry(text)
            case .undoEntry: try await undoEntry(text)
            case .createReminder: try createReminder(text)
            case .manageReminders: try manageReminders(text)
            case .setGoal: try setGoal(text)
            case .createFood: try createFood(text)
            case .createRecipe: try await createRecipe(text)
            case .managePresets: try managePresets(text)
            case .supplyStatus: try supplyStatus(text)
            case .compareMetrics: try await compareMetrics(text)
            case .goalConsistency: try await goalConsistency(text)
            case .symptomPatterns: try await symptomPatterns(text)
            case .personalRecords: try await personalRecords(text)
            case .weeklyReport: try await weeklyReport(text)
            case .logMeal: try logMeal(text)
            case .webSearch:
                guard let query = AssistantWebSearch.requestedQuery(text) else {
                    return tell("To search publicly, start your message with “Search the web for” and add your search terms.")
                }
                reviewSearch(AssistantWebSearch(query: query))
            }
            return "The app is showing the result or review card. No change has been made."
        } catch is CancellationError { return "" }
        catch { return tell(error.healthMessage) }
    }
}
