import Charts
import HealthKit
import SwiftUI

/// Remains open after saving so the next body part can be measured on the same connection.
struct TapeMeasurementsView: View {
    @Environment(HealthStore.self) private var health
    @Environment(BodyMeasurementStore.self) private var measurements
    @Environment(\.dismiss) private var dismiss
    @State private var tape = SmartTape()
    @State private var part: BodyPart
    @State private var chosenUnit: UnitOption?
    @State private var manualCentimeters: Double?
    @State private var date: Date?
    @State private var savedCentimeters: Double?
    @State private var isSaving = false
    @State private var error: String?
    @FocusState private var focused: Bool
    private let editing: BodyMeasurement?
    private let onSaved: (() -> Void)?

    init(part: BodyPart, editing: BodyMeasurement? = nil, unit: UnitOption? = nil, onSaved: (() -> Void)? = nil) {
        self.editing = editing
        self.onSaved = onSaved
        _part = State(initialValue: part)
        _chosenUnit = State(initialValue: unit)
        _manualCentimeters = State(initialValue: editing?.centimeters)
        _date = State(initialValue: editing?.date)
    }

    var body: some View {
        Form {
            Section {
                if editing == nil {
                    Menu {
                        Picker("Body Part", selection: $part) {
                            ForEach(BodyPart.allCases) { Text($0.name).tag($0) }
                        }
                    } label: {
                        HStack {
                            Text("Body Part").foregroundStyle(Color.primary)
                            Spacer()
                            Text(part.name)
                            Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                }
                MeasurementDiagramRow(part: part, onSelect: guideSelection)
                Picker("Unit", selection: Binding(get: { unit }, set: { chosenUnit = $0 })) {
                    ForEach(Metric.waist.unitOptions, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if !tape.isMeasuring {
                    HStack {
                        TextField("Measurement", value: manualValue,
                                  format: .number.precision(.fractionLength(0...unit.fractionDigits)))
                            .keyboardType(.decimalPad)
                            .font(.title2.monospacedDigit())
                            .focused($focused)
                        Text(unit.label).foregroundStyle(.secondary)
                    }
                }
                if let savedCentimeters {
                    let amount = unit.format(unit.displayLength(centimeters: savedCentimeters))
                    Label("Saved \(part.name) · \(amount)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    if let next = part.next {
                        Button("Measure \(next.name)", systemImage: "arrow.right") { part = next }
                    }
                }
            } footer: {
                if let message = validationMessage {
                    Text(message)
                        .foregroundStyle(.red)
                }
            }

            TapeSection(tape: tape, unit: unit)

            Section {
                FittedDatePicker(title: "Date & Time", selection: Binding(get: { date ?? .now }, set: { date = $0 }),
                                 range: .distantPast ... .now)
            } footer: {
                Text(healthMetric != nil ? "Saves to Apple Health." : "Saves only on this iPhone.")
            }

            if editing == nil {
                TapeHistory(part: part, unit: unit) { savedCentimeters = nil }
                    .id(part)
            }
        }
        .disabled(isSaving)
        .tapeSession(tape)
        .onDisappear { savedCentimeters = nil }
        .navigationTitle(editing == nil ? "Tape Measurements" : "Edit \(part.name)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(!isValid || isSaving)
            }
        }
        .entryKeyboardDone(when: focused) { focused = false }
        .onChange(of: part) {
            manualCentimeters = nil
            savedCentimeters = nil
            tape.clear()
        }
        .onChange(of: centimeters) { _, value in
            if value != nil { savedCentimeters = nil }
        }
        .sensoryFeedback(.success, trigger: savedCentimeters) { _, new in new != nil }
        .alert("Couldn't Save", isPresented: .constant(error != nil)) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var unit: UnitOption { chosenUnit ?? health.lengthUnit(for: part) }

    private var canSelectFromGuide: Bool {
        editing == nil && manualCentimeters == nil && tape.reading.held == nil
    }

    private var guideSelection: ((BodyPart) -> Void)? {
        guard canSelectFromGuide else { return nil }
        return { selection in
            // A physical button press can hold a reading while the guide is open.
            guard canSelectFromGuide else { return }
            part = selection
        }
    }

    /// Keep older hip entries local when editing after an upgrade that adds Health support.
    private var healthMetric: Metric? { editing == nil ? part.metric : nil }

    private var centimeters: Double? {
        tape.isMeasuring ? tape.reading.held : manualCentimeters
    }

    private var manualValue: Binding<Double?> {
        Binding {
            manualCentimeters.map(unit.displayLength(centimeters:))
        } set: { value in
            manualCentimeters = value.map(unit.centimeters(fromDisplay:))
        }
    }

    private var validationMessage: String? {
        guard let centimeters else { return nil }
        if healthMetric != nil && !unit.range.contains(unit.displayLength(centimeters: centimeters)) {
            return "Enter a value from \(unit.format(unit.range.lowerBound)) to \(unit.format(unit.range.upperBound))."
        }
        guard BodyMeasurement.centimeterRange.contains(centimeters) else {
            return "Enter a positive measurement within the tape’s range."
        }
        return nil
    }

    private var isValid: Bool {
        centimeters != nil && validationMessage == nil
    }

    private func save() {
        guard !isSaving, isValid, let centimeters else { return }
        focused = false
        isSaving = true
        let entry = BodyMeasurement(id: editing?.id ?? UUID(), part: part, centimeters: centimeters, date: date ?? .now)
        let metric = healthMetric
        Task {
            defer { isSaving = false }
            do {
                if let metric {
                    // Store the exact centimeter reading even when the screen shows rounded inches.
                    try await health.saveQuantity(metric, value: centimeters, option: Metric.circumferenceCentimeters,
                                                  date: entry.date)
                } else {
                    try measurements.save(entry)
                }
                if editing != nil {
                    if let onSaved { onSaved() } else { dismiss() }
                } else {
                    tape.clear()
                    manualCentimeters = nil
                    date = nil
                    savedCentimeters = centimeters
                }
            } catch {
                self.error = error.healthMessage
            }
        }
    }
}

private struct TapeHistory: View {
    let part: BodyPart
    let unit: UnitOption
    let onDelete: () -> Void
    @Environment(HealthStore.self) private var health
    @Environment(BodyMeasurementStore.self) private var measurements
    @State private var healthEntries: [LoggedEntry] = []
    @State private var error: String?

    private struct Point: Identifiable {
        let item: HistoryItem
        let value: Double
        var id: UUID { item.id }
    }

    /// After an iOS upgrade there can be both older local hips and newer Health entries.
    private var points: [Point] {
        var results = measurements.entries.filter { $0.part == part }.map {
            Point(item: .local($0), value: unit.displayLength(centimeters: $0.centimeters))
        }
        if let metric = part.metric {
            for entry in healthEntries where entry.metric == metric {
                if let sample = entry.sample as? HKQuantitySample {
                    results.append(Point(item: .health(entry), value: unit.displayValue(from: sample.quantity)))
                }
            }
        }
        return results.sorted { $0.item.date > $1.item.date }
    }

    var body: some View {
        let readings = points
        Section("\(part.name) History") {
            if readings.isEmpty {
                Text("No measurements yet.").foregroundStyle(.secondary)
            }
            if readings.count > 1 {
                Chart(readings.reversed()) { point in
                    LineMark(x: .value("Date", point.item.date), y: .value(unit.label, point.value))
                        .symbol(.circle)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 140)
                .padding(.vertical, 6)
            }
            ForEach(readings) { point in
                NavigationLink {
                    point.item.editor(in: unit)
                } label: {
                    LabeledContent(point.item.date.formatted(date: .abbreviated, time: .shortened),
                                   value: unit.format(point.value))
                        .monospacedDigit()
                }
            }
            .onDelete { offsets in
                let items = offsets.map { readings[$0].item }
                Task {
                    do {
                        for item in items { try await item.delete(health: health, measurements: measurements) }
                        onDelete()
                    } catch { self.error = error.healthMessage }
                }
            }
        }
        .task(id: health.changeCount) {
            // Hips can have local entries from before HealthKit supported them.
            if part != .waist {
                do { try measurements.load() }
                catch { self.error = error.localizedDescription }
            }
            guard let metric = part.metric else { return }
            do {
                healthEntries = try await health.recentEntries(of: [metric], includingFoods: false, limit: nil)
            } catch {
                if !Task.isCancelled { self.error = error.healthMessage }
            }
        }
        .alert("Couldn't Update History", isPresented: .constant(error != nil)) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }
}
