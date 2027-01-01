import Foundation
import SwiftData

/// Something the user goes through and buys again, like coffee pods or laundry detergent. Not health data, so it's
/// kept here rather than in Health. Synced through iCloud with every field end-to-end encrypted, which is why each
/// has a default.
@Model
final class Supply {
    /// Identifies the supply's reminders. SwiftData's own ID differs between devices.
    @Attribute(.allowsCloudEncryption) private(set) var key = ""
    @Attribute(.allowsCloudEncryption) var name = ""
    @Attribute(.allowsCloudEncryption) var symbol = Supply.symbols[0]
    /// What it's counted in, as typed, e.g. "pods" or "mL". Can be empty.
    @Attribute(.allowsCloudEncryption) var unit = ""
    /// Whether each use is logged. If not, use is worked out from how long refills last.
    @Attribute(.allowsCloudEncryption) var tracksUse = true
    /// How much one tap of Use logs, or 0 to ask each time, for things used in varying amounts like fluids.
    @Attribute(.allowsCloudEncryption) var useAmount = 1.0
    /// How to ask for the amount when `useAmount` is 0; use `useMethod`.
    @Attribute(.allowsCloudEncryption) private var useMethodID = UseMethod.amount.rawValue
    /// What the empty measuring device weighs, to subtract from each reading.
    @Attribute(.allowsCloudEncryption) var deviceWeight = 0.0
    @Attribute(.allowsCloudEncryption) var remindsToRefill = true
    /// How many days before it runs out to remind.
    @Attribute(.allowsCloudEncryption) var leadDays = 7
    /// Set when it's created, so amounts keep their meaning if the phone's region changes.
    @Attribute(.allowsCloudEncryption) private(set) var currency = "USD"
    @Attribute(.allowsCloudEncryption) var created = Date.now
    /// Optional because CloudKit requires it; use `entries`.
    @Relationship(deleteRule: .cascade, inverse: \SupplyEntry.supply) private var storedEntries: [SupplyEntry]?

    init(name: String) {
        key = UUID().uuidString
        self.name = name
        currency = Self.localCurrency
        created = .now
    }

    var useMethod: UseMethod {
        useAmount > 0 ? .same : UseMethod(rawValue: useMethodID) ?? .amount
    }

    /// `amount` is only kept for `.same`.
    func setUse(_ method: UseMethod, amount: Double) {
        useAmount = method == .same ? amount : 0
        if method != .same { useMethodID = method.rawValue }
    }

    /// What the container weighed after the last use, unless it's been refilled or used without weighing since.
    var lastWeight: Double? {
        entries.first { $0.event.kind != .count }?.weightAfter
    }

    /// Newest first.
    var entries: [SupplyEntry] {
        (storedEntries ?? []).sorted { $0.date > $1.date }
    }

    var events: [SupplyEvent] {
        (storedEntries ?? []).map(\.event)
    }

    @MainActor var forecast: SupplyForecast {
        SupplyForecast(events: events, tracksUse: tracksUse)
    }

    func log(_ event: SupplyEvent, weightAfter: Double? = nil) {
        let entry = SupplyEntry(event)
        entry.weightAfter = weightAfter
        modelContext?.insert(entry)
        entry.supply = self
    }

    static var localCurrency: String { Locale.current.currency?.identifier ?? "USD" }

    static let symbols = [
        "shippingbox", "cup.and.saucer", "drop", "fork.knife", "cart", "pawprint", "washer", "bubbles.and.sparkles",
        "toilet", "shower", "comb", "eye", "printer", "battery.100", "lightbulb", "flame", "fuelpump", "car",
        "leaf", "wrench.and.screwdriver", "paintbrush", "gift", "bag", "trash",
    ]
}

/// One refill, use or count of a supply. Its own record, so entries logged on two devices both survive a sync.
@Model
final class SupplyEntry {
    @Attribute(.allowsCloudEncryption) private var kindID = SupplyEvent.Kind.use.rawValue
    @Attribute(.allowsCloudEncryption) var date = Date.now
    @Attribute(.allowsCloudEncryption) var amount = 0.0
    @Attribute(.allowsCloudEncryption) var cost: Double?
    /// The container's weight after a use that was weighed before and after, which the next use starts from.
    @Attribute(.allowsCloudEncryption) var weightAfter: Double?
    var supply: Supply?

    init(_ event: SupplyEvent) {
        self.event = event
    }

    var event: SupplyEvent {
        get { SupplyEvent(kind: SupplyEvent.Kind(rawValue: kindID) ?? .use, date: date, amount: amount, cost: cost) }
        set {
            kindID = newValue.kind.rawValue
            date = newValue.date
            amount = newValue.amount
            cost = newValue.cost
        }
    }
}

// MARK: - Text

extension Supply {
    /// "12 pods", or just "12" without a unit.
    func format(_ amount: Double) -> String {
        let number = amount.formatted(.number.precision(.fractionLength(0...(amount < 10 ? 2 : 1))))
        return unit.isEmpty ? number : "\(number) \(unit)"
    }

    func format(cost: Double) -> String {
        // A gram or milliliter can cost a fraction of a cent, which would round to nothing.
        cost > 0 && cost < 0.1 ? cost.formatted(.currency(code: currency).precision(.significantDigits(1...2)))
            : cost.formatted(.currency(code: currency))
    }

    /// "2 pods a day", or a week or month for something that goes slowly.
    func format(dailyUse: Double) -> String {
        let (amount, period) = dailyUse >= 1 ? (dailyUse, "day")
            : dailyUse * 7 >= 1 ? (dailyUse * 7, "week") : (dailyUse * 30.4, "month")
        return "\(format((amount * 10).rounded() / 10)) a \(period)"
    }
}

extension SupplyForecast {
    enum Status { case unknown, stocked, low, out }

    func status(leadDays: Int, now: Date = .now) -> Status {
        guard let runsOut else { return .unknown }
        if runsOut <= now { return .out }
        return runsOut <= now.addingTimeInterval(Double(leadDays) * 86_400) ? .low : .stocked
    }

    /// "today", "in 6 days" or "in 3 months"
    var runsOutText: String? {
        guard let runsOut else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now),
                                           to: calendar.startOfDay(for: runsOut)).day ?? 0
        switch days {
        case ...0: return "today"
        case 1: return "tomorrow"
        case ..<60: return "in \(days) days"
        case ..<730: return "in \(Int((Double(days) / 30.4).rounded())) months"
        default: return "in over 2 years"
        }
    }
}
