import SwiftUI
import UIKit

struct HistoryView: View {
    @Environment(HealthStore.self) private var health
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var entries: [LoggedEntry] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var selection: LoggedEntry?

    var body: some View {
        // The list beside the entry on a wide screen, like iPhone Duo's inner display; a stack everywhere else.
        SidebarDetailView(selection: $selection) {
            List {
                UnfinishedEditsSection { self.error = $0 }
                ForEach(groupedByDay, id: \.day) { group in
                    Section(group.day.formatted(date: .complete, time: .omitted)) {
                        ForEach(group.entries) { entry in
                            SidebarLink(value: entry, selection: $selection) { row(for: entry) }
                                .logAgainActions(entry, in: health) { self.error = $0 }
                        }
                        .onDelete { offsets in delete(offsets.map { group.entries[$0] }) }
                    }
                }
            }
            .overlay {
                if loaded && entries.isEmpty {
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
            if let metric = entry.metric {
                EntryView(metric: metric, editing: entry, onSaved: { selection = nil }).id(entry)
            } else if entry.food != nil {
                LogFoodView(editing: entry, onSaved: { selection = nil }).id(entry)
            }
        } placeholder: {
            ContentUnavailableView("No Entry Selected", systemImage: "clock",
                                   description: Text("Choose an entry to change it."))
        }
    }

    private func row(for entry: LoggedEntry) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout())
        return layout {
            Label(entry.title, systemImage: entry.systemImage)
                .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            VStack(alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing) {
                Text(entry.valueText)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Text(entry.date, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var groupedByDay: [(day: Date, entries: [LoggedEntry])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!) }
    }

    private func reload() async {
        do {
            entries = try await health.recentEntries()
        } catch where error.isHealthDataLocked {
            // Keep what's showing; this reloads once the phone is unlocked.
        } catch {
            self.error = error.healthMessage
        }
        loaded = true
    }

    private func delete(_ toDelete: [LoggedEntry]) {
        Task {
            do {
                for entry in toDelete { try await health.delete(entry) }
            } catch {
                self.error = error.healthMessage
            }
        }
    }
}
