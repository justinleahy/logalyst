import SwiftUI

/// Nothing in this sheet writes Health. Preparing a log opens the ordinary confirmation card.
struct WebNutritionReview: View {
    @State var draft: AssistantWebNutritionDraft
    let conversation: AssistantConversation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.verticalSizeClass) private var height
    @State private var confirmingRead = false
    @State private var reading: Task<Void, Never>?
    @State private var problem: String?

    private var host: String { draft.result.url.host() ?? "this website" }
    private var scrollActions: Bool { textSize.isAccessibilitySize || height == .compact }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Link(destination: draft.result.url) {
                        Label { Text(verbatim: host) } icon: { Image(systemName: "arrow.up.right.square") }
                    }
                    if !draft.result.snippet.isEmpty && !draft.fromPage {
                        Text(verbatim: draft.result.snippet).font(.footnote).foregroundStyle(.secondary)
                    }
                    if reading != nil {
                        ProgressView("Reading nutrition")
                    } else {
                        Button("Read nutrition from page") { confirmingRead = true }
                    }
                } header: {
                    Text(draft.fromPage ? "Source page" : "Search result")
                } footer: {
                    Text(draft.fromPage ? "Loaded the page’s nutrition label. Check the serving and values before using them."
                         : "Check the serving and values against the source. A snippet can be incomplete or out of date.")
                }
                Section("Portion") {
                    if let drink = draft.drink {
                        Text("Your drink · \(drink.summary)").font(.subheadline)
                        Text("Check the variety and how many label servings you had. Alcohol can add calories beyond the macros.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    field("Food", prompt: "Food name", text: $draft.name)
                    field("One serving", prompt: "e.g. 1 bowl", text: $draft.serving)
                    field("Servings", prompt: "Count", text: $draft.servings).keyboardType(.decimalPad)
                    Picker("Meal", selection: $draft.meal) {
                        ForEach(Meal.allCases) { meal in Text(meal.title).tag(meal) }
                    }
                }
                Section {
                    ForEach(FoodNutrient.metrics) { metric in
                        if let unit = metric.unitOptions.first {
                            field("\(metric.name) (\(unit.label))", prompt: "Unknown",
                                  text: Binding(get: { draft.amounts[metric.id] ?? "" },
                                                set: { draft.amounts[metric.id] = $0 }))
                                .keyboardType(.decimalPad)
                        }
                    }
                } header: {
                    Text("Per serving")
                } footer: {
                    Text("Leave unknown amounts blank. Logalyst keeps the source link and the values you confirm with the Health entry.")
                }
                if scrollActions {
                    Section { reviewActions }
                }
            }
            .disabled(reading != nil)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Review nutrition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = nil }.accessibilityIdentifier("Finish nutrition edit")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !scrollActions && focused == nil {
                    reviewActions.padding(.horizontal).padding(.vertical, 10).background(.bar)
                }
            }
            .confirmationDialog("Read nutrition from \(host)?", isPresented: $confirmingRead,
                                titleVisibility: .visible) {
                Button("Read Page", action: readPage)
            } message: {
                Text("The site will receive a request for this page and your IP address. Logalyst won’t attach your search terms, other messages or Health data. A matching nutrition label will replace the fields here.")
            }
            .alert("Check nutrition", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
            .onDisappear { reading?.cancel() }
        }
    }

    @FocusState private var focused: String?

    private var reviewActions: some View {
        let checked = try? draft.checked()
        return VStack(spacing: 8) {
            if let food = checked, food.hasMacros {
                Text(MealMacro.allCases.map { macro in
                    let value = macro.unit.format(food.portion.amount(of: macro.rawValue))
                    return macro == .calories ? value : "\(value) \(macro == .fat ? "fat" : macro.label.lowercased())"
                }.joined(separator: " · "))
                .font(.footnote).monospacedDigit().multilineTextAlignment(.center)
            } else {
                Text("Ideas need a serving, calories, protein, carbs and total fat. You can log fewer nutrients.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { buttons(canCompare: checked?.hasMacros == true) }.fixedSize()
                VStack { buttons(canCompare: checked?.hasMacros == true) }
            }
            .disabled(reading != nil || conversation.isResponding)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private func field(_ title: String, prompt: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField("", text: text, prompt: Text(prompt))
                .accessibilityIdentifier("Web nutrition \(title)")
                .focused($focused, equals: title)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
        }
    }

    @ViewBuilder private func buttons(canCompare: Bool) -> some View {
        Button("Use for ideas") { finish(.recommend) }
            .buttonStyle(.borderedProminent)
            .disabled(!canCompare)
        Button("Prepare log") { finish(.prepare) }.buttonStyle(.bordered)
    }

    private func finish(_ action: AssistantConversation.NutritionAction) {
        do { try conversation.finishReview(draft, action: action) }
        catch { problem = error.healthMessage }
    }

    private func readPage() {
        guard reading == nil else { return }
        reading = Task {
            defer { reading = nil }
            do {
                let facts = try await PublicSearch.nutrition(in: draft.result)
                try Task.checkCancellation()
                try draft.replaceWithPage(facts)
            } catch {
                if !Task.isCancelled {
                    problem = "I couldn’t read one clear nutrition label from this page. Check the link and enter the values here."
                }
            }
        }
    }
}
