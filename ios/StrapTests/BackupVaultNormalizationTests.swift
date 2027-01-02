import XCTest
import ZIPFoundation
@testable import Strap

#if DEBUG

/// Disposable, synthetic-only codec/copy tests. Not live backup, restore,
/// provider delivery or physical Data Protection evidence.
final class BackupVaultNormalizationTests: XCTestCase {
    private typealias N = BackupVaultNormalization
    private let key = "strap.days.v1"

    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vault-normalization-test-" + UUID().uuidString,
            isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let stage = root.appendingPathComponent("stage", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        try body(source, stage)
    }

    private func compressed(_ data: Data, key: String, source: URL) throws
        -> (URL, String, Data) {
        // The unmodified real producer supplies the exact zlib framing and
        // raw-content name, including opaque/non-JSON bytes.
        try SleepRecoveryVault.preserve(data, key: key, directory: source, compress: true)
        let raw = key + "-" + PersistenceDiagnostics.digest(data) + ".json"
        let url = source.appendingPathComponent(raw + ".zlib")
        return (url, raw, try Data(contentsOf: url))
    }

    private func decode(_ encoded: Data, leaf: N.Leaf, piece: Int = 7,
                        limits: N.Limits = .standard) throws -> (N.LogicalRecord, Data) {
        var offset = 0, decoded = Data()
        let record = try N.stream(leaf: leaf, encodedSize: Int64(encoded.count), limits: limits,
            read: { maximum in
                let count = min(maximum, piece, encoded.count - offset)
                defer { offset += count }
                return Data(encoded[offset..<(offset + count)])
            }, consume: { decoded.append($0) })
        return (record, decoded)
    }

    func testProducerCompressedOnlyAndEquivalentRawCounterpartBecomeOneExactRawRecord() throws {
        try fixture { source, stage in
            let days = Data((0..<140_031).map { UInt8(truncatingIfNeeded: $0) })
            let summary = Data("opaque legacy summary bytes, not clinical records".utf8)
            let one = try compressed(days, key: key, source: source)
            let two = try compressed(summary, key: "strap.capture.summary.v1", source: source)
            let existingRaw = source.appendingPathComponent(two.1)
            try summary.write(to: existingRaw)
            let legacy = source.appendingPathComponent("synthetic.json")
            let legacyBytes = Data([0, 255, 1])
            try legacyBytes.write(to: legacy)
            let originalMembers = try FileManager.default.contentsOfDirectory(atPath: source.path).sorted()
            let result = try N.withOwnedCopy(source: source, stageParent: stage) { copy in
                let expected = [one.1: days, two.1: summary, legacy.lastPathComponent: legacyBytes]
                XCTAssertEqual(Set(copy.records.map(\.name)), Set(expected.keys))
                XCTAssertEqual(copy.records.count, 3)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: copy.directory.path).sorted(),
                    expected.keys.sorted())
                for record in copy.records {
                    let raw = try XCTUnwrap(expected[record.name])
                    XCTAssertEqual(record.bytes, Int64(raw.count))
                    XCTAssertEqual(record.sha256, PersistenceDiagnostics.digest(raw))
                    XCTAssertEqual(try Data(contentsOf: copy.directory.appendingPathComponent(record.name)), raw)
                }
                return copy.records
            }
            XCTAssertEqual(result.count, 3)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: source.path).sorted(), originalMembers)
            XCTAssertEqual(try Data(contentsOf: one.0), one.2)
            XCTAssertEqual(try Data(contentsOf: two.0), two.2)
            XCTAssertEqual(try Data(contentsOf: existingRaw), summary)
            XCTAssertEqual(try Data(contentsOf: legacy), legacyBytes)
        }
    }

    func testStrictOneStreamAcrossReadBoundariesRefusesTrailingTruncatedAndOversizedEvidence() throws {
        try fixture { source, _ in
            let raw = Data(repeating: 0x41, count: 131_072)
            let saved = try compressed(raw, key: key, source: source)
            let leaf = try N.leaf(saved.0.lastPathComponent)
            for piece in [1, 7, 64 * 1024] {
                let decoded = try decode(saved.2, leaf: leaf, piece: piece)
                XCTAssertEqual(decoded.0.sha256, PersistenceDiagnostics.digest(raw))
                XCTAssertEqual(decoded.1, raw)
            }
            for bad in [Data(saved.2.dropLast()), saved.2 + Data([0]), saved.2 + saved.2] {
                XCTAssertThrowsError(try decode(bad, leaf: leaf))
            }
            let wrong = try N.leaf(key + "-" + String(repeating: "0", count: 64) + ".json.zlib")
            XCTAssertThrowsError(try decode(saved.2, leaf: wrong))
            let decodedCap = N.Limits(encodedBytes: 1024 * 1024,
                decodedBytes: Int64(raw.count - 1), totalDecodedBytes: 1024 * 1024, files: 10)
            XCTAssertThrowsError(try decode(saved.2, leaf: leaf, limits: decodedCap))
            let encodedCap = N.Limits(encodedBytes: Int64(saved.2.count - 1),
                decodedBytes: 1024 * 1024, totalDecodedBytes: 1024 * 1024, files: 10)
            XCTAssertThrowsError(try decode(saved.2, leaf: leaf, limits: encodedCap))
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
        }
    }

    func testUnknownCompressedPathAndMismatchedRawCounterpartRemainHeld() throws {
        for name in ["synthetic.json.zlib", "strap.unknown.v1-" + String(repeating: "a", count: 64) + ".json.zlib",
                     key + "-" + String(repeating: "A", count: 64) + ".json.zlib",
                     "interrupted.json.zlib.tmp"] {
            XCTAssertThrowsError(try N.leaf(name))
        }
        try fixture { source, stage in
            let data = Data([0, 1, 2, 3, 4])
            let saved = try compressed(data, key: key, source: source)
            let conflict = source.appendingPathComponent(saved.1)
            let changed = Data([9, 1, 2, 3, 4])
            try changed.write(to: conflict)
            var consumed = false
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: stage) { _ in
                consumed = true
            })
            XCTAssertFalse(consumed)
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
            XCTAssertEqual(try Data(contentsOf: conflict), changed)
        }
        try fixture { source, stage in
            let unknown = source.appendingPathComponent("synthetic.json.zlib")
            let bytes = Data([0x78, 0x9c, 0, 1])
            try bytes.write(to: unknown)
            var consumed = false
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: stage) { _ in
                consumed = true
            })
            XCTAssertFalse(consumed)
            XCTAssertEqual(try Data(contentsOf: unknown), bytes)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty)
        }
    }

    func testCancellationAndSourceOrDerivedChangeCannotCompleteScope() throws {
        try fixture { source, stage in
            let bytes = Data(repeating: 4, count: 100_000)
            let saved = try compressed(bytes, key: key, source: source)
            var consumed = false
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: stage,
                check: { throw CancellationError() }) { _ in consumed = true })
            XCTAssertFalse(consumed)
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty)
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: stage) { copy in
                let raw = copy.directory.appendingPathComponent(saved.1)
                let handle = try FileHandle(forWritingTo: raw)
                defer { try? handle.close() }
                try handle.seek(toOffset: 5)
                try handle.write(contentsOf: Data([9]))
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)],
                    ofItemAtPath: raw.path)
            })
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
            // A real new source arrival after the copy is a hold, not a
            // current receipt or a reason to discard the older source.
            let arrival = source.appendingPathComponent("new-evidence.json")
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: stage) { _ in
                try Data([7]).write(to: arrival)
            })
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
            XCTAssertEqual(try Data(contentsOf: arrival), Data([7]))
        }
    }

    func testSourceSymlinkAndDirectoryAliasNeverGainWriteAuthority() throws {
        try fixture { source, stage in
            let target = stage.appendingPathComponent("owned-target.json")
            let bytes = Data([1, 2, 3])
            try bytes.write(to: target)
            let alias = source.appendingPathComponent("synthetic.json")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
            var consumed = false
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: stage) { _ in
                consumed = true
            })
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: source) { _ in
                consumed = true
            })
            XCTAssertFalse(consumed)
            XCTAssertEqual(try Data(contentsOf: target), bytes)
            XCTAssertEqual(try Data(contentsOf: alias), bytes)
        }
    }
    func testAggregateEncodedWorkRejectsBeforePrivateOutputOrConsumer() throws {
        try fixture { source, stage in
            let a = try compressed(Data([1]), key: key, source: source)
            let b = try compressed(Data([2]), key: "strap.capture.summary.v1", source: source)
            let limit = N.Limits(encodedBytes: 1024, decodedBytes: 1024, totalDecodedBytes: 1024,
                files: 10, totalEncodedBytes: Int64(a.2.count + b.2.count - 1))
            var consumed = false
            XCTAssertThrowsError(try N.withOwnedCopy(source: source, stageParent: stage, limits: limit) { _ in
                consumed = true
            })
            XCTAssertFalse(consumed)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty)
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
            XCTAssertEqual(try Data(contentsOf: b.0), b.2)
        }
    }

    #if os(iOS) && DEBUG
    private func requireNativePreflight(_ parent: URL) throws {
        do {
            try N.testNativeProtectionReadiness(stageParent: parent)
        } catch N.Failure.protectionUnavailable {
            // Only an empty genuine metadata probe may establish platform
            // unavailability. A later metadata loss is an ordinary failure.
            throw XCTSkip("Native Complete/exclusion could not be established in the empty preflight; physical iPhone gate remains.")
        }
    }

    private func requireActualNativeStage(_ source: URL, _ parent: URL,
                                         _ action: (N.Copy) throws -> Void) throws {
        try requireNativePreflight(parent)
        try N.withProtectedOwnedCopy(source: source, stageParent: parent, prepare: action)
    }

    func testNativeProtectedStageUsesExclusiveSameParentRenameAndExactReadbackWhenAvailable() throws {
        try fixture { source, parent in
            let raw = Data(repeating: 0x5a, count: 100_013)
            let saved = try compressed(raw, key: key, source: source)
            try requireActualNativeStage(source, parent) { copy in
                XCTAssertTrue(copy.directory.lastPathComponent.hasPrefix("vault-verified-"))
                XCTAssertEqual(copy.records.count, 1)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path),
                    [copy.directory.lastPathComponent])
                let output = copy.directory.appendingPathComponent(saved.1)
                XCTAssertEqual(try Data(contentsOf: output), raw)
                for url in [copy.directory, output] {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let value = attrs[.protectionKey]
                    XCTAssertTrue((value as? FileProtectionType) == .complete
                        || (value as? String) == FileProtectionType.complete.rawValue)
                    XCTAssertEqual(try URL(fileURLWithPath: url.path)
                        .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
                }
            }
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
        }
    }

    func testNativeProtectedStageCancelledPreparationDoesNotRemoveSourceWhenAvailable() throws {
        try fixture { source, parent in
            let saved = try compressed(Data([1, 2, 3]), key: key, source: source)
            var reached = false
            do {
                try requireActualNativeStage(source, parent) { _ in
                    reached = true
                    throw CancellationError()
                }
                XCTFail("Cancellation must not complete the private stage")
            } catch is CancellationError { }
            XCTAssertTrue(reached)
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
            // The DEBUG callback could have escaped its URL. A failed
            // operation after exposure never infers cleanup authority.
            let names = try FileManager.default.contentsOfDirectory(atPath: parent.path)
            XCTAssertEqual(names.count, 1)
            let retained = parent.appendingPathComponent(try XCTUnwrap(names.first), isDirectory: true)
            XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent(saved.1)), Data([1, 2, 3]))
        }
    }

    func testNativeProtectedStageCancellationBeforeExposureCleansOnlyOwnedDerivedWhenAvailable() throws {
        try fixture { source, parent in
            let saved = try compressed(Data(repeating: 7, count: 1000), key: key, source: source)
            try requireNativePreflight(parent)
            var entered = false, cancelled = false
            XCTAssertThrowsError(try N.withProtectedOwnedCopy(source: source, stageParent: parent, check: {
                let names = try FileManager.default.contentsOfDirectory(atPath: parent.path)
                for name in names where name.hasPrefix("vault-normalization-") {
                    let owned = parent.appendingPathComponent(name, isDirectory: true)
                    if try FileManager.default.contentsOfDirectory(atPath: owned.path).contains(saved.1) {
                        cancelled = true
                        throw CancellationError()
                    }
                }
            }) { _ in entered = true }) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertTrue(cancelled)
            XCTAssertFalse(entered)
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
            // Original exact owned cleanup assertion, now at the safe
            // pre-exposure boundary; callback-exposed stages are retained.
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }

    func testNativeProtectedStageChangedDerivedEvidenceIsRetainedWhenAvailable() throws {
        try fixture { source, parent in
            let saved = try compressed(Data([4, 5, 6]), key: key, source: source)
            var altered: URL?
            do {
                try requireActualNativeStage(source, parent) { copy in
                    let output = copy.directory.appendingPathComponent(saved.1)
                    let writer = try FileHandle(forWritingTo: output)
                    defer { try? writer.close() }
                    try writer.seek(toOffset: 0)
                    try writer.write(contentsOf: Data([9]))
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)],
                        ofItemAtPath: output.path)
                    altered = output
                }
                XCTFail("Changed private copy must not complete")
            } catch N.Failure.changed { }
            let output = try XCTUnwrap(altered)
            XCTAssertEqual(try Data(contentsOf: output), Data([9, 5, 6]))
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
        }
    }
    #endif

    private func expectedRecord(_ data: Data, key: String = "strap.days.v1") -> N.LogicalRecord {
        let digest = PersistenceDiagnostics.digest(data)
        return .init(name: key + "-" + digest + ".json", bytes: Int64(data.count), sha256: digest)
    }

    func testReadOnlyPairProofDistinguishesAbsentWholeVaultAndEquivalentRepresentations() throws {
        try fixture { support, _ in
            let raw = Data([1, 2, 3, 4])
            let record = expectedRecord(raw)
            let absent = try N.inspectExistingTypedPairs(support: support, expected: [record])
            XCTAssertTrue(absent.wholeVaultAbsent)
            XCTAssertEqual(absent.pairs, [.init(rawName: record.name, raw: .absent, compressed: .absent)])
            try absent.requireCurrent()
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            XCTAssertThrowsError(try absent.requireCurrent())
            let empty = try N.inspectExistingTypedPairs(support: support, expected: [record])
            XCTAssertFalse(empty.wholeVaultAbsent)
            XCTAssertEqual(empty.pairs, absent.pairs)
            let saved = try compressed(raw, key: key, source: vault)
            XCTAssertThrowsError(try empty.requireCurrent())
            let retained = try N.inspectExistingTypedPairs(support: support, expected: [record])
            XCTAssertEqual(retained.pairs, [.init(rawName: record.name, raw: .absent,
                compressed: .observed(sourceName: saved.0.lastPathComponent,
                    encodedBytes: Int64(saved.2.count), logical: record))])
            try retained.requireCurrent()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.path),
                [saved.0.lastPathComponent])
            let equivalent = vault.appendingPathComponent(record.name)
            try raw.write(to: equivalent)
            XCTAssertThrowsError(try retained.requireCurrent())
            let both = try N.inspectExistingTypedPairs(support: support, expected: [record])
            XCTAssertEqual(both.pairs, [.init(rawName: record.name,
                raw: .observed(sourceName: record.name, encodedBytes: record.bytes, logical: record),
                compressed: .observed(sourceName: saved.0.lastPathComponent,
                    encodedBytes: Int64(saved.2.count), logical: record))])
            try both.requireCurrent()
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
            XCTAssertEqual(try Data(contentsOf: equivalent), raw)
        }
    }

    func testReadOnlyPairProofRejectsConflictUnknownAliasAndSymlinkWithoutMutation() throws {
        let raw = Data([1, 2, 3]), record = expectedRecord(raw)
        try fixture { support, _ in
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let saved = try compressed(raw, key: key, source: vault)
            let target = vault.appendingPathComponent(record.name)
            let changed = Data([9, 2, 3])
            try changed.write(to: target)
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record]))
            XCTAssertEqual(try Data(contentsOf: target), changed)
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
        }
        try fixture { support, _ in
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let alias = vault.appendingPathComponent(record.name.uppercased())
            try raw.write(to: alias)
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record]))
            XCTAssertEqual(try Data(contentsOf: alias), raw)
        }
        try fixture { support, stage in
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let original = stage.appendingPathComponent("owned-target.json")
            try raw.write(to: original)
            let link = vault.appendingPathComponent(record.name)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record]))
            XCTAssertEqual(try Data(contentsOf: original), raw)
        }
    }

    func testReadOnlyPairProofRejectsInvalidExpectedIdentityAndChangedCurrentObservation() throws {
        try fixture { support, _ in
            let raw = Data([1, 2, 3]), record = expectedRecord(raw)
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let target = vault.appendingPathComponent(record.name)
            try raw.write(to: target)
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support,
                expected: [.init(name: record.name, bytes: record.bytes, sha256: String(repeating: "0", count: 64))]))
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support,
                expected: [.init(name: record.name, bytes: record.bytes + 1, sha256: record.sha256)]))
            let proof = try N.inspectExistingTypedPairs(support: support, expected: [record])
            XCTAssertEqual(proof.pairs.first?.raw,
                .observed(sourceName: record.name, encodedBytes: record.bytes, logical: record))
            XCTAssertEqual(proof.pairs.first?.compressed, .absent)
            try proof.requireCurrent()
            let handle = try FileHandle(forWritingTo: target)
            try handle.seek(toOffset: 0); try handle.write(contentsOf: Data([8])); try handle.close()
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)],
                ofItemAtPath: target.path)
            XCTAssertThrowsError(try proof.requireCurrent())
            XCTAssertEqual(try Data(contentsOf: target), Data([8, 2, 3]))
        }
    }

    func testReadOnlyCollisionRefusesNonFileAndNonordinarySupportOrVault() throws {
        let record = expectedRecord(Data([1]))
        let invalid = try XCTUnwrap(URL(string: "https://example.invalid/synthetic"))
        XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: invalid, expected: [record]))
        try fixture { support, stage in
            let alias = stage.appendingPathComponent("support-link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: support)
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: alias, expected: [record]))
            let vault = support.appendingPathComponent("sleep-recovery")
            try Data([9]).write(to: vault)
            // Non-directory is an uncertain/error state, not ENOENT.
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record]))
            XCTAssertEqual(try Data(contentsOf: vault), Data([9]))
        }
        try fixture { support, stage in
            let actual = stage.appendingPathComponent("other", isDirectory: true)
            try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: false)
            let vault = support.appendingPathComponent("sleep-recovery")
            try FileManager.default.createSymbolicLink(at: vault, withDestinationURL: actual)
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record]))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: actual.path).isEmpty)
        }
    }

    func testReadOnlyCollisionHardlinkDuplicateExpectedAndAggregateEncodedLimitHold() throws {
        let data = Data([1, 2, 3]), record = expectedRecord(data)
        try fixture { support, stage in
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let original = stage.appendingPathComponent("owned-original")
            try data.write(to: original)
            let hardlink = vault.appendingPathComponent(record.name)
            try FileManager.default.linkItem(at: original, to: hardlink)
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record]))
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record, record]))
            XCTAssertEqual(try Data(contentsOf: original), data)
            XCTAssertEqual(try Data(contentsOf: hardlink), data)
        }
        // Independently valid ordinary held target: duplicate input itself
        // must be rejected, not masked by the hardlink negative above.
        try fixture { support, _ in
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let raw = vault.appendingPathComponent(record.name)
            try data.write(to: raw)
            let valid = try N.inspectExistingTypedPairs(support: support, expected: [record])
            try valid.requireCurrent()
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support, expected: [record, record])) {
                guard let failure = $0 as? N.Failure, case .unsupported = failure else {
                    return XCTFail("Duplicate expected identity must have the explicit unsupported result")
                }
            }
            XCTAssertEqual(try Data(contentsOf: raw), data)
        }
        try fixture { support, _ in
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let a = try compressed(data, key: key, source: vault)
            let second = Data([4, 5, 6])
            let b = try compressed(second, key: "strap.capture.summary.v1", source: vault)
            let limit = N.Limits(encodedBytes: 1024, decodedBytes: 1024, totalDecodedBytes: 1024,
                files: 10, totalEncodedBytes: Int64(a.2.count + b.2.count - 1))
            XCTAssertThrowsError(try N.inspectExistingTypedPairs(support: support,
                expected: [record, expectedRecord(second, key: "strap.capture.summary.v1")], limits: limit))
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
            XCTAssertEqual(try Data(contentsOf: b.0), b.2)
        }
    }

    private struct SyntheticPrivateCheckError: LocalizedError {
        var errorDescription: String? { "synthetic-private-callback-path" }
    }

    func testReadOnlyCollisionLastCheckAndFutureRecheckNeverTreatArrivalOrErrorAsAbsence() throws {
        try fixture { support, _ in
            let data = Data([5, 6, 7]), record = expectedRecord(data)
            let proof = try N.inspectExistingTypedPairs(support: support, expected: [record])
            XCTAssertThrowsError(try proof.requireCurrent(check: { throw CancellationError() })) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertThrowsError(try proof.requireCurrent(check: { throw SyntheticPrivateCheckError() })) {
                XCTAssertFalse($0.localizedDescription.contains("synthetic-private-callback-path"))
            }
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            XCTAssertThrowsError(try proof.requireCurrent(check: {
                try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            }))
            let empty = try N.inspectExistingTypedPairs(support: support, expected: [record])
            let raw = vault.appendingPathComponent(record.name)
            XCTAssertThrowsError(try empty.requireCurrent(check: { try data.write(to: raw) }))
            XCTAssertEqual(try Data(contentsOf: raw), data)
            let after = try N.inspectExistingTypedPairs(support: support, expected: [record])
            XCTAssertEqual(after.pairs.first?.raw,
                .observed(sourceName: record.name, encodedBytes: record.bytes, logical: record))
            try after.requireCurrent()
        }
    }

    private func writeSyntheticStageManifest(_ folder: URL, files: [PersistenceDiagnostics.FileRecord],
                                              purpose: String = "strap-backup") throws -> String {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["strap.settings.v1": Data("synthetic".utf8)],
            format: .xml, options: 0)
        try plist.write(to: folder.appendingPathComponent("persisted-records.plist"))
        let entries = files + [.init(path: "persisted-records.plist", bytes: plist.count,
            sha256: PersistenceDiagnostics.digest(plist))]
        let manifest = PersistenceDiagnostics.Manifest(formatVersion: 1, purpose: purpose,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), bundleIdentifier: "synthetic",
            build: "fixture", algorithmVersion: 0, database: nil, files: entries,
            persistedRecords: [], missing: [], note: "synthetic scoped test", deviceIdentity: nil)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(manifest)
        try bytes.write(to: folder.appendingPathComponent("manifest.json"))
        return PersistenceDiagnostics.digest(bytes)
    }

    private func writeTypedStageRaw(_ data: Data, folder: URL) throws
        -> (URL, N.LogicalRecord, PersistenceDiagnostics.FileRecord) {
        let record = expectedRecord(data)
        let vault = folder.appendingPathComponent("sleep-recovery", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
        let url = vault.appendingPathComponent(record.name)
        try data.write(to: url)
        return (url, record, .init(path: "sleep-recovery/" + record.name,
            bytes: data.count, sha256: record.sha256))
    }

    func testActualValidatedStageManifestAndRawProofJoinReadOnlyEquivalentCompressedTarget() throws {
        try fixture { staged, support in
            let data = Data("opaque exact synthetic producer evidence".utf8)
            let incoming = try writeTypedStageRaw(data, folder: staged)
            let digest = try writeSyntheticStageManifest(staged, files: [incoming.2])
            // The actual existing full restore validator supplies the preview
            // digest. The new proof is still only the targeted typed lane.
            let preview = try StrapBackup.validate(staged)
            XCTAssertEqual(preview.manifestSHA256, digest)
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let target = try compressed(data, key: key, source: vault)
            let proof = try N.inspectTypedRestoreCollision(stagedRoot: staged,
                expectedManifestSHA256: preview.manifestSHA256, support: support)
            XCTAssertEqual(proof.incoming.manifestSHA256, digest)
            XCTAssertEqual(proof.incoming.logicalRecords, [incoming.1])
            XCTAssertEqual(proof.incoming.manifestRecords.map(\.path), [incoming.2.path])
            XCTAssertEqual(proof.existing.pairs, [.init(rawName: incoming.1.name, raw: .absent,
                compressed: .observed(sourceName: target.0.lastPathComponent,
                    encodedBytes: Int64(target.2.count), logical: incoming.1))])
            try proof.requireCurrent()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: vault.path),
                [target.0.lastPathComponent])
            XCTAssertEqual(try Data(contentsOf: incoming.0), data)
            XCTAssertEqual(try Data(contentsOf: target.0), target.2)
            // A source stage must not be treated as the same live destination.
            XCTAssertThrowsError(try N.inspectTypedRestoreCollision(stagedRoot: staged,
                expectedManifestSHA256: preview.manifestSHA256, support: staged))
        }
    }

    func testIncomingStageRejectsManifestOrRawReplacementAndTypedFilenameDigestMismatch() throws {
        try fixture { staged, _ in
            let data = Data([1, 2, 3])
            let incoming = try writeTypedStageRaw(data, folder: staged)
            let digest = try writeSyntheticStageManifest(staged, files: [incoming.2])
            let preview = try StrapBackup.validate(staged)
            XCTAssertEqual(preview.manifestSHA256, digest)
            let proof = try N.inspectIncomingTypedVault(stagedRoot: staged,
                expectedManifestSHA256: preview.manifestSHA256)
            let manifestURL = staged.appendingPathComponent("manifest.json")
            let exact = try Data(contentsOf: manifestURL)
            try (exact + Data(" ".utf8)).write(to: manifestURL)
            XCTAssertThrowsError(try proof.requireCurrent())
            XCTAssertThrowsError(try N.inspectIncomingTypedVault(stagedRoot: staged, expectedManifestSHA256: digest))
            XCTAssertEqual(try Data(contentsOf: incoming.0), data)
        }
        try fixture { staged, _ in
            let data = Data([4, 5, 6])
            let incoming = try writeTypedStageRaw(data, folder: staged)
            let digest = try writeSyntheticStageManifest(staged, files: [incoming.2])
            let proof = try N.inspectIncomingTypedVault(stagedRoot: staged,
                expectedManifestSHA256: try StrapBackup.validate(staged).manifestSHA256)
            let changed = Data([9, 5, 6])
            try changed.write(to: incoming.0)
            XCTAssertThrowsError(try proof.requireCurrent())
            XCTAssertThrowsError(try N.inspectIncomingTypedVault(stagedRoot: staged, expectedManifestSHA256: digest))
            XCTAssertEqual(try Data(contentsOf: incoming.0), changed)
        }
        try fixture { staged, _ in
            let incoming = try writeTypedStageRaw(Data([1, 2, 3]), folder: staged)
            let changed = Data([9, 2, 3])
            try changed.write(to: incoming.0)
            let wrong = PersistenceDiagnostics.FileRecord(path: incoming.2.path, bytes: changed.count,
                sha256: PersistenceDiagnostics.digest(changed))
            let digest = try writeSyntheticStageManifest(staged, files: [wrong])
            // Historically checksum-valid bytes at this raw path are allowed,
            // but typed source admission must also bind the raw filename.
            XCTAssertEqual(try StrapBackup.validate(staged).manifestSHA256, digest)
            XCTAssertThrowsError(try N.inspectIncomingTypedVault(stagedRoot: staged, expectedManifestSHA256: digest))
            XCTAssertEqual(try Data(contentsOf: incoming.0), changed)
        }
    }

    func testIncomingOldUnlistedCompressedOpaqueOrNonBackupCannotBeRecertified() throws {
        try fixture { staged, _ in
            let vault = staged.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let saved = try compressed(Data([1, 2]), key: key, source: vault)
            let digest = try writeSyntheticStageManifest(staged, files: [])
            XCTAssertThrowsError(try StrapBackup.validate(staged))
            XCTAssertThrowsError(try N.inspectIncomingTypedVault(stagedRoot: staged, expectedManifestSHA256: digest))
            XCTAssertEqual(try Data(contentsOf: saved.0), saved.2)
        }
        try fixture { staged, _ in
            let vault = staged.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let raw = vault.appendingPathComponent("opaque.json")
            let data = Data([3, 4]); try data.write(to: raw)
            let digest = try writeSyntheticStageManifest(staged, files: [.init(path: "sleep-recovery/opaque.json",
                bytes: data.count, sha256: PersistenceDiagnostics.digest(data))])
            XCTAssertEqual(try StrapBackup.validate(staged).manifestSHA256, digest)
            // Opaque legacy bytes remain compatible with the old route, but
            // are neither inferred typed nor omitted from a typed proof.
            XCTAssertThrowsError(try N.inspectIncomingTypedVault(stagedRoot: staged, expectedManifestSHA256: digest))
            XCTAssertEqual(try Data(contentsOf: raw), data)
        }
        try fixture { staged, _ in
            let incoming = try writeTypedStageRaw(Data([5]), folder: staged)
            let digest = try writeSyntheticStageManifest(staged, files: [incoming.2], purpose: "diagnostics")
            XCTAssertThrowsError(try N.inspectIncomingTypedVault(stagedRoot: staged, expectedManifestSHA256: digest))
            XCTAssertEqual(try Data(contentsOf: incoming.0), Data([5]))
        }
    }

    func testJointReadOnlyProofRejectsLateTargetOrSourceArrivalWithoutActivation() throws {
        try fixture { staged, support in
            let data = Data([1, 2, 3])
            let incoming = try writeTypedStageRaw(data, folder: staged)
            let digest = try writeSyntheticStageManifest(staged, files: [incoming.2])
            let vault = support.appendingPathComponent("sleep-recovery", isDirectory: true)
            try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: false)
            let proof = try N.inspectTypedRestoreCollision(stagedRoot: staged,
                expectedManifestSHA256: try StrapBackup.validate(staged).manifestSHA256, support: support)
            guard let first = proof.existing.pairs.first else { return XCTFail("Expected typed pair") }
            XCTAssertEqual(first.raw, .absent)
            XCTAssertEqual(first.compressed, .absent)
            try proof.requireCurrent()
            let arrival = vault.appendingPathComponent(incoming.1.name)
            XCTAssertThrowsError(try proof.requireCurrent(check: { try data.write(to: arrival) }))
            let next = try N.inspectTypedRestoreCollision(stagedRoot: staged,
                expectedManifestSHA256: digest, support: support)
            let extra = incoming.0.deletingLastPathComponent().appendingPathComponent("unknown.json")
            XCTAssertThrowsError(try next.requireCurrent(check: { try Data([7]).write(to: extra) }))
            XCTAssertEqual(try Data(contentsOf: incoming.0), data)
            XCTAssertEqual(try Data(contentsOf: arrival), data)
            XCTAssertEqual(try Data(contentsOf: extra), Data([7]))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), ["sleep-recovery"])
        }
    }

    #if os(iOS)
    func testCheckedTransportNativeCreatorReadsActualProducerAndBlocksRestorePreflight() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let first = Data((0..<132_019).map { UInt8(truncatingIfNeeded: $0) })
            let second = Data("exact opaque synthetic checkpoint".utf8)
            let a = try compressed(first, key: key, source: source)
            let b = try compressed(second, key: "strap.capture.summary.v1", source: source)
            let raw = source.appendingPathComponent(b.1)
            try second.write(to: raw)
            let url = try N.testCheckedVaultTransport(source: source, stageParent: parent)
            XCTAssertTrue(url.deletingLastPathComponent().lastPathComponent.hasPrefix("checked-evidence-ready-"))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path),
                [url.deletingLastPathComponent().lastPathComponent])
            let archive = try Archive(url: url, accessMode: .read)
            let marker = "strap-checked-evidence-export-v1.json"
            var iterator = archive.makeIterator()
            XCTAssertEqual(iterator.next()?.path, marker)
            XCTAssertFalse(StrapBackup.allowedPath(marker))
            let entries = Array(archive)
            XCTAssertEqual(Set(entries.map(\.path)), Set([marker, "manifest.json", "persisted-records.plist",
                "sleep-recovery/" + a.1, "sleep-recovery/" + b.1]))
            func extract(_ path: String) throws -> Data {
                let member = try XCTUnwrap(archive[path])
                var output = Data()
                _ = try archive.extract(member) { output.append($0) }
                return output
            }
            XCTAssertEqual(try extract("sleep-recovery/" + a.1), first)
            XCTAssertEqual(try extract("sleep-recovery/" + b.1), second)
            let manifestBytes = try extract("manifest.json")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
            XCTAssertEqual(manifest.purpose, "strap-checked-evidence-export-v1")
            XCTAssertEqual(manifest.files.filter { $0.path.hasPrefix("sleep-recovery/") }.count, 2)
            try PersistenceDiagnostics.verifyPackagedArchive(url, expected: manifest.files + [
                .init(path: "manifest.json", bytes: manifestBytes.count, sha256: PersistenceDiagnostics.digest(manifestBytes))
            ])
            // Exact current legacy restorer rejects the explicit first
            // marker in its path preflight, before extracting any entry.
            XCTAssertThrowsError(try StrapBackup.inspect(url)) { error in
                XCTAssertTrue(error.localizedDescription.contains("Unsafe, unknown or duplicate backup path"))
            }
            for member in [url.deletingLastPathComponent(), url] {
                let attributes = try FileManager.default.attributesOfItem(atPath: member.path)
                let protection = attributes[.protectionKey]
                XCTAssertTrue((protection as? FileProtectionType) == .complete
                    || (protection as? String) == FileProtectionType.complete.rawValue)
                XCTAssertEqual(try URL(fileURLWithPath: member.path)
                    .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
            }
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
            XCTAssertEqual(try Data(contentsOf: b.0), b.2)
            XCTAssertEqual(try Data(contentsOf: raw), second)
            // No overwrite/reuse of the previous derived final.
            XCTAssertThrowsError(try N.testCheckedVaultTransport(source: source, stageParent: parent)) {
                guard let failure = $0 as? N.Failure, case .occupied = failure else { return XCTFail("Expected retained export refusal") }
            }
            XCTAssertEqual(try extract("sleep-recovery/" + a.1), first)
        }
    }

    func testCheckedTransportUnknownRetainedPartialAndPreCancelledRequestDoNotCreateOutput() throws {
        try fixture { source, parent in
            let a = try compressed(Data([1, 2, 3]), key: key, source: source)
            let existing = parent.appendingPathComponent("checked-evidence-partial-unknown", isDirectory: true)
            try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false)
            let sentinel = existing.appendingPathComponent("unknown")
            let original = Data([0, 1, 2]); try original.write(to: sentinel)
            XCTAssertThrowsError(try N.testCheckedVaultTransport(source: source, stageParent: parent)) {
                guard let failure = $0 as? N.Failure, case .occupied = failure else { return XCTFail("Expected occupied") }
            }
            XCTAssertEqual(try Data(contentsOf: sentinel), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), [existing.lastPathComponent])
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
        }
        try fixture { source, parent in
            let a = try compressed(Data([4, 5, 6]), key: key, source: source)
            let cancellation = N.CheckedExportCancellation()
            cancellation.cancel()
            XCTAssertThrowsError(try N.testCheckedVaultTransport(source: source, stageParent: parent,
                cancellation: cancellation)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
        }
    }

    func testCheckedTransportRefusesMalformedAndUnknownSourceWithoutFinalPublication() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let a = try compressed(Data([1, 2, 3]), key: key, source: source)
            let malformed = a.2 + Data([0])
            try malformed.write(to: a.0)
            XCTAssertThrowsError(try N.testCheckedVaultTransport(source: source, stageParent: parent)) {
                guard let failure = $0 as? N.Failure, case .corrupt = failure else { return XCTFail("Expected corrupt stream") }
            }
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: parent.path)
                .contains(where: { $0.hasPrefix("checked-evidence-ready-") }))
            XCTAssertEqual(try Data(contentsOf: a.0), malformed)
        }
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let a = try compressed(Data([4, 5, 6]), key: key, source: source)
            let unknown = source.appendingPathComponent("opaque.json")
            let bytes = Data([7, 8]); try bytes.write(to: unknown)
            XCTAssertThrowsError(try N.testCheckedVaultTransport(source: source, stageParent: parent)) {
                guard let failure = $0 as? N.Failure, case .unsupported = failure else { return XCTFail("Expected untyped source refusal") }
            }
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: parent.path)
                .contains(where: { $0.hasPrefix("checked-evidence-ready-") }))
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
            XCTAssertEqual(try Data(contentsOf: unknown), bytes)
        }
    }

    func testCheckedTransportTrustedCancellationAfterSealDoesNotPublish() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let a = try compressed(Data(repeating: 3, count: 80_003), key: key, source: source)
            XCTAssertThrowsError(try N.testCheckedVaultTransport(source: source, stageParent: parent,
                fault: .cancelBeforePublication)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: parent.path)
                .contains(where: { $0.hasPrefix("checked-evidence-ready-") }))
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
        }
    }

    func testCheckedTransportChangedOriginalCreatorCannotPublishOrBeCleanedAsKnown() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let a = try compressed(Data(repeating: 7, count: 65_537), key: key, source: source)
            XCTAssertThrowsError(try N.testCheckedVaultTransport(source: source, stageParent: parent,
                fault: .mutateOwnCreatorAfterSeal)) {
                guard let failure = $0 as? N.Failure, case .changed = failure else { return XCTFail("Expected changed creator rejection") }
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: parent.path)
            XCTAssertFalse(names.contains(where: { $0.hasPrefix("checked-evidence-ready-") }))
            let retained = try XCTUnwrap(names.first(where: { $0.hasPrefix("checked-evidence-partial-") }))
            let file = parent.appendingPathComponent(retained).appendingPathComponent("checked-data.zip")
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            XCTAssertEqual(try handle.read(upToCount: 1), Data([0]))
            XCTAssertEqual(try Data(contentsOf: a.0), a.2)
        }
    }
    #endif

    #if os(iOS)
    func testProtectedOrdinaryMemberExactLogicalRoleAcrossPiecesAndEmptyInput() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let bytes = Data((0..<700_019).map { UInt8(truncatingIfNeeded: $0) })
            let original = source.appendingPathComponent("strap-history-v18.json")
            try bytes.write(to: original)
            let digest = PersistenceDiagnostics.digest(bytes)
            let result = try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory, expectedSHA256: digest)
            XCTAssertEqual(result.path, "strap-history-v18.json")
            XCTAssertEqual(result.bytes, bytes.count)
            XCTAssertEqual(result.sha256, digest)
            XCTAssertEqual(try Data(contentsOf: original), bytes)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let gpsParent = source.appendingPathComponent("Strap", isDirectory: true)
            try FileManager.default.createDirectory(at: gpsParent, withIntermediateDirectories: false)
            let original = gpsParent.appendingPathComponent("gps-runs-v2.json")
            let bytes = Data()
            try bytes.write(to: original)
            let result = try N.testProtectedOrdinaryMember(sourceParent: gpsParent, stageParent: parent,
                role: .gpsRunIndex, maximumBytes: 0)
            XCTAssertEqual(result.path, "Strap/gps-runs-v2.json")
            XCTAssertEqual(result.bytes, 0)
            XCTAssertEqual(result.sha256, PersistenceDiagnostics.digest(bytes))
            XCTAssertEqual(try Data(contentsOf: original), bytes)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }

    func testProtectedOrdinaryMemberRejectsSymlinkAndHardlinkBeforeSpoolBirth() throws {
        try fixture { source, parent in
            let bytes = Data([1, 2, 3])
            let real = source.appendingPathComponent("actual")
            try bytes.write(to: real)
            let selected = source.appendingPathComponent("strap-history-v18.json")
            try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: real)
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
            XCTAssertEqual(try Data(contentsOf: real), bytes)
        }
        try fixture { source, parent in
            let bytes = Data([4, 5, 6])
            let real = source.appendingPathComponent("actual")
            try bytes.write(to: real)
            try FileManager.default.linkItem(at: real, to: source.appendingPathComponent("strap-history-v18.json"))
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
            XCTAssertEqual(try Data(contentsOf: real), bytes)
        }
    }

    func testProtectedOrdinaryMemberEarlyBudgetCancellationAndUnknownSpoolRetained() throws {
        try fixture { source, parent in
            let bytes = Data([1, 2, 3, 4])
            let original = source.appendingPathComponent("strap-history-v18.json")
            try bytes.write(to: original)
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory, maximumBytes: 3)) {
                guard let failure = $0 as? N.Failure, case .budget = failure
                else { return XCTFail("Expected size refusal") }
            }
            let cancel = N.CheckedExportCancellation()
            cancel.cancel()
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory, cancellation: cancel)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
            let prior = parent.appendingPathComponent("checked-ordinary-partial-unknown", isDirectory: true)
            try FileManager.default.createDirectory(at: prior, withIntermediateDirectories: false)
            let sentinel = prior.appendingPathComponent("retained")
            try Data([9]).write(to: sentinel)
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory)) {
                guard let failure = $0 as? N.Failure, case .occupied = failure
                else { return XCTFail("Expected occupied spool") }
            }
            XCTAssertEqual(try Data(contentsOf: sentinel), Data([9]))
            XCTAssertEqual(try Data(contentsOf: original), bytes)
        }
    }

    func testProtectedOrdinaryMemberWrongDigestAndCancelAfterSealRefuseResult() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let bytes = Data(repeating: 3, count: 280_001)
            let original = source.appendingPathComponent("strap-history-v18.json")
            try bytes.write(to: original)
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory, expectedSHA256: String(repeating: "0", count: 64))) {
                guard let failure = $0 as? N.Failure, case .changed = failure
                else { return XCTFail("Expected byte identity mismatch") }
            }
            XCTAssertEqual(try Data(contentsOf: original), bytes)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory, fault: .cancelAfterSeal)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(try Data(contentsOf: original), bytes)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }

    func testProtectedOrdinaryMemberChangedDerivedCreatorRefusesResultAndUnknownCleanup() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let bytes = Data(repeating: 7, count: 70_003)
            let original = source.appendingPathComponent("strap-history-v18.json")
            try bytes.write(to: original)
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory, fault: .mutateOwnAfterSeal)) {
                guard let failure = $0 as? N.Failure, case .changed = failure
                else { return XCTFail("Expected changed creator refusal") }
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: parent.path)
            let retained = try XCTUnwrap(names.first(where: { $0.hasPrefix("checked-ordinary-partial-") }))
            let root = parent.appendingPathComponent(retained)
            let physical = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: root.path).first)
            XCTAssertTrue(physical.hasPrefix("ordinary-member-"))
            XCTAssertNotEqual(physical, original.lastPathComponent)
            let handle = try FileHandle(forReadingFrom: root.appendingPathComponent(physical))
            defer { try? handle.close() }
            XCTAssertEqual(try handle.read(upToCount: 1), Data([0xff]))
            XCTAssertEqual(try Data(contentsOf: original), bytes)
        }
    }
    #endif

    func testCheckedStoredZIP32StrictIndependentParserCanonicalAndMalformedSyntheticBytes() throws {
        try N.testStoredZIP32Parser(fault: .none)
        for fault in N.StoredZIP32ParserTestFault.allCases where fault != .none {
            XCTAssertThrowsError(try N.testStoredZIP32Parser(fault: fault), "Accepted invalid stored ZIP: \(fault)")
        }
    }

    #if os(iOS)
    func testCheckedStoredZIP32JointProtectedPlistLegacyAndNormalizedProducerBytes() throws {
        try fixture { source, parent in
            try requireNativePreflight(parent)
            let ordinary = source.deletingLastPathComponent().appendingPathComponent("ordinary", isDirectory: true)
            try FileManager.default.createDirectory(at: ordinary, withIntermediateDirectories: false)
            let older = Data((0..<260_003).map { UInt8(truncatingIfNeeded: $0) })
            let current = Data((0..<310_007).map { UInt8(truncatingIfNeeded: $0 / 7) })
            let compressed = try self.compressed(older, key: key, source: source)
            let original = ordinary.appendingPathComponent("strap-history-v18.json")
            try current.write(to: original)
            let zip = try N.testCheckedVaultTransport(source: source, stageParent: parent, ordinarySource: ordinary)
            let archive = try Archive(url: zip, accessMode: .read)
            func bytes(_ path: String) throws -> Data {
                let member = try XCTUnwrap(archive[path])
                var data = Data()
                _ = try archive.extract(member) { data.append($0) }
                return data
            }
            XCTAssertEqual(try bytes("sleep-recovery/" + compressed.1), older)
            XCTAssertEqual(try bytes("strap-history-v18.json"), current)
            let plist = try PropertyListSerialization.propertyList(from: bytes("persisted-records.plist"),
                options: [], format: nil)
            let dictionary = try XCTUnwrap(plist as? [String: Data])
            XCTAssertEqual(dictionary["strap.settings.v1"], Data("synthetic-only".utf8))
            let manifestBytes = try bytes("manifest.json")
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
            XCTAssertEqual(manifest.purpose, "strap-checked-evidence-export-v1")
            XCTAssertEqual(Set(manifest.files.map(\.path)), Set(["strap-checked-evidence-export-v1.json",
                "persisted-records.plist", "sleep-recovery/" + compressed.1, "strap-history-v18.json"]))
            try PersistenceDiagnostics.verifyPackagedArchive(zip, expected: manifest.files + [
                .init(path: "manifest.json", bytes: manifestBytes.count, sha256: PersistenceDiagnostics.digest(manifestBytes))
            ])
            XCTAssertThrowsError(try StrapBackup.inspect(zip)) { error in
                XCTAssertTrue(error.localizedDescription.contains("Unsafe, unknown or duplicate backup path"))
            }
            XCTAssertEqual(try Data(contentsOf: original), current)
            XCTAssertEqual(try Data(contentsOf: compressed.0), compressed.2)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path),
                [zip.deletingLastPathComponent().lastPathComponent])
        }
    }

    func testProtectedOrdinaryMemberRejectsActualDifferentUTF8SpellingBeforeSpoolBirth() throws {
        try fixture { source, parent in
            let original = source.appendingPathComponent("STRAP-HISTORY-V18.JSON")
            let bytes = Data([1, 2, 3])
            try bytes.write(to: original)
            XCTAssertThrowsError(try N.testProtectedOrdinaryMember(sourceParent: source, stageParent: parent,
                role: .legacyHistory)) { error in
                guard let failure = error as? N.Failure, case .changed = failure
                else { return XCTFail("Expected exact source spelling refusal") }
            }
            XCTAssertEqual(try Data(contentsOf: original), bytes)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }
    #endif

    func testCheckedStoredZIP32StrictDecodedJSONKeysRejectDuplicatesAndUnknownNestedFields() throws {
        try N.testStoredZIP32Parser(fault: .none)
        let faults: [N.StoredZIP32ParserTestFault] = [.duplicateJSONKey, .escapedDuplicateJSONKey,
            .unknownJSONKey, .nestedDuplicateJSONKey, .nestedUnknownJSONKey]
        for fault in faults {
            XCTAssertThrowsError(try N.testStoredZIP32Parser(fault: fault)) { error in
                guard let failure = error as? N.Failure, case .corrupt = failure
                else { return XCTFail("Expected strict decoded-key schema refusal: \(fault)") }
            }
        }
    }

    #if os(iOS)
    func testCheckedStoredZIP32JointRecursiveCaptureCensusPreservesAllEligibleLiteralEvidence() throws {
        try fixture { source, stage in
            try requireNativePreflight(stage)
            let docs = source.deletingLastPathComponent().appendingPathComponent("synthetic-documents", isDirectory: true)
            let captures = docs.appendingPathComponent("captures", isDirectory: true)
            let passive = captures.appendingPathComponent("passive", isDirectory: true)
            try FileManager.default.createDirectory(at: passive, withIntermediateDirectories: true)
            let top = Data((0..<80_003).map { UInt8(truncatingIfNeeded: $0) })
            let nested = Data("synthetic passive evidence, not a source registration".utf8)
            let unicode = Data([8, 9, 10])
            let topURL = captures.appendingPathComponent("session.bin")
            let nestedURL = passive.appendingPathComponent("sample.jsonl")
            let unicodeName = "caf\u{00e9}.raw"
            let unicodeURL = passive.appendingPathComponent(unicodeName)
            try top.write(to: topURL); try nested.write(to: nestedURL); try unicode.write(to: unicodeURL)
            let prior = try compressed(Data(repeating: 7, count: 70_003), key: key, source: source)
            let zip = try N.testCheckedVaultTransport(source: source, stageParent: stage, captureDocuments: docs)
            let archive = try Archive(url: zip, accessMode: .read)
            func actual(_ path: String) throws -> Data {
                let entry = try XCTUnwrap(archive[path])
                var data = Data()
                _ = try archive.extract(entry) { data.append($0) }
                return data
            }
            XCTAssertEqual(try actual("captures/session.bin"), top)
            XCTAssertEqual(try actual("captures/passive/sample.jsonl"), nested)
            XCTAssertEqual(try actual("captures/passive/" + unicodeName), unicode)
            let manifestBytes = try actual("manifest.json")
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let manifest = try decoder.decode(PersistenceDiagnostics.Manifest.self, from: manifestBytes)
            XCTAssertEqual(Set(manifest.files.filter { $0.path.hasPrefix("captures/") }.map(\.path)),
                Set(["captures/session.bin", "captures/passive/sample.jsonl", "captures/passive/" + unicodeName]))
            try PersistenceDiagnostics.verifyPackagedArchive(zip, expected: manifest.files + [
                .init(path: "manifest.json", bytes: manifestBytes.count, sha256: PersistenceDiagnostics.digest(manifestBytes))
            ])
            XCTAssertEqual(try Data(contentsOf: topURL), top)
            XCTAssertEqual(try Data(contentsOf: nestedURL), nested)
            XCTAssertEqual(try Data(contentsOf: unicodeURL), unicode)
            XCTAssertEqual(try Data(contentsOf: prior.0), prior.2)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stage.path),
                [zip.deletingLastPathComponent().lastPathComponent])
        }
    }

    func testCaptureCensusActualAbsentUnknownAliasAndSymlinkDoNotInferMissingAsEmpty() throws {
        try fixture { docs, _ in
            // Explicit currently absent source is admitted only as absence.
            try N.testCaptureCensus(documents: docs)
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs, afterAdmission: {
                try FileManager.default.createDirectory(at: docs.appendingPathComponent("captures"),
                    withIntermediateDirectories: false)
            }))
        }
        try fixture { docs, _ in
            let aliases = docs.appendingPathComponent("CAPTURES", isDirectory: true)
            try FileManager.default.createDirectory(at: aliases, withIntermediateDirectories: false)
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: aliases.path).isEmpty)
        }
        try fixture { docs, _ in
            let captures = docs.appendingPathComponent("captures", isDirectory: true)
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: false)
            let unknown = captures.appendingPathComponent("unresolved.tmp")
            let bytes = Data([1, 2])
            try bytes.write(to: unknown)
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs))
            XCTAssertEqual(try Data(contentsOf: unknown), bytes)
        }
        try fixture { docs, _ in
            let captures = docs.appendingPathComponent("captures", isDirectory: true)
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: false)
            let actual = docs.appendingPathComponent("actual")
            let bytes = Data([3, 4]); try bytes.write(to: actual)
            try FileManager.default.createSymbolicLink(at: captures.appendingPathComponent("session.bin"),
                withDestinationURL: actual)
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs))
            XCTAssertEqual(try Data(contentsOf: actual), bytes)
        }
    }

    func testCaptureCensusLateSameSizeChangeOrNewNestedMemberRefusesExactInitialProof() throws {
        try fixture { docs, _ in
            let nested = docs.appendingPathComponent("captures/passive", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            let original = nested.appendingPathComponent("session.bin")
            try Data([1, 2, 3]).write(to: original)
            try N.testCaptureCensus(documents: docs)
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs, afterAdmission: {
                try Data([9, 2, 3]).write(to: original)
            }))
            XCTAssertEqual(try Data(contentsOf: original), Data([9, 2, 3]))
            let arrival = nested.appendingPathComponent("late.raw")
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs, afterAdmission: {
                try Data([7]).write(to: arrival)
            }))
            XCTAssertEqual(try Data(contentsOf: arrival), Data([7]))
        }
    }
    #endif

    func testStrictManifestCancellationPollCannotBeSkippedByEscapedStringSteps() throws {
        XCTAssertThrowsError(try N.testStrictManifestStringCancellationThreshold()) {
            XCTAssertTrue($0 is CancellationError, "Expected bounded consumed-byte cancellation poll")
        }
    }

    #if os(iOS)
    func testCaptureCensusSyntheticScopeAndDescriptorDepthBoundsAreFailClosed() throws {
        let temp = FileManager.default.temporaryDirectory
        for outside in [temp, temp.deletingLastPathComponent()] {
            XCTAssertThrowsError(try N.testCaptureCensus(documents: outside)) { error in
                guard let failure = error as? N.Failure, case .unsupported = failure
                else { return XCTFail("Expected strict temp-descendant refusal") }
            }
        }
        try fixture { docs, _ in
            var leaf = docs.appendingPathComponent("captures", isDirectory: true)
            try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: false)
            for index in 0..<17 {
                leaf = leaf.appendingPathComponent("d" + String(index), isDirectory: true)
                try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: false)
            }
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs)) { error in
                guard let failure = error as? N.Failure, case .budget = failure
                else { return XCTFail("Expected pre-open depth refusal") }
            }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: leaf.path).isEmpty)
        }
        try fixture { docs, _ in
            let captures = docs.appendingPathComponent("captures", isDirectory: true)
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: false)
            for index in 0..<128 {
                try FileManager.default.createDirectory(at: captures.appendingPathComponent("dir-" + String(index)),
                    withIntermediateDirectories: false)
            }
            XCTAssertThrowsError(try N.testCaptureCensus(documents: docs)) { error in
                guard let failure = error as? N.Failure, case .budget = failure
                else { return XCTFail("Expected pre-open retained descriptor refusal") }
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: captures.path).count, 128)
        }
    }
    #endif

    func testCheckedStoredZIP32ConservativeFullCaseFoldAliasRefusesBeforeManifestAcceptance() throws {
        XCTAssertThrowsError(try N.testStoredZIP32Parser(fault: .captureFullCaseFoldAlias)) { error in
            guard let failure = error as? N.Failure, case .corrupt = failure
            else { return XCTFail("Expected decoded full-case-fold archive alias refusal") }
        }
    }

}
#endif
