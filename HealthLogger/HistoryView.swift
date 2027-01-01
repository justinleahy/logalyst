import SwiftUI
import UIKit

/// A local circumference has no HKSample. Keep that distinction through editing and deletion.
enum HistoryItem: Identifiable, Hashable {
    case health(LoggedEntry)
    case local(BodyMeasurement)

    var id: UUID {
        switch self {
        case .health(let entry): entry.id
        case .local(let entry): entry.id
        }
    }

    var date: Date {
        switch self {
        case .health(let entry): entry.date
        case .local(let entry): entry.date
        }
    }

    @ViewBuilder func editor(in unit: UnitOption? = nil) -> some View {
        switch self {
        case .health(let entry):
            if let metric = entry.metric { EntryView(metric: metric, editing: entry, initialUnit: unit) }
        case .local(let entry):
            TapeMeasurementsView(part: entry.part, editing: entry, unit: unit)
        }
    }

    func delete(health: HealthStore, measurements: BodyMeasurementStore) async throws {
        switch self {
        case .health(let entry): try await health.delete(entry)
        case .local(let entry): try measurements.delete(entry)
        }
    }
}

struct HistoryView: View {
    @Environment(HealthStore.self) private var health
    @Environment(BodyMeasurementStore.self) private var measurements
    @State private var entries: [LoggedEntry] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(groupedByDay, id: \.day) { group in
                    Section(group.day.formatted(date: .complete, time: .omitted)) {
                        ForEach(group.entries) { entry in
                            // Foods aren't editable here; they're logged by the serving from My Foods.
                            if case .health(let food) = entry, food.metric == nil {
                                row(for: entry).logAgainActions(food, in: health) { self.error = $0 }
                            } else {
                                NavigationLink(value: entry) { row(for: entry) }
                            }
                        }
                        .onDelete { offsets in delete(offsets.map { group.entries[$0] }) }
                    }
                }
            }
            .overlay {
                if loaded && entries.isEmpty && measurements.entries.isEmpty {
                    ContentUnavailableView("No Entries Yet", systemImage: "list.bullet.clipboard",
                                           description: Text("Things you log here or on Apple Watch show up in this list."))
                }
            }
            .navigationTitle("History")
            // Tied to the value rather than the row, so the list reloading after the edit saves doesn't pop it early.
            .navigationDestination(for: HistoryItem.self) { $0.editor() }
            .toolbar { EditButton() }
            .refreshable { await reload() }
            .task(id: health.changeCount) { await reload() }
            // Loads that ran while the phone was locked (such as when iOS prewarms the app) failed, so retry on unlock.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                Task { await reload() }
            }
            .alert("Something Went Wrong", isPresented: .constant(error != nil)) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func row(for item: HistoryItem) -> some View {
        let title: String
        let image: String
        let value: String
        switch item {
        case .health(let entry):
            (title, image, value) = (entry.title, entry.systemImage, entry.valueText)
        case .local(let entry):
            let unit = health.lengthUnit(for: entry.part)
            title = entry.part.name
            image = "ruler"
            value = unit.format(unit.displayLength(centimeters: entry.centimeters))
        }
        return HStack {
            Label(title, systemImage: image)
            Spacer()
            VStack(alignment: .trailing) {
                Text(value).monospacedDigit()
                Text(item.date, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var groupedByDay: [(day: Date, entries: [HistoryItem])] {
        let calendar = Calendar.current
        let all = entries.map(HistoryItem.health) + measurements.entries.map(HistoryItem.local)
        let groups = Dictionary(grouping: all.sorted { $0.date > $1.date }) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!) }
    }

    private func reload() async {
        do { try measurements.load() }
        catch { self.error = error.localizedDescription }
        do {
            entries = try await health.recentEntries()
        } catch where error.isHealthDataLocked {
            // Keep what's showing; this reloads once the phone is unlocked.
        } catch {
            self.error = error.healthMessage
        }
        loaded = true
    }

    private func delete(_ toDelete: [HistoryItem]) {
        Task {
            do {
                for entry in toDelete { try await entry.delete(health: health, measurements: measurements) }
            } catch {
                self.error = error.healthMessage
            }
        }
    }
}
