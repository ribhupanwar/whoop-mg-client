/// Passive Gen5 history metadata shape evidence. Never use a shape match as
/// proof of burst membership, durable persistence, or permission to ACK/trim.
/// Mirrors whoop/history_marker_shapes.py. No uncertain revision is promoted.
enum HistoryMarkerShape: String {
    case notMetadata = "not_metadata"
    case truncatedHeader = "truncated_header"
    case startLegacyObservedLength = "start_legacy_observed_length"
    case startLegacyTruncated = "start_legacy_truncated"
    case startLegacyUnverifiedLength = "start_legacy_unverified_length"
    case endTruncated = "end_truncated"
    case endPrefixWithoutWirePadding = "end_prefix_without_wire_padding"
    case endObservedPaddedLength = "end_observed_padded_length"
    case endNonzeroPadding = "end_nonzero_padding"
    case endUnverifiedLength = "end_unverified_length"
    case completeUnverified = "complete_unverified"
    case semverStartUnverified = "semver_start_unverified"
    case unknownSubtype = "unknown_subtype"

    static func inspect(_ inner: [UInt8]) -> Self {
        guard inner.first == 0x31 else { return .notMetadata }
        guard inner.count >= 3 else { return .truncatedHeader }
        // Byte 1 is the metadata sequence number, not a protocol revision.
        switch inner[2] {
        case 1:
            if inner.count < 40 { return .startLegacyTruncated }
            return inner.count == 40 ? .startLegacyObservedLength : .startLegacyUnverifiedLength
        case 2:
            if inner.count < 21 { return .endTruncated }
            // Only the observed three-byte alignment tail is inspectable here.
            // Longer forms remain unverified regardless of the tail contents.
            if inner.count > 24 { return .endUnverifiedLength }
            guard inner[21...].allSatisfy({ $0 == 0 }) else { return .endNonzeroPadding }
            if inner.count == 21 { return .endPrefixWithoutWirePadding }
            return inner.count == 24 ? .endObservedPaddedLength : .endUnverifiedLength
        case 3: return .completeUnverified
        case 4: return .semverStartUnverified
        default: return .unknownSubtype
        }
    }
}
