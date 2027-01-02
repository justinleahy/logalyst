import Foundation
import FoundationModels
import Observation

/// The assistant users talk to: Apple Intelligence's on-device model, given the actions in `AssistantActions` as
/// tools. Public searches and reading a result page each need explicit approval.
enum Assistant {
    /// Whether this iPhone can run it: iOS 26 or later, with Apple Intelligence turned on and ready.
    static var isAvailable: Bool {
        #if DEBUG
        if isStubbed { return true }
        #endif
        guard #available(iOS 26.0, *) else { return false }
        return SystemLanguageModel.default.availability == .available
    }

    #if DEBUG
    /// With `-StubAssistant YES`, the assistant is offered on any simulator and answers by simple rules, so UI
    /// tests can check the conversation and its cards without depending on Apple Intelligence's answers.
    static var isStubbed: Bool { UserDefaults.standard.bool(forKey: "StubAssistant") }
    #endif

    /// The longest message sent to the model, which has a small context.
    static let maxMessageLength = 500

    static func responder(actions: AssistantActions) -> (any AssistantResponder)? {
        #if DEBUG
        if isStubbed { return StubResponder(actions: actions) }
        #endif
        guard #available(iOS 26.0, *), isAvailable else { return nil }
        return ModelResponder(actions: actions)
    }

    /// What the model is told. It doesn't name the tools: the on-device model writes a tool's name out as text
    /// instead of calling it when the instructions mention one.
    static func instructions(now: Date = .now) -> String {
        """
        You are the assistant in Logalyst, an iPhone app that logs health data to Apple Health. It is \
        \(now.formatted(date: .complete, time: .shortened)). You help the user log entries and answer questions \
        about what is recorded, using your tools.

        When the user tells you something they drank, ate, measured or feel, use a tool to prepare an entry for \
        it. A symptom they mention, like a headache, is something to prepare. Beer, wine and cocktails are \
        Alcoholic Drinks. The tool shows the user a card, and the entry is saved only when they tap Log on it. \
        So say the entry is ready to confirm; never say it was saved or logged.

        Never guess or invent an amount or a reading. If the user didn't give one, ask for it first. A question \
        is never something to log.

        When the user asks about what they have logged or recorded, such as how they are doing today, how much \
        or how many this week, or how something is trending, always use a tool to read it first and answer only \
        from the result. That includes what Apple Health records by itself, like steps, heart rate and sleep. \
        Never make up a number.

        For meal ideas based on today's nutrition, use a tool to compare options with the user's goals. \
        Never treat a request for an idea as a food to look up or log.

        You are not a doctor. Do not diagnose, say whether a reading is good or bad, or give medical advice. For \
        that, suggest a health professional.

        Use the available tools for reviewing meals, goals, reminders, presets, supplies and recorded patterns. \
        Any change requires a review card and a tap by the user. Never claim a change was made. \
        Public searches require the user's explicit request and separate approval. Never supply search terms \
        from the conversation or Health. Do not infer causes or medical advice from patterns.

        If the user says hello or thanks, answer politely. Otherwise stay within Logalyst's features. \
        Reply in one or two short plain sentences without markdown or lists.
        """
    }

    /// What to show when the model fails.
    static func message(for error: any Error) -> String {
        if #available(iOS 26.0, *) {
            switch error {
            case LanguageModelSession.GenerationError.guardrailViolation, LanguageModelSession.GenerationError.refusal:
                return "I can't help with that."
            case LanguageModelSession.GenerationError.unsupportedLanguageOrLocale:
                return "Apple Intelligence doesn't support this language yet."
            case LanguageModelSession.GenerationError.assetsUnavailable:
                return "Apple Intelligence isn't ready right now. Try again in a little while."
            case LanguageModelSession.GenerationError.rateLimited:
                return "Apple Intelligence is busy right now. Try again in a moment."
            default:
                break
            }
        }
        if #available(iOS 27.0, *), let error = error as? LanguageModelError {
            switch error {
            case .guardrailViolation, .refusal: return "I can't help with that."
            case .unsupportedLanguageOrLocale: return "Apple Intelligence doesn't support this language yet."
            case .rateLimited: return "Apple Intelligence is busy right now. Try again in a moment."
            default: break
            }
        }
        return "Something went wrong. Try again."
    }
}

enum AssistantFailure: Error {
    /// The conversation outgrew the model's context. The responder has already started a new one.
    case contextFull
}

/// Answers what the user says, with a model or, in tests, by rule.
protocol AssistantResponder {
    /// Answers `text`, calling `update` with the reply so far as it's written.
    func respond(to text: String, update: (String) -> Void) async throws
    /// Forgets the conversation.
    func reset()
}

// MARK: - The on-device model

@available(iOS 26.0, *)
final class ModelResponder: AssistantResponder {
    private let actions: AssistantActions
    private var session: LanguageModelSession

    init(actions: AssistantActions) {
        self.actions = actions
        menu = AssistantCommand.candidates(for: "")
        session = Self.makeSession(actions, menu: menu)
        session.prewarm()
    }

    private var menu: [AssistantCommand] = []

    static func tools(_ actions: AssistantActions, menu: [AssistantCommand]) -> [any Tool] {
        let basic: [any Tool] = [LogNumberTool(actions: actions), LogBloodPressureTool(actions: actions),
                                 LogSymptomTool(actions: actions), LogFoodTool(actions: actions),
                                 TodaySummaryTool(actions: actions), HistoryTool(actions: actions)]
        return basic + menu.map { AssistantCommandTool(command: $0, actions: actions) }
    }

    private static func makeSession(_ actions: AssistantActions, menu: [AssistantCommand]) -> LanguageModelSession {
        LanguageModelSession(tools: tools(actions, menu: menu), instructions: Assistant.instructions())
    }

    func reset() {
        session = Self.makeSession(actions, menu: menu)
    }

    func respond(to text: String, update: (String) -> Void) async throws {
        let candidates = AssistantCommand.candidates(for: text)
        if candidates != menu {
            menu = candidates
            session = Self.makeSession(actions, menu: menu)
        }
        do {
            // Greedy sampling keeps tool choices and amounts the same for the same words.
            let stream = session.streamResponse(to: text, options: GenerationOptions(samplingMode: .greedy))
            for try await snapshot in stream {
                update(snapshot.content)
            }
        } catch where Self.isContextFull(error) {
            reset()
            throw AssistantFailure.contextFull
        }
    }

    private static func isContextFull(_ error: any Error) -> Bool {
        if case LanguageModelSession.GenerationError.exceededContextWindowSize = error { return true }
        if #available(iOS 27.0, *), case LanguageModelError.contextSizeExceeded = error { return true }
        return false
    }
}

// Each tool hands its arguments to an action on the main actor and returns what it says. None throws: a problem
// comes back as text for the model to relay.

@available(iOS 26.0, *)
nonisolated struct LogNumberTool: Tool {
    let actions: AssistantActions
    let name = "logNumber"
    let description = "Prepares an entry with one number for the user to confirm: something they drank or ate (water, caffeine, alcoholic drinks, calories, protein), a measurement (weight, temperature, blood glucose) or inhaler puffs."

    @Generable
    nonisolated struct Arguments {
        @Guide(description: "One of: Water, Caffeine, Alcoholic Drinks, Calories, Protein, Carbohydrates, Total Fat, Saturated Fat, Sugar, Fiber, Cholesterol, Sodium, Weight, Body Fat, Lean Body Mass, Waist Circumference, Blood Glucose, Body Temperature, Inhaler Use")
        var metric: String
        @Guide(description: "The amount, exactly as the user gave it")
        var amount: Double
        @Guide(description: "The unit the user said, such as mL, fl oz, lb or kg. Leave out if they said none.")
        var unit: String?
    }

    @concurrent func call(arguments: Arguments) async throws -> String {
        await actions.prepareQuantity(metric: arguments.metric, amount: arguments.amount, unit: arguments.unit)
    }
}

@available(iOS 26.0, *)
nonisolated struct LogBloodPressureTool: Tool {
    let actions: AssistantActions
    let name = "logBloodPressure"
    let description = "Prepares a blood pressure reading for the user to confirm."

    @Generable
    nonisolated struct Arguments {
        @Guide(description: "The first, higher number (systolic), in mmHg")
        var systolic: Int
        @Guide(description: "The second, lower number (diastolic), in mmHg")
        var diastolic: Int
    }

    @concurrent func call(arguments: Arguments) async throws -> String {
        await actions.prepareBloodPressure(systolic: Double(arguments.systolic), diastolic: Double(arguments.diastolic))
    }
}

@available(iOS 26.0, *)
nonisolated struct LogSymptomTool: Tool {
    let actions: AssistantActions
    let name = "logSymptom"
    let description = "Prepares a symptom such as a headache or nausea. The app reads severity and duration from the user's words."

    @Generable
    nonisolated struct Arguments {
        @Guide(description: "One of: Headache, Nausea, Fatigue, Dizziness, Abdominal Cramps, Bloating, Heartburn, Coughing, Sore Throat, Runny Nose, Sinus Congestion, Fever, Chills, Shortness of Breath, Lower Back Pain, Body & Muscle Ache, Diarrhea, Vomiting")
        var symptom: String
        @Guide(description: "mild, moderate or severe. Leave out if the user didn't say.")
        var severity: String?
    }

    @concurrent func call(arguments: Arguments) async throws -> String {
        await actions.prepareSymptom(arguments.symptom, severity: arguments.severity)
    }
}

@available(iOS 26.0, *)
nonisolated struct LogFoodTool: Tool {
    let actions: AssistantActions
    let name = "logFood"
    let description = "Prepares one saved food or recipe. The app reads measured portions, meal and date from the user's words."

    @Generable
    nonisolated struct Arguments {
        @Guide(description: "The food's name")
        var food: String
        @Guide(description: "How many servings. Leave out for one.")
        var servings: Double?
        @Guide(description: "breakfast, lunch, dinner or snack. Leave out if the user didn't say.")
        var meal: String?
    }

    @concurrent func call(arguments: Arguments) async throws -> String {
        await actions.prepareFood(arguments.food, servings: arguments.servings, meal: arguments.meal)
    }
}

@available(iOS 26.0, *)
nonisolated struct TodaySummaryTool: Tool {
    let actions: AssistantActions
    let name = "todaySummary"
    let description = "Reads today's water, calories and other intake against the user's daily goals, and what else they logged today."

    @Generable
    nonisolated struct Arguments {}

    @concurrent func call(arguments: Arguments) async throws -> String {
        await actions.todaySummary()
    }
}

@available(iOS 26.0, *)
nonisolated struct HistoryTool: Tool {
    let actions: AssistantActions
    let name = "history"
    let description = "Reads totals or measurements for one metric over an exact date range or recent days. Includes steps, heart rate and sleep."

    @Generable
    nonisolated struct Arguments {
        @Guide(description: "Its name, such as Weight, Headache, Steps, Heart Rate or Sleep")
        var metric: String
        @Guide(description: "How many days back, counting today. 7 for a week, 30 for a month, 365 for a year.", .range(1...366))
        var days: Int
    }

    @concurrent func call(arguments: Arguments) async throws -> String {
        await actions.history(metric: arguments.metric, days: arguments.days)
    }
}

// MARK: - Stub

#if DEBUG
/// Answers by rule: "log 500 mL of water", "blood pressure 120 over 80", "headache" and "today".
final class StubResponder: AssistantResponder {
    private let actions: AssistantActions

    init(actions: AssistantActions) {
        self.actions = actions
    }

    func reset() {}

    func respond(to text: String, update: (String) -> Void) async throws {
        let text = text.lowercased()
        let numbers = text.split { !$0.isNumber && $0 != "." }.compactMap { Double($0) }
        if text.contains("blood pressure"), numbers.count == 2 {
            update(actions.prepareBloodPressure(systolic: numbers[0], diastolic: numbers[1]))
        } else if text.contains("water"), let amount = numbers.first {
            let unit = text.contains("ml") ? "mL" : text.contains("oz") ? "fl oz" : nil
            update(await actions.prepareQuantity(metric: "water", amount: amount, unit: unit))
        } else if text.contains("headache") {
            update(actions.prepareSymptom("headache", severity: text))
        } else if text.contains("today") {
            update(await actions.todaySummary())
        } else {
            update("This is the stubbed assistant.")
        }
    }
}
#endif

// MARK: - Conversation

/// One conversation, kept only in memory while its screen is open.
@Observable
final class AssistantConversation {
    struct Message: Identifiable {
        enum Role { case user, assistant }

        let id = UUID()
        let role: Role
        var text: String
        /// Entries prepared while writing this reply.
        var proposals: [AssistantProposal] = []
        /// What was read from Health to write it.
        var reports: [AssistantReport] = []
        var drink: AssistantDrink? { reports.last?.drink }
        var hasNutrition: Bool { drink?.hasWebCard == true || proposals.contains(where: \.isMeal) }
        var search: AssistantWebSearch?
        var isError = false
    }

    private(set) var messages: [Message] = []
    private(set) var isResponding = false
    var nutritionReview: AssistantWebNutritionDraft?
    private let actions: AssistantActions
    private let responder: (any AssistantResponder)?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    init(actions: AssistantActions) {
        self.actions = actions
        responder = Assistant.responder(actions: actions)
        actions.propose = { [weak self] proposal in
            guard !Task.isCancelled, let self, let last = messages.indices.last, messages[last].role == .assistant else { return }
            guard !messages[last].proposals.contains(where: {
                $0.title == proposal.title && $0.detail == proposal.detail && $0.button == proposal.button
            }) else { return }
            messages[last].proposals.append(proposal)
        }
        actions.show = { [weak self] report in
            guard !Task.isCancelled, let self, let last = messages.indices.last, messages[last].role == .assistant else { return }
            guard !messages[last].reports.contains(where: { $0.title == report.title && $0.summary == report.summary }) else { return }
            messages[last].reports.append(report)
        }
        actions.reviewSearch = { [weak self] search in
            guard !Task.isCancelled, let self, let last = messages.indices.last, messages[last].role == .assistant else { return }
            messages[last].search = search
        }
        actions.reviewedWebFoods = { [weak self] in self?.reviewedFoods ?? [] }
    }

    func send(_ text: String) {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Assistant.maxMessageLength))
        guard !text.isEmpty, !isResponding, nutritionReview == nil else { return }
        let previousMeal = messages.last?.reports.last?.mealIdeas?.request
        let previous = previousMeal == nil && messages.last?.drink == nil && messages.last?.search == nil
            ? messages.last(where: { $0.role == .user })?.text : nil
        messages.append(Message(role: .user, text: text))
        actions.currentMessage = text
        actions.userText = AssistantLookup.context(for: text, previous: previous)
        messages.append(Message(role: .assistant, text: ""))
        isResponding = true
        let token = generation
        task = Task {
            guard token == generation else { return }
            await respond(to: text, previousMeal: previousMeal)
            if token == generation { isResponding = false }
        }
    }

    /// Starts over, forgetting what was said. Entries already logged stay logged.
    func reset() {
        generation = UUID()
        task?.cancel()
        task = nil
        nutritionReview = nil
        for message in messages { message.search?.cancel() }
        actions.userText = nil
        actions.currentMessage = nil
        responder?.reset()
        messages = []
        isResponding = false
    }

    private func respond(to text: String, previousMeal: AssistantMealRequest?) async {
        let id = messages[messages.count - 1].id
        guard let responder else {
            edit(id) { $0.text = "Apple Intelligence isn't available right now. Check that it's turned on in Settings." }
            return
        }
        let handled: Bool
        if followUpOnDrink(text) || followUpOnWebFood(text) || reviewPendingCorrection(text) {
            handled = true
        } else {
            handled = await actions.route(text, following: previousMeal)
        }
        for attempt in 0..<2 where !handled {
            do {
                // Once a card is up the app writes the words (below), so the model's aren't shown beside it.
                try await responder.respond(to: text) { reply in
                    edit(id) { if $0.proposals.isEmpty, $0.reports.isEmpty { $0.text = reply } }
                }
                break
            } catch AssistantFailure.contextFull where attempt == 0 {
                // The conversation got too long for the model, which started a new one. Anything prepared in the
                // failed try is dropped, so answering again can't show the same entry twice.
                edit(id) { $0.text = ""; $0.proposals = []; $0.reports = [] }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                edit(id) { $0.text = Assistant.message(for: error); $0.isError = true }
                return
            }
        }
        edit(id) { message in
            // Beside a card the words are the app's own. The model sometimes says an entry "has been logged" when
            // it has only been prepared, and misreads totals; it's trusted to choose what to do, not to report it.
            if message.drink != nil, let report = message.reports.last {
                message.text = report.summary
            } else if message.search != nil {
                message.text = "Review the terms before starting your web search."
            } else if !message.proposals.isEmpty {
                if message.proposals.allSatisfy({ $0.button == "Log" }) {
                    message.text = message.proposals.count == 1 ? "Here's what I prepared. Tap Log to save it."
                        : "Here's what I prepared. Tap Log on each one to save it."
                } else {
                    message.text = "Review each change below and tap its button to confirm."
                }
                for notice in message.reports where notice.isNotice { message.text += "\n" + notice.summary }
            } else if !message.reports.isEmpty {
                // The model may read the same thing twice.
                var summaries: [String] = []
                for summary in message.reports.map(\.summary) where !summaries.contains(summary) {
                    summaries.append(summary)
                }
                message.text = summaries.joined(separator: "\n\n")
            }
            if message.proposals.isEmpty, message.reports.isEmpty, message.search == nil,
               message.text.lowercased().contains(#/\b(?:saved|logged|prepared|deleted|changed|confirmed|ready to confirm|tap log)\b/#) {
                message.text = "I couldn't prepare a card. Please check the request and try again."
            }
            message.text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.text.isEmpty, message.proposals.isEmpty, message.reports.isEmpty {
                message.text = "I didn't get an answer. Try asking again."
                message.isError = true
            }
        }
    }

    // MARK: Drink review

    /// Move the review forward instead of leaving several live copies. A saved,
    /// dismissed or in-flight card retains its identity and can never be rearmed.
    private func followUpOnDrink(_ text: String) -> Bool {
        guard let old = messages.dropLast(2).indices.last, let drink = messages[old].drink,
              let current = messages.indices.last else { return false }
        do {
            guard let next = try drink.followUp(text) else { return false }
            let previous = messages[old].proposals
            actions.prepareDrink(next)
            for card in previous where card.state != .pending && !card.isFailed {
                messages[current].proposals.removeAll { $0.isMeal == card.isMeal }
                messages[current].proposals.append(card)
            }
            messages[old].proposals = []
            messages[old].reports = []
            messages[old].text = drink.summary
        } catch { actions.tell(error.healthMessage) }
        return true
    }

    func chooseNutrition(_ item: AssistantPortion, in id: Message.ID) {
        guard !isResponding else { return }
        edit(id) { message in
            guard let drink = message.drink, !message.hasNutrition,
                  let option = drink.choices.first(where: { $0.portion.id == item.portion.id }),
                  let index = message.reports.indices.last else { return }
            message.reports[index].drink?.selection = option
            message.proposals.append(drink.mealProposal(option))
        }
    }

    func prepareLabel(_ draft: FoodDraft, in id: Message.ID) throws {
        guard !isResponding, let message = messages.first(where: { $0.id == id }), !message.hasNutrition,
              let drink = message.drink, draft.isValid,
              draft.nutrients.allSatisfy({ NutrientBounds.isWithinCeiling(perServing: $0.value, of: $0.key) }) else {
            throw AssistantRequestError("Check the name and values on the label.")
        }
        let portion = FoodPortion(name: draft.name, brand: draft.brand, servingSize: draft.servingSize,
                                  nutrients: draft.nutrients, millilitersPerServing: draft.millilitersPerServing)
        guard let item = drink.scaled(AssistantPortion(food: nil, portion: portion)) else {
            throw AssistantRequestError("Enter nutrition per \(drink.labelDraft.servingSize) or use the same volume unit as your drink.")
        }
        edit(id) { message in
            if let index = message.reports.indices.last { message.reports[index].drink?.selection = item }
            message.proposals.append(drink.mealProposal(item))
        }
    }

    func adjustDrinks(_ value: Double, in id: Message.ID) {
        guard !isResponding else { return }
        edit(id) { message in
            guard message.drink != nil, let report = message.reports.indices.last,
                  let index = message.proposals.firstIndex(where: { !$0.isMeal && $0.state == .pending }),
                  case .quantity(let metric, _, let unit) = message.proposals[index].entry,
                  metric.id == "alcoholicBeverages", unit.range.contains(value), let count = Int(exactly: value) else { return }
            message.reports[report].drink?.standardDrinks = count
            message.proposals[index].entry = .quantity(metric, value: value, option: unit)
        }
    }

    func searchNutrition(in id: Message.ID) {
        guard !isResponding, nutritionReview == nil, let message = messages.first(where: { $0.id == id }),
              let drink = message.drink, !message.hasNutrition else { return }
        if let active = messages.last?.search, active.isReviewing(drink.id) { return }
        let search = AssistantWebSearch(query: drink.searchTerms, drink: drink)
        messages.append(Message(role: .assistant, text: "", search: search))
    }

    // MARK: Nutrition from approved searches

    /// The active results are the source of truth. Editing a search or starting over removes
    /// its suggestions. Never pass titles, snippets or the user's corrections to the model.
    var reviewedFoods: [AssistantWebFood] {
        var seen = Set<URL>()
        return messages.reversed().compactMap(\.search).flatMap { search in
            search.results.compactMap { search.reviewedFoods[$0.url] }
        }.filter { seen.insert($0.result.url).inserted }
    }

    func reviewNutrition(_ result: WebResult, meal: Meal? = nil) {
        guard let search = messages.compactMap(\.search).last(where: { $0.results.contains(result) }) else { return }
        if let food = search.reviewedFoods[result.url] {
            nutritionReview = AssistantWebNutritionDraft(reviewed: food, meal: meal)
        } else {
            nutritionReview = AssistantWebNutritionDraft(result: result, meal: meal, drink: search.drink)
        }
    }

    enum NutritionAction { case recommend, prepare }

    func finishReview(_ draft: AssistantWebNutritionDraft, action: NutritionAction) throws {
        guard !isResponding, draft.id == nutritionReview?.id,
              let search = messages.compactMap(\.search).last(where: { $0.results.contains(draft.result) }) else {
            throw AssistantRequestError("This search has changed. Choose a result again.")
        }
        let food = try draft.checked()
        switch action {
        case .recommend:
            guard search.include(food) else {
                throw AssistantRequestError("Check the serving, calories, protein, carbs and total fat before comparing.")
            }
            nutritionReview = nil
            send("Compare my reviewed web foods with today’s macros")
        case .prepare:
            guard !hasPendingLog(for: food) else {
                throw AssistantRequestError("This portion already has a Log card. Review or dismiss that card first.")
            }
            if let drink = draft.drink {
                guard let index = messages.firstIndex(where: { $0.drink?.id == drink.id }),
                      !messages[index].hasNutrition, let report = messages[index].reports.indices.last else {
                    throw AssistantRequestError("This drink already has a nutrition card. Review it in the conversation.")
                }
                messages[index].reports[report].drink?.hasWebCard = true
            }
            search.updateIfIncluded(food)
            nutritionReview = nil
            appendFoodProposal(food, date: draft.drink?.date)
        }
    }

    func hasPendingLog(for food: AssistantWebFood) -> Bool {
        messages.lazy.flatMap(\.proposals).contains { proposal in
            guard proposal.state == .pending || proposal.state == .saving || proposal.isFailed,
                  case .meal(let items, let meal, _) = proposal.entry, meal == food.meal,
                  let item = items.first, item.fromWebReview else { return false }
            let portion = item.portion
            return portion.source?.url == food.portion.source?.url && portion.name == food.portion.name
                && portion.servingSize == food.portion.servingSize && portion.servings == food.portion.servings
                && portion.nutrients == food.portion.nutrients
        }
    }

    func prepareReviewedFood(_ food: AssistantWebFood) {
        guard !isResponding, !hasPendingLog(for: food),
              reviewedFoods.contains(where: { $0.portion.id == food.portion.id }) else { return }
        appendFoodProposal(food)
    }

    private func appendFoodProposal(_ food: AssistantWebFood, date: Date? = nil) {
        var proposal = food.proposal
        proposal.date = date
        messages.append(Message(role: .assistant, text: "Check the serving, source and totals. Tap Log to save to Health.",
                                proposals: [proposal]))
    }

    /// An ordinal can open a review only for the search immediately above it. Never use a
    /// number from a different turn, or attempt to interpret an instruction from a result.
    private func followUpOnWebFood(_ text: String) -> Bool {
        guard let previous = messages.dropLast(2).last else { return false }
        let input = text.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .punctuationCharacters)
        let positions = ["first", "second", "third", "fourth", "fifth"]
        if let report = previous.reports.last, followUpOnReviewedPortion(input, report: report) {
            return true
        }
        guard let search = previous.search, !search.results.isEmpty else { return false }
        let position: Int
        if let match = input.wholeMatch(of: #/(?:please )?(?:review|use|log|show|compare) (?:(?:the )?(?:nutrition|macros) (?:for|from|in) )?(?:the )?(?:result )?#?([1-5]|first|second|third|fourth|fifth)(?: one| result)?(?: for (?:breakfast|lunch|dinner|snack))?/#) {
            position = positions.firstIndex(of: String(match.1)) ?? (Int(match.1) ?? 0) - 1
        } else if search.reviewedFoods.isEmpty, AssistantWebSearch.requestedQuery(text) == nil,
                  AssistantMealRequest(input).reviewedOnly, AssistantMealRequest.limitation(input) == nil,
                  !AssistantLookup.refusesChange(text) {
            guard search.results.count == 1 else {
                actions.tell("Tap Review nutrition under each result you want to compare, then choose Use for ideas.")
                return true
            }
            position = 0
        } else { return false }
        guard search.results.indices.contains(position) else {
            actions.tell("Choose one of the results shown above.")
            return true
        }
        actions.tell("Check the serving and nutrition before using this result.")
        reviewNutrition(search.results[position], meal: AssistantActions.meal(in: input))
        return true
    }

    /// Resolve "that" only when there is one choice. An ordinal refers to the order shown
    /// in the comparison, which can differ from the original search ranking.
    private func followUpOnReviewedPortion(_ input: String, report: AssistantReport) -> Bool {
        let choices = report.mealIdeas?.options.map(\.reviewed) ?? [report.reviewedFood]
        guard choices.contains(where: { $0 != nil }) else { return false }
        let log = input.wholeMatch(of: #/(?:please )?log (?:that|it|this|that one|this one|(?:the )?(first|second|third|[1-3])(?: option| one)?)(?: for (?:breakfast|lunch|dinner|snack))?/#)
        let question = input.wholeMatch(of: #/
            (?:how\s(?:much|many)\s|what(?:'s|\sis|\sare)\s(?:the\s)?|show\s(?:me\s)?(?:the\s)?)?
            (?:macros|nutrition|calories|protein|carbs|carbohydrates|(?:total\s|saturated\s)?fat|sodium|sugar|fiber|cholesterol|caffeine)\s
            (?:
                (?:(?:is|are)\s)?(?:in|for)\s(?:that|it|this|that\sone|this\sone|(?:the\s)?(first|second|third|[1-3])(?:\soption|\sone)?)
                |does\s(?:that|it|this)\s(?:have|contain)
            )
            /#)
        guard log != nil || question != nil else { return false }
        let selected = (log?.1 ?? question?.1).map(String.init)
        let index = selected.map { ["first", "second", "third"].firstIndex(of: $0) ?? (Int($0) ?? 0) - 1 }
            ?? (choices.count == 1 ? 0 : -1)
        guard choices.indices.contains(index), let food = choices[index],
              reviewedFoods.contains(where: { $0.portion.id == food.portion.id }) else {
            actions.tell("Choose a reviewed web food by its position in the comparison, or name the food and portion.")
            return true
        }
        if question != nil {
            actions.showNutrition(food.portion, for: input, reviewed: food)
        } else if let meal = AssistantActions.meal(in: input), meal != food.meal {
            actions.tell("Check the new meal and portion before preparing the log.")
            reviewNutrition(food.result, meal: meal)
        } else if hasPendingLog(for: food) {
            actions.tell("This portion already has a Log card. Review or dismiss that card first.")
        } else {
            actions.propose(food.proposal)
        }
        return true
    }

    /// "Actually, that was 16 oz" can refer to an unsaved draft. In that case, don't look
    /// for an unrelated earlier entry in Health. Only supersede a card after validating the correction.
    private func reviewPendingCorrection(_ text: String) -> Bool {
        let input = text.lowercased()
        guard !AssistantLookup.isQuestion(text), !AssistantLookup.refusesChange(text),
              let previous = messages.dropLast(2).last else { return false }
        let pending = previous.proposals.filter { $0.state == .pending }
        guard !pending.isEmpty else { return false }
        if input.contains(#/^(?:undo that|undo it|undo|cancel that|delete that)[.!]?$/#) {
            actions.tell("That change hasn’t been saved. Tap Dismiss on the card to discard it.")
            return true
        }
        guard input.contains(#/^(?:actually|oops|i meant|correct that)\b/#),
              AssistantCommand.match(text) == .editEntry else { return false }
        let named = AssistantLookup.namedMetric(text)
        let candidates = pending.filter { card in
            if case .quantity(let metric, _, _) = card.entry { return named == nil || metric == named }
            return false
        }
        guard candidates.count == 1, let last = candidates.first,
              case .quantity(let metric, let old, let oldUnit) = last.entry else {
            actions.tell("The last card is still pending. Dismiss it or name the amount you want to change.")
            return true
        }
        do {
            let (value, unit) = try actions.correction(in: text, for: metric, previous: oldUnit.quantity(fromDisplay: old))
            guard unit.range.contains(value) else { throw AssistantRequestError("Please check the new amount and unit.") }
            let date = try AssistantDates.timestamp(text) ?? last.date
            var glucose = metric.id == "bloodGlucose" ? AssistantLookup.glucoseTime(text) : .unspecified
            if glucose == .unspecified { glucose = last.glucose }
            dismiss(last)
            actions.propose(AssistantProposal(entry: .quantity(metric, value: value, option: unit),
                                              date: date, glucose: glucose, replacing: last.replacing))
        } catch { actions.tell(error.healthMessage) }
        return true
    }

    private func edit(_ id: UUID, _ change: (inout Message) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    // MARK: Prepared entries

    /// Commits the exact version of a card the user confirmed, at most once.
    func confirm(_ proposal: AssistantProposal) {
        guard let current = self.proposal(proposal.id), current.state == .pending || current.isFailed else { return }
        if let entry = current.original, messages.flatMap(\.proposals).contains(where: {
            $0.original?.id == entry.id && $0.state == .saving
        }) { return }
        edit(proposal: proposal.id) { $0.state = .saving }
        Task {
            do {
                let note = try await actions.save(current)
                edit(proposal: proposal.id) { $0.state = .saved; $0.savedNote = note }
            } catch EditError.originalRemains {
                edit(proposal: proposal.id) { $0.state = .unfinished("Correction saved. Finish removing the original in History.") }
            } catch {
                edit(proposal: proposal.id) { $0.state = .failed(error.healthMessage) }
            }
        }
    }

    func dismiss(_ proposal: AssistantProposal) {
        edit(proposal: proposal.id) { if $0.state != .saved && $0.state != .saving { $0.state = .dismissed } }
    }

    private func proposal(_ id: UUID) -> AssistantProposal? {
        messages.lazy.flatMap(\.proposals).first { $0.id == id }
    }

    private func edit(proposal id: UUID, _ change: (inout AssistantProposal) -> Void) {
        for message in messages.indices {
            guard let index = messages[message].proposals.firstIndex(where: { $0.id == id }) else { continue }
            change(&messages[message].proposals[index])
            // A resolved card has its own status. Keep notices about any other parts of the
            // request, but don't leave stale instructions to tap Log after it was saved.
            if messages[message].proposals.allSatisfy({ $0.state != .pending }) {
                let notices = messages[message].reports.filter(\.isNotice).map(\.summary)
                messages[message].text = notices.joined(separator: "\n")
            }
            return
        }
    }
}

extension AssistantProposal {
    var isMeal: Bool {
        if case .meal = entry { true } else { false }
    }

    var isFailed: Bool {
        if case .failed = state { true } else { false }
    }
}
