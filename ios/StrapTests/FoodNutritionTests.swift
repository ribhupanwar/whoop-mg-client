import XCTest
@testable import Strap

final class FoodNutritionTests: XCTestCase {
    private let exampleBarcode = "3017620422003"

    func testPortionsAndMissingVersusKnownZero() throws {
        var values = FoodNutrients()
        values[.energy] = 130; values[.protein] = 2.69; values[.fat] = 0
        let scaled = try XCTUnwrap(values.scaled(basis: .per100g, amount: 150))
        XCTAssertEqual(try XCTUnwrap(scaled[.energy]), 195, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(scaled[.protein]), 4.035, accuracy: 0.00001)
        XCTAssertEqual(scaled[.fat], 0)
        XCTAssertNil(scaled[.carbohydrates])
        XCTAssertEqual(values.scaled(basis: .per100ml, amount: 50)?[.energy], 65)
        XCTAssertEqual(values.scaled(basis: .perServing, amount: 2.5)?[.energy], 325)
        for bad in [0, -1, Double.infinity, Double.nan, 1e20] {
            XCTAssertNil(values.scaled(basis: .per100g, amount: bad))
        }
        values[.protein] = 101
        XCTAssertNil(values.scaled(basis: .per100g, amount: 100))
        XCTAssertNotNil(values.scaled(basis: .perServing, amount: 1))
        XCTAssertFalse(FoodNutrients(values: ["energy": -.infinity]).isValid)
        XCTAssertFalse(FoodNutrients(values: ["fake": 1]).isValid)
    }

    func testDecimalInputAndRoundTripTinyNonzero() throws {
        XCTAssertEqual(FoodNumeric.parse(" 7,25 "), 7.25)
        XCTAssertEqual(FoodNumeric.parse("3.125"), 3.125)
        XCTAssertEqual(FoodNumeric.parse("0"), 0)
        for bad in ["", "1,000", "1,000.5", "1 000", "<0.5", "-1", "NaN", "inf", "12g", "1e999"] {
            XCTAssertNil(FoodNumeric.parse(bad), bad)
        }
        for known in [Double(0), 0.00000001, 3.33, 100000.0] {
            XCTAssertEqual(FoodNumeric.parse(FoodNumeric.display(known)), known)
        }
    }

    func testSingleColumnLabelAndExplicitKjSodiumConversions() throws {
        let result = FoodLabelParser.parse([
            "Nutritional information per 100 g", "Energy (kcal) 130", "Protein 2,69 g",
            "Total Carbohydrate (g): 28.17", "Total fat 0 g 0%", "Dietary fibre 0.4 g",
            "Total sugars 0.05 g", "Sodium 0.001 g", "Added sugars 10 g", "Saturated fat 2 g"
        ])
        XCTAssertEqual(result.basis, .per100g)
        XCTAssertEqual(result.nutrients[.energy], 130)
        XCTAssertEqual(result.nutrients[.protein], 2.69)
        XCTAssertEqual(result.nutrients[.carbohydrates], 28.17)
        XCTAssertEqual(result.nutrients[.fat], 0)
        XCTAssertEqual(result.nutrients[.fiber], 0.4)
        XCTAssertEqual(result.nutrients[.sugars], 0.05)
        XCTAssertEqual(result.nutrients[.sodium], 1)
        XCTAssertTrue(result.ambiguous.isEmpty)
        let liquid = FoodLabelParser.parse(["Per 100 mL", "Energy 418.4 kJ", "Sodium (mg) 20"])
        XCTAssertEqual(liquid.basis, .per100ml)
        XCTAssertEqual(try XCTUnwrap(liquid.nutrients[.energy]), 100, accuracy: 0.0001)
        XCTAssertEqual(liquid.nutrients[.sodium], 20)
    }

    func testAmbiguityNeverGuessesNumericColumns() {
        let multi = FoodLabelParser.parse(["Per 100g | Per serving | % RDA", "Protein 9 g 3 g"])
        XCTAssertTrue(multi.multipleBases); XCTAssertNil(multi.basis); XCTAssertTrue(multi.nutrients.values.isEmpty)
        let noBasis = FoodLabelParser.parse(["Energy 250 kcal"])
        XCTAssertNil(noBasis.basis); XCTAssertTrue(noBasis.nutrients.values.isEmpty)
        let bad = FoodLabelParser.parse(["Per serving", "Energy 120 kcal 500 kJ", "Protein 7 g", "Protein 9 g",
                                        "Fat 10", "Sugars <0.5 g", "Sodium 25%", "Fiber 2 g 3 g",
                                        "Carbohydrate 8 g"])
        XCTAssertEqual(bad.basis, .perServing)
        XCTAssertEqual(bad.nutrients[.carbohydrates], 8)
        for type in [FoodNutrient.energy, .protein, .fat, .sugars, .sodium, .fiber] {
            XCTAssertNil(bad.nutrients[type]); XCTAssertTrue(bad.ambiguous.contains(type))
        }
        XCTAssertNil(FoodLabelParser.parse(["Per 100g", "Added Sugars 4 g"]).nutrients[.sugars])
    }

    func testBarcodeAndExactMinimalLookupQuery() throws {
        XCTAssertEqual(FoodBarcode.valid(exampleBarcode), exampleBarcode)
        XCTAssertEqual(FoodBarcode.valid("036000291452"), "036000291452")
        XCTAssertTrue(FoodBarcode.same("036000291452", "0036000291452"))
        XCTAssertFalse(FoodBarcode.same(exampleBarcode, "036000291452"))
        for invalid in ["0000000000000", "3017620422004", "3017620422003/path", "https://example.org", "123", "１２３４５６７８"] {
            XCTAssertNil(FoodBarcode.valid(invalid), invalid)
            XCTAssertThrowsError(try FoodBarcodeLookup.url(barcode: invalid))
        }
        let url = try FoodBarcodeLookup.url(barcode: exampleBarcode)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "world.openfoodfacts.org")
        XCTAssertEqual(url.path, "/api/v3.6/product/\(exampleBarcode).json")
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.map(\.name), ["fields"])
    }

    func testOfflineProductResponseKeepsBasisAndFieldsSeparate() throws {
        let fixture = Data(#"{"status":"success","product":{"code":"3017620422003","product_name":"Example","nutrition":{"aggregated_set":{"nutrients":{"fat":{"value":123,"unit":"g"}}},"input_sets":[{"source":"packaging","preparation":"as_sold","per":"100g","per_quantity":100,"per_unit":"g","nutrients":{"energy-kcal":{"value":150,"unit":"kcal"},"proteins":{"value":8,"unit":"g"},"fat":{"value":0,"unit":"g"},"sodium":{"value":0.05,"unit":"g"},"carbohydrates":{"value":"unknown","unit":"g"},"fiber":{"value":true,"unit":"g"},"sugars":{"value":0.5,"unit":"g","modifier":"<"}}},{"source":"packaging","preparation":"as_sold","per":"serving","per_quantity":20,"per_unit":"g","nutrients":{"energy-kj":{"value":418.4,"unit":"kJ"},"sodium":{"value":0,"unit":"mg"}}},{"source":"estimate","preparation":"as_sold","per":"100ml","nutrients":{"energy-kcal":{"value":0,"unit":"kcal"}}},{"source":"packaging","preparation":"prepared","per":"100g","nutrients":{"carbohydrates":{"value":25,"unit":"g"}}}]}}}"#.utf8)
        let product = try FoodBarcodeLookup.decode(fixture, requestedBarcode: exampleBarcode)
        XCTAssertEqual(product.options.count, 2)
        let result = try XCTUnwrap(product.options.first)
        XCTAssertEqual(result.basis, .per100g)
        XCTAssertEqual(result.nutrients[.energy], 150)
        XCTAssertEqual(result.nutrients[.protein], 8)
        XCTAssertEqual(result.nutrients[.fat], 0)
        XCTAssertEqual(result.nutrients[.sodium], 50)
        XCTAssertNil(result.nutrients[.carbohydrates])
        XCTAssertNil(result.nutrients[.fiber]); XCTAssertNil(result.nutrients[.sugars])
        let serving = try XCTUnwrap(product.options.last)
        XCTAssertEqual(serving.basis, .perServing)
        XCTAssertEqual(serving.servingDefinition, .init(kind: .serving, quantity: 20, unit: .g))
        XCTAssertEqual(try XCTUnwrap(serving.nutrients[.energy]), 100, accuracy: 0.00001)
        XCTAssertNil(serving.nutrients[.protein]); XCTAssertEqual(serving.nutrients[.sodium], 0)

        // Verified staging schema can contain several packaging sets and an
        // estimated zero macro aggregate. Do not present estimated zero as label.
        let water = Data(#"{"status":"success","product":{"code":"3017620422003","nutrition":{"aggregated_set":{"nutrients":{"energy-kcal":{"source":"estimate","value":0,"unit":"kcal","modifier":"~"}}},"input_sets":[{"source":"packaging","preparation":"as_sold","per":"100ml","per_quantity":100,"per_unit":"ml","nutrients":{"sodium":{"value":5,"unit":"mg"},"energy-kcal":{"value_computed":0,"unit":"kcal"}}},{"source":"estimate","preparation":"as_sold","per":"100g","nutrients":{"energy-kcal":{"value":0,"unit":"kcal"},"proteins":{"value":0,"unit":"g"}}}]}}}"#.utf8)
        let w = try FoodBarcodeLookup.decode(water, requestedBarcode: exampleBarcode)
        XCTAssertEqual(w.options.count, 1)
        XCTAssertEqual(w.options[0].basis, .per100ml)
        XCTAssertEqual(w.options[0].nutrients[.sodium], 5)
        XCTAssertNil(w.options[0].nutrients[.energy])
        XCTAssertNil(w.options[0].nutrients[.protein])

        let invalid = [
            #"{"status":"failure"}"#,
            #"{"status":"success","product":{"code":"036000291452","nutrition":{"input_sets":[]}}}"#,
            #"{"status":"success","product":{"code":"3017620422003","nutrition":{"input_sets":[{"source":"packaging","preparation":"as_sold","per":"100g","per_unit":"ml","nutrients":{"proteins":{"value":2,"unit":"g"}}}]}}}"#,
            #"{"status":"success","product":{"code":"3017620422003","nutrition":{"input_sets":[{"source":"estimate","preparation":"as_sold","per":"100g","nutrients":{"proteins":{"value":0,"unit":"g"}}}]}}}"#,
            #"{"status":"success","product":{"code":"3017620422003","no_nutrition_data":"on","nutrition":{"input_sets":[]}}}"#,
            #"{"status":"success_with_errors","product":{"code":"3017620422003","nutrition":{"input_sets":[]}}}"#,
            "{"
        ]
        for bad in invalid {
            XCTAssertThrowsError(try FoodBarcodeLookup.decode(Data(bad.utf8), requestedBarcode: exampleBarcode))
        }
        XCTAssertThrowsError(try FoodBarcodeLookup.decode(Data(repeating: 32, count: FoodBarcodeLookup.maxResponseBytes+1),
                                                         requestedBarcode: exampleBarcode))
    }

    func testExactReferenceCatalogAndPartialDailyTotals() throws {
        XCTAssertEqual(FoodReferenceCatalog.entries.count, 20)
        XCTAssertEqual(Set(FoodReferenceCatalog.entries.map(\.id)).count, 20)
        XCTAssertTrue(FoodReferenceCatalog.entries.allSatisfy { $0.nutrients.isValid(for: .per100g) })
        let rice = try XCTUnwrap(FoodReferenceCatalog.entries.first { $0.id == "169757" })
        XCTAssertEqual(rice.nutrients[.energy], 130)
        XCTAssertEqual(rice.nutrients[.protein], 2.69)
        let a = FoodDiaryEntry(id: UUID(), eatenAt: Date(), name: "Rice", basis: .per100g, amount: 150,
                               nutrients: rice.nutrients, source: .usdaReference, sourceReference: rice.id)
        let b = FoodDiaryEntry(id: UUID(), eatenAt: Date(), name: "Unknown kcal", basis: .perServing, amount: 1,
                               nutrients: .init(values: ["protein": 0]), source: .manual, sourceReference: nil)
        XCTAssertTrue(a.isValid); XCTAssertTrue(b.isValid)
        XCTAssertEqual(FoodDailyTotal.calculate(.energy, entries: [a, b]),
                       FoodDailyTotal(knownTotal: 195, knownEntries: 1, totalEntries: 2))
        XCTAssertNil(FoodDailyTotal.calculate(.energy, entries: [b]).knownTotal)
    }

    func testReviewDistinctOffServingSizesPreservedAndPersisted() throws {
        // Public schema permits separate physical sizes with per:"serving".
        // Do not attach global serving_size to both, including equal nutrients.
        let fixture = Data(#"{"status":"success","product":{"code":"3017620422003","serving_size":"50 ml","nutrition":{"input_sets":[{"source":"packaging","preparation":"as_sold","per":"serving","per_quantity":1,"per_unit":"l","nutrients":{"energy-kcal":{"value":500,"unit":"kcal"}}},{"source":"packaging","preparation":"as_sold","per":"serving","per_quantity":50,"per_unit":"ml","nutrients":{"energy-kcal":{"value":25,"unit":"kcal"}}},{"source":"packaging","preparation":"as_sold","per":"serving","per_quantity":30,"per_unit":"g","nutrients":{"energy-kcal":{"value":25,"unit":"kcal"}}},{"source":"packaging","preparation":"as_sold","per":"serving","per_quantity":50,"per_unit":"ml","nutrients":{"energy-kcal":{"value":25,"unit":"kcal"}}},{"source":"packaging","preparation":"as_sold","per":"serving","nutrients":{"energy-kcal":{"value":0,"unit":"kcal"}}},{"source":"packaging","preparation":"as_sold","per":"serving","per_quantity":50,"per_unit":"oz","nutrients":{"energy-kcal":{"value":0,"unit":"kcal"}}},{"source":"packaging","preparation":"as_sold","per":"serving","per_quantity":0,"per_unit":"g","nutrients":{"energy-kcal":{"value":0,"unit":"kcal"}}}]}}}"#.utf8)
        let product = try FoodBarcodeLookup.decode(fixture, requestedBarcode: exampleBarcode)
        XCTAssertEqual(product.options.count, 3)
        XCTAssertEqual(product.options.map(\.servingDefinition), [
            .init(kind: .serving, quantity: 1, unit: .l),
            .init(kind: .serving, quantity: 50, unit: .ml),
            .init(kind: .serving, quantity: 30, unit: .g)
        ])
        XCTAssertEqual(product.options[0].servingDefinition?.title, "1 serving = 1.0 L")
        XCTAssertEqual(product.options[1].servingDefinition?.title, "1 serving = 50.0 mL")
        let rows = product.options.map {
            FoodDiaryEntry(id: UUID(), eatenAt: Date(timeIntervalSince1970: 1_800_000_000),
                name: "Synthetic packaged food", basis: .perServing, amount: 0.5,
                nutrients: $0.nutrients, source: .openFoodFacts,
                sourceReference: product.barcode, servingDefinition: $0.servingDefinition)
        }
        XCTAssertTrue(rows.allSatisfy(\.isValid))
        XCTAssertEqual(rows.map { $0.consumed?[.energy] }, [250, 12.5, 12.5])
        let archive = try FoodDiaryArchive(entries: rows).encoded()
        XCTAssertEqual(try FoodDiaryArchive.decode(archive).entries, rows)
        let withoutContext = FoodDiaryEntry(id: UUID(), eatenAt: Date(), name: "Ambiguous",
            basis: .perServing, amount: 1, nutrients: rows[0].nutrients,
            source: .openFoodFacts, sourceReference: exampleBarcode)
        XCTAssertFalse(withoutContext.isValid)
        let wrongBasis = FoodDiaryEntry(id: UUID(), eatenAt: Date(), name: "Ambiguous",
            basis: .per100g, amount: 1, nutrients: rows[0].nutrients,
            source: .openFoodFacts, sourceReference: exampleBarcode,
            servingDefinition: rows[0].servingDefinition)
        XCTAssertFalse(wrongBasis.isValid)
        let unquantified = FoodServingDefinition(kind: .serving, quantity: nil, unit: nil)
        XCTAssertTrue(unquantified.isValid)
        XCTAssertFalse(unquantified.isQuantified)
        XCTAssertFalse(FoodServingDefinition(kind: .serving, quantity: 50, unit: nil).isValid)
    }

    func testReviewMixedOcrHeadersAndPreparationFailClosed() {
        let headings = [
            ["Per serving | Per pack"],
            ["Per serving (50 mL)", "Per serving (1 L)"],
            ["Per serving", "Per serving (30 g)"],
            ["Per pack (30 g)", "Per pack (35 g)"],
            ["Per 100 g | Per 100 g"],
            ["Per 100g | serving"],
            ["Per serving / 100 mL"],
            ["Per serving (30 oz)"],
            ["As sold per 100 g", "As prepared per 100 g"],
            ["Per 100g as prepared"],
            ["Per 100g", "Prepared"]
        ]
        for header in headings {
            let bad = FoodLabelParser.parse(["Nutrition facts"] + header + ["Protein 3 g", "Fat 18 g"])
            XCTAssertNil(bad.basis, header.joined(separator: " / "))
            XCTAssertNil(bad.servingDefinition)
            XCTAssertTrue(bad.nutrients.values.isEmpty)
        }
        let ambiguousRows = FoodLabelParser.parse(["Per 100 g", "Protein 3 g 4 g", "Energy 100 kcal 418.4 kJ"])
        XCTAssertNil(ambiguousRows.nutrients[.protein]); XCTAssertNil(ambiguousRows.nutrients[.energy])
    }

    func testFssaiLabelAndPortionSyntheticControls() throws {
        let solid = FoodLabelParser.parse(["Nutrition per 100 g | %RDA per serving", "Energy 420 kcal 6.3%",
            "Protein 12 g 7.2%", "Carbohydrates 60 g 6%", "Fat 15 g 6.7%"])
        XCTAssertEqual(solid.basis, .per100g)
        let eaten = try XCTUnwrap(solid.nutrients.scaled(basis: .per100g, amount: 30))
        XCTAssertEqual(try XCTUnwrap(eaten[.energy]), 126, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(eaten[.protein]), 3.6, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(eaten[.carbohydrates]), 18, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(eaten[.fat]), 4.5, accuracy: 0.0001)
        let liquid = FoodLabelParser.parse(["Per 100 mL", "Energy 55 kcal", "Protein 3.2 g"])
        XCTAssertEqual(liquid.basis, .per100ml)
        let liquidEaten = try XCTUnwrap(liquid.nutrients.scaled(basis: .per100ml, amount: 250))
        XCTAssertEqual(liquidEaten[.energy], 137.5); XCTAssertEqual(liquidEaten[.protein], 8)
        for header in ["Per single consumption pack (35 g)", "Per 35 g pack", "Per pack 35 g"] {
            let pack = FoodLabelParser.parse([header, "Energy 165 kcal", "Protein 4 g"])
            XCTAssertEqual(pack.basis, .perServing, header)
            XCTAssertEqual(pack.servingDefinition, .init(kind: .pack, quantity: 35, unit: .g))
            let half = try XCTUnwrap(pack.nutrients.scaled(basis: .perServing, amount: 0.5))
            XCTAssertEqual(half[.energy], 82.5); XCTAssertEqual(half[.protein], 2)
        }
        let kj = FoodLabelParser.parse(["Per 100 g", "Energy 418.4 kJ"])
        let partial = try XCTUnwrap(kj.nutrients.scaled(basis: .per100g, amount: 40))
        XCTAssertEqual(try XCTUnwrap(partial[.energy]), 40, accuracy: 0.0001)
        XCTAssertNil(partial[.protein])
        // Percentages without units must never become nutrient amounts.
        XCTAssertNil(FoodLabelParser.parse(["Per 100 g", "Protein 3%"]).nutrients[.protein])
    }

    func testReviewAmbiguousSingleMatchHeaderNeverAdmitsFirstQuantity() {
        // The first header regex can match even when a second quantity or
        // shorthand alternative lacks the word "per". No column may be inferred.
        let ambiguous = [
            "Per serving (30 g or 50 g)", "Per serving (50 mL / 1 L)",
            "Per pack (35 g / 50 g)", "Per serving (30 g - 50 g)",
            "Per serving 30 g ± 5 g", "Per 100 g / 100 mL",
            "Per 100 g | 100 mL", "Per 100 mL / 100 g",
            "Per 100g / 30g pack", "Per serving (50 mL | 100 mL)",
            "Per serving (30 g each), 50 g pack",
            "Per pack (2 x 35 g)", "Per serving (1/2 cup 30 g)",
            "Per 100g / cup", "Per 100g or per bowl",
            "Per serving (30 g) or 2 slices", "30 g pack / per 100 g",
            "Per 100 g | %RDA per serving | 100 mL"
        ]
        for heading in ambiguous {
            let result = FoodLabelParser.parse([heading, "Energy 25 kcal", "Protein 0 g"])
            XCTAssertNil(result.basis, heading)
            XCTAssertTrue(result.multipleBases, heading)
            XCTAssertNil(result.servingDefinition, heading)
            XCTAssertTrue(result.nutrients.values.isEmpty, heading)
        }
        let single: [(String, FoodBasis, FoodServingDefinition?)] = [
            ("Per serving", .perServing, .init(kind: .serving, quantity: nil, unit: nil)),
            ("Per serving (50 mL)", .perServing, .init(kind: .serving, quantity: 50, unit: .ml)),
            ("Per serving (30 g each)", .perServing, .init(kind: .serving, quantity: 30, unit: .g)),
            ("Per pack (35 g)", .perServing, .init(kind: .pack, quantity: 35, unit: .g)),
            ("Per 100g", .per100g, nil), ("Per 100ml", .per100ml, nil),
            ("Nutritional information per 100 grams", .per100g, nil),
            ("Per 100 g (as sold)", .per100g, nil),
            ("Nutrition per 100 g | %RDA per serving", .per100g, nil),
            ("%DV per serving | Per 100 mL", .per100ml, nil),
            ("Per 35 g pack / %RDA", .perServing, .init(kind: .pack, quantity: 35, unit: .g))
        ]
        for (heading, basis, portion) in single {
            let result = FoodLabelParser.parse([heading, "Energy 25 kcal", "Protein 0 g"])
            XCTAssertEqual(result.basis, basis, heading)
            XCTAssertFalse(result.multipleBases, heading)
            XCTAssertEqual(result.servingDefinition, portion, heading)
            XCTAssertEqual(result.nutrients[.energy], 25, heading)
            XCTAssertEqual(result.nutrients[.protein], 0, heading)
        }
    }

    func testReviewBasisChangeRequiresNewValuesAndRetainsNoFalseSource() {
        let known = FoodServingDefinition(kind: .serving, quantity: 50, unit: .ml)
        var draft = FoodDraftNutritionInput(basis: .perServing, portion: "2", nutrientText: [.energy: "25"],
            source: .openFoodFacts, sourceReference: exampleBarcode, servingDefinition: known)
        let original = draft
        draft.chooseBasis(.perServing)
        XCTAssertEqual(draft, original)
        draft.chooseBasis(.per100ml)
        XCTAssertEqual(draft.basis, .per100ml)
        XCTAssertTrue(draft.portion.isEmpty)
        XCTAssertTrue(draft.nutrientText.isEmpty)
        XCTAssertEqual(draft.source, .manual)
        XCTAssertNil(draft.sourceReference); XCTAssertNil(draft.servingDefinition)
        var manual = FoodDraftNutritionInput(basis: nil, portion: "50", nutrientText: [.energy: "25"],
            source: .manual, sourceReference: nil, servingDefinition: nil)
        manual.chooseBasis(.per100g)
        XCTAssertEqual(manual.nutrientText[.energy], "25")
        manual.chooseBasis(nil)
        XCTAssertTrue(manual.nutrientText.isEmpty)
    }

    func testReviewNonzeroUnderflowNeverBecomesKnownZero() throws {
        XCTAssertNil(FoodNumeric.parse("1e-999"))
        XCTAssertNil(FoodNumeric.parse("1e-325"))
        XCTAssertEqual(FoodNumeric.parse("0e-999"), 0)
        XCTAssertEqual(FoodNumeric.parse("5e-324"), Double.leastNonzeroMagnitude)
        XCTAssertNil(FoodBasis.per100g.multiplier(amount: Double.leastNonzeroMagnitude))
        let positive = FoodNutrients(values: ["energy": Double.leastNonzeroMagnitude])
        XCTAssertNil(positive.scaled(basis: .per100g, amount: 1))
        XCTAssertNil(FoodNumeric.safeDivide(Double.leastNonzeroMagnitude, by: 4.184))
        XCTAssertEqual(FoodNutrients(values: ["energy": 0]).scaled(basis: .per100g, amount: 1)?[.energy], 0)
        XCTAssertThrowsError(try JSONDecoder().decode(Double.self, from: Data("1e-999".utf8)))
        let fixture = Data(#"{"status":"success","product":{"code":"3017620422003","nutrition":{"input_sets":[{"source":"packaging","preparation":"as_sold","per":"100g","nutrients":{"energy-kj":{"value":5e-324,"unit":"kJ"},"proteins":{"value":1e-999,"unit":"g"},"fat":{"value":0,"unit":"g"}}}]}}}"#.utf8)
        let option = try XCTUnwrap(FoodBarcodeLookup.decode(fixture, requestedBarcode: exampleBarcode).options.first)
        XCTAssertNil(option.nutrients[.energy]); XCTAssertNil(option.nutrients[.protein])
        XCTAssertEqual(option.nutrients[.fat], 0)
    }

    func testOverLimitRecognitionCannotPopulateAutomaticNutritionDraft() throws {
        let valid = ["Nutrition per 100g", "Energy 115 kcal", "Protein 0 g"]
        let atLineLimit = valid + Array(repeating: "Ingredient information", count: 117)
        XCTAssertEqual(atLineLimit.count, 120)
        let admitted = FoodLabelParser.parse(atLineLimit)
        XCTAssertFalse(admitted.inputLimitExceeded)
        XCTAssertEqual(admitted.basis, .per100g)
        XCTAssertEqual(admitted.nutrients[.energy], 115)
        XCTAssertEqual(admitted.nutrients[.protein], 0)
        XCTAssertNil(admitted.nutrients[.fat])

        let competing = atLineLimit + ["Per serving 25 g", "Energy 25 kcal"]
        let exactlyOneExtra = atLineLimit + ["Ingredient information"]
        let longHeader = "Nutrition per 100g"
        let exactlyLongEnough = longHeader + String(repeating: " ", count: 300 - longHeader.count)
        let atCharacterLimit = FoodLabelParser.parse([exactlyLongEnough, "Energy 115 kcal", "Protein 0 g"])
        XCTAssertFalse(atCharacterLimit.inputLimitExceeded)
        XCTAssertEqual(atCharacterLimit.basis, .per100g)
        XCTAssertEqual(atCharacterLimit.nutrients[.energy], 115)
        XCTAssertEqual(atCharacterLimit.nutrients[.protein], 0)
        let longCompeting = exactlyLongEnough + " per serving 25 g"
        let longNonHeader = String(repeating: "x", count: 301)
        let cases = [competing, exactlyOneExtra,
                     [longCompeting, "Energy 115 kcal", "Protein 0 g"],
                     [exactlyLongEnough + " ", "Energy 115 kcal", "Protein 0 g"],
                     valid + [longNonHeader]]
        func assertBlocked(_ result: FoodLabelResult, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(result.inputLimitExceeded, file: file, line: line)
            XCTAssertNil(result.basis, file: file, line: line)
            XCTAssertFalse(result.nutrients.isValid, file: file, line: line)
            XCTAssertTrue(result.nutrients.values.isEmpty, file: file, line: line)
            XCTAssertNil(result.nutrients[.energy], file: file, line: line)
            XCTAssertNil(result.nutrients[.protein], file: file, line: line)
            XCTAssertNil(result.servingDefinition, file: file, line: line)
        }
        for lines in cases {
            assertBlocked(FoodLabelParser.parse(lines))
            let preview = FoodLabelParser.boundedInput(lines)
            XCTAssertTrue(preview.limitExceeded)
            XCTAssertLessThanOrEqual(preview.lines.count, 120)
            XCTAssertTrue(preview.lines.allSatisfy { $0.count <= 300 })
            assertBlocked(FoodLabelParser.parse(preview))
        }
        // Scanner truncation took place before topCandidates supplied the
        // actual strings. The bounded observations look entirely legitimate.
        let scannerPreview = FoodLabelParser.boundedInput(valid, sourceWasTruncated: true)
        XCTAssertEqual(scannerPreview.lines, valid)
        assertBlocked(FoodLabelParser.parse(scannerPreview))
        XCTAssertFalse(FoodLabelParser.parse(valid).inputLimitExceeded)
    }

}
