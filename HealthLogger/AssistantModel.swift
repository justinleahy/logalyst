import Foundation
import FoundationModels
import Observation

/// The assistant users talk to: Apple Intelligence's on-device model, given the actions in `AssistantActions` as
/// tools. What's said, and the health data it reads, stay on the iPhone, and a conversation is kept only while its
/// screen is open.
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

        You are not a doctor. Do not diagnose, say whether a reading is good or bad, or give medical advice. For \
        that, suggest a health professional.

        If the user says hello or thanks, answer politely and ask what they would like to log. If a message has \
        nothing to do with health logging, do not use a tool: tell the user you can only log entries and answer \
        questions about what is recorded.

        Reply in one or two short plain sentences, without markdown or lists.

        Some things are done in the app's tabs instead: adding new foods and setting goals in Nutrition, tape \
        measurements and toothbrushing in Log, editing or deleting entries in History, reminders and units in \
        Options.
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
        session = Self.makeSession(actions)
        session.prewarm()
    }

    private static func makeSession(_ actions: AssistantActions) -> LanguageModelSession {
        LanguageModelSession(
            tools: [LogNumberTool(actions: actions), LogBloodPressureTool(actions: actions),
                    LogSymptomTool(actions: actions), LogFoodTool(actions: actions),
                    TodaySummaryTool(actions: actions), HistoryTool(actions: actions)],
            instructions: Assistant.instructions())
    }

    func reset() {
        session = Self.makeSession(actions)
    }

    func respond(to text: String, update: (String) -> Void) async throws {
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
    let description = "Prepares a symptom the user has, such as a headache or nausea, for the user to confirm."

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
    let description = "Prepares one of the user's saved foods or recipes, by the serving, for the user to confirm."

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
    let description = "Reads one metric, symptom or kind of Apple Health data over the last days: daily totals for water, calories or steps, or the readings for weight, blood pressure, heart rate or sleep."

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
        var isError = false
    }

    private(set) var messages: [Message] = []
    private(set) var isResponding = false
    private let actions: AssistantActions
    private let responder: (any AssistantResponder)?
    private var task: Task<Void, Never>?

    init(actions: AssistantActions) {
        self.actions = actions
        responder = Assistant.responder(actions: actions)
        actions.propose = { [weak self] proposal in
            guard let self, let last = messages.indices.last, messages[last].role == .assistant else { return }
            messages[last].proposals.append(proposal)
        }
        actions.show = { [weak self] report in
            guard let self, let last = messages.indices.last, messages[last].role == .assistant else { return }
            messages[last].reports.append(report)
        }
    }

    func send(_ text: String) {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Assistant.maxMessageLength))
        guard !text.isEmpty, !isResponding else { return }
        messages.append(Message(role: .user, text: text))
        // An amount may come in the message after the one that said what to log ("log my weight", then "182").
        actions.userText = messages.filter { $0.role == .user }.suffix(2).map(\.text).joined(separator: "\n")
        messages.append(Message(role: .assistant, text: ""))
        isResponding = true
        task = Task {
            await respond(to: text)
            isResponding = false
        }
    }

    /// Starts over, forgetting what was said. Entries already logged stay logged.
    func reset() {
        task?.cancel()
        task = nil
        responder?.reset()
        messages = []
        isResponding = false
    }

    private func respond(to text: String) async {
        let id = messages[messages.count - 1].id
        guard let responder else {
            edit(id) { $0.text = "Apple Intelligence isn't available right now. Check that it's turned on in Settings." }
            return
        }
        for attempt in 0..<2 {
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
            if !message.proposals.isEmpty {
                message.text = message.proposals.count == 1 ? "Here's what I prepared. Tap Log to save it."
                    : "Here's what I prepared. Tap Log on each one to save it."
            } else if !message.reports.isEmpty {
                // The model may read the same thing twice.
                var summaries: [String] = []
                for summary in message.reports.map(\.summary) where !summaries.contains(summary) {
                    summaries.append(summary)
                }
                message.text = summaries.joined(separator: "\n\n")
            }
            message.text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.text.isEmpty, message.proposals.isEmpty, message.reports.isEmpty {
                message.text = "I didn't get an answer. Try asking again."
                message.isError = true
            }
        }
    }

    private func edit(_ id: UUID, _ change: (inout Message) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    // MARK: Prepared entries

    /// Saves a prepared entry the user tapped Log on.
    func confirm(_ proposal: AssistantProposal) {
        guard let current = self.proposal(proposal.id), current.state == .pending || current.isFailed else { return }
        edit(proposal: proposal.id) { $0.state = .saving }
        Task {
            do {
                let note = try await actions.save(current)
                edit(proposal: proposal.id) { $0.state = .saved; $0.savedNote = note }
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
            return
        }
    }
}

extension AssistantProposal {
    var isFailed: Bool {
        if case .failed = state { true } else { false }
    }
}
