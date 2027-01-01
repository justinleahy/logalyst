import CoreData
import Foundation
import Observation
import SwiftData
import UserNotifications

/// Local reminders to buy more of a supply before it runs out, one per refill. Rescheduled whenever supplies change
/// here or arrive from iCloud, and when the app opens. Taps are handled by `LogReminders`, the notification delegate.
@Observable
final class RefillReminders {
    /// `LogReminders` leaves room for these within iOS's limit on pending notifications.
    static let maxPending = 12

    private static let idPrefix = "refillReminder-"
    private static let scheduledKey = "refillRemindersScheduled"

    private let context: ModelContext
    private let center = UNUserNotificationCenter.current()
    private let defaults = UserDefaults.standard
    private var observer: NSObjectProtocol?
    private var scheduling: Task<Void, Never>?

    init(container: ModelContainer) {
        context = container.mainContext
        // Posted for saves here as well as records arriving from the user's other devices.
        observer = NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reschedule(after: .seconds(1)) }
        }
    }

    /// Asks to send notifications, if the user hasn't been asked, and schedules the reminders once they answer.
    func requestPermission() {
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            reschedule()
        }
    }

    /// Replaces the pending reminders with ones for the latest predictions. The delay lets a burst of changes settle.
    func reschedule(after delay: Duration = .zero) {
        let previous = scheduling
        previous?.cancel()
        scheduling = Task {
            await previous?.value
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await schedule()
        }
    }

    private func schedule() async {
        let status = await center.notificationSettings().authorizationStatus
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.idPrefix) }
        guard !Task.isCancelled else { return }
        guard status == .authorized || status == .provisional,
              let supplies = try? context.fetch(FetchDescriptor<Supply>()) else {
            center.removePendingNotificationRequests(withIdentifiers: pending)
            return
        }

        let now = Date.now
        let before = scheduled
        var after: [String: RefillReminderPlan.Scheduled] = [:]
        var requests: [(date: Date, supply: Supply, stocked: Date, runsOut: Date)] = []
        for supply in supplies where supply.remindsToRefill {
            let forecast = supply.forecast
            guard let runsOut = forecast.runsOut, let stocked = forecast.lastStocked else { continue }
            let previous = before[supply.key]
            if let date = RefillReminderPlan.next(runsOut: runsOut, leadDays: supply.leadDays, stocked: stocked,
                                                  previous: previous, now: now) {
                requests.append((date, supply, stocked, runsOut))
            } else {
                after[supply.key] = previous
            }
        }
        requests.sort { $0.date < $1.date }
        requests = Array(requests.prefix(Self.maxPending))
        for request in requests {
            after[request.supply.key] = .init(stocked: request.stocked, date: request.date)
        }
        let built = requests.map { notification(for: $0.supply, at: $0.date, runsOut: $0.runsOut) }
        if after != before { scheduled = after }

        center.removePendingNotificationRequests(withIdentifiers: pending)
        for request in built { try? await center.add(request) }
    }

    private var scheduled: [String: RefillReminderPlan.Scheduled] {
        get {
            defaults.data(forKey: Self.scheduledKey)
                .flatMap { try? JSONDecoder().decode([String: RefillReminderPlan.Scheduled].self, from: $0) } ?? [:]
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.scheduledKey) }
    }

    private func notification(for supply: Supply, at date: Date, runsOut: Date) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Time to Refill \(supply.name)"
        content.body = runsOut <= date ? "You may have run out."
            : "At your usual rate, you'll run out around \(runsOut.formatted(.dateTime.weekday(.wide).month(.wide).day()))."
        content.sound = .default
        content.threadIdentifier = Self.idPrefix
        content.userInfo = [LogReminders.linkKey: DeepLink.supplies.url.absoluteString]
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return UNNotificationRequest(identifier: Self.idPrefix + supply.key, content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
    }
}
