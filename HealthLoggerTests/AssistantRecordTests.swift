import Foundation
import HealthKit
import SwiftData
import Testing
@testable import HealthLogger

/// Real HealthKit round trips. Use an empty day on the disposable simulator and remove only the
/// test entries from the times below. No SwiftData food or recipe persists between tests.
@MainActor
@Suite(.serialized)
struct AssistantRecordTests {
    private let h: AssistantHarness
    private let day: Date
    private let end: Date
    private let dayText: String
    private var health: HealthStore { h.actions.health }

    init() async throws {
        let store = HKHealthStore()
        try #require(store.authorizationStatus(for: HKQuantityType(.dietaryWater)) == .sharingAuthorized,
                     "Allow Logalyst Health access in the test simulator first.")
        let harness = try AssistantHarness()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        var available: Date?
        for offset in 3...27 {
            let date = calendar.date(byAdding: .day, value: -offset, to: today)!
            let next = calendar.date(byAdding: .day, value: 1, to: date)!
            if try await harness.actions.health.recentEntries(since: date, before: next, limit: 1).isEmpty {
                available = date
                break
            }
        }
        let first = try #require(available, "Test simulator needs one unused day.")
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        h = harness
        day = first
        end = calendar.date(byAdding: .day, value: 1, to: first)!
        dayText = format.string(from: first)
    }

    private func entries() async throws -> [LoggedEntry] {
        try await health.recentEntries(since: day, before: end, limit: nil)
            .filter { $0.date >= day && $0.date < end }
    }

    private func clean() async throws {
        for entry in try await entries() {
            let time = Calendar.current.dateComponents([.hour, .minute], from: entry.date)
            guard time.minute == 17, Calendar.current.component(.second, from: entry.date) == 0 else { continue }
            switch (time.hour, entry.metric?.id) {
            case (6, HKCategoryTypeIdentifier.headache.rawValue), (8, "bloodGlucose"), (10, "dietaryWater"),
                 (12, "dietarySodium"), (13, "inhalerUsage"), (14, "bloodGlucose"):
                try await health.delete(entry)
            case (9, nil) where entry.meal == .breakfast && ["Oatmeal", "Yogurt"].contains(entry.title):
                try await health.delete(entry)
            case (16, nil) where entry.meal == .dinner && entry.title == "Review test bowl":
                try await health.delete(entry)
            case (17, "alcoholicBeverages"):
                try await health.delete(entry)
            case (17, nil) where entry.meal == .dinner && entry.title == "Angry Orchard Crisp Apple":
                try await health.delete(entry)
            default: break
            }
        }
    }

    @Test func drinkAndFoodHaveIndependentHealthWrites() async throws {
        await h.send("I just had a 12fl oz Angry Orchard Crisp Apple for dinner at 5:17 PM on \(dayText)")
        let count = try #require(h.proposals.first { !$0.isMeal })
        let meal = try #require(h.proposals.first { $0.isMeal })
        #expect(count.date == meal.date && count.id != meal.id)
        #expect(try await entries().isEmpty)
        do {
            _ = try await h.actions.save(count)
            let first = try await entries()
            #expect(first.count == 1 && first.first?.metric?.id == "alcoholicBeverages")
            let sample = try #require(first.first?.sample as? HKQuantitySample)
            #expect(sample.quantity.doubleValue(for: .count()) == 1)
            _ = try await h.actions.save(meal)
            let both = try await entries()
            #expect(both.count == 2)
            #expect(both.filter { $0.metric?.id == "alcoholicBeverages" }.count == 1)
            let food = try #require(both.first { $0.meal == .dinner }?.food)
            #expect(food.name == "Angry Orchard Crisp Apple" && food.servings == 1)
            #expect(food.knownAmount(of: "dietaryEnergyConsumed") == 180)
            #expect(food.knownAmount(of: "dietaryCarbohydrates") == 22)
            #expect(food.knownAmount(of: "dietaryFatTotal") == 0 && food.knownAmount(of: "dietaryProtein") == 0)
            #expect(food.knownAmount(of: "dietaryCaffeine") == nil && food.knownAmount(of: "alcoholicBeverages") == nil)
            #expect(food.source?.url.host() == "www.cspi.org")
        } catch {
            try await clean()
            throw error
        }
        try await clean()
        #expect(try await entries().isEmpty)
    }

    @Test func reviewedWebPortionPreservesSourceAndMissingNutrientsAfterConfirmation() async throws {
        let saved = h.food("Review test bowl", calories: 190)
        let result = WebResult(url: URL(string: "https://example.org/bowl?q=private#section")!,
                               title: "Review test bowl", snippet: "Per 1 bowl: 190 calories, 10 g protein and 0 mg sodium.")
        var draft = AssistantWebNutritionDraft(result: result, meal: .dinner)
        draft.servings = "1.5"
        let reviewed = try draft.checked()
        var card = reviewed.proposal
        card.date = Calendar.current.date(bySettingHour: 16, minute: 17, second: 0, of: day)
        #expect(try await entries().isEmpty)
        #expect(card.detail.contains("285 kcal") && card.detail.contains("15 g") && card.detail.contains("0 mg"))
        do {
            _ = try await h.actions.save(card)
            let recorded = try await entries()
            #expect(recorded.count == 1 && recorded.first?.meal == .dinner)
            let portion = try #require(recorded.first?.food)
            #expect(portion.servings == 1.5 && portion.servingSize == "1 bowl")
            #expect(portion.knownAmount(of: "dietaryEnergyConsumed") == 285)
            #expect(portion.knownAmount(of: "dietaryProtein") == 15)
            #expect(portion.knownAmount(of: "dietaryCarbohydrates") == nil)
            #expect(portion.knownAmount(of: "dietarySodium") == 0)
            #expect(portion.source?.url.absoluteString == "https://example.org/bowl")
            #expect(portion.source?.provider == "example.org" && portion.source?.servingBasis == "1 bowl")
            #expect(saved.lastLogged == nil)
        } catch {
            try await clean()
            throw error
        }
        try await clean()
        #expect(try await entries().isEmpty)
    }

    @Test func editSearchAndDeleteASpecificEntry() async throws {
        do {
            let add = try await h.proposal("Log 12 oz of water at 10:17 AM on \(dayText)")
            #expect(try await entries().isEmpty)
            _ = try await h.actions.save(add)
            let old = try #require(try await entries().first)
            await h.send("Show my water entries on \(dayText)")
            #expect(h.reports.first?.lines.count == 1)
            await h.send("Actually, that was 16 oz of water on \(dayText), not 8 oz.")
            #expect(h.proposals.isEmpty)
            #expect(h.reports.first?.summary.contains("doesn't match") == true)
            let change = try await h.proposal("Change my last water entry on \(dayText) to 16 oz")
            #expect(change.replacing?.id == old.id)
            #expect(change.detail.contains("Was 12 fl oz"))
            #expect(try await entries().first?.id == old.id)
            _ = try await h.actions.save(change)
            let updated = try #require(try await entries().first)
            #expect(updated.id != old.id)
            #expect(updated.date == old.date)
            #expect(try await entries().count == 1)
            await #expect(throws: AssistantRequestError.self) { try await h.actions.save(change) }
            for text in ["Delete all my water entries", "Undo unknown food", "How do I delete my last entry?"] {
                await h.send(text)
                #expect(h.proposals.isEmpty)
            }
            let deletion = try await h.proposal("Delete my last water entry on \(dayText)")
            #expect(deletion.original?.id == updated.id)
            #expect(try await entries().count == 1)
            _ = try await h.actions.save(deletion)
            #expect(try await entries().isEmpty)
            await #expect(throws: AssistantRequestError.self) { try await h.actions.save(deletion) }
        } catch {
            try await clean()
            throw error
        }
    }

    @Test func storesGlucoseContextAndDurationAndFiltersByDate() async throws {
        do {
            for message in ["Log 110 mg/dL blood glucose before breakfast at 8:17 AM",
                            "I had a severe headache for three hours at 9:17 AM", "Took 2 puffs of inhaler at 1:17 PM"] {
                let card = try await h.proposal("\(message) on \(dayText)")
                _ = try await h.actions.save(card)
            }
            let saved = try await entries()
            #expect(saved.count == 3)
            let glucose = try #require(saved.first(where: { $0.metric?.id == "bloodGlucose" }))
            #expect(glucose.sample.metadata?[HKMetadataKeyBloodGlucoseMealTime] as? Int == BloodGlucoseMealTime.beforeMeal.healthKitValue?.rawValue)
            let headache = try #require(saved.first(where: { $0.title == "Headache" }))
            #expect(headache.sample.endDate.timeIntervalSince(headache.date) == 10800)
            let correction = try await h.proposal("Change my last headache on \(dayText) to mild")
            #expect(correction.duration == 10800 && correction.detail.contains("Mild"))
            _ = try await h.actions.save(correction)
            let revised = try #require(try await entries().first { $0.title == "Headache" })
            #expect(revised.id != headache.id)
            #expect(revised.date == headache.date && revised.sample.endDate == headache.sample.endDate)
            let glucoseCorrection = try await h.proposal("Change my last glucose on \(dayText) to 115 mg/dL")
            #expect(glucoseCorrection.glucose == .beforeMeal)
            _ = try await h.actions.save(glucoseCorrection)
            let corrected = try #require(try await entries().first { $0.title == glucose.title })
            #expect(corrected.sample.metadata?[HKMetadataKeyBloodGlucoseMealTime] as? Int == BloodGlucoseMealTime.beforeMeal.healthKitValue?.rawValue)
            await h.send("When did I last take my inhaler on \(dayText)?")
            #expect(h.reports.first?.lines.first?.label == "Inhaler Use")
            await h.send("What days of the week do I get headaches on \(dayText)?")
            #expect(h.reports.first?.lines.first?.value == "1 day")
            await h.send("Show my blood glucose on \(dayText)")
            #expect(h.reports.first?.lines.count == 1)
            await h.send("Show my blood glucose on \(dayText) through \(dayText)")
            #expect(h.reports.first?.lines.count == 1)
            let higher = try await h.proposal("Log 135 mg/dL glucose after lunch at 2:17 PM on \(dayText)")
            _ = try await h.actions.save(higher)
            await h.send("What was my highest blood sugar on \(dayText)?")
            let glucoseMetric = try #require(glucose.metric)
            let glucoseUnit = try #require(health.unitOption(for: glucoseMetric))
            let measured = glucoseUnit.displayValue(135, from: try #require(glucoseMetric.unitOptions.first))
            #expect(h.reports.first?.lines.first?.value == glucoseUnit.format(measured))
            let data = try await health.samples(of: glucoseMetric, since: end,
                                                before: end.addingTimeInterval(3600), limit: nil)
            #expect(!data.contains(where: { $0.uuid == glucose.id }))
        } catch {
            try await clean()
            throw error
        }
        try await clean()
    }

    @Test func repeatsMeasuredMealsBuildsRecipesAndReportsSourcesWithoutDoubleCounting() async throws {
        do {
            let oats = h.food("Oatmeal", calories: 200, grams: 100)
            oats.nutrients["dietarySodium"] = 80
            h.food("Yogurt", calories: 90, ml: 100)
            let card = try await h.proposal("For breakfast I had 150 g oatmeal and 50 mL yogurt on \(dayText) at 9:17 AM")
            _ = try await h.actions.save(card)
            #expect(try await entries().count == 2)
            #expect(oats.lastLogged != nil)
            await h.send("Delete my last breakfast on \(dayText)")
            #expect(h.proposals.isEmpty)
            await h.send("When did I last eat oatmeal on \(dayText)?")
            #expect(h.reports.first?.lines.map(\.label) == ["Oatmeal"])
            await h.send("When did I last eat raisins on \(dayText)?")
            #expect(h.reports.first?.isNotice == true)
            let repeatMeal = try await h.proposal("Log my breakfast from \(dayText) again")
            guard case .meal(let items, .breakfast, let repeated?) = repeatMeal.entry else {
                throw AssistantRequestError("Expected a repeated breakfast.")
            }
            #expect(repeated == day)
            #expect(repeatMeal.date == nil)
            #expect(Set(items.map(\.portion.servings)) == [0.5, 1.5])
            #expect(try await entries().count == 2)
            let recipe = try await h.proposal("Save breakfast on \(dayText) as a recipe called Morning bowl")
            _ = try await h.actions.save(recipe)
            let saved = try #require(try h.actions.context.fetch(FetchDescriptor<Recipe>()).first)
            #expect(saved.portion.knownAmount(of: "dietaryEnergyConsumed") == 345)
            let direct = try await h.proposal("Log 15 mg sodium at 12:17 PM on \(dayText)")
            _ = try await h.actions.save(direct)
            await h.send("Where did most of my sodium come from on \(dayText)?")
            let sources = try #require(h.reports.first)
            #expect(sources.lines.map(\.label) == ["Oatmeal", "Logged directly"])
            #expect(sources.lines.map(\.value) == ["120 mg", "15 mg"])
            #expect(sources.summary.contains("135 mg"))
            #expect(sources.footnote?.contains("missing") == true)
            let sodium = try #require(Metric.metric(id: "dietarySodium"))
            let readings = try await health.dailyTotals(for: sodium, days: 1, endingBefore: end)
            #expect(readings.count == 1 && readings.first?.day == day)
            #expect(readings.first?.isPartial == true)
            #expect(readings.first?.value(in: sodium.unitOptions[0]) == 135)
            await h.send("What were my highest calories on \(dayText)?")
            #expect(h.reports.first?.lines.first?.value == "345 kcal")
            await h.send("How many days did I hit my calorie goal on \(dayText)?")
            #expect(h.reports.first?.lines.first?.value == "0 of 1 days")
            await h.send("Compare my calories on \(dayText)")
            #expect(h.reports.first?.lines.last?.value == "345 kcal")
            let edit = try await h.proposal("Change my last oatmeal entry on \(dayText) to 100 g")
            #expect(edit.title == "Oatmeal" && edit.detail.contains("200 kcal"))
            _ = try await h.actions.save(edit)
            let changed = try await entries()
            #expect(changed.count == 3)
            #expect(changed.first(where: { $0.title == "Oatmeal" })?.food?.servings == 1)
            #expect(changed.first(where: { $0.title == "Yogurt" })?.food?.servings == 0.5)
            await h.send("Where did most of my sodium come from on \(dayText)?")
            #expect(h.reports.first?.summary.contains("95 mg") == true)
        } catch {
            try await clean()
            throw error
        }
        try await clean()
    }
}
