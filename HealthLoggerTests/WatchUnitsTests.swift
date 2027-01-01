import HealthKit
import Testing
@testable import HealthLogger

/// The units the iPhone sends so the Watch shows the same ones.
@MainActor
@Suite(.serialized)
struct WatchUnitsTests {
    private let water = Metric.water

    private func option(_ label: String) throws -> UnitOption {
        try #require(water.unitOptions.first { $0.label == label })
    }

    /// Runs the test on stores that don't sync, then puts back the saved units.
    private func withSavedUnitsRestored(_ test: () throws -> Void) rethrows {
        let saved = AppGroup.defaults.dictionary(forKey: "unitOverrides")
        defer { AppGroup.defaults.set(saved, forKey: "unitOverrides") }
        try test()
    }

    @Test func sendsAutomaticUnitsAsWellAsPickedOnes() throws {
        try withSavedUnitsRestored {
            let health = HealthStore(syncs: false)
            for label in ["mL", "fl oz"] {
                health.setUnitOverride(try option(label), for: water)
                #expect(health.shownUnits[water.id] == label)
            }
            health.setUnitOverride(nil, for: water)
            #expect(health.shownUnits[water.id] == health.automaticUnitOption(for: water)?.label)
            #expect(Set(health.shownUnits.keys) == Set(UnitsView.metrics.map(\.id)))
        }
    }

    @Test func receivedUnitsReplaceTheWatchsOwn() throws {
        try withSavedUnitsRestored {
            let health = HealthStore(syncs: false)
            for label in ["mL", "fl oz"] {
                health.receiveUnits([water.id: label])
                #expect(health.unitOption(for: water)?.label == label)
                // Complications read them in their own process.
                #expect(HealthStore(syncs: false).unitOption(for: water)?.label == label)
            }
        }
    }

    /// A newer iPhone app could send a unit this version doesn't have.
    @Test func anUnknownUnitFallsBackToAutomatic() {
        withSavedUnitsRestored {
            let health = HealthStore(syncs: false)
            health.receiveUnits([water.id: "gal"])
            #expect(health.unitOption(for: water) == health.automaticUnitOption(for: water))
        }
    }

    @Test func twelveOuncesOfWaterReadsAsTwelve() throws {
        let canOfWater = HKQuantity(unit: .literUnit(with: .milli), doubleValue: 354.882)
        #expect(try option("fl oz").format(option("fl oz").displayValue(from: canOfWater)) == "12 fl oz")
        #expect(try option("mL").format(option("mL").displayValue(from: canOfWater)) == "355 mL")
    }
}
