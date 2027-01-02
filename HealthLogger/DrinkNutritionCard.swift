import SwiftUI

/// The count has its own Log button. Selecting a label only prepares the food card.
struct DrinkNutritionCard: View {
    let drink: AssistantDrink
    let messageID: AssistantConversation.Message.ID
    let conversation: AssistantConversation
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var enteringLabel = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Nutrition", systemImage: "fork.knife").font(.headline)
            if !drink.choices.isEmpty {
                Text("Which label matches your drink?").font(.subheadline)
                ForEach(drink.choices, id: \.portion.id) { option in
                    if textSize.isAccessibilitySize { details(option) }
                    Button {
                        conversation.chooseNutrition(option, in: messageID)
                    } label: {
                        if textSize.isAccessibilitySize {
                            Text("Choose label").font(.subheadline)
                        } else {
                            HStack {
                                details(option)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.bold())
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 10))
                    .accessibilityLabel("Choose \(option.portion.name), \(option.portion.summary)")
                }
            } else {
                Text(drink.volume == nil
                     ? "Reply with the size, like “12 fl oz”, or use the label on your drink."
                     : "Use the label on your drink or review a web search for its nutrition.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack { buttons }.fixedSize()
                VStack(alignment: .leading) { buttons }
            }
            .font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.background.secondary, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
        .disabled(conversation.isResponding)
        .sheet(isPresented: $enteringLabel) {
            NavigationStack {
                FoodEditor(reviewing: drink.labelDraft) { draft in
                    try conversation.prepareLabel(draft, in: messageID)
                    enteringLabel = false
                }
                .cancelButton { enteringLabel = false }
            }
        }
    }

    private func details(_ option: AssistantPortion) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(option.portion.name).font(.headline)
            Text(option.portion.summary).font(.subheadline)
            Text(option.food == nil ? "Package label" : "My Foods").font(.caption).foregroundStyle(Color.secondary)
        }
        .foregroundStyle(Color.primary)
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder private var buttons: some View {
        Button("Enter label") { enteringLabel = true }
        Button("Look up nutrition") { conversation.searchNutrition(in: messageID) }
            .buttonStyle(.bordered)
            .disabled(conversation.messages.last?.search?.isReviewing(drink.id) == true)
    }
}

struct DrinkNutritionDetails: View {
    let portion: FoodPortion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !portion.brand.isEmpty { Text(portion.brand) }
            if let source = portion.source, source.url.isSecureWeb {
                Link("Label · \(source.provider)", destination: source.url)
            }
            DisclosureGroup("Nutrient totals") {
                ForEach(FoodNutrient.metrics) { metric in
                    if let total = portion.knownAmount(of: metric.id), let unit = metric.unitOptions.first {
                        LabeledContent(metric.name, value: AssistantWebFood.format(total, in: unit))
                    }
                }
            }
        }
        .font(.subheadline)
    }
}
