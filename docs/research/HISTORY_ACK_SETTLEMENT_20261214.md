# Historical transfer settlement versus local persistence

2026-12-14. Source audited at PR #639 head 82ed2be85b095f2b98562a4be411e3d0ab018cf2. HistoryTransferEngine.swift original blob 2f87f75522a4db29bcce1ed42c178bc0875a74f8 and BandLink.swift original blob 25af272cafa65386de31a073b357c958adeecc52. The previously captured R22 research peek deliberately withholds HISTORY_RESULT; exact repeated archived bodies there do not demonstrate a defect in ordinary production cursor advancement. No additional physical acquisition performed.

## Production gap

The ordinary path already validates count, distinct frame identities, scoped burst, corruption and sequence continuity; flushes raw capture; commits SQLite/revision evidence; then sends the eligible eight-byte token. Its ACK callback requires ATT write and a correlated firmware success. Preserve that ordering and all existing ACK eligibility.

The zero-missing predicate in HistoryTransferIntegrityTracker does not include inFlightPersistence or ackFailed token states. The existing success path can also suppress an otherwise eligible ACK when revisionPersistenceFailed is true, yet decrement pendingHistoryFlushes without explicitly settling/failing its token. Later tail persistence is not firmware ACK confirmation. In addition, HistoryBurstFrameAccounting keeps an independent boundaryInvalid flag when historical frames arrive without a START, but final completion only checked hasOpenBurst. A zero deficit, zero flushes or a locally durable tail alone cannot establish a fully acknowledged transfer.

## Correction

Expose hasUnacknowledgedTokens and hasUnsealedEvidence from the existing state machines. Production completion and idle recovery consume those observations; final success and sealed-and-acknowledged continuation require both clean. Explicitly mark a token failed and persistence stalled when its eligible ACK must be suppressed because revision persistence failed or capture writer is missing. Invalid bursts retain their existing incomplete token lifecycle. Use the existing non-trimming abort/recovery path, not another acknowledgement or cursor write. Existing successful zero-record completions with no unsettled evidence remain possible under the prior range/completion policy. No new live commands, no new permissions, no change to count/retry limits, CRC, source attribution, raw history, protected physiological algorithms or firmware security.

## Validation

Four standalone Swift XCTest methods passed against the complete exact HistoryBurstFrameAccounting and HistoryTransferIntegrityTracker declarations, using Linux Swift 6.2.1, equivalent OpenSSL SHA256 (Apple CryptoKit unavailable here) and the existing numeric BandPacket constants. Tests cover zero-deficit pending/failed tokens, multiple token settlement, marker-only retry exhaustion, unscoped/open burst evidence and confirmed settlement after a valid seal. Exact extracted declaration Git blob 6a7a09e10e50d211ecf3f21fd80ebb558b573882 and test blob 7344f37215f925fab77aeb7bbeeec2a5f1db4ae0 verified before push. Full BandLink/CoreBluetooth/SQLite integration and physical cursor advancement after normal sync require native CI and device validation; the focused tests do not establish those results. PR #575 research acquisition lifecycle is unchanged.
