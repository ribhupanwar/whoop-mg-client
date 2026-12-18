import Foundation
import XCTest
@testable import Strap

final class RawPipelineDiagnosticsTests: XCTestCase {
    func testDedicatedIMUCompatibilityEntryPointsShareReceiptLedger() throws {
        var diagnostics = RawPipelineDiagnostics()
        diagnostics.recordDedicatedIMUCandidate(packetType: 51, receivedAtUnix: 100)
        diagnostics.recordDedicatedIMUAccepted(packetType: 52, receivedAtUnix: 101)
        XCTAssertEqual(diagnostics.lastDedicatedIMUReceiptUnix, 101)
        let evidence = try XCTUnwrap(diagnostics.dedicatedIMUWireEvidence)
        XCTAssertEqual(evidence.type51.lastAcceptedPhoneUnix, 100)
        XCTAssertEqual(evidence.type52.lastAcceptedPhoneUnix, 101)
        XCTAssertEqual(diagnostics.decodedByRoute["type51_raw"], 1)
        XCTAssertEqual(diagnostics.decodedByRoute["type52_raw"], 1)
    }

    func testReferenceV21WriterEvidenceIsPassiveAndBackwardCompatible() throws {
        var diagnostics = RawPipelineDiagnostics()
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(diagnostics)) as? [String: Any])
        legacy.removeValue(forKey: "v21ReferenceWriterEvidence")
        XCTAssertNil(try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONSerialization.data(withJSONObject: legacy)).v21ReferenceWriterEvidence)

        var inner = [UInt8](repeating: 0, count: 1232)
        inner[0] = 0x2B; inner[1] = 21; inner[2] = 0x80
        inner[13] = 4; inner[14] = 100; inner[16] = 100; inner[18] = 3
        inner[620] = 100; inner[624] = 5; inner[625] = 2
        let characteristic = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        diagnostics.recordParsedInner(characteristicUUID: characteristic, inner: inner, wroteJSONL: false)
        inner[0] = 0x2F; inner[622] = 100
        diagnostics.recordParsedInner(characteristicUUID: characteristic, inner: inner, wroteJSONL: true)
        diagnostics.recordParsedInner(characteristicUUID: characteristic,
            inner: [0x31, 21, 0, 0], wroteJSONL: true)
        let comparison = try XCTUnwrap(diagnostics.v21ReferenceWriterEvidence)
        XCTAssertEqual(comparison.live.received, 1)
        XCTAssertEqual(comparison.live.zeroGyro, 1)
        XCTAssertEqual(comparison.live.optical25WithBoth100RateFields, 1)
        XCTAssertEqual(comparison.live.jsonlWriterAccepted, 0)
        XCTAssertEqual(comparison.history.received, 1)
        XCTAssertEqual(comparison.history.fullGyro, 1)
        XCTAssertEqual(comparison.history.jsonlWriterAccepted, 1)
        XCTAssertTrue(diagnostics.decodedByRoute.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONEncoder().encode(diagnostics)), diagnostics)
    }

    func testPassiveWireCoverageIsBackwardCompatibleAndSeparatesFailures() throws {
        var diagnostics = RawPipelineDiagnostics()
        let legacy = try JSONEncoder().encode(diagnostics)
        XCTAssertNil(try JSONDecoder().decode(RawPipelineDiagnostics.self, from: legacy).passiveWireCoverage)
        diagnostics.recordPassiveWireAdmission(byteCount: 42, admitted: true, reason: "admitted")
        diagnostics.recordPassiveWireAdmission(byteCount: 12, admitted: false, reason: "archive_quota")
        diagnostics.recordPassiveWireFlushFailure()
        let coverage = try XCTUnwrap(diagnostics.passiveWireCoverage)
        XCTAssertEqual(coverage.admittedChunks, 1)
        XCTAssertEqual(coverage.admittedBytes, 42)
        XCTAssertEqual(coverage.rejectedChunks, 1)
        XCTAssertEqual(coverage.rejectedBytes, 12)
        XCTAssertEqual(coverage.rejectedByReason["archive_quota"], 1)
        XCTAssertEqual(coverage.flushFailures, 1)
        XCTAssertTrue(diagnostics.decodedByRoute.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self,
                                                 from: JSONEncoder().encode(diagnostics)), diagnostics)
    }

    private func makeHistInner(version: UInt8, length: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        bytes[0] = BandPacket.historicalData
        bytes[1] = version
        bytes[2] = 0x80
        // recordIndex=1, unix=1795480000
        bytes[3] = 1
        let unix: UInt32 = 1_795_480_000
        bytes[7] = UInt8(truncatingIfNeeded: unix)
        bytes[8] = UInt8(truncatingIfNeeded: unix >> 8)
        bytes[9] = UInt8(truncatingIfNeeded: unix >> 16)
        bytes[10] = UInt8(truncatingIfNeeded: unix >> 24)
        return bytes
    }

    func testReferenceCounterSourceAndHoldBitRemainDiagnostic() throws {
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner[28] = 0x60
        inner[73] = 0xC0
        inner[49] = 12
        inner[53] = 99
        inner[56] = 0x10
        let active = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertEqual(active.hardwareStepCounterCandidate, 99)
        XCTAssertEqual(active.softwareStepCounterCandidate, 12)
        XCTAssertEqual(active.stepCounter, 12)
        XCTAssertEqual(active.irSourceSelected, false)
        XCTAssertEqual(active.alternateSourceHoldBit, true)
        XCTAssertEqual(active.qualityBit6Raw, 1)
        XCTAssertEqual(active.additionalStateRaw, 3)
        inner[56] = 0
        XCTAssertNil(V18Decoder.decode(inner)?.hardwareStepCounterCandidate)
        inner[53] = 0
        XCTAssertEqual(V18Decoder.decode(inner)?.hardwareStepCounterCandidate, 12)
        XCTAssertNil(V18Decoder.decode(inner)?.softwareStepCounterCandidate)
    }

    func testV18AuxiliaryFieldsRoundTripAndLegacyMissing() throws {
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner[24] = 7; inner[26] = 22; inner[27] = 33
        inner[30] = 0x34; inner[31] = 0x12; inner[32] = 0xC1
        inner[49] = 12; inner[53] = 0xFE; inner[54] = 0x12; inner[56] = 0x10
        inner[97] = 3; inner[98] = 77; inner[99] = 99
        inner[100] = 0x80; inner[101] = 0xF6
        let sample = try XCTUnwrap(V18Decoder.decode(inner))
        let extra = try XCTUnwrap(sample.auxiliaryDiagnostics)
        XCTAssertEqual(extra.rawByte(at: 24), 7)
        XCTAssertEqual(extra.rawByte(at: 26), 22)
        XCTAssertEqual(extra.rawByte(at: 27), 33)
        XCTAssertEqual(extra.packedRRRaw, 0x1234)
        XCTAssertEqual(extra.cardiacStatusRaw, 0xC1)
        XCTAssertEqual(extra.alternateStepCounterRaw, 0x12FE)
        XCTAssertEqual(extra.stepOverrideCandidate, true)
        XCTAssertEqual(extra.rawByte(at: 97), 3)
        XCTAssertEqual(extra.photodiodeMeanBRaw, 77)
        XCTAssertEqual(extra.photodiodeMeanARaw, 99)
        XCTAssertEqual(sample.stepCounter, 12)
        XCTAssertEqual(sample.psnrB, -128)
        XCTAssertNil(sample.availablePSNRB)
        XCTAssertEqual(sample.availablePSNRA, -10)
        let encoded = try JSONEncoder().encode(sample)
        XCTAssertEqual(try JSONDecoder().decode(V18Sample.self, from: encoded), sample)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "auxiliaryDiagnostics")
        let old = try JSONDecoder().decode(V18Sample.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.auxiliaryDiagnostics)
        XCTAssertEqual(old.heartRate, sample.heartRate)
        inner[56] = 0xFF
        XCTAssertNil(V18Decoder.decode(inner)?.auxiliaryDiagnostics?.stepOverrideCandidate)
        XCTAssertNil(V18Decoder.decode(Array(inner.prefix(109)))?.auxiliaryDiagnostics)
    }

    func testV18CorpusCorroboratedRelationshipsPreserveIndependentRawFields() throws {
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner[25] = 0x09
        inner[26] = 0xAB
        inner[27] = 0xD2 // raw word 0xD2AB: state 2, high bit set
        inner[73] = 0x29
        inner[24] = 0x40
        inner[28] = 0x30
        inner[56] = 0x10
        inner[53] = 9
        inner[100] = 128
        inner[101] = 128
        let sample = try XCTUnwrap(V18Decoder.decode(inner))
        let aux = try XCTUnwrap(sample.auxiliaryDiagnostics)
        XCTAssertEqual(aux.packedCardiacStateWordRaw, 0xD2AB)
        XCTAssertEqual(aux.mirroredBandStateRaw, 2)
        XCTAssertEqual(aux.unmappedCardiacWordLow13Raw, 0x12AB)
        XCTAssertEqual(aux.cardiacWordHighBitRaw, 1)
        XCTAssertEqual(aux.cardiacByte24Bit6Raw, 1)
        XCTAssertEqual(sample.cardiacContactBitCopyRaw, 1)
        XCTAssertEqual(sample.bandContactBitRaw, 1)
        XCTAssertEqual(sample.cardiacContactBitMatchesBand, true)
        XCTAssertEqual(sample.cardiacStateBitsMatchBand, true)
        XCTAssertEqual(sample.pairedOpticalBaselineZero, true)
        XCTAssertEqual(sample.pairedOpticalSentinel128, true)
        let encoded = try JSONEncoder().encode(sample)
        XCTAssertEqual(try JSONDecoder().decode(V18Sample.self, from: encoded), sample)

        var evidence = RawByteEvidence.V18RelationshipEvidence()
        evidence.observe(inner)

        // Contradictions are observable, not parser errors or state overrides.
        inner[73] = 0
        inner[56] = 0
        inner[28] = 0x10
        inner[98] = 1
        inner[101] = 20
        let contradictory = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertEqual(contradictory.heartRate, 70)
        XCTAssertEqual(contradictory.sleepState, 0)
        XCTAssertEqual(contradictory.cardiacStateBitsMatchBand, false)
        XCTAssertEqual(contradictory.cardiacContactBitMatchesBand, false)
        XCTAssertEqual(contradictory.pairedOpticalBaselineZero, false)
        XCTAssertEqual(contradictory.pairedOpticalSentinel128, false)
        XCTAssertNil(contradictory.hardwareStepCounterCandidate)
        evidence.observe(inner)

        inner[56] = 0xFF
        inner[28] = 0x20
        inner[25] = 0
        evidence.observe(inner)
        let result = try XCTUnwrap(evidence.additional)
        XCTAssertEqual(result.frames, 3)
        XCTAssertEqual(result.bit25And73Bit0Matches, 2)
        XCTAssertEqual(result.bit25Bit3Set, 2)
        XCTAssertEqual(result.bit25Bit3Without73Bit3, 1)
        XCTAssertEqual(result.baselineBothZero, 1)
        XCTAssertEqual(result.baselineMixedZero, 2)
        XCTAssertEqual(result.amplitudeBoth128, 1)
        XCTAssertEqual(result.amplitudeMixed128, 2)
        XCTAssertEqual(result.stepOverrideActive, 1)
        XCTAssertEqual(result.stepOverrideInactive, 1)
        XCTAssertEqual(result.stepOverrideInactiveWithAlternate, 1)
        XCTAssertEqual(result.stepOverrideUnknown, 1)
        XCTAssertEqual(result.sourceSelectionAndHold, 1)
        XCTAssertEqual(result.sourceSelectionWithoutHold, 1)
        XCTAssertEqual(result.holdWithoutSourceSelection, 1)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(evidence)) as? [String: Any])
        legacy.removeValue(forKey: "additional")
        var old = try JSONDecoder().decode(RawByteEvidence.V18RelationshipEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.additional)
        XCTAssertEqual(old.frames, 3)
        old.observe(inner)
        XCTAssertEqual(old.frames, 4)
        XCTAssertEqual(old.additional?.frames, 1) // independent denominator
    }

    func testV18RelationshipEvidenceCountsMatchesAndContradictionsWithoutGating() throws {
        var evidence = RawByteEvidence()
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner[15] = 1
        inner[16] = 0xE8; inner[17] = 0x03 // 1000 ms
        inner[24] = 0x40; inner[28] = 0x40
        inner[27] = 0x60; inner[73] = 0x30
        inner[32] = 255
        inner[74] = 98
        inner[97] = 0
        inner[100] = 33; inner[101] = 34
        evidence.record(characteristic: "test", inner: inner)

        // Deliberate contradictory states, invalid declared count, optical sentinel.
        inner[24] = 0
        inner[27] = 0
        inner[15] = 5
        inner[32] = 42
        inner[97] = 1
        inner[100] = 0x80; inner[101] = 0x80
        // Even contradictory in-band candidates must be counted, not suppressed.
        evidence.record(characteristic: "test", inner: inner)
        XCTAssertEqual(V18Decoder.decode(inner)?.heartRate, 70)
        XCTAssertEqual(V18Decoder.decode(inner)?.spo2CandidatePct, 98)

        let layout = try XCTUnwrap(evidence.layouts["test|47|18|112"])
        let result = try XCTUnwrap(layout.v18Relationships)
        XCTAssertEqual(result.frames, 2)
        XCTAssertEqual(result.bit24And28Bit6Matches, 1)
        XCTAssertEqual(result.bit27And73StateGroupMatches, 1)
        XCTAssertEqual(result.byte32Equals255.framesWithValidDeclaredRR, 1)
        XCTAssertEqual(result.byte32Other.framesWithValidDeclaredRR, 0)
        XCTAssertEqual(result.byte97EqualsZero.framesWithAnyPSNRUnavailable, 0)
        XCTAssertEqual(result.byte97Nonzero.framesWithAnyPSNRUnavailable, 1)
        XCTAssertEqual(result.byte97Nonzero.framesWithBothPSNRUnavailable, 1)
        XCTAssertEqual(result.byte97Nonzero.framesWithInBandOxygenCandidate, 1)

        var otherRevision = inner
        otherRevision[1] = 22
        evidence.record(characteristic: "test", inner: otherRevision)
        evidence.record(characteristic: "test", inner: Array(inner.prefix(109)))
        XCTAssertNil(evidence.layouts["test|47|22|112"]?.v18Relationships)
        XCTAssertNil(evidence.layouts["test|47|18|109"]?.v18Relationships)

        let encoded = try JSONEncoder().encode(layout)
        XCTAssertEqual(try JSONDecoder().decode(RawByteEvidence.Layout.self, from: encoded), layout)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "v18Relationships")
        let old = try JSONDecoder().decode(RawByteEvidence.Layout.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.v18Relationships)
        XCTAssertEqual(old.framesSampled, 2)
    }

    func testFirmwareReferenceEvidenceFlowsThroughParsedInnerDiagnostics() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner[25] = 1
        inner[27] = 0x40
        inner[73] = 0x21
        inner[98] = 1
        inner[99] = 2
        inner[100] = 35
        inner[101] = 36
        let codes: [UInt8] = [0, 98, 93, 70, 100, 1, 2, 3, 4, 128, 188, 255]
        for code in codes {
            inner[74] = code
            diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        }
        inner[74] = 98
        inner[98] = 0
        inner[100] = 0x80
        inner[73] = 0x30
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let layout = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"])
        let reference = try XCTUnwrap(layout.v18FirmwareReference)
        XCTAssertEqual(reference.frames, 13)
        XCTAssertEqual(reference.sleepStateWordMatches, 12)
        XCTAssertEqual(reference.contactWordMatches, 12)
        XCTAssertEqual(reference.oxygenZero, 1)
        XCTAssertEqual(reference.oxygen98EstimateOrFallback, 2)
        XCTAssertEqual(reference.oxygen98WithEitherOpticalByteZero, 1)
        XCTAssertEqual(reference.oxygen98WithEitherPSNRUnavailable, 1)
        XCTAssertEqual(reference.oxygenOtherEstimateCodes, 3)
        XCTAssertEqual(reference.oxygenBelowRangeCode, 1)
        XCTAssertEqual(reference.oxygenAboveRangeCode, 2)
        XCTAssertEqual(reference.oxygenDiagnosticFlagCodes, 3)
        XCTAssertEqual(reference.oxygenDiagnosticBit7, 2)
        XCTAssertEqual(reference.oxygenOpaqueCodes, 1)
        // A comparison does not rewrite the existing accepted decoder value.
        XCTAssertEqual(V18Decoder.decode(inner)?.spo2CandidatePct, 98)

        diagnostics.recordParsedInner(characteristicUUID: "data", inner: Array(inner.dropLast()), wroteJSONL: true)
        inner[1] = 22
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        XCTAssertNil(diagnostics.byteEvidence?.layouts["data|47|18|111"]?.v18FirmwareReference)
        XCTAssertNil(diagnostics.byteEvidence?.layouts["data|47|22|112"]?.v18FirmwareReference)
    }

    func testFirmwareReferenceUsesExistingSampleBudgetAndLegacyExports() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        inner[74] = 98
        for _ in 0..<128 {
            diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        }
        let layout = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"])
        XCTAssertEqual(layout.framesSeen, 128)
        XCTAssertEqual(layout.framesSampled, 18)
        XCTAssertEqual(layout.v18FirmwareReference?.frames, 18)
        XCTAssertEqual(layout.v18FirmwareReference?.oxygen98EstimateOrFallback, 18)
        let encoded = try JSONEncoder().encode(layout)
        XCTAssertEqual(try JSONDecoder().decode(RawByteEvidence.Layout.self, from: encoded), layout)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "v18FirmwareReference")
        let decodedLegacy = try JSONDecoder().decode(RawByteEvidence.Layout.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decodedLegacy.v18FirmwareReference)
        XCTAssertEqual(decodedLegacy.framesSampled, 18)
        XCTAssertEqual(decodedLegacy.v18Relationships, layout.v18Relationships)
    }

    func testFirmwareReferenceZeroFillCountersPreserveDataAndLegacyDenominator() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        inner[74] = 98
        inner[98] = 77
        inner[101] = 35
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[75] = 7
        inner[111] = 128
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let layout = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"])
        let reference = try XCTUnwrap(layout.v18FirmwareReference)
        XCTAssertEqual(reference.zeroFill?.frames, 2)
        XCTAssertEqual(reference.zeroFill?.framesWithConflicts, 1)
        XCTAssertEqual(reference.zeroFill?.nonzeroCountsByOffset, [75: 1, 111: 1])
        XCTAssertEqual(V18Decoder.decode(inner)?.spo2CandidatePct, 98)
        XCTAssertEqual(V18Decoder.decode(inner)?.psnrA, 35)

        let encoded = try JSONEncoder().encode(reference)
        XCTAssertEqual(try JSONDecoder().decode(V18FirmwareReferenceEvidence.self, from: encoded), reference)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "zeroFill")
        var restored = try JSONDecoder().decode(V18FirmwareReferenceEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.zeroFill)
        XCTAssertEqual(restored.frames, 2)
        restored.observe(inner)
        XCTAssertEqual(restored.frames, 3)
        XCTAssertEqual(restored.zeroFill?.frames, 1)
        XCTAssertEqual(restored.zeroFill?.framesWithConflicts, 1)
    }

    func testFirmwareStatusWordsOnDecodedAndPersistedV18() throws {
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner.replaceSubrange(24..<32, with: [0x40, 1, 0, 0xA0, 0x44, 0x33, 0x22, 0x11])
        inner[74] = 98
        inner.replaceSubrange(97..<102, with: [255, 180, 182, 128, 35])
        let sample = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertEqual(sample.sigprocStatusWordRaw, 0xA0000140)
        XCTAssertEqual(sample.sigprocSecondStatusWordRaw, 0x11223344)
        XCTAssertEqual(sample.sigprocSleepCodeRaw, 1)
        XCTAssertEqual(sample.sigprocSignalByteRaw, 255)
        XCTAssertEqual(sample.quantizedOpticalBRaw, 180)
        XCTAssertEqual(sample.quantizedOpticalARaw, 182)
        XCTAssertEqual(sample.spo2Reference98Ambiguous, true)
        XCTAssertEqual(sample.spo2CandidatePct, 98)
        XCTAssertNil(sample.availablePSNRB)
        XCTAssertEqual(sample.availablePSNRA, 35)
        XCTAssertEqual(sample.heartRate, 70)

        let encoded = try JSONEncoder().encode(sample)
        let restored = try JSONDecoder().decode(V18Sample.self, from: encoded)
        XCTAssertEqual(restored.sigprocStatusWordRaw, sample.sigprocStatusWordRaw)
        XCTAssertEqual(restored.sigprocSecondStatusWordRaw, sample.sigprocSecondStatusWordRaw)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "auxiliaryDiagnostics")
        let old = try JSONDecoder().decode(V18Sample.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.sigprocStatusWordRaw)
        XCTAssertNil(old.sigprocSecondStatusWordRaw)
        XCTAssertNil(old.sigprocSignalByteRaw)
        XCTAssertEqual(old.spo2Reference98Ambiguous, true)
        XCTAssertEqual(old.heartRate, 70)
    }

    func testFirmwareReferenceStrapFitCountsAndLegacyDenominator() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        for (code, bit11) in [(0, false), (1, false), (2, true), (2, false), (3, true)] {
            inner[73] = UInt8(code << 2)
            inner[25] = bit11 ? 8 : 0
            diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        }
        let reference = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"]?.v18FirmwareReference)
        XCTAssertEqual(reference.strapFit?.frames, 5)
        XCTAssertEqual(reference.strapFit?.countsByCode, [0: 1, 1: 1, 2: 2, 3: 1])
        XCTAssertEqual(reference.strapFit?.code2WithStatusBit11, 1)
        XCTAssertEqual(reference.strapFit?.code2WithoutStatusBit11, 1)
        XCTAssertEqual(reference.strapFit?.otherCodeWithStatusBit11, 1)
        XCTAssertEqual(V18Decoder.decode(inner)?.strapFitStateRaw, 3)

        let encoded = try JSONEncoder().encode(reference)
        XCTAssertEqual(try JSONDecoder().decode(V18FirmwareReferenceEvidence.self, from: encoded), reference)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "strapFit")
        var restored = try JSONDecoder().decode(V18FirmwareReferenceEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.strapFit)
        XCTAssertEqual(restored.frames, 5)
        restored.observe(inner)
        XCTAssertEqual(restored.frames, 6)
        XCTAssertEqual(restored.strapFit?.frames, 1)
        XCTAssertEqual(restored.strapFit?.countsByCode, [3: 1])
    }

    func testFirmwareSensorWordsFlowThroughNativeDiagnostics() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        // Physically observed words, with synthetic frame envelopes.
        inner.replaceSubrange(67..<73, with: [0x50, 0x0b, 0x01, 0x0c, 0x06, 0x0c])
        let decoded = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertEqual(decoded.statusWord, 0x0b50)
        XCTAssertEqual(decoded.statusWord1, 0x0c01)
        XCTAssertEqual(decoded.statusWord2, 0x0c06)
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner.replaceSubrange(67..<69, with: [0x60, 0x49])
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        // Preserve contrary words without relabeling or rejecting the packet.
        inner.replaceSubrange(67..<73, with: [0x03, 0xf0, 0x05, 0x0c, 0x02, 0x0c])
        XCTAssertNotNil(V18Decoder.decode(inner))
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let layout = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"])
        var reference = try XCTUnwrap(layout.v18FirmwareReference)
        let words = try XCTUnwrap(reference.sensorWords)
        XCTAssertEqual(words.frames, 3)
        XCTAssertEqual(words.group0.selectorMatches, 2)
        XCTAssertEqual(words.group0.referencePrefixMatches, 2)
        XCTAssertEqual(words.group1.selectorMatches, 3)
        XCTAssertEqual(words.group1.referencePrefixMatches, 2)
        XCTAssertEqual(words.group2.referencePrefixMatches, 3)
        XCTAssertEqual(words.group0.disabledPathPatternFrames, 0)
        XCTAssertEqual(words.group1.disabledPathPatternFrames, 3)
        XCTAssertEqual(words.group2.disabledPathPatternFrames, 3)
        XCTAssertEqual(words.group0.upperNibbleNonzeroFrames, 2)
        XCTAssertEqual(words.group0.bits4To5Counts, [0: 1, 1: 1, 2: 1])
        XCTAssertEqual(words.group0.bits6To7Counts, [0: 1, 1: 2])
        XCTAssertEqual(words.group0.bits8To11Counts, [0: 1, 9: 1, 11: 1])
        XCTAssertEqual(words.group0.bits12To15Counts, [0: 1, 4: 1, 15: 1])

        let before = reference
        reference.observe(Array(inner.dropLast()))
        XCTAssertEqual(reference, before)
        let encoded = try JSONEncoder().encode(reference)
        XCTAssertEqual(try JSONDecoder().decode(V18FirmwareReferenceEvidence.self, from: encoded), reference)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "sensorWords")
        var restored = try JSONDecoder().decode(V18FirmwareReferenceEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.sensorWords)
        XCTAssertEqual(restored.frames, 3)
        restored.observe(inner)
        XCTAssertEqual(restored.sensorWords?.frames, 1)
        XCTAssertEqual(restored.frames, 4)
    }

    func testFirmwareClassifierEvidenceTracksRRWithoutGatingDecoder() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner[32] = 239
        inner[15] = 1
        inner[16] = 0xE8; inner[17] = 0x03
        inner[100] = 35; inner[101] = 34
        let original = V18Decoder.decode(inner)
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[32] = 240
        inner[15] = 0
        inner[100] = 0x80
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[32] = 255
        inner[15] = 1
        inner[100] = 35
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let reference = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"]?.v18FirmwareReference)
        let classifier = try XCTUnwrap(reference.classifier)
        XCTAssertEqual(classifier.frames, 3)
        XCTAssertEqual(classifier.countsByCode, [239: 1, 240: 1, 255: 1])
        XCTAssertEqual(classifier.below240.framesWithDeclaredRRInRange, 1)
        XCTAssertEqual(classifier.atLeast240.framesWithDeclaredRRInRange, 1)
        XCTAssertEqual(classifier.atLeast240.framesWithBothPSNRAvailable, 1)
        XCTAssertEqual(V18Decoder.decode(inner)?.rrIntervalsMS, original?.rrIntervalsMS)

        let encoded = try JSONEncoder().encode(reference)
        XCTAssertEqual(try JSONDecoder().decode(V18FirmwareReferenceEvidence.self, from: encoded), reference)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "classifier")
        var restored = try JSONDecoder().decode(V18FirmwareReferenceEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.classifier)
        XCTAssertEqual(restored.frames, 3)
        restored.observe(inner)
        XCTAssertEqual(restored.classifier?.frames, 1)
        XCTAssertEqual(restored.frames, 4)
    }

    func testFirmwareCardiacCandidateSlotsReachNativeDiagnostics() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 85
        inner[29] = 85
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[14] = 83
        inner[30] = 15
        inner[31] = 21
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let decoded = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertEqual(decoded.heartRateAlt, 85)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.cardiacCandidateSlot0Raw, 15)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.cardiacCandidateSlot1Raw, 21)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.packedRRRaw, 0x150F)
        XCTAssertNil(decoded.nativeRespRateRPM)
        inner[28] = 0x80
        inner[14] = 0
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let layout = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"])
        var reference = try XCTUnwrap(layout.v18FirmwareReference)
        let evidence = try XCTUnwrap(reference.cardiacCandidates)
        XCTAssertEqual(evidence.frames, 3)
        XCTAssertEqual(evidence.bit7Clear.primaryAndCandidateNonzero, 2)
        XCTAssertEqual(evidence.bit7Clear.candidateEqualsPrimary, 1)
        XCTAssertEqual(evidence.bit7Clear.candidateDiffersFromPrimary, 1)
        XCTAssertEqual(evidence.bit7Clear.byte30Nonzero, 1)
        XCTAssertEqual(evidence.bit7Clear.byte31Nonzero, 1)
        XCTAssertEqual(evidence.bit7Set.frames, 1)
        XCTAssertEqual(evidence.bit7Set.primaryAndCandidateNonzero, 0)
        XCTAssertEqual(evidence.bit7Set.byte30Nonzero, 1)
        XCTAssertEqual(evidence.bit7Set.byte31Nonzero, 1)

        let before = reference
        reference.observe(Array(inner.dropLast()))
        XCTAssertEqual(reference, before)
        let encoded = try JSONEncoder().encode(reference)
        XCTAssertEqual(try JSONDecoder().decode(V18FirmwareReferenceEvidence.self, from: encoded), reference)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "cardiacCandidates")
        var restored = try JSONDecoder().decode(V18FirmwareReferenceEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.cardiacCandidates)
        XCTAssertEqual(restored.frames, 3)
        restored.observe(inner)
        XCTAssertEqual(restored.cardiacCandidates?.frames, 1)
        XCTAssertEqual(restored.frames, 4)
    }

    func testFirmwareCardiacSidebandPreservesIndependentRawFields() throws {
        var diagnostics = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 18, length: 112)
        inner[14] = 70
        inner[26] = 0xAB
        inner[27] = 0x45
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[26] = 0
        inner[27] = 0x40
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[26] = 0xFE
        inner[27] = 0xD2
        diagnostics.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let decoded = try XCTUnwrap(V18Decoder.decode(inner))
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.cardiacWordNibbleRaw, 2)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.cardiacWordByte26Raw, 0xFE)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.cardiacWordBit12Raw, 1)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.cardiacWordHighBitRaw, 1)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.mirroredBandStateRaw, 2)
        XCTAssertEqual(decoded.auxiliaryDiagnostics?.packedCardiacStateWordRaw, 0xD2FE)
        XCTAssertNil(decoded.nativeRespRateRPM)

        let layout = try XCTUnwrap(diagnostics.byteEvidence?.layouts["data|47|18|112"])
        var reference = try XCTUnwrap(layout.v18FirmwareReference)
        let sideband = try XCTUnwrap(reference.cardiacSideband)
        XCTAssertEqual(sideband.frames, 3)
        XCTAssertEqual(sideband.bit15Clear.nibbleCounts, [0: 1, 5: 1])
        XCTAssertEqual(sideband.bit15Clear.byte26Nonzero, 1)
        XCTAssertEqual(sideband.bit15Clear.bit12Set, 0)
        XCTAssertEqual(sideband.bit15Set.nibbleCounts, [2: 1])
        XCTAssertEqual(sideband.bit15Set.byte26Nonzero, 1)
        XCTAssertEqual(sideband.bit15Set.bit12Set, 1)

        let before = reference
        reference.observe(Array(inner.dropLast()))
        XCTAssertEqual(reference, before)
        let encoded = try JSONEncoder().encode(reference)
        XCTAssertEqual(try JSONDecoder().decode(V18FirmwareReferenceEvidence.self, from: encoded), reference)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "cardiacSideband")
        var restored = try JSONDecoder().decode(V18FirmwareReferenceEvidence.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(restored.cardiacSideband)
        XCTAssertEqual(restored.frames, 3)
        restored.observe(inner)
        XCTAssertEqual(restored.cardiacSideband?.frames, 1)
        XCTAssertEqual(restored.frames, 4)
    }

    func testBoundedByteEvidenceKeepsSampleCountsAndLayoutIdentity() throws {
        var diag = RawPipelineDiagnostics()
        var v18 = makeHistInner(version: 18, length: 112)
        for i in 1...128 {
            v18[32] = UInt8(i)
            diag.recordParsedInner(characteristicUUID: "data", inner: v18, wroteJSONL: true)
        }
        let evidence = try XCTUnwrap(diag.byteEvidence)
        let layout = try XCTUnwrap(evidence.layouts["data|47|18|112"])
        XCTAssertEqual(layout.framesSeen, 128)
        XCTAssertEqual(layout.framesSampled, 18)
        XCTAssertEqual(layout.observations[32].distinctValues, 18)
        XCTAssertEqual(layout.observations[32].minimum, 1)
        XCTAssertEqual(layout.observations[32].maximum, 128)
        var imu = makeHistInner(version: 21, length: 1232)
        imu[0] = 0x2B
        imu[628] = 231
        diag.recordParsedInner(characteristicUUID: "data", inner: imu, wroteJSONL: false)
        let motion = try XCTUnwrap(diag.byteEvidence?.layouts["data|43|21|1232"])
        let index = try XCTUnwrap(motion.offsets.firstIndex(of: 628))
        XCTAssertEqual(motion.observations[index].maximum, 231)
        XCTAssertEqual(diag.jsonlSkippedFrames, 1)
        for version in 30..<100 {
            diag.recordParsedInner(characteristicUUID: "data",
                inner: [0x2F, UInt8(version), 0, 0], wroteJSONL: false)
        }
        XCTAssertEqual(diag.byteEvidence?.layouts.count, RawByteEvidence.maxLayouts)
        XCTAssertEqual(diag.byteEvidence?.additionalLayoutFrames, 72 - RawByteEvidence.maxLayouts)
        XCTAssertEqual(try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONEncoder().encode(diag)), diag)
    }

    func testUnknownR22VariantsKeepIndependentByteEvidence() throws {
        var diag = RawPipelineDiagnostics()
        var inner = makeHistInner(version: 22, length: 176)
        inner[13] = 8
        inner[14] = 0
        inner[50] = 19
        diag.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[13] = 9
        inner[50] = 240
        diag.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        inner[14] = 1
        diag.recordParsedInner(characteristicUUID: "data", inner: inner, wroteJSONL: true)
        let evidence = try XCTUnwrap(diag.byteEvidence)
        let v8 = try XCTUnwrap(evidence.layouts["data|47|22|176|variant=8.0"])
        let v9 = try XCTUnwrap(evidence.layouts["data|47|22|176|variant=9.0"])
        XCTAssertEqual(v8.framesSeen, 1)
        XCTAssertEqual(v9.framesSeen, 1)
        XCTAssertEqual(v8.observations[50].maximum, 19)
        XCTAssertEqual(v9.observations[50].minimum, 240)
        XCTAssertEqual(evidence.layouts["data|47|22|176|variant=9.1"]?.framesSeen, 1)
        XCTAssertNil(evidence.layouts["data|47|22|176"])
        diag.recordParsedInner(characteristicUUID: "data",
            inner: Array(inner.prefix(172)), wroteJSONL: true)
        XCTAssertEqual(diag.byteEvidence?.layouts["data|47|22|172"]?.framesSeen, 1)

        let r28 = makeHistInner(version: 28, length: 64)
        diag.recordParsedInner(characteristicUUID: "data", inner: r28, wroteJSONL: true)
        let unknown = try XCTUnwrap(diag.byteEvidence?.layouts["data|47|28|64"])
        XCTAssertEqual(unknown.framesSeen, 1)
        XCTAssertEqual(unknown.offsets, Array(0..<64))
        XCTAssertNil(unknown.v18Relationships)
    }

    func testEveryPacketFamilyCountedAndSensorPayloadFullySampled() throws {
        var diagnostics = RawPipelineDiagnostics()
        let packets: [[UInt8]] = [
            [0x28, 2] + Array(repeating: 0x65, count: 18),
            [0x33] + Array(repeating: 0xA5, count: 23),
            [0x34] + Array(repeating: 0x57, count: 27),
            [0x24, 1, 0x91, 0x42],
            [0x32, 1, 0x41, 0x42],
            [0xFE, 1, 0x10, 0x20],
            [0x2F, 20] + Array(repeating: 0xB3, count: 2126),
        ]
        for packet in packets {
            diagnostics.recordParsedInner(characteristicUUID: "data", inner: packet, wroteJSONL: true)
        }
        let evidence = try XCTUnwrap(diagnostics.byteEvidence)
        XCTAssertEqual(evidence.layouts.values.reduce(0) { $0 + $1.framesSeen }, packets.count)
        for (key, length) in [("data|40|2|20", 20), ("data|51|-|24", 24),
                              ("data|52|-|28", 28), ("data|47|20|2128", 2128)] {
            let layout = try XCTUnwrap(evidence.layouts[key])
            XCTAssertEqual(layout.offsets, Array(0..<length))
            XCTAssertEqual(layout.observations.count, length)
            XCTAssertEqual(layout.framesSampled, 1)
        }
        for key in ["data|36|-|4", "data|50|-|4", "data|254|-|4"] {
            let layout = try XCTUnwrap(evidence.layouts[key])
            XCTAssertEqual(layout.framesSeen, 1)
            XCTAssertEqual(layout.framesSampled, 0)
            XCTAssertTrue(layout.offsets.isEmpty)
        }
        // The global budget bounds memory, even with many large shapes.
        for length in stride(from: 3000, through: 3064, by: 4) {
            diagnostics.recordParsedInner(characteristicUUID: "data",
                inner: [0x33] + Array(repeating: 0x5A, count: length - 1), wroteJSONL: false)
        }
        let bounded = try XCTUnwrap(diagnostics.byteEvidence)
        XCTAssertLessThanOrEqual(bounded.layouts.values.reduce(0) { $0 + $1.offsets.count },
                                 RawByteEvidence.maxTrackedOffsets)
        XCTAssertEqual(bounded.layouts["data|51|-|3064"]?.framesSeen, 1)
    }

    func testVerifiedWhoop5RawIMUCommandSequenceAndOpcodes() {
        XCTAssertEqual(BandCommand.startRawData.rawValue, 0x51)
        XCTAssertEqual(BandCommand.stopRawData.rawValue, 0x52)
        XCTAssertEqual(BandCommand.setIMUStream.rawValue, 0x6A)

        XCTAssertEqual(RawIMUCommandSequence.startIMU.map(\.opcode), [0x51, 0x6A])
        XCTAssertEqual(RawIMUCommandSequence.startIMU.map(\.body), [[0x01], [0x01, 0x01]])

        XCTAssertEqual(RawIMUCommandSequence.stopIMU.map(\.opcode), [0x52, 0x6A])
        XCTAssertEqual(RawIMUCommandSequence.stopIMU.map(\.body), [[0x01], [0x01, 0x00]])

        XCTAssertEqual(RawIMUCommandSequence.clampDuration(1), 15)
        XCTAssertEqual(RawIMUCommandSequence.clampDuration(9999), 300)
        XCTAssertEqual(RawIMUCommandSequence.clampDuration(.nan), 60)

        let r81 = BandCommandResult.decode([0x24, 1, 0x51, 2, 1])
        let r82 = BandCommandResult.decode([0x24, 2, 0x52, 3, 1])
        let r106 = BandCommandResult.decode([0x26, 3, 0x6A, 4, 1])
        XCTAssertEqual(r81?.commandName, "START_RAW_DATA")
        XCTAssertEqual(r82?.commandName, "STOP_RAW_DATA")
        XCTAssertEqual(r106?.commandName, "SET_IMU_STREAM")
    }

    func testRemainingNativeRoutesTracksType51Alongside43And52() {
        var routes = RemainingNativeRoutes()
        routes.recordDataType(0x2B)
        routes.recordDataType(0x33)
        routes.recordDataType(0x34)
        XCTAssertEqual(routes.type43Frames, 1)
        XCTAssertEqual(routes.type51Frames, 1)
        XCTAssertEqual(routes.type52Frames, 1)
    }

    func testPassivePipelineDiagnosticsCoversAllLayersAndMissingStages() {
        let dataUUID = BandUUID.data.uuidString.lowercased()

        // 1. ACKed but nothing arrived from band -> notTransmittedAfterAck
        var diag = RawPipelineDiagnostics(sessionTag: "s1", firmwareRevision: "50.40.1.0")
        diag.recordIMUStartRequested()
        diag.recordIMUCommandResult(success: true)
        XCTAssertEqual(diag.diagnoseRawIMUPipeline(), .notTransmittedAfterAck)

        // 2. Notification chunks with reassembler drops -> transportReassemblyOrCRCDrop
        var dropDiag = RawPipelineDiagnostics(sessionTag: "s2", firmwareRevision: "50.40.1.0")
        dropDiag.recordNotificationChunk(characteristicUUID: dataUUID, byteCount: 64, wroteJSONL: true)
        dropDiag.recordReassemblyResult(characteristicUUID: dataUUID, framesProduced: 0, droppedBytesDelta: 12, badFramesDelta: 1)
        XCTAssertEqual(dropDiag.diagnoseRawIMUPipeline(), .transportReassemblyOrCRCDrop)

        // 3. Parsed 0x33 with inactive JSONL writer -> rawJSONLInactiveOrWriteSkipped
        var skippedDiag = RawPipelineDiagnostics(sessionTag: "s3", firmwareRevision: "50.40.1.0")
        var inner51 = [UInt8](repeating: 0, count: 32)
        inner51[0] = 0x33; inner51[16] = 1; inner51[18] = 1
        skippedDiag.recordNotificationChunk(characteristicUUID: dataUUID, byteCount: 44, wroteJSONL: false)
        skippedDiag.recordParsedInner(characteristicUUID: dataUUID, inner: inner51, wroteJSONL: false)
        XCTAssertEqual(skippedDiag.diagnoseRawIMUPipeline(), .rawJSONLInactiveOrWriteSkipped)

        // 4. Parsed 0x2F v18/v20/v21/v22/v26 + 0x2B/0x33/0x34 counts grouped accurately
        var fullDiag = RawPipelineDiagnostics(sessionTag: "s4", firmwareRevision: "50.40.1.0")
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 18, length: 112), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 20, length: 2128), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 21, length: 1232), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 22, length: 176), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: makeHistInner(version: 26, length: 76), wroteJSONL: true)
        fullDiag.recordParsedInner(characteristicUUID: dataUUID, inner: inner51, wroteJSONL: true)
        fullDiag.recordDecoded("type51_raw", rawIMUUnix: 1_795_480_000)

        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[18], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[20], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[21], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[22], 1)
        XCTAssertEqual(fullDiag.parsedHistoricalVersionCounts[26], 1)
        XCTAssertEqual(fullDiag.parsedPacketTypeCounts["0x33"], 1)
        XCTAssertEqual(fullDiag.diagnoseRawIMUPipeline(), .observed)
        XCTAssertEqual(RawPipelineDiagnostics.shortCharacteristicName("A1B2C3D4-0000-0000-0000-111122223333"), "a1b2c3d4")
    }

    func testProducerAttemptRequiresMatchingStartAndEnableResponses() {
        var diag = RawPipelineDiagnostics()
        XCTAssertEqual(diag.producerDiagnosis, "not_requested")
        diag.recordDecoded("v21_hist")
        diag.recordIMUStartRequested()
        diag.recordDataSubscription(true)
        diag.recordProducerSend(opcode: 0x51, sequence: 10)
        diag.recordProducerSend(opcode: 0x6a, sequence: 11)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x6a, 12, 1])!)
        XCTAssertFalse(diag.rawIMUStartAcknowledged)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x51, 10, 1])!)
        XCTAssertEqual(diag.producerDiagnosis, "awaiting_producer_responses")
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x6a, 11, 1])!)
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")
        diag.recordDecoded("type43_imu")
        XCTAssertEqual(diag.producerDiagnosis, "live_imu_observed")
        diag.recordIMUStartRequested()
        diag.recordProducerSend(opcode: 0x51, sequence: 13)
        diag.recordProducerSend(opcode: 0x6a, sequence: 14)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x51, 13, 3])!)
        XCTAssertEqual(diag.producerDiagnosis, "producer_command_rejected")
        diag.recordDataSubscription(false)
        XCTAssertEqual(diag.producerDiagnosis, "data_not_subscribed")
    }

    func testHistoricalAndUnrelatedPacketsCannotConfirmLiveProducer() {
        let dataUUID = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        let commandUUID = "fd4b0003-cce1-4033-93ce-002d5875f58a"
        var diag = RawPipelineDiagnostics()
        diag.recordDataSubscription(true)
        diag.recordDecoded("type51_raw") // Before the new attempt.
        diag.recordIMUStartRequested()
        diag.recordProducerSend(opcode: 0x51, sequence: 20)
        diag.recordProducerSend(opcode: 0x6a, sequence: 21)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x51, 20, 1])!)
        diag.recordProducerResponse(BandCommandResult.decode([0x24, 0, 0x6a, 21, 1])!)
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")

        // A CRC-accepted historical route does not establish realtime production.
        var historical = [UInt8](repeating: 0, count: 32)
        historical[0] = 0x34
        diag.recordParsedInner(characteristicUUID: dataUUID, inner: historical, wroteJSONL: true)
        diag.recordDecoded("type52_raw")
        diag.recordDecoded("v21_hist")
        diag.recordRejected("type43_unrecognized")
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")
        XCTAssertEqual(diag.diagnoseRawIMUPipeline(), .observed)

        // A type byte on another characteristic is not a live data route.
        var realtime = historical
        realtime[0] = 0x33
        diag.recordParsedInner(characteristicUUID: commandUUID, inner: realtime, wroteJSONL: true)
        XCTAssertEqual(diag.producerDiagnosis, "both_commands_acked_no_live_imu")

        // The dedicated data route has arrived, but decoding has not succeeded.
        diag.recordParsedInner(characteristicUUID: dataUUID, inner: realtime, wroteJSONL: true)
        XCTAssertEqual(diag.producerDiagnosis, "raw_route_received_check_layout")
        diag.recordDecoded("type51_raw")
        XCTAssertEqual(diag.producerDiagnosis, "live_imu_observed")
    }

    func testBoundedRawIMUCaptureIsOffByDefaultAndStopsCleanly() throws {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "strap.raw_imu.feature_enabled.v1")
        let link = BandLink(restoreIdentifier: nil)
        XCTAssertFalse(link.rawIMUCaptureFeatureEnabled)
        XCTAssertFalse(link.rawIMUCaptureActive)

        // Cannot start when feature flag is off or disconnected
        XCTAssertFalse(link.startBoundedRawIMUCapture(durationSeconds: 30, label: "rest"))
        link.setRawIMUCaptureFeatureEnabled(true)
        XCTAssertFalse(link.startBoundedRawIMUCapture(durationSeconds: 30, label: "rest"))
        link.setRawIMUCaptureFeatureEnabled(false)
        XCTAssertFalse(link.rawIMUCaptureFeatureEnabled)

        // Verify CaptureWriter marker + acceptsWrites boundary
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let writer = try XCTUnwrap(CaptureWriter(directory: dir, prefix: "raw-imu"))
        XCTAssertTrue(writer.url.lastPathComponent.hasPrefix("raw-imu-"))
        XCTAssertTrue(writer.acceptsWrites)
        writer.marker("raw_imu_start", metadata: ["label": "walk"])
        writer.close()
        XCTAssertFalse(writer.acceptsWrites)
    }
}
