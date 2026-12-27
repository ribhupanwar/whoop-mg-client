import Foundation

/// USDA FoodData Central, SR Legacy April 2018 (CC0), exact nutrient records
/// from food.csv / food_nutrient.csv. All amounts are per 100 g edible food,
/// not a recipe, volume or inferred serving. See docs/FOOD_DIARY.md.
/// References are intentionally small; individual regional recipes vary.
enum FoodReferenceCatalog {
    static let entries: [FoodReference] = [
        .init(id: "169757", name: "Plain cooked white rice", description: "Rice, white, long-grain, regular, unenriched, cooked without salt", nutrients: .init(values: ["carbohydrates": 28.17, "energy": 130, "fat": 0.28, "fiber": 0.4, "protein": 2.69, "sodium": 1, "sugars": 0.05])),
        .init(id: "172421", name: "Cooked lentils (plain dal ingredient)", description: "Lentils, mature seeds, cooked, boiled, without salt", nutrients: .init(values: ["carbohydrates": 20.13, "energy": 116, "fat": 0.38, "fiber": 7.9, "protein": 9.02, "sodium": 2, "sugars": 1.8])),
        .init(id: "173757", name: "Cooked chickpeas (chana ingredient)", description: "Chickpeas (garbanzo beans, bengal gram), mature seeds, cooked, boiled, without salt", nutrients: .init(values: ["carbohydrates": 27.42, "energy": 164, "fat": 2.59, "fiber": 7.6, "protein": 8.86, "sodium": 7, "sugars": 4.8])),
        .init(id: "171844", name: "Commercial plain roti / chapati", description: "Bread, chapati or roti, plain, commercially prepared", nutrients: .init(values: ["carbohydrates": 46.36, "energy": 297, "fat": 7.45, "fiber": 4.9, "protein": 11.25, "sodium": 409, "sugars": 2.72])),
        .init(id: "171845", name: "Commercial plain naan", description: "Bread, naan, plain, commercially prepared, refrigerated", nutrients: .init(values: ["carbohydrates": 50.43, "energy": 291, "fat": 5.65, "fiber": 2.2, "protein": 9.62, "sodium": 465, "sugars": 3.55])),
        .init(id: "173424", name: "Hard-boiled egg", description: "Egg, whole, cooked, hard-boiled", nutrients: .init(values: ["carbohydrates": 1.12, "energy": 155, "fat": 10.61, "fiber": 0, "protein": 12.58, "sodium": 124, "sugars": 1.12])),
        .init(id: "171477", name: "Roasted chicken breast, meat only", description: "Chicken, broilers or fryers, breast, meat only, cooked, roasted", nutrients: .init(values: ["carbohydrates": 0, "energy": 165, "fat": 3.57, "fiber": 0, "protein": 31.02, "sodium": 74, "sugars": 0])),
        .init(id: "171284", name: "Plain whole-milk yogurt / dahi reference", description: "Yogurt, plain, whole milk", nutrients: .init(values: ["carbohydrates": 4.66, "energy": 61, "fat": 3.25, "fiber": 0, "protein": 3.47, "sodium": 46, "sugars": 4.66])),
        .init(id: "171265", name: "Whole milk (by weight)", description: "Milk, whole, 3.25% milkfat, with added vitamin D", nutrients: .init(values: ["carbohydrates": 4.8, "energy": 61, "fat": 3.25, "fiber": 0, "protein": 3.15, "sodium": 43, "sugars": 5.05])),
        .init(id: "173944", name: "Raw banana", description: "Bananas, raw", nutrients: .init(values: ["carbohydrates": 22.84, "energy": 89, "fat": 0.33, "fiber": 2.6, "protein": 1.09, "sodium": 1, "sugars": 12.23])),
        .init(id: "171688", name: "Raw apple with skin", description: "Apples, raw, with skin (Includes foods for USDA's Food Distribution Program)", nutrients: .init(values: ["carbohydrates": 13.81, "energy": 52, "fat": 0.17, "fiber": 2.4, "protein": 0.26, "sodium": 1, "sugars": 10.39])),
        .init(id: "170438", name: "Boiled potato", description: "Potatoes, boiled, cooked in skin, flesh, without salt", nutrients: .init(values: ["carbohydrates": 20.13, "energy": 87, "fat": 0.1, "fiber": 1.8, "protein": 1.87, "sodium": 4, "sugars": 0.91])),
        .init(id: "170457", name: "Raw tomato", description: "Tomatoes, red, ripe, raw, year round average", nutrients: .init(values: ["carbohydrates": 3.89, "energy": 18, "fat": 0.2, "fiber": 1.2, "protein": 0.88, "sodium": 5, "sugars": 2.63])),
        .init(id: "170000", name: "Raw onion", description: "Onions, raw", nutrients: .init(values: ["carbohydrates": 9.34, "energy": 40, "fat": 0.1, "fiber": 1.7, "protein": 1.1, "sodium": 4, "sugars": 4.24])),
        .init(id: "168409", name: "Raw cucumber", description: "Cucumber, with peel, raw", nutrients: .init(values: ["carbohydrates": 3.63, "energy": 15, "fat": 0.11, "fiber": 0.5, "protein": 0.65, "sodium": 2, "sugars": 1.67])),
        .init(id: "170567", name: "Almonds", description: "Nuts, almonds", nutrients: .init(values: ["carbohydrates": 21.55, "energy": 579, "fat": 49.93, "fiber": 12.5, "protein": 21.15, "sodium": 1, "sugars": 4.35])),
        .init(id: "173412", name: "Anhydrous butter oil / ghee reference", description: "Butter oil, anhydrous", nutrients: .init(values: ["carbohydrates": 0, "energy": 876, "fat": 99.48, "fiber": 0, "protein": 0.28, "sodium": 2, "sugars": 0])),
        .init(id: "171413", name: "Olive oil", description: "Oil, olive, salad or cooking", nutrients: .init(values: ["carbohydrates": 0, "energy": 884, "fat": 100, "fiber": 0, "protein": 0, "sodium": 2, "sugars": 0])),
        .init(id: "168893", name: "Whole wheat flour (dry)", description: "Wheat flour, whole-grain (Includes foods for USDA's Food Distribution Program)", nutrients: .init(values: ["carbohydrates": 71.97, "energy": 340, "fat": 2.5, "fiber": 10.7, "protein": 13.21, "sodium": 2, "sugars": 0.41])),
        .init(id: "172475", name: "Firm raw tofu", description: "Tofu, raw, firm, prepared with calcium sulfate", nutrients: .init(values: ["carbohydrates": 2.78, "energy": 144, "fat": 8.72, "fiber": 2.3, "protein": 17.27, "sodium": 14])),
    ]
}
