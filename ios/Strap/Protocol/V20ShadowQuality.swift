/// One-frame research-only R20 shape and observational-signature assessment.
/// Never use this for archive, transfer, pulse, respiratory or score admission.
struct V20ShadowQuality: Equatable, Codable {
    enum TailProvenance: String, Codable {
        case observedZeroTail = "observed_zero_tail"
        case unverifiedNonzeroTail = "unverified_nonzero_tail"
    }

    let tailProvenance: TailProvenance
    let structurallyClean25Hz: Bool
    let observedTailCompatibleClean25Hz: Bool
    let cleanDrivenBlocks: Int
    let cleanDrivenSlots: Int
    let uniqueCleanObservationalSignatures: Int

    /// Exact metadata and sample-value identity within a single decoded frame.
    /// Neither equality nor inequality proves a particular physical acquisition
    /// phase, unique detector path or an independent physiological measurement.
    private struct ObservationalSignature: Hashable {
        let afe: UInt8
        let collection: UInt8
        let flags: UInt8
        let writerFallback: Bool?
        let sourceA: UInt8
        let driveA: UInt16
        let sourceB: UInt8
        let driveB: UInt16
        let detectorSelector: UInt8
        let detectorRange: UInt32
        let detectorOffset: Int16
        let samples: [Int32]
    }

    static func assess(_ record: Gen5V20Record) -> Self {
        var quality = Gen5V20DrainQuality()
        quality.record(record)
        let tail: TailProvenance = record.padding == 0 ? .observedZeroTail : .unverifiedNonzeroTail

        var blocks = 0
        var slots = 0
        var signatures = Set<ObservationalSignature>()
        if record.sampleRateHz == 25, record.blocks.count == Gen5V20Record.numBlocks {
            for (index, block) in record.blocks.enumerated() where !block.isDarkBlock {
                var hasCleanSlot = false
                for detector in [block.detectorA, block.detectorB] {
                    let samples = detector.samples.compactMap { $0 }
                    guard detector.samples.count == 25, samples.count == 25,
                          detector.saturatedSampleCount == 0, !detector.isFlatline else { continue }
                    hasCleanSlot = true
                    slots += 1
                    signatures.insert(ObservationalSignature(
                        afe: record.afePeripheral, collection: record.collectionConfiguration,
                        flags: block.flags,
                        writerFallback: record.referenceWriterFallbackRouteRaw(blockIndex: index),
                        sourceA: block.driveA == 0 ? 0 : block.sourceA, driveA: block.driveA,
                        sourceB: block.driveB == 0 ? 0 : block.sourceB, driveB: block.driveB,
                        detectorSelector: detector.selector, detectorRange: detector.range,
                        detectorOffset: detector.offset, samples: samples
                    ))
                }
                if hasCleanSlot { blocks += 1 }
            }
        }

        // Same per-frame structure and quality rules as the current feature
        // provider. Not an inter-frame conflict/coverage or burst claim.
        let structural = slots > 0 && (quality.validSampleFraction ?? 0) >= 0.9
            && quality.saturatedSamples == 0 && quality.flatlineSlots == 0
        return Self(tailProvenance: tail,
                    structurallyClean25Hz: structural,
                    observedTailCompatibleClean25Hz: structural && tail == .observedZeroTail,
                    cleanDrivenBlocks: blocks, cleanDrivenSlots: slots,
                    uniqueCleanObservationalSignatures: signatures.count)
    }
}
