import Foundation

/// Energy and the three macros tracked in Nutrition. Keep the same units and goals as the log.
enum MealMacro: String, CaseIterable {
    case calories = "dietaryEnergyConsumed", protein = "dietaryProtein"
    case carbs = "dietaryCarbohydrates", fat = "dietaryFatTotal"

    var metric: Metric { Metric.metric(id: rawValue)! }
    var unit: UnitOption { metric.unitOptions[0] }
    var label: String { self == .carbs ? "Carbs" : metric.name }
    var isLimit: Bool { metric.dailyGoal?.isLimit == true }
}

/// Local example portions, or a snapshot of a web food the user explicitly reviewed.
struct MealIdea: Identifiable {
    enum Diet { case omnivore, vegetarian, vegan }

    let name: String
    let meals: Set<Meal>
    let portions: [(ingredient: Ingredient, grams: Int)]
    let reviewed: AssistantWebFood?
    var id: String { reviewed?.portion.id.uuidString ?? name }

    init(_ name: String, _ meals: Set<Meal>, _ portions: [(Ingredient, Int)]) {
        self.name = name
        self.meals = meals
        self.portions = portions
        reviewed = nil
    }

    init?(reviewed food: AssistantWebFood) {
        guard food.hasMacros else { return nil }
        name = food.portion.name
        meals = [food.meal]
        portions = []
        reviewed = food
    }

    func allows(_ diet: Diet) -> Bool {
        // Macro values alone can't establish a recipe's ingredients.
        if reviewed != nil { return diet == .omnivore }
        return switch diet {
        case .omnivore: true
        case .vegetarian: portions.allSatisfy { $0.ingredient.diet != .omnivore }
        case .vegan: portions.allSatisfy { $0.ingredient.diet == .vegan }
        }
    }

    /// Add unrounded nutrient amounts, rounding only for display.
    func amount(_ macro: MealMacro) -> Double {
        if let reviewed { return reviewed.portion.amount(of: macro.rawValue) }
        return portions.reduce(0) { $0 + $1.ingredient.per100g[macro]! * Double($1.grams) / 100 }
    }

    static let all: [Self] = {
        let main: Set<Meal> = [.lunch, .dinner]
        return [
            Self("Chicken, brown rice & broccoli", main, [(.chicken, 120), (.rice, 160), (.broccoli, 120), (.oil, 5)]),
            Self("Black bean sweet potato", main, [(.sweetPotato, 200), (.beans, 140), (.avocado, 50), (.tomato, 80)]),
            Self("Salmon & quinoa bowl", main, [(.salmon, 120), (.quinoa, 140), (.spinach, 50), (.cucumber, 100)]),
            Self("Baked cod & broccoli", main, [(.cod, 150), (.broccoli, 160), (.tomato, 100)]),
            Self("Lentil & brown rice pilaf", main, [(.lentils, 180), (.rice, 150), (.pepper, 100), (.spinach, 40)]),
            Self("Tofu & edamame salad", main, [(.tofu, 150), (.edamame, 100), (.cucumber, 100), (.carrots, 60)]),
            Self("Chicken & avocado salad", main, [(.chicken, 110), (.avocado, 60), (.spinach, 50), (.tomato, 100)]),
            Self("Chickpea & quinoa salad", main, [(.chickpeas, 120), (.quinoa, 120), (.tomato, 80), (.cucumber, 80), (.oil, 5)]),
            Self("Baked potato with lentils", main, [(.potato, 220), (.lentils, 120), (.broccoli, 100)]),
            Self("Chicken & black bean bowl", main, [(.chicken, 140), (.beans, 100), (.rice, 160), (.pepper, 80)]),
            Self("Salmon & sweet potato", main, [(.salmon, 150), (.sweetPotato, 200), (.broccoli, 150)]),
            Self("Tofu & brown rice bowl", main, [(.tofu, 120), (.rice, 150), (.broccoli, 120), (.pepper, 80)]),
            Self("Berry yogurt oats", [.breakfast], [(.yogurt, 200), (.oats, 45), (.blueberries, 100)]),
            Self("Eggs & avocado toast", [.breakfast, .lunch], [(.egg, 100), (.bread, 60), (.avocado, 60), (.tomato, 60)]),
            Self("Banana almond oatmeal", [.breakfast], [(.oats, 60), (.banana, 100), (.almonds, 20)]),
            Self("Tofu breakfast bowl", [.breakfast], [(.tofu, 150), (.spinach, 50), (.potato, 150), (.pepper, 80)]),
            Self("Apple & peanut butter toast", [.breakfast], [(.bread, 60), (.apple, 140), (.peanutButter, 25)]),
            Self("Black bean breakfast hash", [.breakfast], [(.beans, 100), (.potato, 160), (.pepper, 80)]),
            Self("Greek yogurt & berries", [.breakfast, .snack], [(.yogurt, 170), (.strawberries, 100)]),
            Self("Apple & almonds", [.snack], [(.apple, 150), (.almonds, 20)]),
            Self("Edamame & cucumber", [.snack], [(.edamame, 100), (.cucumber, 80)]),
            Self("Strawberry banana cup", [.snack], [(.strawberries, 100), (.banana, 80)]),
            Self("Egg & carrot sticks", [.snack], [(.egg, 50), (.carrots, 80)]),
            Self("Banana with peanut butter", [.snack], [(.banana, 110), (.peanutButter, 16)]),
            Self("Blueberries & strawberries", [.snack], [(.blueberries, 70), (.strawberries, 100)]),
        ]
    }()
}

extension MealIdea {
    /// USDA FoodData Central, SR Legacy (April 2018). The trailing numbers are FDC IDs.
    /// Amounts per 100 g of the named preparation, in nutrient order 1008, 1003, 1005, 1004.
    /// https://fdc.nal.usda.gov/download-datasets/
    struct Ingredient {
        let name: String
        let per100g: [MealMacro: Double]
        let diet: Diet

        private init(_ name: String, _ kcal: Double, _ protein: Double, _ carbs: Double, _ fat: Double,
                     _ diet: Diet = .vegan) {
            self.name = name
            self.per100g = [.calories: kcal, .protein: protein, .carbs: carbs, .fat: fat]
            self.diet = diet
        }

        static let almonds = Self("almonds", 579, 21.15, 21.55, 49.93) // 170567
        static let apple = Self("apple", 52, 0.26, 13.81, 0.17) // 171688
        static let avocado = Self("avocado", 160, 2, 8.53, 14.66) // 171705
        static let banana = Self("banana", 89, 1.09, 22.84, 0.33) // 173944
        static let beans = Self("cooked black beans", 132, 8.86, 23.71, 0.54) // 173735
        static let blueberries = Self("blueberries", 57, 0.74, 14.49, 0.33) // 171711
        static let bread = Self("whole wheat bread", 252, 12.45, 42.71, 3.5) // 172688
        static let broccoli = Self("cooked broccoli", 35, 2.38, 7.18, 0.41) // 169967
        static let carrots = Self("carrots", 41, 0.93, 9.58, 0.24) // 170393
        static let chicken = Self("roast chicken breast", 165, 31.02, 0, 3.57, .omnivore) // 171477
        static let chickpeas = Self("cooked chickpeas", 164, 8.86, 27.42, 2.59) // 173757
        static let cod = Self("baked Atlantic cod", 105, 22.83, 0, 0.86, .omnivore) // 171956
        static let cucumber = Self("cucumber", 15, 0.65, 3.63, 0.11) // 168409
        static let edamame = Self("cooked shelled edamame", 121, 11.91, 8.91, 5.2) // 168411
        static let egg = Self("hard-boiled egg", 155, 12.58, 1.12, 10.61, .vegetarian) // 173424
        static let lentils = Self("cooked lentils", 116, 9.02, 20.13, 0.38) // 172421
        static let oats = Self("dry rolled oats", 379, 13.15, 67.7, 6.52) // 173904
        static let oil = Self("olive oil", 884, 0, 0, 100) // 171413
        static let peanutButter = Self("peanut butter", 598, 22.21, 22.31, 51.36) // 172470
        static let pepper = Self("red bell pepper", 26, 0.99, 6.03, 0.3) // 170108
        static let potato = Self("baked potato", 93, 2.5, 21.15, 0.13) // 170093
        static let quinoa = Self("cooked quinoa", 120, 4.4, 21.3, 1.92) // 168917
        static let rice = Self("cooked brown rice", 123, 2.74, 25.58, 0.97) // 169704
        static let salmon = Self("baked Atlantic salmon", 206, 22.1, 0, 12.35, .omnivore) // 175168
        static let spinach = Self("spinach", 23, 2.86, 3.63, 0.39) // 168462
        static let strawberries = Self("strawberries", 32, 0.67, 7.68, 0.3) // 167762
        static let sweetPotato = Self("baked sweet potato", 90, 2.01, 20.71, 0.15) // 168483
        static let tofu = Self("firm tofu", 144, 17.27, 2.78, 8.72) // 172475
        static let tomato = Self("tomato", 18, 0.88, 3.89, 0.2) // 170457
        static let yogurt = Self("plain nonfat Greek yogurt", 59, 10.19, 3.6, 0.39, .vegetarian) // 170894
    }
}
