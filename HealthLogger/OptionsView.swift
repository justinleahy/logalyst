import SwiftUI

struct OptionsView: View {
    @Environment(HealthStore.self) private var health
    @Environment(LogReminders.self) private var reminders
    @State private var selection: Page?

    /// The screens Options opens.
    private enum Page: Hashable {
        case reminders, units, tipJar
    }

    var body: some View {
        // The list beside the open screen on a wide screen, like iPhone Duo's inner display; a stack everywhere else.
        SidebarDetailView(selection: $selection) {
            Form {
                Section {
                    SidebarLink(value: .reminders, selection: $selection) {
                        LabeledContent {
                            Text(reminderCount == 0 ? "Off" : "\(reminderCount) On")
                        } label: {
                            Label("Log Reminders", systemImage: "bell")
                        }
                    }
                } footer: {
                    Text("Get reminded to log water, blood pressure, weight or any other metric, on a schedule you choose.")
                }
                Section {
                    SidebarLink(value: .units, selection: $selection) {
                        LabeledContent {
                            Text(customUnitCount == 0 ? "Automatic" : "\(customUnitCount) Custom")
                        } label: {
                            Label("Units", systemImage: "ruler")
                        }
                    }
                } footer: {
                    Text("Choose how values are shown and entered, like kilograms or pounds.")
                }
                Section {
                    SidebarLink(value: .tipJar, selection: $selection) {
                        Label("Tip Jar", systemImage: "heart")
                    }
                } footer: {
                    Text("Enjoying Logalyst? Leave a tip to support its development.")
                }
                Section("About") {
                    LabeledContent("Version", value: bundleValue("CFBundleShortVersionString"))
                    LabeledContent("Build", value: bundleValue("CFBundleVersion"))
                }
            }
            .navigationTitle("Options")
        } detail: { page in
            switch page {
            case .reminders: LogRemindersView()
            case .units: UnitsView()
            case .tipJar: TipJarView()
            }
        } placeholder: {
            ContentUnavailableView("No Option Selected", systemImage: "gearshape",
                                   description: Text("Choose an option to change it."))
        }
    }

    private var reminderCount: Int {
        reminders.reminders.filter(\.isEnabled).count
    }

    private var customUnitCount: Int {
        UnitsView.metrics.filter { health.unitOverride(for: $0) != nil }.count
    }

    private func bundleValue(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "—"
    }
}
