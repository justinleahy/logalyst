import Foundation
import HealthKit
import Testing
@testable import HealthLogger

// Regression tests for the October 8, 2026 follow-up in SECURITY-REVIEW.md. LR-1: another app's tagged samples
// can't crowd Logalyst's entries out of a limited read. LR-2: reminders don't disclose health details unless asked.
// LR-3: garbage nutrition from an import is left out, while real large servings and totals are kept.

// MARK: - LR-1: Limited reads of entries

/// `recentEntries` needs a real Health store, and only another signed app can save a sample that carries our tag
/// but fails `isOwn`, so the paging it uses is tested here with unsaved samples and a stand-in for Health's query.
@MainActor
struct EntryPagingTests {
    private let water = HKQuantityType(.dietaryWater)
    private let now = Date.now

    private func sample(minutesAgo minutes: Double, own: Bool) -> HKSample {
        HKQuantitySample(type: water, quantity: HKQuantity(unit: .literUnit(with: .milli), doubleValue: 250),
                         start: now.addingTimeInterval(-minutes * 60), end: now.addingTimeInterval(-minutes * 60),
                         metadata: ["own": own])
    }

    private func isOwn(_ sample: HKSample) -> Bool {
        sample.metadata?["own"] as? Bool == true
    }

    /// Reads like Health: newest first, then the bound, then the limit.
    private func read(_ samples: [HKSample], _ bound: HealthStore.EntryPageBound?, _ limit: Int?) -> [HKSample] {
        let sorted = samples.enumerated()
            .sorted { $0.element.startDate != $1.element.startDate
                ? $0.element.startDate > $1.element.startDate : $0.offset < $1.offset }
            .map(\.element)
            .filter { sample in
                switch bound {
                case nil: true
                case .through(let date)?: sample.startDate <= date
                case .before(let date)?: sample.startDate < date
                case .at(let date)?: sample.startDate == date
                }
            }
        return limit.map { Array(sorted.prefix($0)) } ?? sorted
    }

    @Test func taggedSamplesFromAnotherAppDontCrowdOutOurs() async throws {
        let spoofed = (0..<450).map { sample(minutesAgo: Double($0) / 10, own: false) }
        let ours = [sample(minutesAgo: 100, own: true), sample(minutesAgo: 200, own: true),
                    sample(minutesAgo: 300, own: true)]
        var reads = 0
        let found = try await HealthStore.ownSamples(limit: 2, pageSize: 200, isOwn: isOwn) { bound, limit in
            reads += 1
            return read(spoofed + ours, bound, limit)
        }
        #expect(found.map(\.uuid) == ours.prefix(2).map(\.uuid))
        #expect(reads == 3, "Two full pages of spoofed samples, then the page with ours.")
    }

    @Test func samplesSharingAStartTimeAreEachReadOnce() async throws {
        // More spoofed samples than a page at the same time as one of ours.
        let spoofed = (0..<5).map { _ in sample(minutesAgo: 10, own: false) }
        let ours = [sample(minutesAgo: 10, own: true), sample(minutesAgo: 20, own: true),
                    sample(minutesAgo: 20, own: true), sample(minutesAgo: 30, own: true)]
        let found = try await HealthStore.ownSamples(limit: 10, pageSize: 2, isOwn: isOwn) { bound, limit in
            read(spoofed + ours, bound, limit)
        }
        #expect(Set(found.map(\.uuid)) == Set(ours.map(\.uuid)))
        #expect(found.count == ours.count)
        #expect(found.map(\.startDate) == found.map(\.startDate).sorted(by: >), "Newest first.")
    }

    @Test func theLimitIsKept() async throws {
        let ours = (0..<10).map { sample(minutesAgo: Double($0), own: true) }
        let found = try await HealthStore.ownSamples(limit: 4, pageSize: 3, isOwn: isOwn) { bound, limit in
            read(ours, bound, limit)
        }
        #expect(found.map(\.uuid) == ours.prefix(4).map(\.uuid))
    }
}

/// Health accepts the start-time bounds pages continue from, with the meaning the paging relies on. Needs Health
/// access in the simulator, like `OwnEntryHealthTests`.
@MainActor
@Suite(.serialized)
final class EntryPageBoundHealthTests {
    private let raw = HKHealthStore()
    private let health = HealthStore(syncs: false, editDefaults: UserDefaults(suiteName: "EntryPageBoundHealthTests")!)
    private let start = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3 * 3600).rounded())

    init() throws {
        let status = raw.authorizationStatus(for: HKQuantityType(.dietaryWater))
        try #require(status == .sharingAuthorized, "Open Logalyst in this simulator and allow Health access first.")
    }

    @Test func boundsReadByStartTime() async throws {
        let water = Metric.water
        let option = try #require(water.unitOptions.first)
        let tie = start.addingTimeInterval(-60)
        for (value, date) in [(101.0, start), (102, tie), (103, tie), (104, start.addingTimeInterval(-120))] {
            try await health.saveQuantity(water, value: value, option: option, date: date)
        }
        let window = start.addingTimeInterval(-180)...start.addingTimeInterval(1)
        let entries = try await health.recentEntries(of: [water], includingFoods: false, since: window.lowerBound,
                                                     before: window.upperBound)
        #expect(entries.count == 4)
        func read(_ bound: HealthStore.EntryPageBound) async throws -> [Double] {
            let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForObjects(withMetadataKey: HealthStore.entryMetadataKey),
                HKQuery.predicateForSamples(withStart: window.lowerBound, end: window.upperBound), bound.predicate,
            ])
            let descriptor = HKSampleQueryDescriptor(
                predicates: [.quantitySample(type: HKQuantityType(.dietaryWater), predicate: predicate)],
                sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: nil)
            return try await descriptor.result(for: raw).map { $0.quantity.doubleValue(for: option.unit) }
        }
        let through = try await read(.through(tie))
        let before = try await read(.before(tie))
        let at = try await read(.at(tie))
        for entry in entries { try await health.delete(entry) }
        #expect(Set(through) == [102, 103, 104])
        #expect(before == [104])
        #expect(Set(at) == [102, 103])
    }
}

// MARK: - LR-2: Reminder notifications

@MainActor
struct ReminderPrivacyTests {
    private let water = Metric.water
    private var progress: LogReminders.Progress {
        LogReminders.Progress(total: 500, goal: 2000, option: water.unitOptions[0])
    }

    @Test func remindersAreGenericByDefault() throws {
        let reminder = LogReminder(metric: water)
        let text = LogReminders.text(for: reminder, at: .now, lastLog: .now.addingTimeInterval(-3600),
                                     progress: progress, showsHealthDetails: false)
        #expect(text.title == LogReminders.privateTitle)
        #expect(text.body == LogReminders.privateBody)
        let weight = try #require(Metric.metric(id: "bodyMass"))
        let other = LogReminders.text(for: LogReminder(metric: weight), at: .now, lastLog: .now.addingTimeInterval(-3600),
                                      progress: nil, showsHealthDetails: false)
        #expect(other.title == LogReminders.privateTitle)
        #expect(other.body == LogReminders.privateBody)
        for text in [text.title, text.body, other.title, other.body] {
            #expect(!text.contains("Water") && !text.contains("Weight") && !text.contains("goal")
                    && !text.contains("Last logged"))
        }
    }

    @Test func detailsAreShownWhenAskedFor() throws {
        let reminder = LogReminder(metric: water)
        let text = LogReminders.text(for: reminder, at: .now, lastLog: nil, progress: progress,
                                     showsHealthDetails: true)
        #expect(text.title == "Time to Log Water")
        #expect(text.body.contains("to go to reach your"))
        let weight = try #require(Metric.metric(id: "bodyMass"))
        let other = LogReminders.text(for: LogReminder(metric: weight), at: .now, lastLog: .now.addingTimeInterval(-3600),
                                      progress: nil, showsHealthDetails: true)
        #expect(other.title == "Time to Log Weight")
        #expect(other.body.hasPrefix("Last logged"))
    }

    @Test func aMessageTheUserWroteIsAlwaysShown() {
        var reminder = LogReminder(metric: water)
        reminder.message = "  Drink up!  "
        let generic = LogReminders.text(for: reminder, at: .now, lastLog: nil, progress: progress,
                                        showsHealthDetails: false)
        #expect(generic.title == LogReminders.privateTitle)
        #expect(generic.body == "Drink up!")
        let detailed = LogReminders.text(for: reminder, at: .now, lastLog: nil, progress: progress,
                                         showsHealthDetails: true)
        #expect(detailed.title == "Time to Log Water")
        #expect(detailed.body == "Drink up!")
    }
}

// MARK: - LR-3: Nutrient bounds

@MainActor
struct NutrientBoundsTests {
    private let pdf = URL(string: "https://www.example.com/nutrition.pdf")!

    @Test func manualEntryRangesAreSeparateFromTheImportCeilings() throws {
        #expect(NutrientBounds.calories == 1...5000)
        #expect(NutrientBounds.grams == 0.1...1000)
        #expect(NutrientBounds.milligrams == 1...10_000)
        #expect(NutrientBounds.caffeine == 1...1000)
        let ranges = ["dietaryEnergyConsumed": NutrientBounds.calories, "dietaryCaffeine": NutrientBounds.caffeine,
                      "dietaryCholesterol": NutrientBounds.milligrams, "dietarySodium": NutrientBounds.milligrams]
        for metric in FoodNutrient.metrics {
            let range = try #require(metric.unitOptions.first?.range, "\(metric.id)")
            #expect(range == ranges[metric.id] ?? NutrientBounds.grams, "\(metric.id)")
            #expect(NutrientBounds.ceilingPerServing(of: metric.id) == range.upperBound * 10, "\(metric.id)")
        }
        #expect(NutrientBounds.ceilingPerServing(of: "dietaryWater") == nil)
        #expect(NutrientBounds.isWithinCeiling(perServing: 0, of: "dietarySodium"), "A stated zero is known.")
        #expect(NutrientBounds.isWithinCeiling(perServing: 50_000, of: "dietaryEnergyConsumed"))
        #expect(!NutrientBounds.isWithinCeiling(perServing: 50_000.1, of: "dietaryEnergyConsumed"))
        #expect(!NutrientBounds.isWithinCeiling(perServing: .infinity, of: "dietaryProtein"))
        #expect(!NutrientBounds.isWithinCeiling(perServing: -1, of: "dietaryProtein"))
    }

    @Test func garbageTableValuesAreLeftOut() throws {
        let lines = ["Serving", "Calories", "Total Fat (g)", "Sodium (mg)", "Protein (g)",
                     "Wrap 1 ea 300 10 1200 12",
                     "Party Platter 1 tray 6000 300 12000 1500",
                     "Giant Wrap 1 ea 999999 10 1200 12",
                     "Salty Wrap 1 ea 300 10 999999 12",
                     "Fatty Wrap 1 ea 300 99999 1200 12",
                     "Bucket 20 kg 300 10 1200 12",
                     "Broken Wrap 1 ea 999999 99999 999999 99999"]
        let foods = NutritionTable.foods(in: NutritionDocument(url: pdf, title: "t", lines: lines), brand: "B",
                                         retrieved: .now)
        func food(_ name: String) -> PublishedFood? { foods.first { $0.name == name } }
        #expect(food("Wrap")?.nutrients == ["dietaryEnergyConsumed": 300, "dietaryFatTotal": 10,
                                            "dietarySodium": 1200, "dietaryProtein": 12])
        #expect(food("Party Platter")?.nutrients == ["dietaryEnergyConsumed": 6000, "dietaryFatTotal": 300,
                                                     "dietarySodium": 12000, "dietaryProtein": 1500],
                "Beyond what can be typed in, but a real serving.")
        #expect(food("Giant Wrap")?.nutrients == ["dietaryFatTotal": 10, "dietarySodium": 1200, "dietaryProtein": 12])
        #expect(food("Salty Wrap")?.nutrients["dietarySodium"] == nil)
        #expect(food("Salty Wrap")?.nutrients["dietaryEnergyConsumed"] == 300)
        #expect(food("Fatty Wrap")?.nutrients["dietaryFatTotal"] == nil)
        let bucket = try #require(food("Bucket"))
        #expect(bucket.servingBasis == "20 kg")
        #expect(bucket.gramsPerServing == nil, "A serving over 10 kg isn't taken as its weight.")
        #expect(food("Broken Wrap") == nil, "A row with nothing usable left isn't a food.")
    }

    @Test func anOversizedServingColumnIsLeftOut() {
        let lines = ["Serving Size (g)", "Calories", "Total Fat (g)", "Sodium (mg)", "Protein (g)",
                     "Burger 250 500 20 800 30",
                     "Vat 50000 500 20 800 30"]
        let foods = NutritionTable.foods(in: NutritionDocument(url: pdf, title: "t", lines: lines), brand: "B",
                                         retrieved: .now)
        #expect(foods.map(\.name) == ["Burger"])
        #expect(foods.first?.gramsPerServing == 250)
    }

    @Test func theModelsGarbageValuesAreLeftOut() throws {
        let document = NutritionDocument(url: pdf, title: "t", lines: [])
        let line = ModelRowExtractor.Line(number: 0, text: "Chicken 1 bowl; Calories 999999; Protein 32 g",
                                          document: document)
        let food = try #require(ModelRowExtractor.verified(
            ModelRowExtractor.Extracted(name: "Chicken", serving: "1 bowl",
                                        nutrients: ["dietaryEnergyConsumed": 999999, "dietaryProtein": 32]),
            line: line, brand: "B", retrieved: .now))
        #expect(food.nutrients == ["dietaryProtein": 32])

        let platter = ModelRowExtractor.Line(number: 1, text: "Platter 1 tray; Calories 6000; Sodium 12000 mg",
                                             document: document)
        let large = try #require(ModelRowExtractor.verified(
            ModelRowExtractor.Extracted(name: "Platter", serving: "1 tray",
                                        nutrients: ["dietaryEnergyConsumed": 6000, "dietarySodium": 12000]),
            line: platter, brand: "B", retrieved: .now))
        #expect(large.nutrients == ["dietaryEnergyConsumed": 6000, "dietarySodium": 12000])
    }

    @Test func garbageDatabaseValuesAreLeftOut() throws {
        let data = Data(#"""
            {"product":{"product_name":"Bar","serving_size":"1 bar (40 g)","serving_quantity":40,
             "serving_quantity_unit":"g","nutriments":{"energy-kcal_serving":999999,"proteins_serving":5,
             "sodium_serving":150,"fat_serving":20000}},"status":1}
            """#.utf8)
        let draft = try #require(try FoodDatabase.draft(from: data, barcode: "123"))
        #expect(draft.nutrients == ["dietaryProtein": 5], "150 g of sodium is 150,000 mg.")
        #expect(draft.gramsPerServing == 40)

        let tub = Data(#"""
            {"product":{"product_name":"Tub","serving_size":"1 tub (20 kg)","serving_quantity":20000,
             "serving_quantity_unit":"g","nutriments":{"energy-kcal_serving":100}},"status":1}
            """#.utf8)
        let tubDraft = try #require(try FoodDatabase.draft(from: tub, barcode: "123"))
        #expect(tubDraft.gramsPerServing == nil)
        #expect(tubDraft.nutrients == ["dietaryEnergyConsumed": 100])
    }

    @Test func saltsSodiumPer100GramsIsImported() throws {
        let data = Data(#"""
            {"product":{"product_name":"Sea Salt","quantity":"500 g","product_quantity_unit":"g",
             "nutriments":{"energy-kcal_100g":0,"sodium_100g":39}},"status":1}
            """#.utf8)
        let draft = try #require(try FoodDatabase.draft(from: data, barcode: "123"))
        #expect(draft.servingSize == "100 g")
        #expect(draft.gramsPerServing == 100)
        #expect(draft.nutrients == ["dietaryEnergyConsumed": 0, "dietarySodium": 39000])
    }

    @Test func aPublishedFoodsPortionLeavesOutGarbageValues() {
        let source = NutritionSource(title: "t", url: pdf, retrieved: .now, servingBasis: "1 ea", provider: "example.com")
        let food = PublishedFood(id: "1", name: "Wrap", brand: "B",
                                 nutrients: ["dietaryEnergyConsumed": 999999, "dietaryProtein": 12,
                                             "dietarySodium": 39000],
                                 source: source)
        #expect(food.portion.nutrients == ["dietaryProtein": 12, "dietarySodium": 39000])
    }

    /// What `HealthStore.foodEntry` writes for each nutrient: its total for the servings eaten, however large.
    @Test func servingTotalsArentCapped() {
        let entree = FoodPortion(name: "Entree", nutrients: ["dietaryEnergyConsumed": 2000, "dietaryProtein": 80,
                                                             "dietarySodium": 4000],
                                 servings: 3)
        #expect(entree.amount(of: "dietaryEnergyConsumed") == 6000)
        #expect(entree.knownAmount(of: "dietarySodium") == 12000)
        #expect(entree.coverage(of: "dietaryEnergyConsumed") == NutrientCoverage(known: 1, missing: 0))
        #expect(entree.hasKnownNutrition)

        let recipe = FoodPortion(name: "Big Batch", nutrients: ["dietaryCarbohydrates": 1500], servings: 2)
        #expect(recipe.amount(of: "dietaryCarbohydrates") == 3000)
        #expect(recipe.hasKnownNutrition)
        #expect(!FoodPortion(name: "Unknown", nutrients: [:]).hasKnownNutrition)
    }
}

/// Saving a food to Health writes its totals as they are. Needs Health access in the simulator, like
/// `OwnEntryHealthTests`.
@MainActor
@Suite(.serialized)
final class NutrientTotalsHealthTests {
    private let raw = HKHealthStore()
    private let health = HealthStore(syncs: false, editDefaults: UserDefaults(suiteName: "NutrientTotalsHealthTests")!)
    private let name = "Totals \(UUID().uuidString)"
    private let date = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 2 * 3600).rounded())

    init() throws {
        let status = raw.authorizationStatus(for: HKQuantityType(.dietaryEnergyConsumed))
        try #require(status == .sharingAuthorized, "Open Logalyst in this simulator and allow Health access first.")
    }

    @Test func threeServingsOfABigFoodAreSavedInFull() async throws {
        let entree = FoodPortion(name: name, nutrients: ["dietaryEnergyConsumed": 2000, "dietarySodium": 4000],
                                 servings: 3)
        try await health.saveFoods([entree], meal: .dinner, date: date)
        let entries = try await health.recentEntries(of: [], since: date.addingTimeInterval(-1),
                                                     before: date.addingTimeInterval(1), limit: nil)
            .filter { $0.title == name }
        for entry in entries { try await health.delete(entry) }
        let entry = try #require(entries.first)
        #expect(entries.count == 1)
        let food = try #require(entry.sample as? HKCorrelation)
        func total(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double {
            food.objects(for: HKQuantityType(id))
                .compactMap { ($0 as? HKQuantitySample)?.quantity.doubleValue(for: unit) }.reduce(0, +)
        }
        #expect(total(.dietaryEnergyConsumed, .kilocalorie()) == 6000)
        #expect(total(.dietarySodium, .gramUnit(with: .milli)) == 12000)
        #expect(entry.food?.coverage(of: "dietaryEnergyConsumed").missing == 0)
    }
}
