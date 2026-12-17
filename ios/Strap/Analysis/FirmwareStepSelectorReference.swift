import Foundation

/// Independent arithmetic for the pinned 50.41 reference step selector.
/// No embedded weights, inferred score, physical step validity or sport class.
enum FirmwareStepSelectorReference {
    static let modelShape = [51, 32, 32, 1]
    struct Selection: Equatable {
        let smoothedScore: Float
        let firstBranch: Bool
        let counter: UInt16
    }

    /// Supply an already gated raw score, or the cached score on the hold path.
    static func select(previousCounter: UInt16, firstCount: UInt16, secondCount: UInt16,
                       previousSmoothed: Float, rawScore: Float? = nil,
                       heldScore: Float? = nil) -> Selection? {
        guard (rawScore == nil) != (heldScore == nil),
              let supplied = rawScore ?? heldScore,
              previousSmoothed.isFinite, (0...1).contains(previousSmoothed),
              supplied.isFinite, (0...1).contains(supplied) else { return nil }
        let smoothed: Float
        let score: Float
        if let rawScore {
            let alpha: Float = 0.7
            smoothed = ((1 - alpha) * rawScore).addingProduct(alpha, previousSmoothed)
            score = smoothed
        } else {
            smoothed = previousSmoothed
            score = supplied
        }
        let first = score > Float(0.24)
        return Selection(smoothedScore: smoothed, firstBranch: first,
                         counter: previousCounter &+ (first ? firstCount : secondCount))
    }
}

/// R18 writer-route evidence only, not a step total or freshness/quality gate.
struct FirmwareStepWireReference: Equatable, Codable {
    let selected: UInt16
    let alternate: UInt16
    let flag: UInt8
    let cadenceWord: UInt16?
    let gait: UInt8?

    var contextCounter: UInt16? {
        if flag == 16 { return alternate }
        return flag == 0 && alternate == 0 ? selected : nil
    }
    var modelCounter: UInt16? { flag == 16 ? selected : nil }
    var layoutMatches: Bool? {
        guard [0, 16].contains(flag), flag != 0 || alternate == 0 else { return false }
        if let cadenceWord, cadenceWord > 255 { return false }
        if let gait, ![0, 1, 2, 255].contains(gait) { return false }
        guard cadenceWord != nil, gait != nil else { return nil }
        return true
    }

    static func readVerifiedInner(_ inner: [UInt8]) -> Self? {
        guard inner.count == 112, inner[0] == 47, inner[1] == 18 else { return nil }
        func word(_ i: Int) -> UInt16 { UInt16(inner[i]) | UInt16(inner[i + 1]) << 8 }
        return Self(selected: word(49), alternate: word(53), flag: inner[56],
                    cadenceWord: word(51), gait: inner[55])
    }

    /// Retained samples omit cadence high byte 52. Do not fabricate it.
    static func read(_ sample: V18Sample) -> Self? {
        guard let aux = sample.auxiliaryDiagnostics,
              let selected = sample.stepCounter.flatMap({ UInt16(exactly: $0) }),
              let alternate = aux.alternateStepCounterRaw.flatMap({ UInt16(exactly: $0) }),
              let flag = aux.stepOverrideRaw.flatMap({ UInt8(exactly: $0) }) else { return nil }
        return Self(selected: selected, alternate: alternate, flag: flag,
                    cadenceWord: nil, gait: sample.activityClass.flatMap { UInt8(exactly: $0) })
    }

    var diagnosticSummary: String {
        let mode = flag == 16 ? "model override" : flag == 0 ? "context route" : "unknown route"
        return "R18 reference: \(mode) · selected \(selected) · alternate \(alternate) · flag \(flag)" +
            (layoutMatches == false ? " · layout differs" : "")
    }
}
