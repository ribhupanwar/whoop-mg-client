import Foundation

/// Bounded comparison with the pinned 50.41.1.0 R22 writers. These are
/// observations of a reference layout, never authenticated firmware identity,
/// current sleep state, sample freshness, or calibrated optical measurements.
struct V22ReferenceOpticalCoverage: Equatable {
    struct Observation: Equatable {
        let tag: UInt8
        let statusWordRaw: UInt32
        let writtenPositions: [Int]
        let unambiguousPrefixPositions: [Int]
        let unwrittenWordsRaw: [UInt16]

        var statusCodeRaw: UInt8 { UInt8((statusWordRaw >> 29) & 3) }
        var ambiguousWindows: Int {
            zip(writtenPositions, unambiguousPrefixPositions).filter { $0.0 != $0.1 }.count
        }
    }

    struct TagCoverage: Equatable {
        fileprivate(set) var observations = 0
        fileprivate(set) var writtenPositions = 0
        fileprivate(set) var unambiguousPrefixPositions = 0
        fileprivate(set) var ambiguousWindows = 0
        fileprivate(set) var statusCodeCounts: [UInt8: Int] = [:]
    }

    private(set) var byTag: [UInt8: TagCoverage] = [:]
    var observations: Int { byTag.values.reduce(0) { $0 + $1.observations } }
    var writtenPositions: Int { byTag.values.reduce(0) { $0 + $1.writtenPositions } }
    var unambiguousPrefixPositions: Int { byTag.values.reduce(0) { $0 + $1.unambiguousPrefixPositions } }
    var ambiguousWindows: Int { byTag.values.reduce(0) { $0 + $1.ambiguousWindows } }

    /// Caller already validates the transport. The exact inner shape is
    /// checked here; unsupported tags/subversions remain opaque.
    static func inspect(_ inner: [UInt8]) -> Observation? {
        guard inner.count == 176, inner[0] == 0x2F, inner[1] == 22,
              inner[14] == 0 else { return nil }
        let tag = inner[13]
        let anchors: [Int]
        let deltaCount: Int
        let statusOffset: Int
        switch tag {
        case 1, 2, 4:
            anchors = [15]; deltaCount = 49; statusOffset = 117
        case 3:
            anchors = [15, 67]; deltaCount = 23; statusOffset = 119
        default:
            return nil
        }
        func u16(_ offset: Int) -> UInt16 {
            UInt16(inner[offset]) | (UInt16(inner[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(u16(offset)) | (UInt32(u16(offset + 2)) << 16)
        }
        // A clipped delta makes that sample and every following sample
        // ambiguous. Tag-3 gap words are not part of either writer window.
        let prefixes = anchors.map { anchor -> Int in
            for i in 0..<deltaCount {
                let delta = u16(anchor + 4 + i * 2)
                if delta == 0x8000 || delta == 0x7FFF { return i + 1 }
            }
            return deltaCount + 1
        }
        return Observation(tag: tag, statusWordRaw: u32(statusOffset),
            writtenPositions: anchors.map { _ in deltaCount + 1 },
            unambiguousPrefixPositions: prefixes,
            unwrittenWordsRaw: tag == 3 ? [u16(65), u16(117)] : [])
    }

    mutating func record(_ inner: [UInt8]) {
        guard let observation = Self.inspect(inner) else { return }
        var coverage = byTag[observation.tag] ?? TagCoverage()
        coverage.observations += 1
        coverage.writtenPositions += observation.writtenPositions.reduce(0, +)
        coverage.unambiguousPrefixPositions += observation.unambiguousPrefixPositions.reduce(0, +)
        coverage.ambiguousWindows += observation.ambiguousWindows
        coverage.statusCodeCounts[observation.statusCodeRaw, default: 0] += 1
        byTag[observation.tag] = coverage
    }
}
