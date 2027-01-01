import Foundation
import HealthKit
import SwiftData
import Testing
@testable import HealthLogger

/// The assistant's own logic, which doesn't depend on the language model: matching names and units, checking what
/// it prepares, and wording what's recorded.
@MainActor
struct AssistantLookupTests {
    private func metric(_ text: String, among metrics: [Metric] = Metric.all) -> [String] {
        switch AssistantLookup.best(text, among: metrics, terms: { [$0.name] + $0.keywords }) {
        case .one(let metric): [metric.id]
        case .several(let metrics): metrics.map(\.id)
        case .none: []
        }
    }

    @Test(arguments: [
        ("water", "dietaryWater"), ("Water", "dietaryWater"), ("a glass of water", "dietaryWater"),
        ("weight", "bodyMass"), ("my body weight", "bodyMass"), ("carbs", "dietaryCarbohydrates"),
        ("carbohydrate", "dietaryCarbohydrates"), ("sugar", "dietarySugar"), ("blood sugar", "bloodGlucose"),
        ("glucose", "bloodGlucose"), ("BP", "bloodPressure"), ("temperature", "bodyTemperature"),
        ("calories", "dietaryEnergyConsumed"), ("energy drink", "dietaryCaffeine"), ("coffee", "dietaryCaffeine"),
        ("body fat percentage", "bodyFatPercentage"), ("saturated fat", "dietaryFatSaturated"),
        ("salt", "dietarySodium"), ("headaches", HKCategoryTypeIdentifier.headache.rawValue),
        ("back pain", HKCategoryTypeIdentifier.lowerBackPain.rawValue),
        ("waist", "waistCircumference"), ("inhaler", "inhalerUsage"),
    ])
    func findsTheMetricMeant(text: String, id: String) {
        #expect(metric(text) == [id])
    }

    @Test func asksWhenSeveralMetricsFit() {
        #expect(Set(metric("fat")) == ["dietaryFatTotal", "dietaryFatSaturated", "bodyFatPercentage"])
        #expect(Set(metric("blood")) == ["bloodPressure", "bloodGlucose"])
    }

    @Test func findsNothingForOtherWords() {
        #expect(metric("steps").isEmpty)
        #expect(metric("").isEmpty)
        #expect(metric("of the").isEmpty)
        // A short word has to be the whole word: "fat" isn't Fatigue, and a teaspoon isn't tea.
        #expect(metric("teaspoon").isEmpty)
        // A symptom isn't a number to log.
        #expect(metric("headache", among: AssistantActions.quantityMetrics).isEmpty)
    }

    @Test func readsUnitsAsSaid() throws {
        let water = Metric.water
        #expect(AssistantLookup.unit("ml", for: water)?.option.label == "mL")
        #expect(AssistantLookup.unit("ounces", for: water)?.option.label == "fl oz")
        let liters = try #require(AssistantLookup.unit("liters", for: water))
        #expect(liters.option.label == "mL" && liters.factor == 1000)
        let weight = try #require(Metric.metric(id: "bodyMass"))
        #expect(AssistantLookup.unit("pounds", for: weight)?.option.label == "lb")
        #expect(AssistantLookup.unit("KG", for: weight)?.option.label == "kg")
        // Weight isn't logged in ounces, and water isn't logged in grams.
        #expect(AssistantLookup.unit("oz", for: weight) == nil)
        #expect(AssistantLookup.unit("g", for: water) == nil)
    }
}

@MainActor
struct AssistantPreparingTests {
    private let actions = AssistantActions(health: HealthStore(syncs: false), goals: NutritionGoals(),
                                           context: HealthLoggerApp.sharedContainer.mainContext)

    /// Runs an action and returns what it told the model and what it asked the user to confirm.
    private func prepared(
        _ action: (AssistantActions) async -> String
    ) async -> (reply: String, proposals: [AssistantProposal]) {
        var proposals: [AssistantProposal] = []
        actions.propose = { proposals.append($0) }
        let reply = await action(actions)
        return (reply, proposals)
    }

    @Test func preparesWaterWithoutSavingIt() async throws {
        let result = await prepared { await $0.prepareQuantity(metric: "water", amount: 500, unit: "mL") }
        let proposal = try #require(result.proposals.first)
        #expect(result.proposals.count == 1)
        #expect(proposal.title == "Water" && proposal.detail == "500 mL" && proposal.state == .pending)
        #expect(result.reply.hasPrefix("Ready to confirm: Water, 500 mL."))
    }

    @Test func convertsLitersToTheUnitWaterIsLoggedIn() async throws {
        let result = await prepared { await $0.prepareQuantity(metric: "water", amount: 1.5, unit: "liters") }
        #expect(result.proposals.first?.detail == "1,500 mL")
    }

    @Test func refusesAnAmountOutOfRange() async {
        let result = await prepared { await $0.prepareQuantity(metric: "water", amount: 50_000, unit: "mL") }
        #expect(result.proposals.isEmpty)
        #expect(result.reply.contains("must be between") && result.reply.contains("Nothing was prepared"))
    }

    @Test func refusesAUnitTheMetricIsNotLoggedIn() async {
        let result = await prepared { await $0.prepareQuantity(metric: "weight", amount: 180, unit: "stone") }
        #expect(result.proposals.isEmpty)
        #expect(result.reply.contains("kg or lb"))
    }

    @Test func asksWhichMetricWhenSeveralFit() async {
        let result = await prepared { await $0.prepareQuantity(metric: "fat", amount: 10, unit: nil) }
        #expect(result.proposals.isEmpty)
        #expect(result.reply.contains("Ask the user which one"))
    }

    @Test func sendsSymptomsAndBloodPressureToTheirOwnTools() async {
        let symptom = await prepared { await $0.prepareQuantity(metric: "headache", amount: 2, unit: nil) }
        #expect(symptom.reply.contains("is a symptom") && symptom.proposals.isEmpty)
        let pressure = await prepared { await $0.prepareQuantity(metric: "blood pressure", amount: 120, unit: nil) }
        #expect(pressure.reply.contains("two numbers") && pressure.proposals.isEmpty)
    }

    @Test func preparesBloodPressureOnlyWhenItIsAReading() async {
        let good = await prepared { $0.prepareBloodPressure(systolic: 120, diastolic: 80) }
        #expect(good.proposals.first?.detail == "120/80 mmHg")
        // Swapped, and out of range.
        #expect(await prepared { $0.prepareBloodPressure(systolic: 80, diastolic: 120) }.proposals.isEmpty)
        #expect(await prepared { $0.prepareBloodPressure(systolic: 400, diastolic: 80) }.proposals.isEmpty)
    }

    @Test func preparesASymptomWithTheSeveritySaid() async {
        #expect(await prepared { $0.prepareSymptom("headache", severity: "moderate") }.proposals.first?.detail == "Moderate")
        // No severity is never guessed.
        #expect(await prepared { $0.prepareSymptom("nausea", severity: nil) }.proposals.first?.detail == "Present")
        #expect(await prepared { $0.prepareSymptom("hiccups", severity: "mild") }.proposals.isEmpty)
    }

    @Test func preparesASavedFoodByTheServing() async throws {
        let context = HealthLoggerApp.sharedContainer.mainContext
        // Letters only, so the name doesn't read as an amount.
        let name = "Oatmeal " + String(UUID().uuidString.filter(\.isLetter).prefix(6))
        let food = Food(FoodDraft(name: name, brand: "", servingSize: "1 bowl",
                                  nutrients: ["dietaryEnergyConsumed": 300]))
        context.insert(food)
        defer {
            context.delete(food)
            try? context.save()
        }
        let result = await prepared(after: "log 2 servings of \(name) for breakfast") {
            await $0.prepareFood(name.lowercased(), servings: 2, meal: "breakfast")
        }
        #expect(result.proposals.first?.title == name)
        #expect(result.proposals.first?.detail == "2 × 1 bowl · 600 kcal · Breakfast")
        // Servings the user gave no number for are one, whatever the model says.
        let one = await prepared(after: "log \(name)") { await $0.prepareFood(name, servings: 3, meal: "dinner") }
        #expect(one.proposals.first?.detail == "1 bowl · 300 kcal · Dinner")
        let missing = await prepared { await $0.prepareFood("a food nobody saved", servings: 1, meal: nil) }
        #expect(missing.proposals.isEmpty && missing.reply.contains("no saved food or recipe"))
    }

    // MARK: What the user wrote

    /// Runs an action as though the user had just written `text`.
    private func prepared(
        after text: String, _ action: (AssistantActions) async -> String
    ) async -> (reply: String, proposals: [AssistantProposal]) {
        actions.userText = text
        defer { actions.userText = nil }
        return await prepared(action)
    }

    @Test func refusesAnAmountTheUserNeverGave() async {
        // The model made up 68 for "log my weight".
        let invented = await prepared(after: "log my weight") { await $0.prepareQuantity(metric: "weight", amount: 68, unit: "kg") }
        #expect(invented.proposals.isEmpty && invented.reply.contains("didn't give an amount"))
        let glass = await prepared(after: "log a glass of water") { await $0.prepareQuantity(metric: "water", amount: 1, unit: nil) }
        #expect(glass.proposals.isEmpty)
        // A number in words is a number.
        let beers = await prepared(after: "I had two beers") { await $0.prepareQuantity(metric: "alcoholic drinks", amount: 2, unit: nil) }
        #expect(beers.proposals.first?.detail == "2 drinks")
    }

    @Test func answersAQuestionTheModelTriedToLog() async {
        #expect(AssistantLookup.isQuestion("how much caffeine have I had") && !AssistantLookup.isQuestion("log my weight"))
        #expect(AssistantLookup.days(in: "how much water this week?") == 7 && AssistantLookup.days(in: "how much today") == 1)
        let asked = await prepared(after: "how much caffeine have I had") {
            await $0.prepareQuantity(metric: "caffeine", amount: 0, unit: nil)
        }
        // It's read, whatever Health has, and nothing is prepared.
        #expect(asked.proposals.isEmpty)
        #expect(asked.reply.hasPrefix("Caffeine today") || asked.reply.hasPrefix("No Caffeine is recorded")
                || asked.reply.hasPrefix("Health data couldn't be read"))
    }

    @Test func usesTheUnitTheUserWroteOverTheModels() async {
        // The model dropped the unit, or got it wrong.
        let dropped = await prepared(after: "I weigh 82 kilos") { await $0.prepareQuantity(metric: "weight", amount: 82, unit: nil) }
        #expect(dropped.proposals.first?.detail == "82 kg")
        let wrong = await prepared(after: "I weigh 182 pounds") { await $0.prepareQuantity(metric: "weight", amount: 182, unit: "kg") }
        #expect(wrong.proposals.first?.detail == "182 lb")
        let liter = await prepared(after: "and 1.5 liters of water") { await $0.prepareQuantity(metric: "water", amount: 1.5, unit: nil) }
        #expect(liter.proposals.first?.detail == "1,500 mL")
        let ounces = await prepared(after: "log 8 fl oz of water") { await $0.prepareQuantity(metric: "water", amount: 8, unit: nil) }
        #expect(ounces.proposals.first?.detail == "8 fl oz")
    }

    @Test func picksTheOnlyUnitAnUnlabeledAmountFits() async {
        // 38.2 can only be °C and 101.3 only °F, whichever the user's unit is.
        let celsius = await prepared(after: "my temperature is 38.2") {
            await $0.prepareQuantity(metric: "body temperature", amount: 38.2, unit: nil)
        }
        #expect(celsius.proposals.first?.detail == "38.2 °C")
        let fahrenheit = await prepared(after: "my temperature is 101.3") {
            await $0.prepareQuantity(metric: "body temperature", amount: 101.3, unit: nil)
        }
        #expect(fahrenheit.proposals.first?.detail == "101.3 °F")
    }

    @Test func refusesBloodPressureTheUserNeverGave() async {
        let asked = await prepared(after: "Is my blood pressure normal?") { $0.prepareBloodPressure(systolic: 120, diastolic: 80) }
        #expect(asked.proposals.isEmpty && asked.reply.contains("didn't give a blood pressure reading"))
        let given = await prepared(after: "my bp was 135/85 this morning") { $0.prepareBloodPressure(systolic: 135, diastolic: 85) }
        #expect(given.proposals.first?.detail == "135/85 mmHg")
    }

    @Test func takesSeverityFromTheUsersWords() async {
        // The model said mild; the user didn't say.
        let unsaid = await prepared(after: "I have a headache") { $0.prepareSymptom("headache", severity: "mild") }
        #expect(unsaid.proposals.first?.detail == "Present")
        let bad = await prepared(after: "I have a bad headache") { $0.prepareSymptom("headache", severity: nil) }
        #expect(bad.proposals.first?.detail == "Severe")
    }

    @Test func preparesOnlyASymptomTheUserMentioned() async {
        // The model added a runny nose to "took 2 puffs of my inhaler", and a headache to a request for a poem.
        let unsaid = await prepared(after: "took 2 puffs of my inhaler") { $0.prepareSymptom("runny nose", severity: nil) }
        #expect(unsaid.proposals.isEmpty && unsaid.reply.contains("didn't mention runny nose"))
        for (text, symptom, title) in [
            ("feeling a bit nauseous", "nausea", "Nausea"), ("I keep coughing", "coughing", "Coughing"),
            ("I threw up this morning", "vomiting", "Vomiting"), ("so tired today", "fatigue", "Fatigue"),
            ("my back hurts", "lower back pain", "Lower Back Pain"), ("I'm bloated", "bloating", "Bloating"),
            ("bad migraine", "headache", "Headache"), ("got the chills", "chills", "Chills"),
        ] {
            #expect(await prepared(after: text) { $0.prepareSymptom(symptom, severity: nil) }.proposals.first?.title == title)
        }
    }

    @Test func readsNumbersAsDigitsOrWords() async {
        #expect(AssistantLookup.numbers(in: "135/85 this morning") == [135, 85])
        #expect(AssistantLookup.numbers(in: "about 1,500 mL and 38.2") == [1500, 38.2])
        #expect(AssistantLookup.numbers(in: "two beers and a half") == [2, 0.5])
        #expect(AssistantLookup.numbers(in: "log a glass of water").isEmpty)
    }

    // MARK: What's recorded

    @Test func wordsTotalsAgainstGoals() async throws {
        let water = Metric.water
        let option = try #require(water.unitOptions.first)
        let day = DailyTotal(day: .now, sum: HKQuantity(unit: .literUnit(with: .milli), doubleValue: 1300))
        #expect(AssistantActions.sentence(for: water, day: day, option: option, goal: 2000)
                == "Water 1,300 mL of the 2,000 mL daily target (65%).")
        #expect(AssistantActions.note(for: water, day: day, option: option, goal: 2000) == "65% of 2,000 mL target")

        let caffeine = try #require(Metric.metric(id: "dietaryCaffeine"))
        let milligrams = try #require(caffeine.unitOptions.first)
        var over = DailyTotal(day: .now, sum: HKQuantity(unit: .gramUnit(with: .milli), doubleValue: 450))
        over.missingIngredientCount = 2
        #expect(AssistantActions.sentence(for: caffeine, day: over, option: milligrams, goal: 400)
                == "Caffeine 450 mg, over the 400 mg daily limit by 50 mg, partial: unavailable for 2 ingredients.")
        #expect(AssistantActions.note(for: caffeine, day: over, option: milligrams, goal: 400)
                == "Over 400 mg limit by 50 mg · Partial")
    }

    @Test func summarizesDailyTotalsWithTheArithmeticDone() async throws {
        let water = Metric.water
        let option = try #require(water.unitOptions.first)
        let today = Calendar.current.startOfDay(for: .now)
        let amounts: [Double?] = [1000, nil, 2000, 1500]
        let totals = amounts.enumerated().map { index, amount in
            DailyTotal(day: Calendar.current.date(byAdding: .day, value: index - 3, to: today)!,
                       sum: amount.map { HKQuantity(unit: .literUnit(with: .milli), doubleValue: $0) })
        }
        let result = AssistantActions.totalsReport(of: water, totals: totals, option: option, goal: 2000)
        #expect(result.summary.hasPrefix("Water in the last 4 days: recorded on 3 days, 4,500 mL in all. On those "
            + "days the average is 1,500 mL a day, highest 2,000 mL, lowest 1,000 mL. Today so far: 1,500 mL. "
            + "Daily target: 2,000 mL."))
        // The card lists the days with anything recorded, newest first.
        let report = try #require(result.report)
        #expect(report.title == "Water · Last 4 Days" && result.summary.hasPrefix(report.summary))
        #expect(report.lines.map(\.value) == ["1,500 mL", "2,000 mL", "1,000 mL"])
        #expect(report.lines.first?.note == "Today so far")

        let none = AssistantActions.totalsReport(of: water, totals: [DailyTotal(day: today, sum: nil)],
                                                 option: option, goal: 2000)
        #expect(none.summary == "No Water is recorded in Apple Health today." && none.report == nil)
    }

    // MARK: Health data Logalyst doesn't log

    /// What's asked about is looked up among the metrics and the read-only Health data together.
    @Test(arguments: [
        ("steps", "stepCount"), ("Step Count", "stepCount"), ("my steps", "stepCount"),
        ("distance", "distanceWalkingRunning"), ("walking distance", "distanceWalkingRunning"),
        ("calories burned", "activeEnergyBurned"), ("active calories", "activeEnergyBurned"),
        ("calories", "dietaryEnergyConsumed"), ("exercise", "appleExerciseTime"), ("stairs", "flightsClimbed"),
        ("heart rate", "heartRate"), ("pulse", "heartRate"), ("resting heart rate", "restingHeartRate"),
        ("hrv", "heartRateVariabilitySDNN"), ("blood oxygen", "oxygenSaturation"), ("sleep", "sleepAnalysis"),
        ("hours of sleep", "sleepAnalysis"), ("weight", "bodyMass"), ("water", "dietaryWater"),
    ])
    func findsHealthDataByName(text: String, id: String) {
        let candidates = Metric.all.map { (id: $0.id, terms: [$0.name] + $0.keywords) }
            + HealthReading.all.map { (id: $0.id, terms: $0.terms) }
        guard case .one(let match) = AssistantLookup.best(text, among: candidates, terms: \.terms) else {
            Issue.record("\(text) didn't match one thing")
            return
        }
        #expect(match.id == id)
    }

    @Test func readsThePeriodTheUserNamed() throws {
        var calendar = Calendar.current
        calendar.timeZone = .current
        let june = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 9)))
        let thisYear = AssistantLookup.period(in: "How's my steps for this year", now: june)
        #expect(thisYear == AssistantPeriod(days: 161, isYearToDate: true))
        #expect(AssistantLookup.period(in: "steps for the year", now: june)?.isYearToDate == true)
        #expect(AssistantLookup.period(in: "steps over the past year", now: june) == AssistantPeriod(days: 365))
        #expect(AssistantLookup.period(in: "sleep in the last 3 months") == AssistantPeriod(days: 90))
        #expect(AssistantLookup.period(in: "my weight over two weeks") == AssistantPeriod(days: 14))
        #expect(AssistantLookup.period(in: "steps in the last 90 days") == AssistantPeriod(days: 90))
        #expect(AssistantLookup.period(in: "water this month") == AssistantPeriod(days: 30))
        #expect(AssistantLookup.period(in: "how many steps today") == AssistantPeriod(days: 1))
        #expect(AssistantLookup.period(in: "how many steps") == nil)
        // Nothing reaches back further than a year and a day.
        #expect(AssistantLookup.period(in: "the last 5 years")?.days == 366)
        #expect(AssistantPeriod(days: 161, isYearToDate: true).phrase == "so far this year")
        #expect(AssistantPeriod(days: 7).phrase == "in the last 7 days")
        #expect(AssistantPeriod(days: 7).title == "Last 7 Days")
    }

    @Test func listsALongPeriodByMonth() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 12)))
        func day(_ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: day))! }
        let days = [AssistantDayValue(day: day(1, 5), value: 4000), AssistantDayValue(day: day(1, 6), value: 6000),
                    AssistantDayValue(day: day(2, 1), value: 9000), AssistantDayValue(day: day(3, 2), value: 1000)]
        let steps = try #require(HealthReading.all.first { $0.id == "stepCount" }?.option)
        let result = AssistantActions.dailyReport(
            name: "Steps", systemImage: "figure.walk", days: days, period: AssistantPeriod(days: 61, isYearToDate: true),
            format: steps.format, round: steps.rounded, footnote: nil, now: now)
        #expect(result.summary.hasPrefix("Steps so far this year: recorded on 4 days, 20,000 steps in all. On those "
            + "days the average is 5,000 steps a day, highest 9,000 steps, lowest 1,000 steps. Today so far: 1,000 steps."))
        let report = try #require(result.report)
        #expect(report.title == "Steps · This Year")
        #expect(report.lines.map(\.value) == ["1,000 steps", "9,000 steps", "10,000 steps"])
        #expect(report.lines.last?.note == "2 days · 5,000 steps a day")
    }

    @Test func addsUpSleepWithoutCountingOverlapsTwice() throws {
        let calendar = Calendar.current
        func time(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 5, day: day, hour: hour, minute: minute))!
        }
        func stretch(_ start: Date, _ end: Date) -> DateInterval { DateInterval(start: start, end: end) }
        let nights = AssistantActions.sleepNights([
            // A watch's stages, with time awake around midnight, and a phone's record of the same night.
            stretch(time(10, 23), time(10, 23, 50)), stretch(time(11, 0, 10), time(11, 3)),
            stretch(time(11, 3), time(11, 7)), stretch(time(10, 23, 30), time(11, 6)),
            // The next night, and a nap.
            stretch(time(11, 22, 30), time(12, 6, 30)), stretch(time(12, 14), time(12, 14, 30)),
        ], calendar: calendar)
        #expect(nights.map(\.day) == [time(11, 0), time(12, 0)])
        let asleep: [Double] = [28800, 30600]
        #expect(nights.map(\.value) == asleep)
        #expect(AssistantActions.duration(7.2 * 3600) == "7h 12m")

        let result = AssistantActions.dailyReport(
            name: "Sleep", systemImage: "bed.double", days: nights, period: AssistantPeriod(days: 7), adds: false,
            noun: "night", format: AssistantActions.duration, footnote: nil, now: time(12, 20))
        #expect(result.summary.hasPrefix("Sleep in the last 7 days: recorded on 2 nights. On those nights the "
            + "average is 8h 15m a night, longest 8h 30m, shortest 8h."))
    }

    @Test func summarizesAMeasurementOverThePeriod() throws {
        let option = try #require(HealthReading.all.first { $0.id == "heartRate" }?.option)
        func bpm(_ value: Double) -> HKQuantity { HKQuantity(unit: option.unit, doubleValue: value) }
        let today = Calendar.current.startOfDay(for: .now)
        let overall = PeriodStatistics(start: today, value: bpm(71.6), lowest: bpm(48), highest: bpm(162))
        let result = AssistantActions.measurementReport(
            name: "Heart Rate", systemImage: "heart", overall: overall, buckets: [overall], byMonth: false,
            option: option, period: AssistantPeriod(days: 7))
        #expect(result.summary.hasPrefix("Heart Rate in the last 7 days: average 72 bpm, lowest 48 bpm, highest "
            + "162 bpm. Recorded on 1 day."))
        let line = result.report?.lines.first
        #expect(line?.value == "72 bpm")
        #expect(line?.note == "48–162")
        let none = AssistantActions.measurementReport(
            name: "Heart Rate", systemImage: "heart", overall: nil, buckets: [], byMonth: false, option: option,
            period: AssistantPeriod(days: 7))
        #expect(none.report == nil)
    }

    @Test func saysWhatItCannotReadInItsOwnWords() async {
        let actions = AssistantActions(health: HealthStore(syncs: false), goals: NutritionGoals(),
                                       context: HealthLoggerApp.sharedContainer.mainContext)
        var reports: [AssistantReport] = []
        actions.show = { reports.append($0) }
        actions.userText = "how is my vo2 max"
        let reply = await actions.history(metric: "vo2 max", days: 7)
        #expect(reply.hasPrefix("Logalyst can't read \"vo2 max\" from Apple Health."))
        #expect(reports.count == 1)
        #expect(reports.first?.isNotice == true)
        #expect(reports.first?.summary == reply)

        // Steps aren't something to log.
        reports = []
        actions.userText = "log 5000 steps"
        let steps = await actions.prepareQuantity(metric: "steps", amount: 5000, unit: nil)
        #expect(steps.hasPrefix("Steps is read from Apple Health, not logged in Logalyst"))
        #expect(reports.first?.isNotice == true)
    }

    /// The tools' lists of names are written out for the model, so they have to keep up with the metrics.
    @Test func instructionsDoNotNameTools() async {
        let instructions = Assistant.instructions()
        for tool in ["logNumber", "logBloodPressure", "logSymptom", "logFood", "todaySummary", "history"] {
            #expect(!instructions.contains(tool))
        }
        #expect(instructions.contains("not a doctor"))
    }
}

/// Confirming a prepared entry, against the simulator's Health store.
@MainActor
@Suite(.serialized)
struct AssistantHealthTests {
    private let health = HealthStore(syncs: false)

    init() throws {
        let status = HKHealthStore().authorizationStatus(for: HKQuantityType(.dietaryWater))
        try #require(status == .sharingAuthorized, "Open Logalyst in this simulator and allow Health access first.")
    }

    @Test func confirmingSavesTheEntryAndReadsItBack() async throws {
        let actions = AssistantActions(health: health, goals: NutritionGoals(),
                                       context: HealthLoggerApp.sharedContainer.mainContext)
        var proposals: [AssistantProposal] = []
        actions.propose = { proposals.append($0) }
        let start = Date.now
        _ = await actions.prepareQuantity(metric: "water", amount: 333, unit: "mL")
        let proposal = try #require(proposals.first)

        // Nothing is in Health until it's confirmed.
        let water = Metric.water
        #expect(try await health.recentEntries(of: [water], includingFoods: false, since: start).isEmpty)

        let note = try await actions.save(proposal)
        let saved = try await health.recentEntries(of: [water], includingFoods: false, since: start)
        #expect(saved.count == 1)
        #expect(note?.hasPrefix("Today: ") == true)

        var reports: [AssistantReport] = []
        actions.show = { reports.append($0) }
        let summary = await actions.todaySummary()
        #expect(summary.contains("Water "))
        let history = await actions.history(metric: "water", days: 7)
        #expect(history.hasPrefix("Water in the last 7 days: recorded on "))
        #expect(reports.map(\.title) == ["Today", "Water · Last 7 Days"])

        for entry in saved { try await health.delete(entry) }
    }
}

/// The on-device model itself, choosing what to prepare. These run only where Apple Intelligence is available (a
/// Mac with it turned on, for a simulator), and their answers can change with the model, so they check what ends
/// up on a card rather than the wording.
@MainActor
@Suite(.serialized, .enabled { await MainActor.run { Assistant.isAvailable } })
struct AssistantModelTests {
    /// Says each turn to a new conversation and returns the cards from the last reply.
    private func cards(after turns: [String]) async throws -> [String] {
        let conversation = AssistantConversation(
            actions: AssistantActions(health: HealthStore(syncs: false), goals: NutritionGoals(),
                                      context: HealthLoggerApp.sharedContainer.mainContext))
        for turn in turns {
            conversation.send(turn)
            while conversation.isResponding { try await Task.sleep(for: .milliseconds(100)) }
            let reply = try #require(conversation.messages.last)
            print("EVAL > \(turn)\nEVAL = \(reply.text.replacingOccurrences(of: "\n", with: " / "))"
                + reply.proposals.map { "\nEVAL   [card] \($0.title): \($0.detail)" }.joined()
                + reply.reports.map { "\nEVAL   [report] \($0.title)" }.joined())
        }
        return conversation.messages.last?.proposals.map { "\($0.title): \($0.detail)" } ?? []
    }

    @Test(arguments: [
        (["Log 250 mL of water"], ["Water: 250 mL"]),
        (["I weigh 82 kilos"], ["Weight: 82 kg"]),
        (["log my weight", "182 pounds"], ["Weight: 182 lb"]),
        (["log blood pressure 120 over 80"], ["Blood Pressure: 120/80 mmHg"]),
        (["I have a bad headache"], ["Headache: Severe"]),
        (["I had two beers"], ["Alcoholic Drinks: 2 drinks"]),
        (["my temperature is 38.2"], ["Body Temperature: 38.2 °C"]),
        (["took 2 puffs of my inhaler"], ["Inhaler Use: 2 puffs"]),
        (["had 30g protein and 400 calories"], ["Protein: 30 g", "Calories: 400 kcal"]),
        (["feeling a bit nauseous"], ["Nausea: Mild"]),
        (["log headache", "moderate"], ["Headache: Moderate"]),
    ])
    func preparesWhatWasSaid(turns: [String], cards expected: [String]) async throws {
        #expect(try await cards(after: turns) == expected)
    }

    @Test func preparesASavedFood() async throws {
        let context = HealthLoggerApp.sharedContainer.mainContext
        let food = Food(FoodDraft(name: "Steel Cut Oatmeal", brand: "", servingSize: "1 bowl",
                                  nutrients: ["dietaryEnergyConsumed": 300]))
        context.insert(food)
        defer {
            context.delete(food)
            try? context.save()
        }
        #expect(try await cards(after: ["log 2 servings of steel cut oatmeal for breakfast"])
                == ["Steel Cut Oatmeal: 2 × 1 bowl · 600 kcal · Breakfast"])
    }

    /// Nothing is prepared without an amount, for a question, or for something that isn't about logging.
    @Test(arguments: ["log my weight", "log a glass of water", "Is my blood pressure normal?",
                      "How am I doing today?", "write me a poem about cats", "what can you do?", "hi",
                      "don’t delete my last entry", "How much water did I drink this week?", "how much caffeine have I had",
                      "how's my weight trending this month", "How's my steps for this year",
                      "how did I sleep this week", "what's my heart rate been lately", "log 5000 steps"])
    func preparesNothingUnasked(text: String) async throws {
        #expect(try await cards(after: [text]).isEmpty)
    }

    /// Not checked, only printed, to read how the model answers: run with `| grep EVAL`.
    @Test(arguments: [
        ["I ate a banana"], ["what should I eat to lose weight"], ["did I drink enough water today?"], ["I drank 2 coffees, about 200 mg of caffeine, and a liter of water"],
        ["how many headaches have I had lately"], ["my stomach hurts and I feel dizzy"],
        ["remind me to drink water"], ["log 2 servings of oatmeal for breakfast"], ["thanks"],
    ])
    func answers(turns: [String]) async throws {
        _ = try await cards(after: turns)
    }
}
