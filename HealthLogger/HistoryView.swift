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

    @ViewBuilder func editor(in unit: UnitOption? = nil, onSaved: (() -> Void)? = nil) -> some View {
        switch self {
        case .health(let entry):
            if let metric = entry.metric {
                EntryView(metric: metric, editing: entry, initialUnit: unit, onSaved: onSaved)
            } else if entry.food != nil {
                LogFoodView(editing: entry, onSaved: onSaved)
            }
        case .local(let entry):
            TapeMeasurementsView(part: entry.part, editing: entry, unit: unit, onSaved: onSaved)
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var entries: [LoggedEntry] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var selection: HistoryItem?

    var body: some View {
        // The list beside the entry on a wide screen, like iPhone Duo's inner display; a stack everywhere else.
        SidebarDetailView(selection: $selection) {
            List {
                UnfinishedEditsSection { self.error = $0 }
                ForEach(groupedByDay, id: \.day) { group in
                    Section(group.day.formatted(date: .complete, time: .omitted)) {
                        ForEach(group.entries) { entry in
                            let link = SidebarLink(value: entry, selection: $selection) { row(for: entry) }
                            if case .health(let logged) = entry {
                                link.logAgainActions(logged, in: health) { self.error = $0 }
                            } else {
                                link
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
        } detail: { entry in
            // Tied to the selection rather than the row, so the list reloading after the edit saves doesn't
            // close it early.
            entry.editor(onSaved: { selection = nil }).id(entry)
        } placeholder: {
            ContentUnavailableView("No Entry Selected", systemImage: "clock",
                                   description: Text("Choose an entry to change it."))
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
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout())
        return layout {
            Label(title, systemImage: image)
                .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing) {
                Text(value)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.date, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                for entry in toDelete {
                    try await entry.delete(health: health, measurements: measurements)
                    if selection == entry { selection = nil }
                }
            } catch {
                self.error = error.healthMessage
            }
        }
    }
}
