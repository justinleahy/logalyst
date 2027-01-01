import Foundation
import HealthKit
import Observation

enum BodyPart: String, CaseIterable, Codable, Identifiable {
    case neck, shoulders, chest, waist, abdomen, hips
    case leftUpperArm, rightUpperArm, leftThigh, rightThigh, leftCalf, rightCalf

    var id: Self { self }

    var name: String {
        switch self {
        case .neck: "Neck"
        case .shoulders: "Shoulders"
        case .chest: "Chest"
        case .waist: "Waist"
        case .abdomen: "Abdomen"
        case .hips: "Hips"
        case .leftUpperArm: "Left Upper Arm"
        case .rightUpperArm: "Right Upper Arm"
        case .leftThigh: "Left Thigh"
        case .rightThigh: "Right Thigh"
        case .leftCalf: "Left Calf"
        case .rightCalf: "Right Calf"
        }
    }

    var placement: String {
        switch self {
        case .neck: "Measure at the base of your neck without pulling the tape tight."
        case .shoulders: "Wrap the tape around the widest part of your deltoids."
        case .chest: "Measure at nipple level with your arms relaxed."
        case .waist: "Measure halfway between your lowest rib and your hip bone."
        case .abdomen: "Place the tape across your belly button."
        case .hips: "Wrap the tape around the fullest part of your buttocks."
        case .leftUpperArm, .rightUpperArm: "Relax your arm and measure at the midpoint of your upper arm."
        case .leftThigh, .rightThigh: "Measure halfway between your hip and your knee."
        case .leftCalf, .rightCalf: "Measure around the widest part of your calf."
        }
    }

    var next: BodyPart? {
        Self.allCases.drop(while: { $0 != self }).dropFirst().first
    }

    /// Only use Health when it has a quantity type for this exact measurement.
    var metric: Metric? {
        switch self {
        case .waist: .waist
        case .hips: .hip
        default: nil
        }
    }

    static func search(_ text: String) -> BodyPart? {
        let query = text.trimmingCharacters(in: .whitespaces)
        if let part = allCases.first(where: { $0.name.localizedStandardContains(query) }) { return part }
        let alternatives: [(BodyPart, [String])] = [
            (.leftUpperArm, ["Left Arm", "Left Biceps", "Left Upper Arms"]),
            (.rightUpperArm, ["Right Arm", "Right Biceps", "Right Upper Arms"]),
            (.leftThigh, ["Left Thighs"]), (.rightThigh, ["Right Thighs"]),
            (.leftCalf, ["Left Calves"]), (.rightCalf, ["Right Calves"]),
            (.neck, ["Tape Measurements", "Body Measurements", "Bluetooth", "RENPHO", "RF-BMF01", "ES-Tape", "Circumference"]),
        ]
        return alternatives.first { _, terms in terms.contains { $0.localizedStandardContains(query) } }?.0
    }
}

extension UnitOption {
    func displayLength(centimeters: Double) -> Double {
        displayValue(from: HKQuantity(unit: .meterUnit(with: .centi), doubleValue: centimeters))
    }

    func centimeters(fromDisplay value: Double) -> Double {
        quantity(fromDisplay: value).doubleValue(for: .meterUnit(with: .centi))
    }
}

/// The canonical value stays in centimeters, even when the user chooses to see rounded inches.
struct BodyMeasurement: Codable, Hashable, Identifiable {
    /// The full positive range of the tape's five-digit field, including measurements smaller than a waist.
    static let centimeterRange = 0.01...999.99

    var id = UUID()
    var part: BodyPart
    var centimeters: Double
    var date: Date
}

extension HealthStore {
    /// Local measurements follow the waist unit preference in Options.
    func lengthUnit(for part: BodyPart) -> UnitOption {
        unitOption(for: part.metric ?? .waist) ?? Metric.circumferenceCentimeters
    }
}

/// Health measurements don't belong in the SwiftData store that syncs foods and settings to iCloud.
/// Keep only parts without a HealthKit type in a protected, backup-excluded directory on this iPhone.
@Observable
final class BodyMeasurementStore {
    private(set) var entries: [BodyMeasurement] = []
    private let directory: URL
    private var file: URL { directory.appending(path: "measurements.plist") }
    private var loaded = false

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "BodyMeasurements", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func load() throws {
        guard !loaded else { return }
        do {
            entries = try PropertyListDecoder().decode([BodyMeasurement].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            entries = []
        }
        loaded = true
    }

    func save(_ entry: BodyMeasurement) throws {
        guard BodyMeasurement.centimeterRange.contains(entry.centimeters) else { throw CocoaError(.coderInvalidValue) }
        try load()
        var updated = entries.filter { $0.id != entry.id }
        updated.append(entry)
        try write(updated.sorted { $0.date > $1.date })
    }

    func delete(_ entry: BodyMeasurement) throws {
        try load()
        try write(entries.filter { $0.id != entry.id })
    }

    private func write(_ updated: [BodyMeasurement]) throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try folder.setResourceValues(resources)
        let data = try PropertyListEncoder().encode(updated)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        entries = updated
    }
}
