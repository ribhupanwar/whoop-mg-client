import Foundation

/// Arithmetic reference for pinned firmware 50.41.1.0, not model inference.
/// Inputs must be explicitly supplied processed values and prior state.
enum FirmwareMotionPredictorReference {
    struct Update: Equatable {
        let coefficients: [Float]
        let history: [Float]
        let residualEnergy: Float
        let iterations: Int
    }

    private static func dot(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(Float(0)) { $0.addingProduct($1.0, $1.1) }
    }

    /// 0x68124 / 0x67f98: pre-update residual energy and bounded
    /// conjugate-gradient coefficient correction, with zero regularization.
    /// Nonfinite arithmetic is refused, not modeled as a firmware FP fault.
    static func update(history: [Float], coefficients: [Float], samples: [Float]) -> Update? {
        guard history.count == 15, coefficients.count == 15, samples.count == 25,
              (history + coefficients + samples).allSatisfy({ $0.isFinite }) else { return nil }
        let x = history + samples
        let rows = (0..<25).map { Array(x[$0..<($0 + 15)]) }
        let cols = (0..<15).map { Array(x[$0..<($0 + 25)]) }
        let errors = zip(samples, rows).map { $0.0 - dot($0.1, coefficients) }
        let energy = dot(errors, errors)
        var residual = cols.map { dot($0, errors) }
        var direction = residual
        var delta = [Float](repeating: 0, count: 15)
        var norm = dot(residual, residual)
        let epsilon = Float(bitPattern: 0x2edbe6ff)
        var iterations = 0
        guard energy.isFinite, norm.isFinite else { return nil }
        for _ in 0..<5 {
            let projected = rows.map { dot($0, direction) }
            let normal = cols.map { dot($0, projected) }
            let denominator = dot(direction, normal)
            guard denominator.isFinite, denominator >= 0 else { return nil }
            if denominator < epsilon { break }
            let alpha = norm / denominator
            delta = zip(delta, direction).map { $0.0.addingProduct(alpha, $0.1) }
            residual = zip(residual, normal).map { $0.0.addingProduct(-alpha, $0.1) }
            let nextNorm = dot(residual, residual)
            iterations += 1
            guard nextNorm.isFinite, delta.allSatisfy({ $0.isFinite }) else { return nil }
            if nextNorm < epsilon { break }
            guard norm > 0 else { return nil }
            let beta = nextNorm / norm
            direction = zip(direction, residual).map { beta * $0.0 + $0.1 }
            norm = nextNorm
        }
        let result = zip(coefficients, delta).map { $0.0 + $0.1 }
        guard result.allSatisfy({ $0.isFinite }) else { return nil }
        return Update(coefficients: result, history: Array(x.suffix(15)),
                      residualEnergy: energy, iterations: iterations)
    }

    /// 51 feature slots; caller supplies accumulated processed-axis energies.
    static func featureVector(axes: [Update], axisEnergy: [Float]) -> [Float]? {
        guard axes.count == 3, axisEnergy.count == 3,
              axes.allSatisfy({ $0.coefficients.count == 15 }),
              (axisEnergy + axes.map(\.residualEnergy)).allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        let values = axes.flatMap(\.coefficients) + axisEnergy + axes.map(\.residualEnergy)
        return values.allSatisfy({ $0.isFinite }) ? values : nil
    }
}
