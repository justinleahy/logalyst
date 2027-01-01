import SwiftData
import SwiftUI

/// A conversation with the assistant: ask about what's recorded, or say what to log and confirm the card it shows.
struct AssistantView: View {
    @Environment(HealthStore.self) private var health
    @Environment(NutritionGoals.self) private var goals
    @Environment(LogReminders.self) private var reminders
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var conversation: AssistantConversation?
    @State private var draft = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let conversation, !conversation.messages.isEmpty {
                        ForEach(conversation.messages) { message in
                            MessageView(message: message, isWriting: conversation.isResponding
                                            && message.id == conversation.messages.last?.id,
                                        confirm: conversation.confirm, dismiss: conversation.dismiss)
                        }
                    } else {
                        introduction
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("Ask Logalyst")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(AssistantCommand.Group.allCases, id: \.self) { group in
                            Menu(group.rawValue) {
                                ForEach(group.examples, id: \.self) { example in
                                    Button(example) {
                                        draft = example
                                        isTyping = true
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("Examples", systemImage: "lightbulb")
                    }
                    .accessibilityIdentifier("Examples")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Chat", systemImage: "square.and.pencil") {
                        draft = ""
                        isTyping = false
                        conversation?.reset()
                    }
                    .disabled((conversation?.messages.isEmpty ?? true) && draft.isEmpty)
                }
            }
        }
        .onDisappear { conversation?.reset() }
        .task {
            guard conversation == nil else { return }
            conversation = AssistantConversation(
                actions: AssistantActions(health: health, goals: goals, context: modelContext, reminders: reminders))
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Ask about what you've logged, or say what to log.", systemImage: "sparkles")
                .font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(suggestions, id: \.self) { suggestion in
                    Button(suggestion) { send(suggestion) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .multilineTextAlignment(.leading)
                }
            }
            Text("Tap the lightbulb for examples. Review each change before confirming. The conversation stays on "
                 + "this iPhone. Only a web search you approve sends search terms to DuckDuckGo. Answers can be wrong. "
                 + "Logalyst doesn’t give medical advice.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Things to try, with water in the user's own unit.
    private var suggestions: [String] {
        var water = "Log a glass of water"
        if let option = health.unitOption(for: .water) {
            let amount = health.presets(for: .water, in: option).first ?? option.defaultValue
            water = "Log \(option.format(amount)) of water"
        }
        return [water, "How am I doing today?", "How much water did I drink this week?",
                "Give me a weekly report", "Search the web"]
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($isTyping)
                .accessibilityIdentifier("Assistant Message")
                .submitLabel(.send)
                .onSubmit { send(draft) }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.fill.tertiary, in: .rect(cornerRadius: 18))
            Button("Send", systemImage: "arrow.up.circle.fill") { send(draft) }
                .labelStyle(.iconOnly)
                .font(.title)
                .accessibilityIdentifier("Assistant Send")
                .disabled(!canSend)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && conversation?.isResponding == false
    }

    private func send(_ text: String) {
        guard let conversation, !conversation.isResponding,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        conversation.send(text)
        draft = ""
        isTyping = false
    }
}

private struct MessageView: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let message: AssistantConversation.Message
    /// Whether the reply is still being written.
    let isWriting: Bool
    let confirm: (AssistantProposal) -> Void
    let dismiss: (AssistantProposal) -> Void

    var body: some View {
        switch message.role {
        case .user:
            Text(message.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(.white)
                .background(.tint, in: .rect(cornerRadius: 18))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, textSize.isAccessibilitySize ? 0 : 40)
                .accessibilityLabel("You: \(message.text)")
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !message.text.isEmpty, message.search == nil {
                    Text(message.text)
                        .foregroundStyle(message.isError ? .secondary : .primary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.fill.tertiary, in: .rect(cornerRadius: 18))
                        .accessibilityLabel("Logalyst: \(message.text)")
                } else if isWriting, message.search == nil {
                    ProgressView()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .accessibilityLabel("Logalyst is answering")
                }
                if let search = message.search { WebSearchCard(search: search) }
                ForEach(message.reports.filter { !$0.isNotice }) { ReportCard(report: $0) }
                ForEach(message.proposals) { proposal in
                    ProposalCard(proposal: proposal, confirm: { confirm(proposal) }, dismiss: { dismiss(proposal) })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, textSize.isAccessibilitySize ? 0 : 40)
        }
    }
}

/// Health entries, settings and food drafts all share the same confirmation state.
private struct ProposalCard: View {
    let proposal: AssistantProposal
    let confirm: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(proposal.title).font(.headline)
                    Text(proposal.detail).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: proposal.systemImage).foregroundStyle(.tint)
            }
            .accessibilityElement(children: .combine)
            status
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
        .opacity(proposal.state == .dismissed ? 0.6 : 1)
    }

    @ViewBuilder private var status: some View {
        switch proposal.state {
        case .pending:
            buttons(title: proposal.button)
        case .saving:
            ProgressView().accessibilityLabel("Saving")
        case .saved:
            Label(proposal.savedNote.map { "\(proposal.success) · \($0)" } ?? proposal.success, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.subheadline)
        case .dismissed:
            Text(proposal.button == "Log" ? "Not logged" : "Dismissed").font(.subheadline).foregroundStyle(.secondary)
        case .unfinished(let message):
            Text(message).font(.subheadline).foregroundStyle(.red)
        case .failed(let message):
            Text(message).font(.subheadline).foregroundStyle(.red)
            buttons(title: "Try Again")
        }
    }

    private func buttons(title: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { actions(title: title) }.fixedSize()
            VStack(alignment: .leading) { actions(title: title) }
        }
    }

    @ViewBuilder private func actions(title: String) -> some View {
        Button(title, role: proposal.isDestructive ? .destructive : nil, action: confirm)
            .buttonStyle(.borderedProminent)
            .tint(proposal.isDestructive ? .red : .accentColor)
            .accessibilityLabel("\(title) \(proposal.title), \(proposal.detail)")
        Button("Dismiss", action: dismiss)
            .buttonStyle(.bordered)
    }
}

/// What was read from Health to answer a question.
private struct ReportCard: View {
    let report: AssistantReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(report.title, systemImage: report.systemImage).font(.headline)
            ForEach(report.lines) { line in
                LabeledContent {
                    Text(line.value)
                } label: {
                    Text(line.label)
                    if let note = line.note { Text(note) }
                }
            }
            if let footnote = report.footnote {
                Text(footnote).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
    }
}

/// Never make a network request on appear, on a keystroke, or in response to a tool invocation.
private struct WebSearchCard: View {
    @Bindable var search: AssistantWebSearch

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "globe").font(.headline)
            if let submitted = search.submitted { Text(submitted).font(.subheadline).bold() }
            switch search.state {
            case .review:
                Text("DuckDuckGo will receive these words and your IP address. Remove personal details before searching. "
                     + "Logalyst won’t attach your chat or Health records.")
                    .font(.footnote).foregroundStyle(.secondary)
                TextField("Search terms", text: $search.query, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("Public Search Query")
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !search.canSubmit && !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Use a single line of up to 250 characters.").font(.footnote).foregroundStyle(.red)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { controls }.fixedSize()
                    VStack(alignment: .leading) { controls }
                }
            case .loading:
                HStack {
                    ProgressView("Searching DuckDuckGo")
                    Spacer()
                    Button("Cancel", action: search.cancel)
                }
            case .results(let results):
                if results.isEmpty { Text("No web results found.") }
                ForEach(results) { result in
                    Divider()
                    Link(destination: result.url) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: result.url.host() ?? "").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: result.title).font(.subheadline.weight(.semibold))
                            if !result.snippet.isEmpty {
                                Text(verbatim: result.snippet).font(.footnote).foregroundStyle(.primary)
                            }
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .accessibilityIdentifier("Public Search Result")
                }
                more
            case .failed(let reason):
                Text(reason).font(.subheadline)
                more
            case .dismissed:
                Text("Search dismissed").foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
    }

    private var title: String {
        switch search.state {
        case .review: "Review web search"
        case .loading, .failed, .dismissed: "Web search"
        case .results: "DuckDuckGo results"
        }
    }

    @ViewBuilder private var controls: some View {
        Button("Search", action: search.submit)
            .buttonStyle(.borderedProminent)
            .disabled(!search.canSubmit)
        Button("Dismiss", action: search.cancel).buttonStyle(.bordered)
    }

    @ViewBuilder private var more: some View {
        if let query = search.submitted {
            Divider()
            Link("Open DuckDuckGo", destination: PublicSearch.url(query, browser: true))
            Button("Edit search", action: search.review)
        }
    }
}
