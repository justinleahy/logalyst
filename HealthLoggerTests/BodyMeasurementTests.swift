import Foundation
import HealthKit
import Testing
@testable import HealthLogger

@MainActor
struct BodyMeasurementTests {
    @Test func guidesTheFullSequenceWithSeparateLeftAndRightMeasurements() {
        let order: [BodyPart] = [.neck, .shoulders, .chest, .waist, .abdomen, .hips, .leftUpperArm, .rightUpperArm,
                                 .leftThigh, .rightThigh, .leftCalf, .rightCalf]
        #expect(BodyPart.allCases == order)
        #expect(Set(order.map(\.placement)).count == 9)
        for (current, next) in zip(order, order.dropFirst()) {
            #expect(current.next == next)
        }
        #expect(BodyPart.rightCalf.next == nil)
    }

    @Test func onlyWritesToMatchingHealthQuantities() {
        #expect(BodyPart.waist.metric?.historyType == HKQuantityType(.waistCircumference))
        if #available(iOS 27.3, *) {
            #expect(BodyPart.hips.metric?.historyType == HKQuantityType(.hipCircumference))
        } else {
            #expect(BodyPart.hips.metric == nil)
        }
        for part in BodyPart.allCases where part != .waist && part != .hips {
            #expect(part.metric == nil)
        }
    }

    @Test func inchesAreDisplayOnlyForTapeReadings() throws {
        let inches = try #require(Metric.waist.unitOptions.first { $0.unit == .inch() })
        let cm = try #require(Metric.waist.unitOptions.first { $0.unit == .meterUnit(with: .centi) })
        #expect(abs(inches.displayLength(centimeters: 76.2) - 30) < 1e-10)
        #expect(abs(inches.centimeters(fromDisplay: 30) - 76.2) < 1e-10)
        #expect(abs(cm.displayLength(centimeters: 5.3) - 5.3) < 1e-10)
        let unrounded = inches.displayLength(centimeters: 83.47)
        #expect(abs(inches.centimeters(fromDisplay: unrounded) - 83.47) < 1e-10)
    }

    @Test func searchesForDevicesAndSpecificParts() {
        #expect(BodyPart.search("es-tape") == .neck)
        #expect(BodyPart.search("bluetooth") == .neck)
        #expect(BodyPart.search("RF-BMF01") == .neck)
        #expect(BodyPart.search("bicep") == .leftUpperArm)
        #expect(BodyPart.search("right arm") == .rightUpperArm)
        #expect(BodyPart.search("calves") == .leftCalf)
        #expect(BodyPart.search("  RIGHT CALF ") == .rightCalf)
        #expect(BodyPart.search("water") == nil)
    }

    @Test func rejectsInvalidMeasurementsBeforeWriting() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BodyMeasurementStore(directory: directory)
        for value in [0, -1, Double.nan, .infinity, 1000] {
            let entry = BodyMeasurement(part: .chest, centimeters: value, date: .now)
            #expect(throws: (any Error).self) { try store.save(entry) }
        }
        #expect(store.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func localEntriesSurviveRelaunchAndCanBeCorrectedAndDeleted() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BodyMeasurementStore(directory: directory)
        let now = Date.now
        var left = BodyMeasurement(part: .leftUpperArm, centimeters: 31.56, date: now)
        let right = BodyMeasurement(part: .rightUpperArm, centimeters: 32, date: now.addingTimeInterval(-5))
        try store.save(left)
        try store.save(right)
        #expect(store.entries == [left, right])
        let resources = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resources.isExcludedFromBackup == true)

        let reopened = BodyMeasurementStore(directory: directory)
        try reopened.load()
        #expect(reopened.entries == [left, right])
        left.centimeters = 31.55
        left.date = now.addingTimeInterval(-6)
        try reopened.save(left)
        #expect(reopened.entries == [right, left])
        try reopened.delete(right)
        let last = BodyMeasurementStore(directory: directory)
        try last.load()
        #expect(last.entries == [left])
    }

    @Test func unreadableStoreIsNeverOverwritten() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entry = BodyMeasurement(part: .chest, centimeters: 101.5, date: .now)
        try BodyMeasurementStore(directory: directory).save(entry)
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory,
                                                                       includingPropertiesForKeys: nil).first)
        let unknownData = Data("unreadable".utf8)
        try unknownData.write(to: file)
        let store = BodyMeasurementStore(directory: directory)
        #expect(throws: (any Error).self) { try store.save(entry) }
        #expect(try Data(contentsOf: file) == unknownData)
        #expect(store.entries.isEmpty)
    }
}
