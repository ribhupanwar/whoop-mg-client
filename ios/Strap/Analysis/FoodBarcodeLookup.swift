import Foundation

enum FoodLookupError: Error, LocalizedError {
    case invalidBarcode, notFound, missingNutrition, wrongProduct, invalidResponse, rateLimited, unavailable
    var errorDescription: String? {
        switch self {
        case .invalidBarcode: return "Enter a valid EAN, UPC-A or GTIN barcode."
        case .notFound: return "Product not found. Scan its nutrition label or enter values manually."
        case .missingNutrition: return "No supported printed nutrition data for this product. Use the package label instead."
        case .wrongProduct: return "The barcode response did not match. Nothing was applied."
        case .invalidResponse: return "The product response could not be verified. Enter values from the label."
        case .rateLimited: return "Please wait before another lookup, or use the offline label scanner."
        case .unavailable: return "Barcode lookup is unavailable. Offline label scanning and manual entry still work."
        }
    }
}

struct FoodBarcodeOption: Identifiable, Equatable, Sendable {
    let id: Int
    let basis: FoodBasis
    let nutrients: FoodNutrients
    let servingDefinition: FoodServingDefinition?
}
struct FoodBarcodeProduct: Equatable, Sendable {
    let barcode: String
    let name: String
    /// Individual original packaging sets, never mixed across units or rows.
    let options: [FoodBarcodeOption]
}

enum FoodBarcodeLookup {
    static let attribution = "Open Food Facts • ODbL database, DBCL contents"
    static let maxResponseBytes = 128 * 1024
    /// Pinned current published v3.6 nutrition input-set response, verified
    /// with OFF's public staging example. Do not use aggregated/estimated values.
    static func url(barcode: String) throws -> URL {
        guard let valid = FoodBarcode.valid(barcode) else { throw FoodLookupError.invalidBarcode }
        var components = URLComponents()
        components.scheme = "https"; components.host = "world.openfoodfacts.org"
        components.path = "/api/v3.6/product/\(valid).json"
        components.queryItems = [URLQueryItem(name: "fields", value: "code,product_name,nutrition,no_nutrition_data")]
        guard let url = components.url else { throw FoodLookupError.invalidBarcode }
        return url
    }

    private struct Envelope: Decodable {
        let status: String
        let product: Product?
    }
    private struct Product: Decodable {
        let code: String?
        let product_name: String?
        let no_nutrition_data: String?
        let nutrition: Nutrition?
    }
    private struct Nutrition: Decodable {
        let input_sets: [InputSet]?
    }
    private struct InputSet: Decodable {
        let preparation: String?
        let source: String?
        let per: String?
        let per_quantity: Double?
        let per_unit: String?
        let unspecified_nutrients: [String]?
        let nutrients: RawNutrients?
    }
    private struct RawNutrients: Decodable {
        let values: [String: RawValue]
        struct Key: CodingKey {
            let stringValue: String
            init?(stringValue: String) { self.stringValue = stringValue }
            var intValue: Int? { nil }
            init?(intValue: Int) { return nil }
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            let supported = ["energy-kcal", "energy-kj", "energy", "proteins", "carbohydrates", "carbohydrates-total",
                             "fat", "fiber", "sugars", "sodium"]
            var result: [String: RawValue] = [:]
            for field in supported {
                if let key = Key(stringValue: field), let value = try? c.decode(RawValue.self, forKey: key) {
                    result[field] = value
                }
            }
            values = result
        }
    }
    private struct RawValue: Decodable {
        let value: Double?
        let unit: String?
        let modifier: String?
        // If the response contains a computed value but the original label
        // does not contain a numeric value, leave it missing.
        var exact: Double? {
            guard modifier == nil || modifier == "" || modifier == "=",
                  let value, value.isFinite, value >= 0 else { return nil }
            return value
        }
    }

    private static func option(_ input: InputSet, index: Int) -> FoodBarcodeOption? {
        guard input.preparation == "as_sold", input.source == "packaging",
              let per = input.per, let raw = input.nutrients?.values else { return nil }
        let basis: FoodBasis
        var servingDefinition: FoodServingDefinition?
        switch per {
        case "100g":
            guard input.per_quantity == nil || input.per_quantity == 100,
                  input.per_unit == nil || input.per_unit == "g" else { return nil }
            basis = .per100g
        case "100ml":
            guard input.per_quantity == nil || input.per_quantity == 100,
                  input.per_unit == nil || input.per_unit == "ml" else { return nil }
            basis = .per100ml
        case "serving":
            // The global product serving_size is not the size of each input
            // set. A serving of 50 mL and a serving of 1 L are distinguishable
            // even if their nutrient values are accidentally identical.
            guard let quantity = input.per_quantity, let unit = input.per_unit,
                  let recognized = FoodServingDefinition.Unit(rawValue: unit.lowercased()) else { return nil }
            let definition = FoodServingDefinition(kind: .serving, quantity: quantity, unit: recognized)
            guard definition.isQuantified else { return nil }
            servingDefinition = definition
            basis = .perServing
        default: return nil
        }

        let unspecified = Set(input.unspecified_nutrients ?? [])
        func read(_ key: String, unit: String) -> Double? {
            guard !unspecified.contains(key), let nutrient = raw[key], nutrient.unit?.lowercased() == unit else { return nil }
            return nutrient.exact
        }
        var values = FoodNutrients()
        values[.energy] = read("energy-kcal", unit: "kcal") ??
            (read("energy-kj", unit: "kj") ?? read("energy", unit: "kj")).flatMap { FoodNumeric.safeDivide($0, by: 4.184) }
        values[.protein] = read("proteins", unit: "g")
        values[.carbohydrates] = read("carbohydrates-total", unit: "g") ?? read("carbohydrates", unit: "g")
        values[.fat] = read("fat", unit: "g")
        values[.fiber] = read("fiber", unit: "g")
        values[.sugars] = read("sugars", unit: "g")
        values[.sodium] = read("sodium", unit: "mg") ?? read("sodium", unit: "g").flatMap { FoodNumeric.safeScale($0, by: 1_000) }
        guard values.isValid(for: basis) else { return nil }
        return FoodBarcodeOption(id: index, basis: basis, nutrients: values, servingDefinition: servingDefinition)
    }

    static func decode(_ data: Data, requestedBarcode: String) throws -> FoodBarcodeProduct {
        guard FoodBarcode.valid(requestedBarcode) != nil else { throw FoodLookupError.invalidBarcode }
        guard data.count <= maxResponseBytes,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw FoodLookupError.invalidResponse
        }
        if envelope.status == "failure", envelope.product == nil { throw FoodLookupError.notFound }
        guard ["success", "success_with_warnings"].contains(envelope.status),
              let product = envelope.product else { throw FoodLookupError.invalidResponse }
        guard let code = product.code, FoodBarcode.same(code, requestedBarcode) else { throw FoodLookupError.wrongProduct }
        guard product.no_nutrition_data != "on", let sets = product.nutrition?.input_sets, sets.count <= 64 else {
            throw FoodLookupError.missingNutrition
        }
        // Do not combine conflicting or partial input sets. Separate candidate
        // rows must be chosen explicitly by the user against the package.
        var options: [FoodBarcodeOption] = []
        for (index, set) in sets.enumerated() {
            if let candidate = option(set, index: index),
               !options.contains(where: {
                   $0.basis == candidate.basis && $0.nutrients == candidate.nutrients &&
                   $0.servingDefinition == candidate.servingDefinition
               }) {
                options.append(candidate)
            }
        }
        guard !options.isEmpty else { throw FoodLookupError.missingNutrition }
        let name = product.product_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return FoodBarcodeProduct(barcode: requestedBarcode, name: String(name.prefix(200)), options: options)
    }
}
