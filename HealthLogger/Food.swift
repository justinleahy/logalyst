import Foundation
import SwiftData

/// A food the user saved, logged to Health as a food entry of its nutrients times the servings eaten.
/// Synced through iCloud with every field end-to-end encrypted, which is why each has a default.
@Model
final class Food {
    @Attribute(.allowsCloudEncryption) var name = ""
    @Attribute(.allowsCloudEncryption) var brand = ""
    /// Free text from the label, e.g. "1 cup" or "30 g".
    @Attribute(.allowsCloudEncryption) var servingSize = ""
    /// What one serving weighs in grams, so the food can be logged by weight. Nil when it isn't known, as for foods
    /// saved before 1.1 or known only by volume. Added in 1.1, so it's optional for older records and iCloud.
    @Attribute(.allowsCloudEncryption) var gramsPerServing: Double?
    /// Explicit serving volume in mL; optional so older local and iCloud records remain usable.
    @Attribute(.allowsCloudEncryption) var millilitersPerServing: Double?
    @Attribute(.allowsCloudEncryption) var barcode: String?
    /// Amount per serving keyed by metric ID, in each metric's first unit option (kcal, g, mg).
    @Attribute(.allowsCloudEncryption) var nutrients: [String: Double] = [:]
    @Attribute(.allowsCloudEncryption) var created = Date.now
    @Attribute(.allowsCloudEncryption) var lastLogged: Date?
    /// Favorites sort to the top of My Foods.
    @Attribute(.allowsCloudEncryption) var isFavorite = false
    /// A permanent ID that iCloud syncs with the food, so a shortcut made on any of the user's iPhones logs this
    /// food and no other. Added in 1.1, so it's optional: older foods, and those saved on an iPhone still on 1.0,
    /// get one when Siri and Shortcuts first look for them (see `SavedFoodQuery`).
    @Attribute(.allowsCloudEncryption) var uuid: UUID?

    init(_ draft: FoodDraft) {
        uuid = UUID()
        update(from: draft)
    }

    func update(from draft: FoodDraft) {
        name = draft.name.trimmingCharacters(in: .whitespaces)
        brand = draft.brand.trimmingCharacters(in: .whitespaces)
        servingSize = draft.servingSize.trimmingCharacters(in: .whitespaces)
        gramsPerServing = draft.gramsPerServing.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        millilitersPerServing = draft.millilitersPerServing.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        barcode = draft.barcode
        nutrients = draft.nutrients.filter { $0.value.isFinite && $0.value >= 0 }
    }

    var draft: FoodDraft {
        FoodDraft(name: name, brand: brand, servingSize: servingSize, gramsPerServing: gramsPerServing,
                  millilitersPerServing: millilitersPerServing, barcode: barcode, nutrients: nutrients)
    }

    /// One serving, ready to log. A food whose serving is just a weight, like "100 g", starts out entered in grams.
    var portion: FoodPortion {
        FoodPortion(name: name, brand: brand, servingSize: servingSize, nutrients: nutrients,
                    gramsPerServing: gramsPerServing,
                    weightUnit: gramsPerServing != nil && ServingWeight.isWeightOnly(servingSize) ? .grams : nil,
                    millilitersPerServing: millilitersPerServing,
                    volumeUnit: millilitersPerServing != nil && ServingVolume.isVolumeOnly(servingSize) ? .milliliters : nil)
    }

    /// "Brand · 1 cup · 150 kcal", skipping whatever is missing.
    var summary: String {
        let calories = nutrients["dietaryEnergyConsumed"].map { "\($0.formatted(.number.precision(.fractionLength(0)))) kcal" }
        return [brand, servingSize, calories].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

/// Editable copy of a food's fields, also used to prefill a new food from a barcode lookup.
struct FoodDraft: Hashable {
    enum Source { case manual, database, notFound, label }

    var name = ""
    var brand = ""
    var servingSize = ""
    /// Grams per serving, when known.
    var gramsPerServing: Double?
    /// Explicit mL per serving, never inferred from weight or a food photo.
    var millilitersPerServing: Double?
    var barcode: String?
    var nutrients: [String: Double] = [:]
    var source = Source.manual

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && nutrients.values.contains { $0.isFinite && $0 >= 0 }
    }

    /// A weight the serving size states in grams, to offer when the food has none yet. Not offered for the
    /// "100 g" that barcode lookups before 1.1 wrote for any product without a serving, since those amounts may be
    /// per 100 mL.
    var statedServingWeight: Double? {
        guard gramsPerServing == nil, !(barcode != nil && servingSize == FoodDatabase.per100Serving) else { return nil }
        return ServingWeight.grams(in: servingSize)
    }

    /// An unambiguous volume from existing text is offered for review, never silently applied to old foods.
    var statedServingVolume: Double? {
        guard millilitersPerServing == nil else { return nil }
        return ServingVolume.milliliters(in: servingSize)
    }
}

enum FoodNutrient {
    /// What a food can contain: everything in Intake except water and alcohol, which are logged directly.
    /// Caffeine goes last so the list reads like a nutrition label.
    static let metrics: [Metric] = {
        let foods = Metric.metrics(in: .intake).filter { !["dietaryWater", "alcoholicBeverages"].contains($0.id) }
        return foods.filter { $0.id != "dietaryCaffeine" } + foods.filter { $0.id == "dietaryCaffeine" }
    }()
}

// MARK: - Barcode lookup

/// Looks up packaged foods by barcode in Open Food Facts (openfoodfacts.org), a free, open food database.
enum FoodDatabase {
    /// Open Food Facts nutriment names per metric ID, with the factor that converts to our unit.
    private static let fields: [String: (key: String, factor: Double)] = [
        "dietaryEnergyConsumed": ("energy-kcal", 1),
        "dietaryProtein": ("proteins", 1),
        "dietaryCarbohydrates": ("carbohydrates", 1),
        "dietaryFatTotal": ("fat", 1),
        "dietaryFatSaturated": ("saturated-fat", 1),
        "dietaryCholesterol": ("cholesterol", 1000), // reported in grams
        "dietarySodium": ("sodium", 1000), // reported in grams
        "dietarySugar": ("sugars", 1),
        "dietaryFiber": ("fiber", 1),
        "dietaryCaffeine": ("caffeine", 1000), // reported in grams
    ]

    /// The serving size used when a product lists amounts only per 100 g or 100 mL and which isn't known.
    static let per100Serving = "100 g"

    /// Open Food Facts asks apps to identify themselves by name, version and a contact address, as
    /// "Logalyst/1.1 (support@logalyst.app)". The privacy policy lists what this sends.
    static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Logalyst/\(version) (support@logalyst.app)"
    }()

    /// The longest product barcode (a GTIN-14); anything longer isn't a product number.
    static let maxBarcodeLength = 14
    /// A product response asks only for the fields above, so it's a few kilobytes; anything near this is wrong.
    static let maxResponseBytes = 1_000_000

    /// A draft prefilled from the database, or nil if the product isn't listed.
    static func lookUp(barcode: String) async throws -> FoodDraft? {
        guard !barcode.isEmpty, barcode.count <= maxBarcodeLength, barcode.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        var components = URLComponents(string: "https://world.openfoodfacts.org/api/v2/product/\(barcode).json")!
        components.queryItems = [URLQueryItem(name: "fields", value: "product_name,brands,serving_size,"
            + "serving_quantity,serving_quantity_unit,quantity,product_quantity_unit,nutriments")]
        var request = URLRequest(url: components.url!)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        do {
            data = try await BoundedDownload.data(for: request, session: .shared, maxBytes: maxResponseBytes,
                                                  accepts: BoundedDownload.isJSON)
        } catch BoundedDownload.Failure.status(404) {
            return nil
        }
        return try draft(from: data, barcode: barcode)
    }

    /// A draft from an Open Food Facts product response, or nil if it has no product.
    static func draft(from data: Data, barcode: String) throws -> FoodDraft? {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let product = json["product"] as? [String: Any] else { return nil }

        let nutriments = product["nutriments"] as? [String: Any] ?? [:]
        let servingSize = (product["serving_size"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        // Prefer per-serving values; fall back to per 100 g (or 100 mL) when the label doesn't give a serving.
        let perServing = !servingSize.isEmpty && fields.values.contains { number(nutriments[$0.key + "_serving"]) != nil }
        let suffix = perServing ? "_serving" : "_100g"

        var draft = FoodDraft(
            name: (product["product_name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "",
            brand: (product["brands"] as? String)?.split(separator: ",").first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? "",
            barcode: barcode,
            source: .database)
        if perServing {
            draft.servingSize = servingSize
            draft.gramsPerServing = servingWeight(printed: servingSize, in: product)
                .flatMap { NutrientBounds.isPlausibleServing(grams: $0) ? $0 : nil }
            draft.millilitersPerServing = servingVolume(printed: servingSize, in: product)
                .flatMap { NutrientBounds.isPlausibleServing(milliliters: $0) ? $0 : nil }
        } else {
            // Open Food Facts gives these per 100 g, or per 100 mL for liquids. Only a product known to be sold by
            // weight gets a 100 g serving weight; a drink mustn't.
            switch per100Unit(of: product) {
            case .grams?:
                draft.servingSize = "100 g"
                draft.gramsPerServing = 100
            case .milliliters?:
                draft.servingSize = "100 mL"
                draft.millilitersPerServing = 100
            case nil:
                draft.servingSize = per100Serving
            }
        }
        for (id, field) in fields {
            if let value = number(nutriments[field.key + suffix]) {
                draft.nutrients[id] = (value * field.factor * 10).rounded() / 10
            }
        }
        // Some products only list energy in kilojoules.
        if draft.nutrients["dietaryEnergyConsumed"] == nil, let kilojoules = number(nutriments["energy" + suffix]) {
            draft.nutrients["dietaryEnergyConsumed"] = (kilojoules / 4.184).rounded()
        }
        // A value over its garbage ceiling is a mistake in the database, so it's left for the user to fill in. These
        // are per serving or per 100 g, so salt's 39,000 mg of sodium is kept.
        draft.nutrients = NutrientBounds.withinCeilings(perServing: draft.nutrients)
        return draft
    }

    /// A per-serving product's weight: the one printed in its serving, like "1 bar (40 g)", or the database's own
    /// serving amount when it's in grams, from which its per-serving values are worked out. Nil when they disagree,
    /// or the printed one isn't a single amount (like "2 x 30 g"), since it's then unclear what the nutrition is
    /// for. A serving in mL has no weight.
    private static func servingWeight(printed: String, in product: [String: Any]) -> Double? {
        let listed = (product["serving_quantity_unit"] as? String)?.lowercased() == "g"
            ? number(product["serving_quantity"]).flatMap { $0 > 0 ? $0 : nil } : nil
        switch ServingWeight.reading(of: printed) {
        case .unstated:
            return listed
        case .grams(let grams):
            // Allowing for the database rounding it.
            if let listed, abs(listed - grams) > max(0.5, grams * 0.01) { return nil }
            return grams
        case .ambiguous:
            return nil
        }
    }

    /// Only a stated volume is usable. Bare fluid ounces and conflicting database/text amounts wait for
    /// review in the editor; neither the package's weight nor an assumed density can supply a conversion.
    private static func servingVolume(printed: String, in product: [String: Any]) -> Double? {
        let listed: Double?
        if let quantity = number(product["serving_quantity"]), quantity > 0,
           let unit = product["serving_quantity_unit"] as? String {
            listed = ServingVolume.milliliters(in: "\(quantity) \(unit)")
        } else {
            listed = nil
        }
        switch ServingVolume.reading(of: printed) {
        case .unstated:
            return listed
        case .milliliters(let milliliters):
            if let listed, abs(listed - milliliters) > max(0.5, milliliters * 0.01) { return nil }
            return milliliters
        case .ambiguous:
            return nil
        }
    }

    private enum Per100Unit: Equatable { case grams, milliliters }

    /// Whether a product's per-100 amounts are per 100 g or 100 mL, from the unit its package size is in.
    /// Nil when that isn't clear.
    private static func per100Unit(of product: [String: Any]) -> Per100Unit? {
        let listed: Per100Unit?
        switch (product["product_quantity_unit"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "g", "kg": listed = .grams
        case "ml", "cl", "dl", "l": listed = .milliliters
        default: listed = nil
        }
        let quantity = (product["quantity"] as? String)?.lowercased() ?? ""
        // Identifying this as a liquid does not require converting the package's fluid ounces: Open Food
        // Facts expresses its per-100 liquid column in mL. Conflicting package evidence establishes neither.
        let isVolume = quantity.contains(#/\d\s*(?:(?:u\.?s\.?|imperial|u\.?k\.?)\s+)?(ml|cl|dl|l|fl\.?\s*oz|fluid\s+ounces?)\b/#)
        let isWeight = quantity.contains(#/\d\s*(g|kg)\b/#)
        guard !(isWeight && isVolume) else { return nil }
        let printed: Per100Unit? = isWeight ? .grams : isVolume ? .milliliters : nil
        if let listed, let printed, listed != printed { return nil }
        return listed ?? printed
    }

    private static func number(_ value: Any?) -> Double? {
        let number: Double? = switch value {
        case let number as NSNumber: number.doubleValue
        case let string as String: Double(string)
        default: nil
        }
        return number.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

extension FoodPortion {
    /// This portion with the serving weight of the saved food it was logged from, for an entry logged before that
    /// food had one, so it can be weighed when logged again. Only a saved food on exactly the same basis counts:
    /// the same name, brand, serving size and nutrition per serving. Otherwise it stays by the serving.
    func withServingWeight(from foods: [Food]) -> FoodPortion {
        guard gramsPerServing == nil else { return self }
        let match = foods.first { food in
            guard food.gramsPerServing != nil, isSameFood(as: food.portion),
                  food.servingSize.localizedCaseInsensitiveCompare(servingSize) == .orderedSame,
                  Set(food.nutrients.keys) == Set(nutrients.keys) else { return false }
            // Health stores totals, so per-serving amounts read back can be off in the last digits.
            return food.nutrients.allSatisfy { id, amount in
                abs((nutrients[id] ?? 0) - amount) <= max(0.01, amount * 0.001)
            }
        }
        guard let grams = match?.gramsPerServing else { return self }
        var portion = self
        portion.gramsPerServing = grams
        return portion
    }
}

extension Food {
    /// Marks the saved foods matching these portions as just logged, so they move up in My Foods.
    @MainActor static func markLogged(_ portions: [FoodPortion], among foods: [Food]) {
        for food in foods where portions.contains(where: { $0.isSameFood(as: food.portion) }) {
            food.lastLogged = .now
        }
    }
}
