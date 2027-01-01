import SwiftData
import SwiftUI

/// A conversation with the assistant: ask about what's recorded, or say what to log and confirm the card it shows.
struct AssistantView: View {
    @Environment(HealthStore.self) private var health
    @Environment(NutritionGoals.self) private var goals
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
                    Button("New Chat", systemImage: "square.and.pencil") { conversation?.reset() }
                        .disabled(conversation?.messages.isEmpty ?? true)
                }
            }
        }
        .task {
            guard conversation == nil else { return }
            conversation = AssistantConversation(
                actions: AssistantActions(health: health, goals: goals, context: modelContext))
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
            Text("Answers come from Apple Intelligence on this iPhone and can be wrong. Nothing is saved until "
                 + "you tap Log, and what you say isn't kept or sent anywhere. Logalyst doesn't give medical advice.")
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
                "Log blood pressure 120 over 80"]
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
    }
}

private struct MessageView: View {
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
                .padding(.leading, 40)
                .accessibilityLabel("You: \(message.text)")
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !message.text.isEmpty {
                    Text(message.text)
                        .foregroundStyle(message.isError ? .secondary : .primary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.fill.tertiary, in: .rect(cornerRadius: 18))
                        .accessibilityLabel("Logalyst: \(message.text)")
                } else if isWriting {
                    ProgressView()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .accessibilityLabel("Logalyst is answering")
                }
                ForEach(message.reports.filter { !$0.isNotice }) { ReportCard(report: $0) }
                ForEach(message.proposals) { proposal in
                    ProposalCard(proposal: proposal, confirm: { confirm(proposal) }, dismiss: { dismiss(proposal) })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 40)
        }
    }
}

/// An entry the assistant prepared, which is saved only when Log is tapped.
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
            buttons(title: "Log")
        case .saving:
            ProgressView().accessibilityLabel("Logging")
        case .saved:
            Label(proposal.savedNote.map { "Logged · \($0)" } ?? "Logged", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.subheadline)
        case .dismissed:
            Text("Not logged").font(.subheadline).foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).font(.subheadline).foregroundStyle(.red)
            buttons(title: "Try Again")
        }
    }

    private func buttons(title: String) -> some View {
        HStack {
            Button(title, action: confirm)
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("\(title) \(proposal.title), \(proposal.detail)")
            Button("Dismiss", action: dismiss)
                .buttonStyle(.bordered)
        }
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
