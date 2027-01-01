import HealthKit
import Observation
import WidgetKit

/// A sample this app wrote, shaped for display in the history list.
struct LoggedEntry: Identifiable, Hashable {
    let sample: HKSample
    /// The metric it logs, or nil for a food.
    let metric: Metric?
    let title: String
    let systemImage: String
    let valueText: String
    /// For a food, what was eaten, so it can be logged again.
    var food: FoodPortion?
    /// For a food, the meal it was saved under, or the usual meal for its time if it was saved without one.
    var meal: Meal?

    var id: UUID { sample.uuid }
    var date: Date { sample.startDate }

    static func == (lhs: LoggedEntry, rhs: LoggedEntry) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One day's summed intake of a metric.
struct DailyTotal: Identifiable {
    let day: Date
    let sum: HKQuantity?
    /// Known missing ingredients in Logalyst entries only. Zero is not proof of complete intake.
    var missingIngredientCount = 0

    var hasRecordedData: Bool { sum != nil }
    var isPartial: Bool { missingIngredientCount > 0 }
    var coverageText: String {
        if isPartial {
            return "Unavailable for \(missingIngredientCount) ingredient\(missingIngredientCount == 1 ? "" : "s")"
        }
        return hasRecordedData ? "Recorded total; coverage may be incomplete" : "No recorded data available"
    }

    var id: Date { day }

    func value(in option: UnitOption) -> Double {
        sum.map(option.displayValue(from:)) ?? 0
    }
}

/// A quantity over one stretch of time: the sum for something that adds up, like steps, or the average for a
/// measurement like heart rate, with its lowest and highest.
struct PeriodStatistics {
    let start: Date
    let value: HKQuantity
    let lowest: HKQuantity?
    let highest: HKQuantity?
}

extension Error {
    /// True when Health refused because the device is locked. Health data is encrypted until the next unlock.
    nonisolated var isHealthDataLocked: Bool {
        (self as? HKError)?.code == .errorDatabaseInaccessible
    }

    /// Text for an alert, replacing HealthKit's "Protected health data is inaccessible" with what to do about it.
    nonisolated var healthMessage: String {
        guard isHealthDataLocked else { return localizedDescription }
        #if os(watchOS)
        return "Unlock your Apple Watch to use Health data, then try again."
        #else
        return "Unlock your iPhone to use Health data, then try again."
        #endif
    }
}

enum BloodGlucoseMealTime: Int, CaseIterable, Identifiable {
    case unspecified, beforeMeal, afterMeal

    var id: Self { self }

    var title: String {
        switch self {
        case .unspecified: "Not Set"
        case .beforeMeal: "Before Meal"
        case .afterMeal: "After Meal"
        }
    }

    var healthKitValue: HKBloodGlucoseMealTime? {
        switch self {
        case .unspecified: nil
        case .beforeMeal: .preprandial
        case .afterMeal: .postprandial
        }
    }
}

@Observable
final class HealthStore {
    /// Tags every sample this app (phone or watch) writes, so history can find entries from both. Any app allowed
    /// to write the same types can add this key too, so it only marks an entry as ours alongside `isOwn(_:)`.
    static let entryMetadataKey = "HealthLoggerEntry"
    /// The apps whose samples are Logalyst's: the iPhone app, the Watch app and their widget extensions. Health sets
    /// a sample's source from the app that saved it, so unlike metadata another app can't claim one of these. These
    /// identifiers haven't changed since the first release, so there are no older ones to accept.
    static let ownBundleIdentifiers: Set<String> = [
        "com.justinleahy.HealthLogger", "com.justinleahy.HealthLogger.watchkitapp",
        "com.justinleahy.HealthLogger.widgets", "com.justinleahy.HealthLogger.watchkitapp.widgets",
    ]
    // Custom keys added from now on are named "com.justinleahy.HealthLogger.<name>" so they can't collide with
    // another app's; the ones above keep their names so earlier entries still read.

    /// Whether Logalyst saved this object: it carries the entry tag and Health says one of our apps saved it. An
    /// entry from another app that copies the tag isn't listed, edited, deleted or read for food details.
    static func isOwn(_ object: HKObject) -> Bool {
        isOwn(metadata: object.metadata, sourceBundleIdentifier: object.sourceRevision.source.bundleIdentifier)
    }

    static func isOwn(metadata: [String: Any]?, sourceBundleIdentifier: String) -> Bool {
        metadata?[entryMetadataKey] != nil && ownBundleIdentifiers.contains(sourceBundleIdentifier)
    }

    /// Extra details saved on food entries, so a past entry can be logged again as it was.
    private static let mealMetadataKey = "HealthLoggerMeal"
    private static let servingsMetadataKey = "HealthLoggerServings"
    private static let servingSizeMetadataKey = "HealthLoggerServingSize"
    private static let brandMetadataKey = "HealthLoggerBrand"
    /// Grams per serving, saved from 1.1 on when the food's serving weight is known.
    private static let gramsPerServingMetadataKey = "HealthLoggerGramsPerServing"
    /// "g" or "oz" when the amount was entered by weight.
    private static let weightUnitMetadataKey = "HealthLoggerWeightUnit"
    private static let millilitersPerServingMetadataKey = "HealthLoggerMillilitersPerServing"
    private static let volumeUnitMetadataKey = "HealthLoggerVolumeUnit"
    private static let nutrientCoverageMetadataKey = "HealthLoggerNutrientCoverage"
    /// From 1.1: true when the nutrition is an estimate from a photo, and where published nutrition came from.
    private static let estimatedMetadataKey = "HealthLoggerEstimated"
    static let sourceTitleMetadataKey = "HealthLoggerSourceTitle"
    static let sourceURLMetadataKey = "HealthLoggerSourceURL"
    static let sourceRetrievedMetadataKey = "HealthLoggerSourceRetrieved"
    private static let sourceMarketMetadataKey = "HealthLoggerSourceMarket"
    private static let sourceServingMetadataKey = "HealthLoggerSourceServing"
    private static let sourceProviderMetadataKey = "HealthLoggerSourceProvider"

    let isAvailable = HKHealthStore.isHealthDataAvailable()
    private(set) var preferredUnits: [HKQuantityType: HKUnit] = [:]
    /// Incremented after every save, delete or unit change so views can refresh.
    private(set) var changeCount = 0

    private static let unitOverridesKey = "unitOverrides"
    /// Units the user picked in Options, as unit labels keyed by metric ID. Missing means automatic.
    /// On the Watch, the units the iPhone shows, which it sends: see `sendUnits()`.
    private var unitOverrides = AppGroup.defaults.dictionary(forKey: unitOverridesKey) as? [String: String] ?? [:]

    private let store = HKHealthStore()

    private var writeTypes: Set<HKSampleType> {
        Set(Metric.all.flatMap(\.sampleTypes))
    }

    // MARK: Authorization

    func requestAuthorization() async throws {
        guard isAvailable else { return }
        #if DEBUG
        // For UI tests on simulators whose Health permission sheet they can't reach, which then test without Health.
        if UserDefaults.standard.bool(forKey: "SkipHealthAuthorization") { return }
        #endif
        // Read access to the same types lets us show history and prefill the last value.
        try await store.requestAuthorization(toShare: writeTypes, read: writeTypes)
        await loadPreferredUnits()
    }

    /// Whether Health has asked for access on this device before, whatever the answer: the types this app writes
    /// are only undetermined until then.
    var hasAskedForAccess: Bool {
        guard isAvailable else { return true }
        return writeTypes.contains { store.authorizationStatus(for: $0) != .notDetermined }
    }

    /// Asks to read height, weight, age, sex and resting energy, only when the user opens Suggest Goals.
    func requestProfileAuthorization() async throws {
        guard isAvailable else { return }
        try await store.requestAuthorization(toShare: [], read: [
            HKQuantityType(.height), HKQuantityType(.bodyMass), HKQuantityType(.basalEnergyBurned),
            HKCharacteristicType(.dateOfBirth), HKCharacteristicType(.biologicalSex),
        ])
    }

    /// Asks to read types Logalyst doesn't log, like steps and sleep, the first time the assistant is asked about
    /// one. Health only shows its sheet for types it hasn't asked about before.
    func requestReadAuthorization(for types: Set<HKObjectType>) async throws {
        guard isAvailable else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "SkipHealthAuthorization") { return }
        #endif
        try await store.requestAuthorization(toShare: [], read: types)
    }

    func loadPreferredUnits() async {
        let types = Set(Metric.all.flatMap(\.sampleTypes).compactMap { $0 as? HKQuantityType })
        do {
            preferredUnits = try await store.preferredUnits(for: types)
        } catch HKError.errorDatabaseInaccessible {
            // Locked: the Watch keeps the units it has, rather than getting the region's.
            return
        } catch {
            // Health hasn't been asked for access, so units follow the region.
        }
        hasLoadedUnits = true
        sendUnits()
    }

    /// Whether automatic units are known, so they're safe to send to the Watch.
    private var hasLoadedUnits = false

    /// The unit to show for a metric: the user's choice in Options, otherwise the automatic one.
    func unitOption(for metric: Metric) -> UnitOption? {
        unitOverride(for: metric) ?? automaticUnitOption(for: metric)
    }

    /// Picks the unit that matches the user's Health app preference, falling back to their region.
    func automaticUnitOption(for metric: Metric) -> UnitOption? {
        let options = metric.unitOptions
        guard case .quantity(let id, _) = metric.kind else { return nil }
        if let preferred = preferredUnits[HKQuantityType(id)],
           let match = options.first(where: { $0.unit == preferred }) {
            return match
        }
        let isUS = Locale.current.measurementSystem == .us
        return options.first { $0.system == .both || $0.system == (isUS ? .us : .metric) } ?? options.first
    }

    func unitOverride(for metric: Metric) -> UnitOption? {
        guard let label = unitOverrides[metric.id] else { return nil }
        return metric.unitOptions.first { $0.label == label }
    }

    /// Pass nil to go back to the automatic unit.
    func setUnitOverride(_ option: UnitOption?, for metric: Metric) {
        unitOverrides[metric.id] = option?.label
        AppGroup.defaults.set(unitOverrides, forKey: Self.unitOverridesKey)
        sendUnits()
        didChange()
    }

    /// The label of the unit shown for each metric that has a choice, keyed by metric ID.
    var shownUnits: [String: String] {
        let metrics = Metric.all.filter { $0.unitOptions.count > 1 }
        return Dictionary(uniqueKeysWithValues: metrics.compactMap { metric in
            unitOption(for: metric).map { (metric.id, $0.label) }
        })
    }

    /// Offers the Watch the units this iPhone shows, so its app, complications and controls use the same ones. Sends
    /// automatic units too, since the Watch's own Health preferences or region can differ.
    func sendUnits() {
        #if os(iOS)
        guard hasLoadedUnits else { return }
        sync?.send(units: shownUnits)
        #endif
    }

    /// Stores the units the iPhone sent.
    func receiveUnits(_ units: [String: String]) {
        guard units != unitOverrides else { return }
        unitOverrides = units
        AppGroup.defaults.set(units, forKey: Self.unitOverridesKey)
        didChange()
    }

    // MARK: Favorites

    private static let favoritesKey = "favoriteMetrics"
    private static let favoritesUpdatedKey = "favoriteMetricsUpdated"
    /// Metric IDs the user starred, synced between iPhone and Watch.
    private var favoriteIDs = Set(AppGroup.defaults.stringArray(forKey: favoritesKey) ?? [])
    /// When favorites last changed on either device; nil until they're first edited.
    private var favoritesUpdated = AppGroup.defaults.object(forKey: favoritesUpdatedKey) as? Date
    private var sync: DeviceSync?

    /// Widgets pass false: they only read favorites and goals, and syncing is the app's job. Unfinished edits are
    /// kept in `editDefaults`.
    init(syncs: Bool = true, editDefaults: UserDefaults = .standard) {
        self.editDefaults = editDefaults
        pendingEdits = (editDefaults.data(forKey: Self.pendingEditsKey))
            .flatMap { try? JSONDecoder().decode([PendingEdit].self, from: $0) } ?? []
        guard syncs else { return }
        sync = DeviceSync { [weak self] remote in self?.reconcile(with: remote) }
        sync?.activate()
    }

    /// A HealthStore for widgets and intents, which run outside the app's screens, with units loaded.
    static func standalone() async -> HealthStore {
        let health = HealthStore(syncs: false)
        await health.loadPreferredUnits()
        return health
    }

    /// Starred metrics in catalog order.
    var favorites: [Metric] {
        Metric.all.filter { favoriteIDs.contains($0.id) }
    }

    func isFavorite(_ metric: Metric) -> Bool {
        favoriteIDs.contains(metric.id)
    }

    func toggleFavorite(_ metric: Metric) {
        if favoriteIDs.remove(metric.id) == nil { favoriteIDs.insert(metric.id) }
        saveFavorites(updated: .now)
        if let state = favoritesState { sync?.send(state) }
    }

    private var favoritesState: FavoritesState? {
        favoritesUpdated.map { FavoritesState(ids: favoriteIDs.sorted(), updated: $0) }
    }

    private func saveFavorites(updated: Date) {
        favoritesUpdated = updated
        AppGroup.defaults.set(favoriteIDs.sorted(), forKey: Self.favoritesKey)
        AppGroup.defaults.set(updated, forKey: Self.favoritesUpdatedKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func reconcile(with remote: RemoteState) {
        reconcileFavorites(with: remote.favorites)
        #if os(watchOS)
        if let goals = remote.goals { NutritionGoals.receive(goals) }
        if let presets = remote.presets { receivePresets(presets) }
        if let units = remote.units { receiveUnits(units) }
        #else
        sendGoals()
        sendPresets()
        sendUnits()
        #endif
    }

    /// Takes the other device's favorites if they're newer, otherwise sends ours so it catches up.
    private func reconcileFavorites(with remote: FavoritesState?) {
        if let remote, remote.updated > favoritesUpdated ?? .distantPast {
            favoriteIDs = Set(remote.ids)
            saveFavorites(updated: remote.updated)
        } else if let local = favoritesState, local.updated != remote?.updated {
            sync?.send(local)
        }
    }

    /// Reads units, favorites and presets again after iCloud brought newer ones from another iPhone,
    /// and passes them on to the Watch.
    func reloadSettings() {
        unitOverrides = AppGroup.defaults.dictionary(forKey: Self.unitOverridesKey) as? [String: String] ?? [:]
        favoriteIDs = Set(AppGroup.defaults.stringArray(forKey: Self.favoritesKey) ?? [])
        favoritesUpdated = AppGroup.defaults.object(forKey: Self.favoritesUpdatedKey) as? Date
        customPresets = AppGroup.defaults.dictionary(forKey: Self.presetsKey) as? [String: [String: [Double]]] ?? [:]
        if let state = favoritesState { sync?.send(state) }
        sendPresets()
        sendUnits()
        didChange()
    }

    // MARK: Goals

    /// Offers the Watch the goals set on this iPhone, so its complications can show progress toward them.
    /// Does nothing if the Watch already has them.
    func sendGoals() {
        sync?.send(goals: NutritionGoals.saved)
    }

    // MARK: Presets

    static let maxPresets = 6
    private static let presetsKey = "customPresets"
    /// Preset amounts the user edited, keyed by metric ID then unit label, in that unit. A missing entry means the
    /// unit's built-in presets; an empty list means the user removed them all. Set on the iPhone, synced to the Watch.
    private var customPresets = AppGroup.defaults.dictionary(forKey: presetsKey) as? [String: [String: [Double]]] ?? [:]

    /// Quick-entry amounts for a metric in a unit, smallest first: the user's own if they've edited them,
    /// otherwise the built-in ones.
    func presets(for metric: Metric, in option: UnitOption) -> [Double] {
        customPresets[metric.id]?[option.label] ?? option.presets
    }

    func hasCustomPresets(for metric: Metric, in option: UnitOption) -> Bool {
        customPresets[metric.id]?[option.label] != nil
    }

    /// Whether the amount could be added as a new preset: in range, not already one, and under the limit.
    func canAddPreset(_ value: Double, for metric: Metric, in option: UnitOption) -> Bool {
        let presets = presets(for: metric, in: option)
        return option.range.contains(value) && !presets.contains(option.rounded(value))
            && presets.count < Self.maxPresets
    }

    func addPreset(_ value: Double, for metric: Metric, in option: UnitOption) {
        guard canAddPreset(value, for: metric, in: option) else { return }
        setPresets((presets(for: metric, in: option) + [option.rounded(value)]).sorted(), for: metric, in: option)
    }

    func removePreset(_ value: Double, for metric: Metric, in option: UnitOption) {
        setPresets(presets(for: metric, in: option).filter { $0 != value }, for: metric, in: option)
    }

    /// Goes back to the unit's built-in presets.
    func resetPresets(for metric: Metric, in option: UnitOption) {
        setPresets(nil, for: metric, in: option)
    }

    private func setPresets(_ amounts: [Double]?, for metric: Metric, in option: UnitOption) {
        // A list matching the built-in one isn't stored, so the unit counts as unedited again.
        customPresets[metric.id, default: [:]][option.label] = amounts == option.presets ? nil : amounts
        if customPresets[metric.id]?.isEmpty == true { customPresets[metric.id] = nil }
        AppGroup.defaults.set(customPresets, forKey: Self.presetsKey)
        WidgetCenter.shared.reloadAllTimelines()
        sendPresets()
    }

    /// Offers the Watch the presets edited on this iPhone, so its Log Water control logs the same glass.
    func sendPresets() {
        sync?.send(presets: customPresets)
    }

    /// Stores the presets the iPhone sent.
    private func receivePresets(_ presets: [String: [String: [Double]]]) {
        guard presets != customPresets else { return }
        customPresets = presets
        AppGroup.defaults.set(presets, forKey: Self.presetsKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Saving

    // Each save can replace an entry being edited: see Editing.

    func saveQuantity(_ metric: Metric, value: Double, option: UnitOption, date: Date,
                      mealTime: BloodGlucoseMealTime = .unspecified, replacing original: LoggedEntry? = nil) async throws {
        guard case .quantity(let id, _) = metric.kind else { return }
        var metadata = baseMetadata
        if let mealTime = mealTime.healthKitValue {
            metadata[HKMetadataKeyBloodGlucoseMealTime] = mealTime.rawValue
        }
        let sample = HKQuantitySample(type: HKQuantityType(id), quantity: option.quantity(fromDisplay: value),
                                      start: date, end: date, metadata: metadata)
        try await save([sample], replacing: original)
    }

    func saveBloodPressure(systolic: Double, diastolic: Double, date: Date,
                           replacing original: LoggedEntry? = nil) async throws {
        let metadata = baseMetadata
        let systolicSample = HKQuantitySample(
            type: HKQuantityType(.bloodPressureSystolic),
            quantity: HKQuantity(unit: BloodPressure.unit, doubleValue: systolic),
            start: date, end: date, metadata: metadata)
        let diastolicSample = HKQuantitySample(
            type: HKQuantityType(.bloodPressureDiastolic),
            quantity: HKQuantity(unit: BloodPressure.unit, doubleValue: diastolic),
            start: date, end: date, metadata: metadata)
        let correlation = HKCorrelation(type: HKCorrelationType(.bloodPressure), start: date, end: date,
                                        objects: [systolicSample, diastolicSample], metadata: metadata)
        try await save([correlation], replacing: original)
    }

    func saveSymptom(_ metric: Metric, severity: Severity, start: Date, end: Date,
                     replacing original: LoggedEntry? = nil) async throws {
        guard case .symptom(let id) = metric.kind else { return }
        let sample = HKCategorySample(type: HKCategoryType(id), value: severity.healthKitValue.rawValue,
                                      start: start, end: max(start, end), metadata: baseMetadata)
        try await save([sample], replacing: original)
    }

    /// Saves an event that ended at `end` and lasted `duration` seconds.
    func saveTimedEvent(_ metric: Metric, duration: TimeInterval, end: Date,
                        replacing original: LoggedEntry? = nil) async throws {
        guard case .timedEvent(let id) = metric.kind else { return }
        let sample = HKCategorySample(type: HKCategoryType(id), value: HKCategoryValue.notApplicable.rawValue,
                                      start: end.addingTimeInterval(-duration), end: end, metadata: baseMetadata)
        try await save([sample], replacing: original)
    }

    func saveSexualActivity(protection: Protection, date: Date, replacing original: LoggedEntry? = nil) async throws {
        var metadata = baseMetadata
        if let used = protection.healthKitValue {
            metadata[HKMetadataKeySexualActivityProtectionUsed] = used
        }
        let sample = HKCategorySample(type: HKCategoryType(.sexualActivity), value: HKCategoryValue.notApplicable.rawValue,
                                      start: date, end: date, metadata: metadata)
        try await save([sample], replacing: original)
    }

    private var baseMetadata: [String: Any] {
        [HKMetadataKeyWasUserEntered: true, Self.entryMetadataKey: true]
    }

    private func didChange() {
        changeCount += 1
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func save(_ objects: [HKObject]) async throws {
        try await store.save(objects)
        didChange()
    }

    private func save(_ objects: [HKObject], replacing original: LoggedEntry?) async throws {
        if let original {
            try await replace(original, with: objects)
        } else {
            try await save(objects)
        }
    }

    /// Saves each food as one Health food entry, so Health shows it by name alongside its nutrients.
    /// Excluded portions are skipped. Entirely unknown foods need a recipe aggregate with actual nutrition;
    /// Health rejects empty correlations, and a zero placeholder would invent a measurement.
    /// When replacing a logged food, pass the one food that corrects it.
    func saveFoods(_ foods: [FoodPortion], meal: Meal, date: Date, replacing original: LoggedEntry? = nil) async throws {
        let included = foods.filter { $0.servings.isFinite && $0.servings > 0 }
        let unknown = included.filter { !$0.hasKnownNutrition }
        guard unknown.isEmpty else { throw FoodLoggingError.noKnownNutrition(unknown.map(\.name)) }
        let entries = included.compactMap { foodEntry(for: $0, meal: meal, date: date) }
        guard !entries.isEmpty else { return }
        try await save(entries, replacing: original)
    }

    private func foodEntry(for food: FoodPortion, meal: Meal, date: Date) -> HKCorrelation? {
        guard food.servings.isFinite, food.servings > 0 else { return nil }
        // Only the food entry is tagged as ours, so history lists the food once rather than per nutrient.
        let nutrientMetadata: [String: Any] = [HKMetadataKeyWasUserEntered: true, HKMetadataKeyFoodType: food.name]
        let samples = food.nutrients.keys.sorted().compactMap { id -> HKSample? in
            let value = food.amount(of: id)
            guard value.isFinite, value >= 0, let metric = Metric.metric(id: id),
                  case .quantity(let type, let options) = metric.kind, let unit = options.first else { return nil }
            return HKQuantitySample(type: HKQuantityType(type), quantity: unit.quantity(fromDisplay: value),
                                    start: date, end: date, metadata: nutrientMetadata)
        }
        guard !samples.isEmpty else { return nil }
        var metadata = baseMetadata
        metadata[HKMetadataKeyFoodType] = food.name
        metadata[Self.mealMetadataKey] = meal.rawValue
        metadata[Self.servingsMetadataKey] = food.servings
        if !food.servingSize.isEmpty { metadata[Self.servingSizeMetadataKey] = food.servingSize }
        if !food.brand.isEmpty { metadata[Self.brandMetadataKey] = food.brand }
        if food.canWeigh, let grams = food.gramsPerServing {
            metadata[Self.gramsPerServingMetadataKey] = grams
            if let unit = food.enteredWeightUnit { metadata[Self.weightUnitMetadataKey] = unit.rawValue }
        }
        if food.canMeasureVolume, let milliliters = food.millilitersPerServing {
            metadata[Self.millilitersPerServingMetadataKey] = milliliters
            if let unit = food.enteredVolumeUnit { metadata[Self.volumeUnitMetadataKey] = unit.rawValue }
        }
        let coverage = Dictionary(uniqueKeysWithValues: Self.foodNutrientIDs.map { ($0, food.coverage(of: $0)) })
        if let data = try? JSONEncoder().encode(coverage), let json = String(data: data, encoding: .utf8) {
            metadata[Self.nutrientCoverageMetadataKey] = json
        }
        if food.isEstimate { metadata[Self.estimatedMetadataKey] = true }
        if let source = food.source {
            metadata[Self.sourceTitleMetadataKey] = source.title
            metadata[Self.sourceURLMetadataKey] = source.url.absoluteString
            metadata[Self.sourceRetrievedMetadataKey] = source.retrieved
            metadata[Self.sourceServingMetadataKey] = source.servingBasis
            metadata[Self.sourceProviderMetadataKey] = source.provider
            if let market = source.market { metadata[Self.sourceMarketMetadataKey] = market }
        }
        return HKCorrelation(type: HKCorrelationType(.food), start: date, end: date,
                             objects: Set(samples), metadata: metadata)
    }

    /// Where a food entry's nutrition was published, or nil for one that wasn't looked up (including every entry
    /// saved before 1.1). Only secure web addresses are read, since the source is offered as a link.
    static func source(in metadata: [String: Any]) -> NutritionSource? {
        guard let title = metadata[sourceTitleMetadataKey] as? String,
              let url = (metadata[sourceURLMetadataKey] as? String).flatMap(URL.init(string:)), url.isSecureWeb,
              let retrieved = metadata[sourceRetrievedMetadataKey] as? Date else { return nil }
        return NutritionSource(title: title, url: url, retrieved: retrieved,
                               market: metadata[sourceMarketMetadataKey] as? String,
                               servingBasis: metadata[sourceServingMetadataKey] as? String ?? "",
                               provider: metadata[sourceProviderMetadataKey] as? String ?? "")
    }

    // MARK: Reading

    /// Most recent value of a quantity metric (from any source), used to prefill entry screens.
    func latestValue(for metric: Metric, option: UnitOption) async -> Double? {
        guard case .quantity(let id, _) = metric.kind else { return nil }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(id))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1)
        guard let sample = try? await descriptor.result(for: store).first else { return nil }
        return option.displayValue(from: sample.quantity)
    }

    func latestBloodPressure() async -> (systolic: Double, diastolic: Double)? {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.correlation(type: HKCorrelationType(.bloodPressure))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1)
        guard let correlation = try? await descriptor.result(for: store).first else { return nil }
        return bloodPressureValues(correlation)
    }

    /// Most recent height in centimeters, from any source.
    func latestHeightCm() async -> Double? {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.height))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1)
        return try? await descriptor.result(for: store).first?.quantity.doubleValue(for: .meterUnit(with: .centi))
    }

    /// Typical resting energy burned a day, in kcal: the median of the last two weeks' full days that have any,
    /// so days the Watch was off for a while don't drag it down. Nil with fewer than 3 days of data.
    func typicalRestingEnergy() async -> Double? {
        guard let totals = try? await dailyTotals(of: .basalEnergyBurned, days: 15) else { return nil }
        // Drop today, which isn't over yet.
        let days = totals.dropLast().compactMap { $0.sum?.doubleValue(for: .kilocalorie()) }.sorted()
        guard days.count >= 3 else { return nil }
        return days[days.count / 2]
    }

    /// The user's age from the birthday in their Health profile, or nil if it isn't set or can't be read.
    func age() -> Int? {
        guard let birthday = try? store.dateOfBirthComponents(), let date = Calendar.current.date(from: birthday) else {
            return nil
        }
        return Calendar.current.dateComponents([.year], from: date, to: .now).year
    }

    /// The sex in the user's Health profile, or nil if it isn't set or can't be read.
    func biologicalSex() -> HKBiologicalSex? {
        guard let sex = try? store.biologicalSex().biologicalSex, sex != .notSet else { return nil }
        return sex
    }

    /// Newest sample of a metric from any source, or nil if there is none. Unlike `latestValue`, this throws
    /// when Health can't be read, such as while the device is locked.
    func latestSample(of metric: Metric) async throws -> HKSample? {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.sample(type: metric.historyType)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 1)
        return try await descriptor.result(for: store).first
    }

    /// A metric's samples from any source since `start`, newest first, for the assistant's answers about readings
    /// such as weight, which a scale's app may have saved.
    func samples(of metric: Metric, since start: Date, before end: Date? = nil, limit: Int?) async throws -> [HKSample] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.sample(type: metric.historyType,
                                 predicate: HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: limit)
        return try await descriptor.result(for: store)
    }

    /// Entries logged by this app on iPhone or Apple Watch, newest first, starting from `start` and before `end`
    /// when given. A nil limit reads them all. Samples another app tagged as ours are left out (see `isOwn`) and
    /// don't count toward the limit, so up to `limit` of ours are returned however many of theirs there are.
    func recentEntries(of metrics: [Metric] = Metric.all, includingFoods: Bool = true, since start: Date? = nil,
                       before end: Date? = nil, limit: Int? = 200) async throws -> [LoggedEntry] {
        var ours = HKQuery.predicateForObjects(withMetadataKey: Self.entryMetadataKey)
        if start != nil || end != nil {
            ours = NSCompoundPredicate(andPredicateWithSubpredicates: [
                ours, HKQuery.predicateForSamples(withStart: start, end: end),
            ])
        }
        var types = Set(metrics.map(\.historyType))
        if includingFoods { types.insert(HKCorrelationType(.food)) }
        let page = { (bound: EntryPageBound?, limit: Int?) async throws -> [HKSample] in
            let predicate = bound.map { NSCompoundPredicate(andPredicateWithSubpredicates: [ours, $0.predicate]) } ?? ours
            let descriptor = HKSampleQueryDescriptor(
                predicates: types.map { HKSamplePredicate.sample(type: $0, predicate: predicate) },
                sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
                limit: limit)
            return try await descriptor.result(for: self.store)
        }
        guard let limit else { return try await page(nil, nil).filter(Self.isOwn).compactMap(entry(for:)) }
        return try await Self.ownSamples(limit: limit, pageSize: max(limit, Self.entryPageSize), isOwn: Self.isOwn,
                                         page: page).compactMap(entry(for:))
    }

    /// How many samples a limited read of entries asks Health for at a time, at least.
    static let entryPageSize = 200

    /// Where a page of entries ends, by start time.
    enum EntryPageBound: Equatable {
        /// At or before this time.
        case through(Date)
        /// Strictly before it.
        case before(Date)
        /// Exactly at it.
        case at(Date)

        var predicate: NSPredicate {
            switch self {
            case .through(let date): NSPredicate(format: "%K <= %@", HKPredicateKeyPathStartDate, date as NSDate)
            case .before(let date): NSPredicate(format: "%K < %@", HKPredicateKeyPathStartDate, date as NSDate)
            case .at(let date): NSPredicate(format: "%K == %@", HKPredicateKeyPathStartDate, date as NSDate)
            }
        }
    }

    /// Up to `limit` samples that pass `isOwn`, newest first. Health applies a limit before provenance can be
    /// checked, so another app's tagged samples could fill a single read; this reads older pages, each of
    /// `pageSize` sorted newest first, until enough are found or Health has no more. A page continues from the
    /// last one's oldest start time, including it, so samples sharing it aren't skipped, and each sample is taken
    /// once. If more than a page share one start time, they're read together and the next page starts before it.
    static func ownSamples(limit: Int, pageSize: Int, isOwn: (HKSample) -> Bool,
                           page: (EntryPageBound?, Int?) async throws -> [HKSample]) async throws -> [HKSample] {
        var owned: [HKSample] = []
        var seen: Set<UUID> = []
        var bound: EntryPageBound?
        while owned.count < limit {
            let samples = try await page(bound, pageSize)
            let new = samples.filter { seen.insert($0.uuid).inserted }
            owned += new.filter(isOwn)
            guard samples.count >= pageSize, let oldest = samples.last?.startDate else { break }
            if new.isEmpty {
                owned += try await page(.at(oldest), nil).filter { seen.insert($0.uuid).inserted && isOwn($0) }
                bound = .before(oldest)
            } else {
                bound = .through(oldest)
            }
        }
        return Array(owned.prefix(limit))
    }

    /// Per-day sums of a quantity metric from every source in Health (not just this app),
    /// oldest first. The end is exclusive and defaults to tomorrow at midnight. Days without logs have a nil sum.
    func dailyTotals(for metric: Metric, days: Int, endingBefore end: Date? = nil) async throws -> [DailyTotal] {
        guard case .quantity(let id, _) = metric.kind else { return [] }
        let totals = try await dailyTotals(of: id, days: days, endingBefore: end)
        guard Self.foodNutrientIDs.contains(metric.id) else { return totals }
        let coverage = try await dailyFoodCoverage(days: days, endingBefore: end)
        return totals.map { day in
            var day = day
            day.missingIngredientCount = coverage[day.day]?[metric.id]?.missing ?? 0
            return day
        }
    }

    /// Reads food coverage once for all nutrients; numerical totals still come from every source in Health.
    func dailyNutritionTotals(for metrics: [Metric], days: Int, endingBefore end: Date? = nil) async throws -> [Metric: [DailyTotal]] {
        let coverage = try await dailyFoodCoverage(days: days, endingBefore: end)
        var result: [Metric: [DailyTotal]] = [:]
        for metric in metrics {
            guard case .quantity(let id, _) = metric.kind else { continue }
            result[metric] = try await dailyTotals(of: id, days: days, endingBefore: end).map { day in
                var day = day
                day.missingIngredientCount = coverage[day.day]?[metric.id]?.missing ?? 0
                return day
            }
        }
        return result
    }

    private static var foodNutrientIDs: [String] {
        Metric.metrics(in: .intake).map(\.id).filter { !["dietaryWater", "alcoholicBeverages"].contains($0) }
    }

    private static func coverage(in metadata: [String: Any]) -> [String: NutrientCoverage]? {
        guard let json = metadata[nutrientCoverageMetadataKey] as? String, let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode([String: NutrientCoverage].self, from: data)
    }

    private func dailyFoodCoverage(days: Int, endingBefore boundary: Date?) async throws -> [Date: [String: NutrientCoverage]] {
        let calendar = Calendar.current
        let end = boundary ?? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now))!
        let start = calendar.date(byAdding: .day, value: -days, to: end)!
        let entries = try await recentEntries(of: [], since: start, before: end, limit: nil)
        var result: [Date: [String: NutrientCoverage]] = [:]
        for entry in entries {
            // Legacy entries do not reveal how many ingredients their nutrition represents.
            guard let coverage = Self.coverage(in: entry.sample.metadata ?? [:]) else { continue }
            let day = calendar.startOfDay(for: entry.date)
            for (id, value) in coverage {
                let previous = result[day]?[id]
                result[day, default: [:]][id] = NutrientCoverage(
                    known: (previous?.known ?? 0) + max(0, value.known),
                    missing: (previous?.missing ?? 0) + max(0, value.missing))
            }
        }
        return result
    }

    private func dailyTotals(of id: HKQuantityTypeIdentifier, days: Int, endingBefore boundary: Date? = nil) async throws -> [DailyTotal] {
        let calendar = Calendar.current
        let end = boundary ?? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now))!
        let start = calendar.date(byAdding: .day, value: -days, to: end)!
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(id),
                                       predicate: HKQuery.predicateForSamples(withStart: start, end: end)),
            options: .cumulativeSum, anchorDate: start, intervalComponents: DateComponents(day: 1))
        let collection = try await descriptor.result(for: store)
        var totals: [DailyTotal] = []
        collection.enumerateStatistics(from: start, to: end) { statistics, _ in
            guard statistics.startDate < end else { return }
            totals.append(DailyTotal(day: statistics.startDate, sum: statistics.sumQuantity()))
        }
        return totals
    }

    /// Health quantities in buckets aligned to `anchor` (defaulting to `start`). Returns sums for cumulative
    /// types, otherwise the average, lowest and highest. Buckets with nothing recorded are left out.
    func statistics(of id: HKQuantityTypeIdentifier, from start: Date, to end: Date,
                    every interval: DateComponents, anchor: Date? = nil) async throws -> [PeriodStatistics] {
        let type = HKQuantityType(id)
        let isCumulative = type.aggregationStyle == .cumulative
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: HKQuery.predicateForSamples(withStart: start, end: end)),
            options: isCumulative ? .cumulativeSum : [.discreteAverage, .discreteMin, .discreteMax],
            anchorDate: anchor ?? start, intervalComponents: interval)
        let collection = try await descriptor.result(for: store)
        var result: [PeriodStatistics] = []
        collection.enumerateStatistics(from: start, to: end) { statistics, _ in
            guard statistics.startDate < end else { return }
            if isCumulative {
                guard let sum = statistics.sumQuantity() else { return }
                result.append(PeriodStatistics(start: statistics.startDate, value: sum, lowest: nil, highest: nil))
            } else if let average = statistics.averageQuantity() {
                result.append(PeriodStatistics(start: statistics.startDate, value: average,
                                               lowest: statistics.minimumQuantity(),
                                               highest: statistics.maximumQuantity()))
            }
        }
        return result
    }

    /// The stretches recorded as asleep that ended in the period, from every source. They can overlap.
    func sleepIntervals(from start: Date, to end: Date) async throws -> [DateInterval] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis),
                                         predicate: HKQuery.predicateForSamples(withStart: start, end: end,
                                                                                options: .strictEndDate))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        let asleep = HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)
        return try await descriptor.result(for: store)
            .filter { asleep.contains($0.value) }
            .map { DateInterval(start: $0.startDate, end: $0.endDate) }
    }

    private func entry(for sample: HKSample) -> LoggedEntry? {
        if let food = sample as? HKCorrelation, food.correlationType == HKCorrelationType(.food) {
            return foodEntry(food)
        }
        guard let metric = Metric.metric(for: sample.sampleType) else { return nil }
        let text: String
        switch sample {
        case let quantity as HKQuantitySample:
            guard let option = unitOption(for: metric) else { return nil }
            text = option.format(option.displayValue(from: quantity.quantity))
        case let correlation as HKCorrelation:
            guard let values = bloodPressureValues(correlation) else { return nil }
            text = "\(Int(values.systolic))/\(Int(values.diastolic)) mmHg"
        case let category as HKCategorySample:
            text = metric.summary(of: category)
        default:
            return nil
        }
        return LoggedEntry(sample: sample, metric: metric, title: metric.name, systemImage: metric.systemImage, valueText: text)
    }

    private func foodEntry(_ food: HKCorrelation) -> LoggedEntry {
        let metadata = food.metadata ?? [:]
        let name = metadata[HKMetadataKeyFoodType] as? String ?? "Food"
        // Entries saved before servings were recorded count as one serving of what was eaten.
        let servings = (metadata[Self.servingsMetadataKey] as? NSNumber)?.doubleValue ?? 1
        var totals: [String: Double] = [:]
        for case let sample as HKQuantitySample in food.objects {
            guard let metric = Metric.metric(for: sample.quantityType),
                  case .quantity(_, let options) = metric.kind, let unit = options.first else { continue }
            totals[metric.id, default: 0] += unit.displayValue(from: sample.quantity)
        }
        // Entries saved before 1.1, or of foods with no known serving weight, can only be entered by the serving.
        let gramsPerServing = ((metadata[Self.gramsPerServingMetadataKey] as? NSNumber)?.doubleValue)
            .flatMap { $0 > 0 ? $0 : nil }
        var portion = FoodPortion(
            name: name, brand: metadata[Self.brandMetadataKey] as? String ?? "",
            servingSize: metadata[Self.servingSizeMetadataKey] as? String ?? "",
            nutrients: servings > 0 ? totals.mapValues { $0 / servings } : totals, servings: servings > 0 ? servings : 1,
            gramsPerServing: gramsPerServing,
            weightUnit: gramsPerServing == nil ? nil
                : (metadata[Self.weightUnitMetadataKey] as? String).flatMap(WeightUnit.init(rawValue:)),
            source: Self.source(in: metadata),
            isEstimate: (metadata[Self.estimatedMetadataKey] as? NSNumber)?.boolValue ?? false)
        portion.millilitersPerServing = ((metadata[Self.millilitersPerServingMetadataKey] as? NSNumber)?.doubleValue)
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        portion.volumeUnit = (metadata[Self.volumeUnitMetadataKey] as? String).flatMap(VolumeUnit.init(rawValue:))
        portion.nutrientCoverage = Self.coverage(in: metadata)
        portion.coverageIsUncertain = portion.nutrientCoverage == nil
        let meal = (metadata[Self.mealMetadataKey] as? String).flatMap(Meal.init(rawValue:)) ?? Meal(at: food.startDate)
        let calorieCoverage = portion.coverage(of: "dietaryEnergyConsumed")
        let text = totals["dietaryEnergyConsumed"].map {
            "\($0.formatted(.number.precision(.fractionLength(0)))) kcal" + (calorieCoverage.missing > 0 ? " · Partial" : "")
                + (calorieCoverage.isUncertain ? " · Coverage unknown" : "")
        } ?? "Calories unavailable"
        return LoggedEntry(sample: food, metric: nil, title: name, systemImage: "fork.knife", valueText: text,
                           food: portion, meal: meal)
    }

    func bloodPressureValues(_ correlation: HKCorrelation) -> (systolic: Double, diastolic: Double)? {
        let value = { (id: HKQuantityTypeIdentifier) in
            (correlation.objects(for: HKQuantityType(id)).first as? HKQuantitySample)?
                .quantity.doubleValue(for: BloodPressure.unit)
        }
        guard let systolic = value(.bloodPressureSystolic), let diastolic = value(.bloodPressureDiastolic) else { return nil }
        return (systolic, diastolic)
    }

    // MARK: Deleting

    func delete(_ entry: LoggedEntry) async throws {
        guard Self.isOwn(entry.sample) else { throw EntryError.notOwn }
        try await delete(entry.sample)
        // Deleting either side of an unfinished edit leaves one entry, so there's nothing left to finish: removing
        // the original after its correction was deleted would leave neither.
        for edit in pendingEdits where edit.original == entry.id || edit.replacement == entry.id {
            forget(edit)
        }
    }

    /// Deletes a sample, and for a correlation (a food or blood pressure entry) the samples in it.
    private func delete(_ sample: HKSample) async throws {
        var objects: [HKObject] = [sample]
        if let correlation = sample as? HKCorrelation {
            objects += Array(correlation.objects)
        }
        try await store.delete(objects)
        didChange()
    }

    /// The entry with this ID, or nil if it isn't in Health (any more).
    func sample(of type: HKSampleType, id: UUID) async throws -> HKSample? {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.sample(type: type, predicate: HKQuery.predicateForObject(with: id))],
            sortDescriptors: [], limit: 1)
        return try await descriptor.result(for: store).first
    }

    // MARK: Editing

    private static let pendingEditsKey = "pendingEntryEdits"
    /// Where unfinished edits are kept. On this device only: Health syncs the entries themselves.
    private let editDefaults: UserDefaults
    /// Edits that were saved but not finished, oldest first. See `replace(_:with:)`.
    private(set) var pendingEdits: [PendingEdit] = []
    /// Edits this run of the app is in the middle of, which `finishPendingEdits` leaves alone.
    private var editsInProgress: Set<UUID> = []
    /// Whether `finishPendingEdits` is running, since launch, unlocking and coming back can all start it at once.
    private var finishingPendingEdits = false

    /// Edits whose correction is in Health while the original still is too, so both are listed.
    var unfinishedEdits: [PendingEdit] {
        pendingEdits.filter { $0.replacementSaved && !editsInProgress.contains($0.id) }
    }

    /// Health can't change an entry, so an edit saves the corrected one and then deletes the original. The edit is
    /// recorded first, so if it's cut short (the delete fails, or the app closes) it can be finished later without
    /// saving the correction again. If the save fails, nothing has changed and its error is thrown. If the original
    /// can't be deleted, both stay in Health and `EditError.originalRemains` is thrown; `finishEdit` retries.
    private func replace(_ original: LoggedEntry, with objects: [HKObject]) async throws {
        // Health keeps the ID an object is created with, so the correction can be found again before it's saved.
        guard let replacement = objects.first else { return }
        guard Self.isOwn(original.sample) else { throw EntryError.notOwn }
        try await settleEdits(involving: original)
        var edit = PendingEdit(original: original.id, metricID: original.metric?.id, replacement: replacement.uuid,
                               title: original.title, started: .now)
        editsInProgress.insert(edit.id)
        defer { editsInProgress.remove(edit.id) }
        record(edit)
        do {
            try injectFault(at: .save)
            try await store.save(objects)
        } catch {
            forget(edit)
            throw error
        }
        try injectFault(at: .stop)
        edit.replacementSaved = true
        record(edit)
        didChange()
        do {
            try injectFault(at: .delete)
            try await delete(original.sample)
            forget(edit)
        } catch {
            throw EditError.originalRemains(edit, error)
        }
    }

    /// Before an entry is edited again, finishes or rules out an unfinished edit it's part of, so the new edit can't
    /// leave an extra entry. Editing the correction of an unfinished edit first removes that edit's original:
    /// otherwise the new edit would delete the correction, and the unfinished one, finding its correction gone,
    /// would keep its original alongside the new correction. If the original can't be removed,
    /// `EditError.earlierEditUnfinished` is thrown and nothing changes. Editing the original of an unfinished edit,
    /// while its correction is in Health, throws `EditError.alreadyCorrected`, since both would then be corrections.
    private func settleEdits(involving entry: LoggedEntry) async throws {
        for edit in pendingEdits where !editsInProgress.contains(edit.id) {
            if edit.replacement == entry.id {
                do {
                    _ = try await finish(edit)
                } catch {
                    throw EditError.earlierEditUnfinished(edit, error)
                }
            } else if edit.original == entry.id {
                guard try await sample(of: edit.sampleType, id: edit.replacement) == nil else {
                    throw EditError.alreadyCorrected(edit)
                }
                // Its correction was never saved, so this is still the only entry.
                forget(edit)
            }
        }
    }

    /// Deletes the original of an edit whose correction was saved, looking both up again in case either is gone
    /// already. If the correction is gone, such as deleted in the Health app, the original is the only entry left,
    /// so it's kept, the edit is dropped and `EditError.correctionMissing` is thrown.
    func finishEdit(_ edit: PendingEdit) async throws {
        guard try await finish(edit) else { throw EditError.correctionMissing(edit) }
    }

    /// Finishes an edit, or drops it and returns false if its correction isn't in Health. An edit whose correction
    /// turns out to have been saved is noted as such first, so if the delete fails it's still listed in History.
    private func finish(_ edit: PendingEdit) async throws -> Bool {
        guard let replacement = try await sample(of: edit.sampleType, id: edit.replacement),
              Self.isOwn(replacement) else {
            forget(edit)
            return false
        }
        if !edit.replacementSaved, pendingEdits.contains(where: { $0.id == edit.id }) {
            var saved = edit
            saved.replacementSaved = true
            record(saved)
        }
        try injectFault(at: .delete)
        // Edits only ever start from our own entries, so one that isn't is left alone rather than deleted.
        if let original = try await sample(of: edit.sampleType, id: edit.original), Self.isOwn(original) {
            try await delete(original)
        }
        forget(edit)
        return true
    }

    /// Stops offering to finish an edit, leaving both entries in Health for the user to sort out.
    func keepBoth(_ edit: PendingEdit) {
        forget(edit)
    }

    /// Finishes edits that an earlier run of the app left part done: deletes the original if the correction was
    /// saved, and otherwise drops the edit, since the original is still the only entry. Edits that can't be checked
    /// or finished now, such as while the device is locked, are tried again next time, and History lists those
    /// whose correction was found meanwhile.
    func finishPendingEdits() async {
        guard !finishingPendingEdits else { return }
        finishingPendingEdits = true
        defer { finishingPendingEdits = false }
        for edit in pendingEdits where !editsInProgress.contains(edit.id) {
            _ = try? await finish(edit)
        }
    }

    private func record(_ edit: PendingEdit) {
        if let index = pendingEdits.firstIndex(where: { $0.id == edit.id }) {
            pendingEdits[index] = edit
        } else {
            pendingEdits.append(edit)
        }
        savePendingEdits()
    }

    private func forget(_ edit: PendingEdit) {
        pendingEdits.removeAll { $0.id == edit.id }
        savePendingEdits()
    }

    private func savePendingEdits() {
        if pendingEdits.isEmpty {
            editDefaults.removeObject(forKey: Self.pendingEditsKey)
        } else {
            editDefaults.set(try? JSONEncoder().encode(pendingEdits), forKey: Self.pendingEditsKey)
        }
    }

    // MARK: Testing edits

    /// A step at which an edit can be made to fail, to check that it recovers.
    enum EditFault: String {
        /// Saving the correction fails.
        case save
        /// The app stops right after the correction is saved, before noting that it was, as if it had been closed.
        case stop
        /// Deleting the original fails.
        case delete
    }

    #if DEBUG
    /// Fails the next edit at this step, once. Set by tests, or at launch with `-InjectEditFault save`, `stop` or
    /// `delete`.
    var editFault = UserDefaults.standard.string(forKey: "InjectEditFault").flatMap(EditFault.init(rawValue:))
    /// What `stop` does: quits the app, unless a test replaces it.
    var stopForFault: () throws -> Void = { exit(0) }
    #endif

    private func injectFault(at step: EditFault) throws {
        #if DEBUG
        guard editFault == step else { return }
        editFault = nil
        if step == .stop { try stopForFault() }
        throw InjectedFault(step: step)
        #endif
    }
}

#if DEBUG
struct InjectedFault: LocalizedError {
    let step: HealthStore.EditFault

    var errorDescription: String? { "Injected \(step.rawValue) failure for testing." }
}
#endif

/// An edit that was started: the entry it replaces and the correction that replaces it. See `HealthStore.replace`.
struct PendingEdit: Codable, Identifiable, Hashable {
    /// The entry being corrected.
    let original: UUID
    /// The metric it logs, or nil for a food, so it can be looked up again.
    let metricID: String?
    /// The corrected entry.
    let replacement: UUID
    /// What was edited, like "Oatmeal" or "Weight", to say which edit didn't finish.
    let title: String
    let started: Date
    /// Whether the correction was saved. An edit cut short during the save is checked in Health instead.
    var replacementSaved = false

    var id: UUID { replacement }

    var sampleType: HKSampleType {
        metricID.flatMap(Metric.metric(id:))?.historyType ?? HKCorrelationType(.food)
    }
}

enum EditError: LocalizedError {
    /// The correction was saved, but the original couldn't be deleted, so both are in Health.
    case originalRemains(PendingEdit, Error)
    /// The correction was deleted before the edit was finished, so the original was kept rather than removed.
    case correctionMissing(PendingEdit)
    /// The entry being edited is the correction of an earlier edit whose original couldn't be removed, so it wasn't
    /// edited.
    case earlierEditUnfinished(PendingEdit, Error)
    /// The entry being edited is the original of an unfinished edit, whose correction is in Health too, so it wasn't
    /// edited.
    case alreadyCorrected(PendingEdit)

    var errorDescription: String? {
        switch self {
        case .originalRemains(_, let error):
            "The corrected entry was saved, but the original is still in Health, so both are listed. "
                + "Try again now, or later from History.\n\n\(error.healthMessage)"
        case .correctionMissing:
            "The corrected entry is no longer in Health, so the original was kept."
        case .earlierEditUnfinished(_, let error):
            "This entry corrects another that's still in Health, from an edit that didn't finish, and that one "
                + "couldn't be removed, so nothing was changed. Remove the original or keep both in History, then "
                + "edit this entry again.\n\n\(error.healthMessage)"
        case .alreadyCorrected:
            "This entry was corrected by an edit that didn't finish, so both are listed. Remove the original or "
                + "keep both in History before editing it."
        }
    }
}
enum EntryError: LocalizedError {
    /// The entry wasn't saved by Logalyst, so it isn't changed here. Health only lets an app delete its own.
    case notOwn

    var errorDescription: String? {
        "This entry was saved by another app, so it can only be changed in the Health app."
    }
}

enum FoodLoggingError: LocalizedError {
    case noKnownNutrition([String])

    var errorDescription: String? {
        switch self {
        case .noKnownNutrition(let names):
            "No nutrition is available for \(names.formatted(.list(type: .and))). Add a known nutrient or leave the food out before logging. If other ingredients have nutrition, save the meal as a recipe to retain the unavailable ingredients together."
        }
    }
}
