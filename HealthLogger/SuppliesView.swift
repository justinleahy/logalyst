import Charts
import SwiftData
import SwiftUI
import UIKit

/// Everything the user is tracking that isn't health data, soonest to run out first, and what it costs.
struct SuppliesView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Supply.name) private var supplies: [Supply]
    /// Watched so amounts update when an entry arrives from another device.
    @Query private var entries: [SupplyEntry]
    @State private var creating = false
    @State private var refilling: Supply?
    @State private var using: Supply?
    @State private var deleting: Supply?
    @State private var usesLogged = 0

    private static let months = 6

    var body: some View {
        NavigationStack {
            // Predictions count from now, so they'd go stale if the app stayed open.
            TimelineView(.everyMinute) { _ in
                List {
                    if !supplies.isEmpty {
                        Section {
                            ForEach(sorted, id: \.supply.persistentModelID) { row(for: $0.supply, $0.forecast) }
                        } footer: {
                            Text("Swipe right on an item to log a refill.")
                        }
                        ForEach(currencies, id: \.self) { spendingSection(currency: $0) }
                    }
                }
            }
            .overlay {
                if supplies.isEmpty {
                    ContentUnavailableView {
                        Label("No Supplies Yet", systemImage: "shippingbox")
                    } description: {
                        Text("Track things you use up, like coffee pods, detergent or pet food, to see what they cost and when you'll need more.")
                    } actions: {
                        Button("Add Supply") { creating = true }
                    }
                }
            }
            .navigationTitle("Supplies")
            .navigationDestination(for: Supply.self) { SupplyDetailView(supply: $0) }
            .toolbar {
                Button("Add Supply", systemImage: "plus") { creating = true }
            }
            .sheet(isPresented: $creating) { NavigationStack { SupplyEditor() } }
            .sheet(item: $refilling) { supply in
                NavigationStack { SupplyEntryEditor(supply: supply, kind: .refill) }
            }
            .sheet(item: $using) { supply in
                NavigationStack { SupplyEntryEditor(supply: supply, kind: .use) }
            }
            .confirmDelete($deleting) { delete($0) }
            .sensoryFeedback(.success, trigger: usesLogged)
        }
    }

    private var sorted: [(supply: Supply, forecast: SupplyForecast)] {
        supplies.map { ($0, $0.forecast) }
            .sorted { ($0.1.runsOut ?? .distantFuture) < ($1.1.runsOut ?? .distantFuture) }
    }

    private func row(for supply: Supply, _ forecast: SupplyForecast) -> some View {
        NavigationLink(value: supply) {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(supply.name)
                        SupplyStatusText(supply: supply, forecast: forecast)
                            .font(.caption)
                    }
                } icon: {
                    Image(systemName: supply.symbol)
                }
                Spacer()
                if supply.tracksUse {
                    Button("Use") {
                        guard supply.useAmount > 0 else { return using = supply }
                        supply.log(SupplyEvent(kind: .use, date: .now, amount: supply.useAmount))
                        try? context.save()
                        usesLogged += 1
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .accessibilityLabel(supply.useAmount > 0 ? "Use \(supply.format(supply.useAmount)) of \(supply.name)"
                                        : "Use \(supply.name)")
                }
            }
        }
        .swipeActions(edge: .leading) {
            Button("Refill", systemImage: "cart.badge.plus") { refilling = supply }.tint(.green)
        }
        .swipeActions(edge: .trailing) {
            // Not the destructive role, which would remove the row before the delete is confirmed.
            Button("Delete", systemImage: "trash") { deleting = supply }.tint(.red)
        }
        .contextMenu {
            Button("Refill", systemImage: "cart.badge.plus") { refilling = supply }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = supply }
        }
    }

    // MARK: Spending

    /// Amounts in different currencies can't be added up, so each gets its own section. Nearly always just one.
    private var currencies: [String] {
        Set(supplies.filter { $0.events.contains { $0.cost != nil } }.map(\.currency)).sorted()
    }

    private func spendingSection(currency: String) -> some View {
        let supplies = supplies.filter { $0.currency == currency }
        let months = MonthlySpending.recent(Self.months, of: supplies.flatMap(\.events))
        let estimates = supplies.compactMap(\.forecast.monthlyCost)
        return Section {
            LabeledContent("Spent This Month", value: (months.last?.total ?? 0).formatted(.currency(code: currency)))
            if !estimates.isEmpty {
                LabeledContent("Estimated Use per Month",
                               value: estimates.reduce(0, +).formatted(.currency(code: currency)))
            }
            Chart(months) { month in
                BarMark(x: .value("Month", month.month, unit: .month), y: .value("Spent", month.total))
                    .foregroundStyle(Color.accentColor)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) {
                    AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                }
            }
            .chartYAxis {
                AxisMarks { AxisGridLine(); AxisValueLabel(format: .currency(code: currency).precision(.fractionLength(0))) }
            }
            .frame(height: 160)
            .padding(.vertical, 8)
        } header: {
            Text(currencies.count > 1 ? "Spending (\(currency))" : "Spending")
        } footer: {
            if !estimates.isEmpty {
                Text("Estimated from how fast you use each item and the last price you paid.")
            }
        }
    }

    private func delete(_ supply: Supply) {
        context.delete(supply)
        try? context.save()
    }
}

/// "12 pods left · runs out in 6 days"
private struct SupplyStatusText: View {
    let supply: Supply
    let forecast: SupplyForecast

    var body: some View {
        switch forecast.status(leadDays: supply.leadDays) {
        case .out:
            Text(supply.tracksUse ? "Out" : "Probably out").foregroundStyle(.red)
        case .low:
            Text(text).foregroundStyle(.orange)
        case .stocked, .unknown:
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var text: String {
        guard supply.tracksUse, let onHand = forecast.onHand else {
            // Without uses there's only an estimate, which reads oddly as an amount, like 0.06 bottles.
            return forecast.runsOutText.map { "Runs out \($0)" } ?? "No prediction yet"
        }
        let left = "\(supply.format(onHand)) left"
        return forecast.runsOutText.map { "\(left) · runs out \($0)" } ?? left
    }
}

// MARK: - Detail

/// One supply's prediction, costs and log.
struct SupplyDetailView: View {
    let supply: Supply

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var logging: SupplyEvent.Kind?
    @State private var editingEntry: SupplyEntry?
    @State private var deleting: Supply?
    @State private var isDeleted = false

    var body: some View {
        // The screen is still showing while it slides away, and a deleted supply can't be read.
        if isDeleted { Color.clear } else { content }
    }

    private var content: some View {
        let forecast = supply.forecast
        let entries = supply.entries
        let events = supply.events
        return List {
            Section {
                if supply.tracksUse, let onHand = forecast.onHand {
                    LabeledContent("Left", value: supply.format(onHand))
                }
                if let runsOut = forecast.runsOut {
                    if runsOut <= .now {
                        LabeledContent("Runs Out", value: supply.tracksUse ? "Out" : "Probably out")
                    } else {
                        LabeledContent("Runs Out") {
                            VStack(alignment: .trailing) {
                                Text(runsOut, format: .dateTime.month(.wide).day().year())
                                Text(forecast.runsOutText ?? "").font(.caption)
                            }
                        }
                    }
                }
                if let dailyUse = forecast.dailyUse {
                    LabeledContent("Average Use", value: supply.format(dailyUse: dailyUse))
                }
            } footer: {
                if forecast.dailyUse == nil {
                    Text(supply.tracksUse
                         ? "Log use for a few days to see when you'll run out."
                         : "Log another refill to see how long they last. If you remember when you last bought it, add that now for a prediction right away.")
                }
            }
            Section {
                if supply.tracksUse {
                    Button("Log Use", systemImage: "minus.circle") { logging = .use }
                }
                Button("Log Refill", systemImage: "cart.badge.plus") { logging = .refill }
                if supply.tracksUse {
                    Button("Set Amount Left", systemImage: "equal.circle") { logging = .count }
                }
            } footer: {
                if supply.tracksUse {
                    Text("Forgot to log some? Set the amount left, and the difference counts as used.")
                }
            }
            costSection(forecast)
            Section("Log") {
                ForEach(entries) { entry in
                    Button { editingEntry = entry } label: { row(for: entry.event, in: events) }
                        .foregroundStyle(.primary)
                }
                .onDelete { offsets in
                    offsets.map { entries[$0] }.forEach(context.delete)
                    try? context.save()
                }
            }
        }
        .navigationTitle(supply.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Edit", systemImage: "pencil") { editing = true }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = supply }
            }
        }
        .sheet(isPresented: $editing) { NavigationStack { SupplyEditor(supply: supply) } }
        .sheet(item: $logging) { kind in NavigationStack { SupplyEntryEditor(supply: supply, kind: kind) } }
        .sheet(item: $editingEntry) { entry in
            NavigationStack { SupplyEntryEditor(supply: supply, kind: entry.event.kind, entry: entry) }
        }
        .confirmDelete($deleting) { supply in
            isDeleted = true
            context.delete(supply)
            try? context.save()
            dismiss()
        }
    }

    @ViewBuilder
    private func costSection(_ forecast: SupplyForecast) -> some View {
        if let unitCost = forecast.unitCost {
            Section("Cost") {
                if !supply.unit.isEmpty {
                    LabeledContent("Per Unit (\(supply.unit))", value: supply.format(cost: unitCost))
                }
                if supply.tracksUse, let amount = supply.useAmount > 0 ? supply.useAmount : supply.events.averageUse {
                    LabeledContent(supply.useAmount > 0 ? "Per Use" : "Average Use",
                                   value: supply.format(cost: unitCost * amount))
                }
                if let monthlyCost = forecast.monthlyCost {
                    LabeledContent("Estimated per Month", value: supply.format(cost: monthlyCost))
                }
                LabeledContent("Spent in Total", value: supply.format(cost: supply.events.reduce(0) {
                    $1.kind == .refill ? $0 + ($1.cost ?? 0) : $0
                }))
            }
        }
    }

    private func row(for event: SupplyEvent, in events: [SupplyEvent]) -> some View {
        let cost = event.kind == .use ? events.unitCost(at: event.date).map { $0 * event.amount } : event.cost
        return HStack {
            Label(event.kind.title, systemImage: event.kind.systemImage)
            Spacer()
            VStack(alignment: .trailing) {
                Text([supply.format(event.amount), cost.map(supply.format(cost:))].compactMap(\.self)
                    .joined(separator: " · "))
                    .monospacedDigit()
                Text(event.date, format: .dateTime.month().day().year().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
    }
}

extension SupplyEvent.Kind: Identifiable {
    var id: Self { self }

    var title: String {
        switch self {
        case .refill: "Refill"
        case .use: "Use"
        case .count: "Amount Left"
        }
    }

    var systemImage: String {
        switch self {
        case .refill: "cart"
        case .use: "minus.circle"
        case .count: "equal.circle"
        }
    }
}

private extension UseMethod {
    var title: String {
        switch self {
        case .same: "Same Amount"
        case .amount: "Enter Amount"
        case .beforeAndAfter: "Weigh Before & After"
        case .measuringDevice: "Weigh Measuring Device"
        }
    }

    var explanation: String {
        switch self {
        case .same: "Tap Use each time, and the prediction follows how fast you go through it."
        case .amount: "Tap Use and enter how much, like the grams of a fluid. You'll see what each use costs."
        case .beforeAndAfter: "Tap Use and enter what the container weighs before and after. The difference is what you used."
        case .measuringDevice: "Tap Use and enter what the cup, syringe or other device weighs when filled. Its empty weight is subtracted."
        }
    }
}

private extension View {
    func confirmDelete(_ supply: Binding<Supply?>, action: @escaping (Supply) -> Void) -> some View {
        alert("Delete \(supply.wrappedValue?.name ?? "Supply")?",
              isPresented: Binding { supply.wrappedValue != nil } set: { if !$0 { supply.wrappedValue = nil } },
              presenting: supply.wrappedValue) { supply in
            Button("Delete", role: .destructive) { action(supply) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its refills, uses and costs are deleted too.")
        }
    }
}

// MARK: - Editors

/// Logs or corrects a refill, use or count.
struct SupplyEntryEditor: View {
    let supply: Supply
    let kind: SupplyEvent.Kind
    let entry: SupplyEntry?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var amount: Double?
    @State private var heavier: Double?
    @State private var lighter: Double?
    @State private var cost: Double?
    @State private var date: Date
    private let method: UseMethod
    private let lastWeight: Double?

    init(supply: Supply, kind: SupplyEvent.Kind, entry: SupplyEntry? = nil) {
        self.supply = supply
        self.kind = kind
        self.entry = entry
        // A refill is usually the same as the last one.
        let event = entry?.event ?? (kind == .refill ? supply.entries.first { $0.event.kind == .refill }?.event : nil)
        _amount = State(initialValue: event?.amount ?? (kind == .use && supply.useAmount > 0 ? supply.useAmount : nil))
        // The readings aren't kept, so a logged use is corrected by its amount.
        method = kind == .use && entry == nil ? supply.useMethod : .amount
        lastWeight = method == .beforeAndAfter ? supply.lastWeight : nil
        _heavier = State(initialValue: lastWeight)
        _lighter = State(initialValue: method == .measuringDevice ? supply.deviceWeight : nil)
        _cost = State(initialValue: event?.cost)
        _date = State(initialValue: entry?.date ?? .now)
    }

    var body: some View {
        Form {
            switch method {
            case .same, .amount:
                AmountField(title: kind == .count ? "Amount Left" : "Amount", unit: supply.unit, value: $amount)
            case .beforeAndAfter:
                Section {
                    AmountField(title: "Weight Before", unit: supply.unit, value: $heavier)
                    AmountField(title: "Weight After", unit: supply.unit, value: $lighter)
                } footer: {
                    if lastWeight != nil {
                        Text("Weight Before is from the last time you weighed it. Change it if it's different now.")
                    }
                }
            case .measuringDevice:
                Section {
                    AmountField(title: "Filled Weight", unit: supply.unit, value: $heavier)
                    AmountField(title: "Empty Weight", unit: supply.unit, value: $lighter)
                }
            }
            if isWeighed {
                LabeledContent("Used", value: usedAmount.map { supply.format($0) } ?? "–")
            }
            if kind == .refill {
                AmountField(title: "Total Cost", unit: supply.currency, prompt: "Optional", value: $cost)
            }
            if kind == .use, let unitCost = supply.events.unitCost(at: date) {
                LabeledContent("Cost", value: supply.format(cost: unitCost * (usedAmount ?? 0)))
            }
            DatePicker("Date", selection: $date, in: ...Date.now)
        }
        .navigationTitle(entry == nil ? newTitle : "Edit \(kind.title)")
        .navigationBarTitleDisplayMode(.inline)
        .cancelButton { dismiss() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(!isValid)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var newTitle: String {
        kind == .count ? "Set Amount Left" : "Log \(kind.title)"
    }

    private var isWeighed: Bool { method == .beforeAndAfter || method == .measuringDevice }

    private var usedAmount: Double? {
        isWeighed ? UseMethod.amount(heavier: heavier, lighter: lighter) : amount
    }

    private var isValid: Bool {
        guard let amount = usedAmount, (cost ?? 0) >= 0 else { return false }
        return kind == .count ? amount >= 0 : amount > 0
    }

    private func save() {
        guard let amount = usedAmount else { return }
        let event = SupplyEvent(kind: kind, date: date, amount: amount, cost: kind == .refill ? cost : nil)
        if let entry {
            // A corrected amount means the weight it came from was probably wrong too.
            if entry.event.amount != amount { entry.weightAfter = nil }
            entry.event = event
        } else {
            supply.log(event, weightAfter: method == .beforeAndAfter ? lighter : nil)
        }
        try? context.save()
        dismiss()
    }
}

/// Creates or edits a supply. A new one starts with what's on hand.
struct SupplyEditor: View {
    let supply: Supply?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(LogReminders.self) private var reminders
    @Environment(RefillReminders.self) private var refillReminders
    @State private var name: String
    @State private var symbol: String
    @State private var unit: String
    @State private var tracksUse: Bool
    @State private var method: UseMethod
    @State private var deviceWeight: Double?
    @State private var useAmount: Double?
    @State private var reminds: Bool
    @State private var leadDays: Int
    @State private var amount: Double?
    @State private var cost: Double?
    @State private var bought = Date.now

    init(supply: Supply? = nil) {
        self.supply = supply
        _name = State(initialValue: supply?.name ?? "")
        _symbol = State(initialValue: supply?.symbol ?? Supply.symbols[0])
        _unit = State(initialValue: supply?.unit ?? "")
        _tracksUse = State(initialValue: supply?.tracksUse ?? true)
        _method = State(initialValue: supply?.useMethod ?? .same)
        _deviceWeight = State(initialValue: supply.flatMap { $0.deviceWeight > 0 ? $0.deviceWeight : nil })
        _useAmount = State(initialValue: supply.map { $0.useAmount > 0 ? $0.useAmount : nil } ?? 1)
        _reminds = State(initialValue: supply?.remindsToRefill ?? true)
        _leadDays = State(initialValue: supply?.leadDays ?? 7)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    TextField("Name", text: $name, prompt: Text("Required")).multilineTextAlignment(.trailing)
                }
                LabeledContent("Unit") {
                    TextField("Unit", text: $unit, prompt: Text("pods, g, mL…"))
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        // Units are often abbreviations, which it would change to other words.
                        .autocorrectionDisabled()
                }
            }
            Section {
                Picker("Log", selection: $tracksUse) {
                    Text("Each Use").tag(true)
                    Text("Refills Only").tag(false)
                }
                .pickerStyle(.segmented)
                if tracksUse {
                    Picker("How Much", selection: $method) {
                        ForEach(UseMethod.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if method == .same {
                        AmountField(title: "Amount per Use", unit: trimmedUnit, value: $useAmount)
                    }
                    if method == .measuringDevice {
                        AmountField(title: "Empty Weight", unit: trimmedUnit, prompt: "Required", value: $deviceWeight)
                    }
                }
            } footer: {
                Text(tracksUse
                     ? method.explanation
                     : "Just log when you buy more. The prediction comes from how long refills last, so it starts with your second one.")
            }
            if supply == nil {
                Section {
                    AmountField(title: "Amount", unit: trimmedUnit, prompt: "Required", value: $amount)
                    AmountField(title: "Total Cost", unit: Supply.localCurrency, prompt: "Optional", value: $cost)
                    // Older stock would already be partly used, which only matters when uses are logged.
                    if !tracksUse {
                        DatePicker("Bought", selection: $bought, in: ...Date.now, displayedComponents: .date)
                    }
                } header: {
                    Text(tracksUse ? "What You Have Now" : "Last Refill")
                } footer: {
                    if tracksUse && method == .beforeAndAfter {
                        Text("Enter only the contents, without the container's own weight.")
                    }
                }
            }
            Section {
                Toggle("Remind Me to Refill", isOn: $reminds)
                if reminds {
                    Stepper("\(leadDays) \(leadDays == 1 ? "day" : "days") before", value: $leadDays, in: 0...60)
                }
            } footer: {
                if reminds && reminders.isDenied {
                    Text("Notifications are turned off for Logalyst. You can turn them on in Settings.")
                }
            }
            Section("Icon") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))], spacing: 8) {
                    ForEach(Supply.symbols, id: \.self) { symbolButton($0) }
                }
                .padding(.vertical, 4)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(supply == nil ? "New Supply" : "Edit Supply")
        .navigationBarTitleDisplayMode(.inline)
        .cancelButton { dismiss() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(!isValid)
            }
        }
    }

    private func symbolButton(_ name: String) -> some View {
        Button { symbol = name } label: {
            Image(systemName: name)
                .font(.title3)
                .frame(width: 44, height: 44)
                .background(symbol == name ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .foregroundStyle(symbol == name ? Color.accentColor : .secondary)
        .accessibilityAddTraits(symbol == name ? .isSelected : [])
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
    private var trimmedUnit: String { unit.trimmingCharacters(in: .whitespaces) }

    private var isValid: Bool {
        !trimmedName.isEmpty && (!tracksUse || isMethodValid)
            && (supply != nil || (amount ?? 0 > 0 && cost ?? 0 >= 0))
    }

    private var isMethodValid: Bool {
        switch method {
        case .same: useAmount ?? 0 > 0
        case .measuringDevice: deviceWeight ?? 0 > 0
        case .amount, .beforeAndAfter: true
        }
    }

    private func save() {
        let saved = supply ?? Supply(name: trimmedName)
        if supply == nil { context.insert(saved) }
        saved.name = trimmedName
        saved.symbol = symbol
        saved.unit = trimmedUnit
        saved.tracksUse = tracksUse
        if tracksUse {
            saved.setUse(method, amount: useAmount ?? 1)
            if method == .measuringDevice { saved.deviceWeight = deviceWeight ?? 0 }
        }
        saved.remindsToRefill = reminds
        saved.leadDays = leadDays
        if supply == nil, let amount {
            saved.log(SupplyEvent(kind: .refill, date: tracksUse ? .now : bought, amount: amount, cost: cost))
        }
        try? context.save()
        if reminds { refillReminders.requestPermission() }
        dismiss()
    }
}

/// A labeled number with its unit.
private struct AmountField: View {
    let title: String
    let unit: String
    var prompt = "0"
    @Binding var value: Double?

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(title, value: $value, format: .number, prompt: Text(prompt))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                if !unit.isEmpty { Text(unit) }
            }
        }
    }
}
