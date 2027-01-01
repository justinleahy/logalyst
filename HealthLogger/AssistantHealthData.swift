import Foundation
import HealthKit

/// Health data Logalyst doesn't log but the assistant can read when asked, like steps, heart rate and sleep. It's
/// kept apart from `Metric`, whose list is what the app writes and shows in the Log tab.
struct HealthReading: Identifiable, Hashable {
    enum Kind: Hashable {
        /// Adds up over a day, like steps.
        case total(HKQuantityTypeIdentifier)
        /// Measured many times a day, like heart rate.
        case measurement(HKQuantityTypeIdentifier)
        case sleep
    }

    let id: String
    let name: String
    let systemImage: String
    let kind: Kind
    /// Other ways people ask for it.
    let keywords: [String]
    /// The unit it's shown in. Sleep has none: it's shown as hours and minutes.
    var option: UnitOption?

    var type: HKObjectType {
        switch kind {
        case .total(let id), .measurement(let id): HKQuantityType(id)
        case .sleep: HKCategoryType(.sleepAnalysis)
        }
    }

    private static func unit(_ unit: HKUnit, _ label: String, singular: String? = nil, digits: Int = 0,
                             scale: Double = 1) -> UnitOption {
        UnitOption(unit: unit, label: label, system: .both, range: 0...Double.greatestFiniteMagnitude, step: 1,
                   defaultValue: 0, fractionDigits: digits, scale: scale, singularLabel: singular)
    }

    private static var distance: UnitOption {
        Locale.current.measurementSystem == .metric ? unit(.meterUnit(with: .kilo), "km", digits: 1)
            : unit(.mile(), "mi", digits: 1)
    }

    private static let perMinute = HKUnit.count().unitDivided(by: .minute())

    static let all: [HealthReading] = [
        HealthReading(id: "stepCount", name: "Steps", systemImage: "figure.walk", kind: .total(.stepCount),
                      keywords: ["step", "step count", "steps taken", "steps walked"],
                      option: unit(.count(), "steps", singular: "step")),
        HealthReading(id: "distanceWalkingRunning", name: "Walking + Running Distance",
                      systemImage: "figure.walk.motion", kind: .total(.distanceWalkingRunning),
                      keywords: ["distance", "walking distance", "running distance", "distance walked", "walked",
                                 "walking", "running"],
                      option: distance),
        HealthReading(id: "activeEnergyBurned", name: "Active Energy", systemImage: "flame",
                      kind: .total(.activeEnergyBurned),
                      keywords: ["active calories", "calories burned", "energy burned", "active energy burned",
                                 "burned", "move calories"],
                      option: unit(.kilocalorie(), "kcal")),
        HealthReading(id: "appleExerciseTime", name: "Exercise Minutes", systemImage: "figure.run",
                      kind: .total(.appleExerciseTime),
                      keywords: ["exercise", "exercise time", "workout minutes", "active minutes", "exercised"],
                      option: unit(.minute(), "min")),
        HealthReading(id: "flightsClimbed", name: "Flights Climbed", systemImage: "figure.stairs",
                      kind: .total(.flightsClimbed),
                      keywords: ["flights", "flights of stairs", "stairs", "stairs climbed", "floors climbed"],
                      option: unit(.count(), "flights", singular: "flight")),
        HealthReading(id: "heartRate", name: "Heart Rate", systemImage: "heart", kind: .measurement(.heartRate),
                      keywords: ["pulse", "bpm", "heartbeat", "heart beat"], option: unit(perMinute, "bpm")),
        HealthReading(id: "restingHeartRate", name: "Resting Heart Rate", systemImage: "heart",
                      kind: .measurement(.restingHeartRate), keywords: ["resting pulse", "resting hr"],
                      option: unit(perMinute, "bpm")),
        HealthReading(id: "heartRateVariabilitySDNN", name: "Heart Rate Variability", systemImage: "waveform.path.ecg",
                      kind: .measurement(.heartRateVariabilitySDNN), keywords: ["hrv"],
                      option: unit(.secondUnit(with: .milli), "ms")),
        HealthReading(id: "oxygenSaturation", name: "Blood Oxygen", systemImage: "lungs",
                      kind: .measurement(.oxygenSaturation),
                      keywords: ["oxygen", "spo2", "oxygen saturation", "blood oxygen saturation"],
                      option: unit(.percent(), "%", scale: 100)),
        HealthReading(id: "respiratoryRate", name: "Respiratory Rate", systemImage: "wind",
                      kind: .measurement(.respiratoryRate), keywords: ["breathing rate", "breaths per minute"],
                      option: unit(perMinute, "breaths/min")),
        HealthReading(id: "sleepAnalysis", name: "Sleep", systemImage: "bed.double", kind: .sleep,
                      keywords: ["slept", "sleeping", "asleep", "time asleep", "hours of sleep", "sleep time"]),
    ]

    static var readTypes: Set<HKObjectType> { Set(all.map(\.type)) }

    var terms: [String] { [name] + keywords }

    /// "steps, walking + running distance, … and sleep", for saying what can be read.
    static var list: String {
        all.map { $0.name.lowercased() }.formatted(.list(type: .and))
    }
}

/// How far back a question looks, counting today.
struct AssistantPeriod: Equatable {
    static let longest = 366

    var days: Int
    /// Since January 1, as in "this year".
    var isYearToDate = false
    /// An explicit window may end before today.
    var firstDay: Date?

    init(days: Int, isYearToDate: Bool = false) {
        self.days = min(max(days, 1), Self.longest)
        self.isYearToDate = isYearToDate
    }

    /// "in the last 7 days", "so far this year" or "today".
    var phrase: String {
        if let datesTitle { return days == 1 ? "on \(datesTitle)" : "from \(datesTitle)" }
        return isYearToDate ? "so far this year" : days == 1 ? "today" : "in the last \(days) days"
    }
    var title: String { datesTitle ?? (isYearToDate ? "This Year" : days == 1 ? "Today" : "Last \(days) Days") }

    /// The start of its first day.
    func start(now: Date = .now, calendar: Calendar = .current) -> Date {
        firstDay ?? calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) ?? now
    }

    /// Long enough that it's listed by month rather than by day.
    var isListedByMonth: Bool { days > 31 }
}
