import Foundation

/// Intake estimates, independent of band-derived energy expenditure.
enum FoodNutrient: String, Codable, CaseIterable, Sendable {
    case energy, protein, carbohydrates, fat, fiber, sugars, sodium
    var title: String {
        switch self {
        case .energy: return "Calories"
        case .protein: return "Protein"
        case .carbohydrates: return "Carbs"
        case .fat: return "Fat"
        case .fiber: return "Fiber"
        case .sugars: return "Total sugars"
        case .sodium: return "Sodium"
        }
    }
    var unit: String { self == .energy ? "kcal" : self == .sodium ? "mg" : "g" }
}

enum FoodBasis: String, Codable, CaseIterable, Identifiable, Sendable {
    case per100g, per100ml, perServing
    var id: String { rawValue }
    var title: String {
        switch self {
        case .per100g: return "Per 100 g"
        case .per100ml: return "Per 100 mL"
        case .perServing: return "Per labeled serving / pack"
        }
    }
    var portionUnit: String {
        switch self {
        case .per100g: return "g"
        case .per100ml: return "mL"
        case .perServing: return "label portions"
        }
    }
    func multiplier(amount: Double) -> Double? {
        guard amount.isFinite, amount > 0,
              amount <= (self == .perServing ? 1_000 : 100_000) else { return nil }
        let factor = self == .perServing ? amount : amount / 100
        return factor.isFinite && factor > 0 ? factor : nil
    }
}

/// One label portion is not a universal mass or volume. Retain its original
/// explicit quantity/unit and distinguish a serving from an entire pack.
/// An unquantified printed label can be counted by the user, but an OFF
/// serving candidate must carry a known quantity/unit.
struct FoodServingDefinition: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable { case serving, pack }
    enum Unit: String, Codable, Hashable, Sendable {
        case g, kg, ml, l
        var title: String { self == .ml ? "mL" : self == .l ? "L" : rawValue }
    }
    let kind: Kind
    let quantity: Double?
    let unit: Unit?

    var isValid: Bool {
        switch (quantity, unit) {
        case (nil, nil): return true
        case let (quantity?, unit?):
            // Bound mass or volume independently; never convert dimensions.
            let maximum = (unit == .kg || unit == .l) ? 100 : 100_000
            return quantity.isFinite && quantity > 0 && quantity <= Double(maximum)
        default: return false
        }
    }
    var isQuantified: Bool { isValid && quantity != nil && unit != nil }
    var title: String {
        let label = "1 " + kind.rawValue
        guard let quantity, let unit, isQuantified else { return label + " (size not specified)" }
        return label + " = " + FoodNumeric.display(quantity) + " " + unit.title
    }
}

/// Unknown values remain missing. A measured/labeled zero is not missing.
struct FoodNutrients: Codable, Equatable, Sendable {
    var values: [String: Double] = [:]
    subscript(_ nutrient: FoodNutrient) -> Double? {
        get { values[nutrient.rawValue] }
        set { values[nutrient.rawValue] = newValue }
    }
    var isValid: Bool {
        !values.isEmpty && values.allSatisfy {
            FoodNutrient(rawValue: $0.key) != nil && $0.value.isFinite && $0.value >= 0 && $0.value <= 1_000_000
        }
    }
    func isValid(for basis: FoodBasis) -> Bool {
        guard isValid else { return false }
        // Grams per 100 g cannot individually exceed 100. Do not sum macro
        // categories: carbohydrate/fiber conventions differ between labels.
        return basis != .per100g || [.protein, .carbohydrates, .fat, .fiber, .sugars].allSatisfy {
            self[$0].map { $0 <= 100 } ?? true
        }
    }
    func scaled(basis: FoodBasis, amount: Double) -> FoodNutrients? {
        guard isValid(for: basis), let factor = basis.multiplier(amount: amount) else { return nil }
        var scaled: [String: Double] = [:]
        for (key, value) in values {
            guard let amount = FoodNumeric.safeScale(value, by: factor) else { return nil }
            scaled[key] = amount
        }
        return FoodNutrients(values: scaled)
    }
}

enum FoodNumeric {
    /// Accept a standard decimal point or an unambiguous decimal comma.
    /// Never interpret a grouping separator or OCR inequality as an exact amount.
    static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 24,
              trimmed.range(of: #"^[0-9]+(?:[.,][0-9]+)?(?:[eE][+-]?[0-9]{1,3})?$"#, options: .regularExpression) != nil else { return nil }
        if let comma = trimmed.firstIndex(of: ","),
           trimmed[trimmed.index(after: comma)...].prefix(while: { $0.isNumber }).count == 3 {
            return nil // e.g. 1,000 could mean one or one thousand.
        }
        guard let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return nil }
        // Double's string parser can underflow a positive number to 0. That
        // would falsely turn an observed nonzero nutrient into known zero.
        let mantissa = trimmed.prefix { $0 != "e" && $0 != "E" }
        guard value != 0 || !mantissa.contains(where: { "123456789".contains($0) }) else { return nil }
        return value
    }
    static func safeScale(_ value: Double, by factor: Double) -> Double? {
        guard value.isFinite, value >= 0, factor.isFinite, factor > 0 else { return nil }
        let result = value * factor
        return result.isFinite && (value == 0 || result > 0) ? result : nil
    }
    static func safeDivide(_ value: Double, by divisor: Double) -> Double? {
        guard value.isFinite, value >= 0, divisor.isFinite, divisor > 0 else { return nil }
        let result = value / divisor
        return result.isFinite && (value == 0 || result > 0) ? result : nil
    }
    static func display(_ value: Double) -> String {
        // POSIX decimal point is accepted by parse in every UI locale;
        // no grouping separators or binary floating-point tail.
        // Preserve all meaningful input through round-trip, avoid rounding
        // very small nonzero nutrients into a false measured zero.
        String(value)
    }
}

enum FoodSource: String, Codable, CaseIterable, Sendable {
    case manual, label, openFoodFacts, usdaReference
    var title: String {
        switch self {
        case .manual: return "Manually entered estimate"
        case .label: return "Label, reviewed by you"
        case .openFoodFacts: return "Open Food Facts, reviewed by you"
        case .usdaReference: return "USDA reference estimate"
        }
    }
}

/// A manual basis change never reinterprets existing label or reference values.
struct FoodDraftNutritionInput: Equatable {
    var basis: FoodBasis?
    var portion: String
    var nutrientText: [FoodNutrient: String]
    var source: FoodSource
    var sourceReference: String?
    var servingDefinition: FoodServingDefinition?

    mutating func chooseBasis(_ choice: FoodBasis?) {
        if basis != nil && basis != choice {
            portion = ""; nutrientText = [:]
            source = .manual; sourceReference = nil; servingDefinition = nil
        }
        basis = choice
    }
}

struct FoodDiaryEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let eatenAt: Date
    let name: String
    let basis: FoodBasis
    let amount: Double
    let nutrients: FoodNutrients
    let source: FoodSource
    /// A GTIN or FDC identifier, not an image, raw OCR or user/device identifier.
    let sourceReference: String?
    /// Optional for manual/printed counts; quantified for OFF serving values.
    /// Stored with the entry so export, correction or relaunch cannot
    /// reinterpret a 50 mL serving as a 1 L serving.
    let servingDefinition: FoodServingDefinition?

    init(id: UUID, eatenAt: Date, name: String, basis: FoodBasis, amount: Double,
         nutrients: FoodNutrients, source: FoodSource, sourceReference: String?,
         servingDefinition: FoodServingDefinition? = nil) {
        self.id = id; self.eatenAt = eatenAt; self.name = name; self.basis = basis
        self.amount = amount; self.nutrients = nutrients; self.source = source
        self.sourceReference = sourceReference; self.servingDefinition = servingDefinition
    }

    var consumed: FoodNutrients? { nutrients.scaled(basis: basis, amount: amount) }
    var isValid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let stamp = eatenAt.timeIntervalSince1970
        guard !trimmed.isEmpty, trimmed.count <= 200, stamp.isFinite, stamp >= 0,
              stamp < 32_503_680_000, consumed != nil,
              (sourceReference?.count ?? 0) <= 32,
              servingDefinition?.isValid != false,
              basis == .perServing || servingDefinition == nil else { return false }
        switch source {
        case .openFoodFacts:
            guard let ref = sourceReference, FoodBarcode.valid(ref) != nil,
                  basis != .perServing || (servingDefinition?.isQuantified == true && servingDefinition?.kind == .serving) else { return false }
        case .usdaReference:
            guard basis == .per100g, let ref = sourceReference, ref.count <= 12,
                  !ref.isEmpty, ref.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        case .manual, .label:
            guard sourceReference == nil else { return false }
        }
        return true
    }
}

struct FoodDailyTotal: Equatable {
    let knownTotal: Double?
    let knownEntries: Int
    let totalEntries: Int
    static func calculate(_ nutrient: FoodNutrient, entries: [FoodDiaryEntry]) -> Self {
        let known = entries.compactMap { $0.consumed?[nutrient] }
        return Self(knownTotal: known.isEmpty ? nil : known.reduce(0, +),
                    knownEntries: known.count, totalEntries: entries.count)
    }
}

enum FoodBarcode {
    /// GTIN-8, UPC-A, EAN-13, GTIN-14. Preserve leading zeros.
    /// UPC-E is not an EAN-8 and is not accepted from the camera symbologies.
    static func valid(_ text: String) -> String? {
        let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(code.utf8)
        guard [8, 12, 13, 14].contains(bytes.count), bytes.allSatisfy({ (48...57).contains($0) }),
              bytes.contains(where: { $0 != 48 }), let last = bytes.last else { return nil }
        let sum = bytes.dropLast().reversed().enumerated().reduce(0) {
            $0 + (Int($1.element) - 48) * ($1.offset.isMultiple(of: 2) ? 3 : 1)
        }
        return (10 - sum % 10) % 10 == Int(last) - 48 ? code : nil
    }
    static func same(_ lhs: String, _ rhs: String) -> Bool {
        guard let a = valid(lhs), let b = valid(rhs) else { return false }
        return a.drop(while: { $0 == "0" }) == b.drop(while: { $0 == "0" })
    }
}

struct FoodLabelResult: Equatable, Sendable {
    let basis: FoodBasis?
    let nutrients: FoodNutrients
    let ambiguous: Set<FoodNutrient>
    let multipleBases: Bool
    let servingDefinition: FoodServingDefinition?
    let ambiguousPreparation: Bool
    let inputLimitExceeded: Bool
}

/// Conservative single-column OCR parser. Missing units, mixed columns, %RDA,
/// inequalities, broken rows or conflicts are left for the user to correct.
enum FoodLabelParser {
    private static let patterns: [(FoodNutrient, String)] = [
        (.energy, #"^(?:energy(?: value)?|calories)\b"#),
        (.protein, #"^proteins?\b"#),
        (.carbohydrates, #"^(?:total\s+)?carbohydrates?\b"#),
        (.fat, #"^(?:total\s+)?fat\b"#),
        (.fiber, #"^(?:dietary\s+|total\s+)?fib(?:er|re)\b"#),
        (.sugars, #"^(?:total\s+)?sugars?\b"#),
        (.sodium, #"^sodium\b"#)
    ]

    private enum Header: Hashable {
        case mass, volume, portion(FoodServingDefinition)
        var basis: FoodBasis {
            switch self {
            case .mass: return .per100g
            case .volume: return .per100ml
            case .portion: return .perServing
            }
        }
        var serving: FoodServingDefinition? {
            if case .portion(let definition) = self { return definition }
            return nil
        }
    }

    static let maximumLines = 120
    static let maximumCharactersPerLine = 300

    /// Keep a bounded preview, but never treat a clipped OCR input as a
    /// complete label: the omitted portion can contain another nutrition basis.
    struct BoundedInput {
        let lines: [String]
        let limitExceeded: Bool

        fileprivate init(lines: [String], limitExceeded: Bool) {
            self.lines = lines
            self.limitExceeded = limitExceeded
        }
    }

    static func boundedInput(_ lines: [String], sourceWasTruncated: Bool = false) -> BoundedInput {
        var limitExceeded = sourceWasTruncated || lines.count > maximumLines
        let preview = lines.prefix(maximumLines).map { line in
            let bounded = line.prefix(maximumCharactersPerLine + 1)
            if bounded.count > maximumCharactersPerLine { limitExceeded = true }
            return String(bounded.prefix(maximumCharactersPerLine))
        }
        return BoundedInput(lines: preview, limitExceeded: limitExceeded)
    }

    static func parse(_ lines: [String]) -> FoodLabelResult {
        parse(boundedInput(lines))
    }

    static func parse(_ input: BoundedInput) -> FoodLabelResult {
        guard !input.limitExceeded else {
            return FoodLabelResult(basis: nil, nutrients: .init(), ambiguous: [],
                                   multipleBases: false, servingDefinition: nil,
                                   ambiguousPreparation: false, inputLimitExceeded: true)
        }
        let normalized = input.lines.map {
            $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var headers: Set<Header> = []
        var headerCount = 0
        var invalidHeader = false
        var ambiguousPreparation = false
        // Capture repeated headers, including more than one on the same line.
        // A pack and a serving (or differing quantities) must not collapse
        // just because both ultimately count label portions.
        let portionPattern = #"\bper\s*(serving|serve|(?:single\s+consumption\s+)?pack)\b(?:\s*[:(]?\s*([0-9]+(?:[.,][0-9]+)?)\s*(kg|g|ml|l)\b\s*\)?)?"#
        let quantityPackPattern = #"\bper\s*([0-9]+(?:[.,][0-9]+)?)\s*(kg|g|ml|l)\s*(?:single\s+consumption\s+)?pack\b"#
        guard let portionRegex = try? NSRegularExpression(pattern: portionPattern),
              let quantityPackRegex = try? NSRegularExpression(pattern: quantityPackPattern),
              let massRegex = try? NSRegularExpression(pattern: #"\bper\s*100\s*g(?:rams?)?\b"#),
              let volumeRegex = try? NSRegularExpression(pattern: #"\bper\s*100\s*ml\b"#) else {
            return FoodLabelResult(basis: nil, nutrients: .init(), ambiguous: [],
                                   multipleBases: true, servingDefinition: nil, ambiguousPreparation: false,
                                   inputLimitExceeded: false)
        }
        for line in normalized {
            // Only a clearly labeled RDA/DV percentage heading may be ignored.
            // A real Per Serving amount column adjacent to %RDA is ambiguous.
            let headerLine = line.replacingOccurrences(
                of: #"(?:\s*[/|&]\s*)?%\s*(?:rda|dv)\b(?:\s*per\s*(?:serving|serve|pack)\b)?(?:\s*[/|&]\s*)?"#,
                with: " ", options: .regularExpression)
            let range = NSRange(headerLine.startIndex..., in: headerLine)
            let massMatches = massRegex.matches(in: headerLine, range: range)
            let volumeMatches = volumeRegex.matches(in: headerLine, range: range)
            let portionMatches = portionRegex.matches(in: headerLine, range: range)
            let quantityPackMatches = quantityPackRegex.matches(in: headerLine, range: range)
            let matches = massMatches + volumeMatches + portionMatches + quantityPackMatches
            // OCR has no reliable column association. A single recognized
            // regex match is not enough: a second amount or alternative may
            // omit "per" (e.g. Per 100 g / 100 mL, or Per serving 30 g ± 5 g).
            // Beyond the exact recognized heading, permit only unambiguous
            // descriptive decoration. Any other suffix/prefix requires manual
            // entry rather than borrowing the first recognized quantity.
            if matches.count == 1, let only = matches.first,
               let match = Range(only.range, in: headerLine) {
                let decoration = (String(headerLine[..<match.lowerBound]) + " " +
                    String(headerLine[match.upperBound...])).replacingOccurrences(
                        of: #"\b(?:nutrition(?:al)?(?:\s+(?:information|facts|declaration|values?))?|amounts?|values?|as\s+sold|each)\b"#,
                        with: " ", options: .regularExpression)
                if decoration.range(of: #"^[\s():.]*$"#, options: .regularExpression) == nil {
                    invalidHeader = true
                }
            }
            if !massMatches.isEmpty { headers.insert(.mass); headerCount += massMatches.count }
            if !volumeMatches.isEmpty { headers.insert(.volume); headerCount += volumeMatches.count }
            if headerLine.range(of: #"\bper\s*100\s*(?:g|ml)\s*(?:/|\||&|and)\s*(?:per\s*)?(?:serving|serve|pack)\b"#,
                                options: .regularExpression) != nil ||
                headerLine.range(of: #"\bper\s*(?:serving|serve|pack)\s*(?:/|\||&|and)\s*(?:per\s*)?100\s*(?:g|ml)\b"#,
                                 options: .regularExpression) != nil {
                invalidHeader = true
            }
            // A dry/as-sold versus prepared column can use the same per-100
            // basis. Do not infer which recipe/column an OCR value came from.
            if headerLine.range(of: #"\b(?:as\s+prepared|when\s+prepared|after\s+preparation|prepared\s+(?:product|food)|as\s+consumed)\b"#,
                                options: .regularExpression) != nil ||
                (headerLine.contains("per") && headerLine.range(of: #"\bprepared\b"#, options: .regularExpression) != nil) ||
                headerLine == "prepared" {
                ambiguousPreparation = true
            }
            func capture(_ m: NSTextCheckingResult, _ i: Int) -> String? {
                Range(m.range(at: i), in: headerLine).map { String(headerLine[$0]) }
            }
            func add(_ kind: FoodServingDefinition.Kind, quantity: String?, unit: String?) {
                let definition = FoodServingDefinition(kind: kind,
                    quantity: quantity.flatMap(FoodNumeric.parse),
                    unit: unit.flatMap(FoodServingDefinition.Unit.init(rawValue:)))
                guard definition.isValid, quantity == nil || definition.isQuantified else {
                    invalidHeader = true; return
                }
                headers.insert(.portion(definition)); headerCount += 1
            }
            for m in portionMatches {
                let kind: FoodServingDefinition.Kind = capture(m, 1)?.contains("pack") == true ? .pack : .serving
                let quantity = capture(m, 2)
                // Do not treat a visibly stated unsupported quantity/unit
                // (e.g. per serving 30 oz) as a safe unquantified header.
                if quantity == nil, let match = Range(m.range, in: headerLine),
                   headerLine[match.upperBound...].range(of: #"^\s*[:(]?\s*[+-]?(?:[0-9]|\.[0-9])"#, options: .regularExpression) != nil {
                    invalidHeader = true
                }
                add(kind, quantity: quantity, unit: capture(m, 3))
            }
            for m in quantityPackMatches {
                add(.pack, quantity: capture(m, 1), unit: capture(m, 2))
            }
        }
        guard headers.count == 1, headerCount == 1, !invalidHeader, !ambiguousPreparation, let header = headers.first else {
            return FoodLabelResult(basis: nil, nutrients: .init(), ambiguous: [],
                multipleBases: headers.count > 1 || headerCount > 1 || invalidHeader, servingDefinition: nil,
                ambiguousPreparation: ambiguousPreparation, inputLimitExceeded: false)
        }
        let basis = header.basis
        var values = FoodNutrients()
        var ambiguous: Set<FoodNutrient> = []
        for line in normalized {
            for (nutrient, pattern) in patterns {
                guard let match = line.range(of: pattern, options: .regularExpression) else { continue }
                let tail = String(line[match.upperBound...])
                guard let amount = parseTail(tail, nutrient: nutrient),
                      !ambiguous.contains(nutrient) else {
                    ambiguous.insert(nutrient); values[nutrient] = nil; break
                }
                if let previous = values[nutrient], previous != amount {
                    ambiguous.insert(nutrient); values[nutrient] = nil
                } else {
                    var one = FoodNutrients()
                    one[nutrient] = amount
                    if one.isValid(for: basis) { values[nutrient] = amount }
                    else { ambiguous.insert(nutrient); values[nutrient] = nil }
                }
                break
            }
        }
        return FoodLabelResult(basis: basis, nutrients: values, ambiguous: ambiguous,
                               multipleBases: false, servingDefinition: header.serving,
                               ambiguousPreparation: false, inputLimitExceeded: false)
    }

    private static func parseTail(_ raw: String, nutrient: FoodNutrient) -> Double? {
        var tail = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A clearly labeled trailing percentage column is not a nutrient amount.
        tail = tail.replacingOccurrences(of: #"\s+[0-9]+(?:[.,][0-9]+)?\s*%\s*(?:rda|dv)?$"#,
                                         with: "", options: .regularExpression)
        let allowed = nutrient == .energy ? "kcal|kj" : nutrient == .sodium ? "mg|g" : "g"
        let number = #"([0-9]+(?:[.,][0-9]+)?)"#
        // Allow either “12 g” or “(g): 12”. Anything else is ambiguous.
        let after = #"^\s*[:=]?\s*"# + number + #"\s*("# + allowed + #")\s*$"#
        let before = #"^\s*\(?"# + "(" + allowed + ")" + #"\)?\s*[:=]?\s*"# + number + #"\s*$"#
        var value: Double?
        var unit: String?
        for (pattern, valueIndex, unitIndex) in [(after, 1, 2), (before, 2, 1)] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)),
                  let v = Range(m.range(at: valueIndex), in: tail),
                  let u = Range(m.range(at: unitIndex), in: tail) else { continue }
            value = FoodNumeric.parse(String(tail[v])); unit = String(tail[u]); break
        }
        guard let value, let unit else { return nil }
        if nutrient == .energy && unit == "kj" { return FoodNumeric.safeDivide(value, by: 4.184) }
        if nutrient == .sodium && unit == "g" { return FoodNumeric.safeScale(value, by: 1_000) }
        return value
    }
}

struct FoodReference: Identifiable, Sendable {
    let id: String
    let name: String
    let description: String
    let nutrients: FoodNutrients
}
