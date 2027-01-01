import Foundation
import XCTest
@testable import Strap

final class OpticalAcquisitionReadinessTests: XCTestCase {
    private let base: UInt32 = 1_796_000_000

    // Synthetic fixture reproducing the observed configuration topology,
    // never containing the owner's original waveform samples.
    private func optical(_ second: UInt32, rail: Bool = false,
                         sameSource: Bool = false, identical: Bool = false,
                         offset: Int16 = 800, rate: UInt16 = 25,
                         subsec: Int = 4915, headerFlags: Int = 0x80,
                         drivenFourth: Bool = false) -> Gen5V20Record {
        let header = BandRecordHeader(version: 20, flags: headerFlags,
            recordIndex: second, unix: base + second, subsecQ15: subsec)
        var blocks = (0..<5).map { index -> Gen5V20Record.Block in
            let populated = [0, 3, 4].contains(index)
            var samples: [Int32?] = populated ? (0..<25).map {
                Int32($0 * 10 + (index == 4 && !identical ? 17 : 0))
            } : []
            if index == 0 && rail { samples[0] = 524_287 }
            let detector = Gen5V20Record.Detector(selector: 3, range: 32,
                offset: index == 0 ? offset : 0, samples: samples)
            let empty = Gen5V20Record.Detector(selector: 4, range: 32, offset: 0, samples: [])
            return Gen5V20Record.Block(sourceA: index == 4 && !sameSource ? 2 : 1,
                driveA: index == 0 ? 2200 : (index == 4 ? 200 : 0),
                sourceB: 0, driveB: 0, detectorA: detector, detectorB: empty, flags: 0)
        }
        if drivenFourth { blocks.swapAt(3, 4) }
        return Gen5V20Record(header: header, rawBody: [], sampleRateHz: rate, blocks: blocks,
            afePeripheral: 4, collectionConfiguration: 0, padding: 0)
    }

    func testRailBreaksPhysicalTopologyPairRunAndTenSecondPrerequisite() throws {
        var evidence = V20AcquisitionReadiness()
        for i in UInt32(0)..<7 { evidence.record(optical(i, rail: i == 1 || i == 2)) }
        XCTAssertEqual(evidence.observedFrames, 7)
        XCTAssertEqual(evidence.framesWithSameDetectorPair, 5)
        XCTAssertEqual(evidence.framesWithDifferentActiveSourcePatterns, 5)
        XCTAssertEqual(evidence.longestPairSeconds, 4)
        XCTAssertEqual(evidence.framesWithTenSecondPair, 0)
        for i in UInt32(7)..<13 { evidence.record(optical(i)) }
        XCTAssertEqual(evidence.currentPairSeconds, 10)
        XCTAssertEqual(evidence.framesWithTenSecondPair, 1)
        XCTAssertEqual(try JSONDecoder().decode(V20AcquisitionReadiness.self,
            from: JSONEncoder().encode(evidence)), evidence)
        // ADC offset change starts a new raw acquisition run.
        evidence.record(optical(13, offset: 801))
        XCTAssertEqual(evidence.currentPairSeconds, 1)
        evidence.record(optical(13, offset: 801))
        XCTAssertEqual(evidence.currentPairSeconds, 0)
        XCTAssertEqual(evidence.nonMonotonicFrames, 1)
        evidence.record(optical(14, rate: 50))
        XCTAssertEqual(evidence.currentPairSeconds, 0)
        evidence.record(optical(16, offset: 801))
        XCTAssertEqual(evidence.currentPairSeconds, 1)
    }

    func testDriveOnlyChangesDarkAndIdenticalCodesCannotProvePair() {
        var same = V20AcquisitionReadiness()
        same.record(optical(0, sameSource: true))
        XCTAssertEqual(same.framesWithSameDetectorPair, 0)
        var identical = V20AcquisitionReadiness()
        identical.record(optical(0, identical: true))
        XCTAssertEqual(identical.framesWithDifferentActiveSourcePatterns, 1)
        XCTAssertEqual(identical.equalWaveformPairObservations, 1)
        XCTAssertEqual(identical.currentPairSeconds, 0)
        XCTAssertEqual(identical.latestSlots.filter(\.cleanDriven25Hz).count, 2)
        XCTAssertFalse(identical.latestSlots[6].cleanDriven25Hz)
    }

    func testFourthBlockRouteBitResetsOnlyAffectedPair() {
        var affected = V20AcquisitionReadiness()
        var unaffected = V20AcquisitionReadiness()
        for i in UInt32(0)..<9 {
            affected.record(optical(i, drivenFourth: true))
            unaffected.record(optical(i))
        }
        XCTAssertEqual(affected.currentPairSeconds, 9)
        XCTAssertEqual(unaffected.currentPairSeconds, 9)
        affected.record(optical(9, headerFlags: 0x81, drivenFourth: true))
        unaffected.record(optical(9, headerFlags: 0x81))
        XCTAssertEqual(affected.latestSlots[6].configuration.writerFallbackRouteRaw, true)
        XCTAssertNil(affected.latestSlots[0].configuration.writerFallbackRouteRaw)
        XCTAssertEqual(affected.currentPairSeconds, 1)
        XCTAssertEqual(affected.framesWithTenSecondPair, 0)
        XCTAssertEqual(unaffected.currentPairSeconds, 10)
        XCTAssertEqual(unaffected.framesWithTenSecondPair, 1)
        affected.record(optical(10, headerFlags: 0x81, drivenFourth: true))
        XCTAssertEqual(affected.currentPairSeconds, 2)
    }

    func testLegacyMissingRouteCannotExtendFourthBlockRun() throws {
        var evidence = V20AcquisitionReadiness()
        evidence.record(optical(0, drivenFourth: true))
        evidence.record(optical(1, drivenFourth: true))
        let encoded = try JSONEncoder().encode(evidence)
        func removeRoute(_ object: Any) -> Any {
            if let dictionary = object as? [String: Any] {
                return dictionary.filter { $0.key != "writerFallbackRouteRaw" }.mapValues(removeRoute)
            }
            if let array = object as? [Any] { return array.map(removeRoute) }
            return object
        }
        let legacy = try JSONSerialization.data(withJSONObject: removeRoute(JSONSerialization.jsonObject(with: encoded)))
        var decoded = try JSONDecoder().decode(V20AcquisitionReadiness.self, from: legacy)
        XCTAssertNil(decoded.latestSlots[6].configuration.writerFallbackRouteRaw)
        XCTAssertEqual(decoded.currentPairSeconds, 2)
        decoded.record(optical(2, drivenFourth: true))
        XCTAssertEqual(decoded.latestSlots[6].configuration.writerFallbackRouteRaw, false)
        XCTAssertEqual(decoded.currentPairSeconds, 1)
    }

    func testLiveTransportLossDoesNotBridgeStructuralPairs() throws {
        let data = "fd4b0005-cce1-4033-93ce-002d5875f58a"
        let command = "fd4b0003-cce1-4033-93ce-002d5875f58a"
        var diagnostics = RawPipelineDiagnostics()
        diagnostics.recordReassemblyResult(characteristicUUID: data, framesProduced: 0,
            droppedBytesDelta: 0, badFramesDelta: 1)
        XCTAssertNil(diagnostics.liveOpticalEvidence)
        for i in UInt32(0)..<9 {
            diagnostics.recordReassemblyResult(characteristicUUID: data, framesProduced: 1,
                droppedBytesDelta: 0, badFramesDelta: 0)
            diagnostics.recordLiveOptical(optical(i))
        }
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.currentPairSeconds, 9)
        diagnostics.recordReassemblyResult(characteristicUUID: command, framesProduced: 0,
            droppedBytesDelta: 4, badFramesDelta: 1)
        diagnostics.recordRejected("type43_v21_invalid")
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.currentPairSeconds, 9)
        // All observations in a mixed error batch remain visible, but none
        // may extend the current pair or manufacture a ten-second run.
        diagnostics.recordReassemblyResult(characteristicUUID: data, framesProduced: 2,
            droppedBytesDelta: 1, badFramesDelta: 0)
        diagnostics.recordLiveOptical(optical(9))
        diagnostics.recordLiveOptical(optical(10))
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.currentPairSeconds, 0)
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.observedFrames, 11)
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.longestPairSeconds, 9)
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.framesWithTenSecondPair, 0)
        diagnostics.recordReassemblyResult(characteristicUUID: data, framesProduced: 1,
            droppedBytesDelta: 0, badFramesDelta: 0)
        diagnostics.recordLiveOptical(optical(11))
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.currentPairSeconds, 1)
        diagnostics.recordRejected("type43_v20_invalid")
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.currentPairSeconds, 0)
        diagnostics.recordLiveOptical(optical(12))
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.currentPairSeconds, 1)
        XCTAssertEqual(diagnostics.liveOpticalEvidence?.acquisitionReadiness?.longestPairSeconds, 9)
        let roundTrip = try JSONDecoder().decode(RawPipelineDiagnostics.self,
            from: JSONEncoder().encode(diagnostics))
        XCTAssertEqual(roundTrip, diagnostics)
    }

    func testV26SummaryAndReadinessShareStructuralQualityGate() {
        func record(anchor: Int32 = 0, delta: Int16 = 1, count: Int = 24,
                    morphology: UInt8 = 1, flags: Int = 0x80) -> Gen5V26Record {
            Gen5V26Record(header: BandRecordHeader(version: 26, flags: flags,
                recordIndex: 1, unix: base, subsecQ15: 0),
                pipStateCounter: 7, firstSampleADC: anchor,
                opticalDeltas: Array(repeating: delta, count: count),
                channelStateWord: 1, primaryFlagsByte: 0,
                morphologyByte: morphology, alignedTailByte: 0)
        }
        let cases: [(String, Gen5V26Record, Bool)] = [
            ("clean", record(), true),
            ("lower ADC rail", record(anchor: -524_288), false),
            ("upper ADC rail", record(anchor: 524_287, delta: -1), false),
            ("flatline", record(delta: 0), false),
            ("morphology zero", record(morphology: 0), true),
            ("unknown morphology", record(morphology: 2), true),
            ("50 Hz", record(flags: 0), false),
            ("short waveform", record(count: 23), false),
            ("ambiguous delta", record(delta: Int16.max), false),
            ("out of range", record(anchor: 524_280), false)
        ]
        for (name, raw, qualified) in cases {
            let summary = PhysiologicalFeatureProvider.V26SecondSummary.from(record: raw)
            var readiness = V26AcquisitionReadiness()
            readiness.record(raw)
            let eligible = qualified && raw.morphologyByte == 1
            XCTAssertEqual(summary.isStructural25Hz, qualified, name)
            XCTAssertEqual(summary.morphologyRaw, raw.morphologyByte, name)
            XCTAssertEqual(summary.railCodeCount, raw.reconstruction.railCodeCount, name)
            XCTAssertEqual(summary.isFlatline, raw.reconstruction.isFlatline, name)
            XCTAssertEqual(summary.completeNonRailCodes, raw.reconstruction.hasCompleteNonRailCodes, name)
            XCTAssertEqual(summary.isClean25Hz, raw.isClean25HzWaveform, name)
            XCTAssertEqual(summary.isClean25Hz, eligible, name)
            XCTAssertEqual(summary.isMorphologyEligible25Hz, eligible, name)
            XCTAssertEqual(readiness.structuralFrames, qualified ? 1 : 0, name)
            XCTAssertEqual(readiness.currentSeconds, qualified ? 1 : 0, name)
            XCTAssertEqual(readiness.morphologyEligibleFrames, eligible ? 1 : 0, name)
        }
        var conflict = PhysiologicalFeatureProvider.V26SecondSummary.from(record: record())
        conflict.hasConflictingFrames = true
        XCTAssertFalse(conflict.isClean25Hz)
        XCTAssertFalse(conflict.isStructural25Hz)
        let unknown = PhysiologicalFeatureProvider.V26SecondSummary(unix: Int(base),
            sampleRateHz: 25, pipStateCounter: 7, deltaRMSADC: 1,
            outOfRangeCount: 0, hasAmbiguousDeltas: false, accelDeltaG: nil)
        XCTAssertFalse(unknown.isClean25Hz)
        XCTAssertFalse(unknown.isStructural25Hz)
        var missingRail = PhysiologicalFeatureProvider.V26SecondSummary.from(record: record())
        missingRail.railCodeCount = nil
        XCTAssertFalse(missingRail.isStructural25Hz)
        var missingCompleteness = PhysiologicalFeatureProvider.V26SecondSummary.from(record: record())
        missingCompleteness.completeNonRailCodes = nil
        XCTAssertFalse(missingCompleteness.isStructural25Hz)
        var missingFlatline = PhysiologicalFeatureProvider.V26SecondSummary.from(record: record())
        missingFlatline.isFlatline = nil
        XCTAssertFalse(missingFlatline.isStructural25Hz)
        var missingMorphology = PhysiologicalFeatureProvider.V26SecondSummary.from(record: record())
        missingMorphology.morphologyRaw = nil
        XCTAssertTrue(missingMorphology.isStructural25Hz)
        XCTAssertFalse(missingMorphology.isMorphologyEligible25Hz)
    }

    func testV26MorphologyDoesNotInterruptStructuralRun() {
        func record(_ second: UInt32, _ morphology: UInt8, channel: UInt16 = 1) -> Gen5V26Record {
            Gen5V26Record(header: BandRecordHeader(version: 26, flags: 0x80,
                recordIndex: second, unix: base + second, subsecQ15: 0),
                pipStateCounter: 7, firstSampleADC: 100,
                opticalDeltas: Array(repeating: 1, count: 24),
                channelStateWord: channel, primaryFlagsByte: 0,
                morphologyByte: morphology, alignedTailByte: 0)
        }
        var evidence = V26AcquisitionReadiness()
        // Synthetic reconstruction of the owner-reported 79-record counts;
        // not a physical waveform fixture or the recorded order of flags.
        for i in UInt32(0)..<79 {
            evidence.record(record(i, i < 65 ? 0 : 1))
        }
        XCTAssertEqual(evidence.structuralFrames, 79)
        XCTAssertEqual(evidence.morphologyEligibleFrames, 14)
        XCTAssertEqual(evidence.morphologyCodeCounts, [0: 65, 1: 14])
        XCTAssertEqual(evidence.longestSeconds, 79)
        XCTAssertEqual(evidence.longestMorphologySeconds, 14)
        evidence.record(record(79, 2))
        XCTAssertEqual(evidence.currentSeconds, 80)
        XCTAssertEqual(evidence.currentMorphologySeconds, 0)
        evidence.record(record(80, 1))
        XCTAssertEqual(evidence.currentSeconds, 81)
        XCTAssertEqual(evidence.currentMorphologySeconds, 1)
        evidence.record(record(81, 1, channel: 2))
        XCTAssertEqual(evidence.currentSeconds, 1)
        XCTAssertEqual(evidence.currentMorphologySeconds, 1)
        evidence.record(record(83, 1, channel: 2))
        XCTAssertEqual(evidence.currentSeconds, 1)
        XCTAssertEqual(evidence.currentMorphologySeconds, 1)
        evidence.record(record(83, 1, channel: 2))
        XCTAssertEqual(evidence.currentSeconds, 0)
        XCTAssertEqual(evidence.currentMorphologySeconds, 0)
    }

    func testV26StructuralRunRejectsRailFlatlineAndChannelChanges() {
        func record(_ second: UInt32, anchor: Int32 = 0, flat: Bool = false,
                    channel: UInt16 = 1, flags: Int = 0x80) -> Gen5V26Record {
            Gen5V26Record(header: BandRecordHeader(version: 26, flags: flags,
                recordIndex: second, unix: base + second, subsecQ15: 0),
                pipStateCounter: 1, firstSampleADC: anchor,
                opticalDeltas: Array(repeating: flat ? 0 : 1, count: 24),
                channelStateWord: channel, primaryFlagsByte: 0,
                morphologyByte: 1, alignedTailByte: 0)
        }
        var evidence = V26AcquisitionReadiness()
        evidence.record(record(0))
        evidence.record(record(1))
        XCTAssertEqual(evidence.currentSeconds, 2)
        evidence.record(record(2, channel: 2))
        XCTAssertEqual(evidence.currentSeconds, 1)
        evidence.record(record(3, flat: true, channel: 2))
        XCTAssertEqual(evidence.currentSeconds, 0)
        evidence.record(record(4, anchor: -524_288, channel: 2))
        XCTAssertEqual(evidence.railFrames, 1)
        evidence.record(record(5, channel: 2, flags: 0))
        XCTAssertEqual(evidence.currentSeconds, 0)
        XCTAssertEqual(evidence.structuralFrames, 3)
        XCTAssertEqual(evidence.longestSeconds, 2)
        XCTAssertEqual(evidence.flatlineFrames, 1)
    }
}
