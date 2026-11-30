import Foundation

/// Pure, deterministic classification of a band-reported clock against a
/// reference time. This is a measurement/validation helper only: it never
/// changes stored samples, never fabricates timestamps, and never touches the
/// frozen HRV/RHR/Recovery algorithms.
///
/// It mirrors the behavior a reliable band companion needs when the strap's
/// real-time clock is wrong (Sixteen 2.0.11: "The strap clock reads in the
/// future, so its range was ignored" / `whoop.clockDriftSec`):
///   - reject non-finite or implausible absolute timestamps,
///   - treat a future-dated strap clock as unusable for range/history decisions,
///   - report signed drift so callers can log or bound it without guessing.
enum ClockDrift {
    /// A strap clock more than this far ahead of the reference is "in the
    /// future" and its reported range must not be trusted. Five minutes covers
    /// normal second-level jitter between the phone and the band.
    static let futureToleranceS: TimeInterval = 5 * 60

    /// Signed drift = strapClock - reference. Positive means the strap is ahead.
    /// Nil when either side is non-finite or the strap time is implausible.
    static func seconds(strapClock: TimeInterval, reference: TimeInterval) -> TimeInterval? {
        guard strapClock.isFinite, reference.isFinite else { return nil }
        guard strapClock >= Double(DataRangeResponse.minPlausibleUnix),
              strapClock <= Double(DataRangeResponse.maxPlausibleUnix) else { return nil }
        return strapClock - reference
    }

    /// True when the strap clock is ahead of the reference by more than the
    /// future tolerance. A future-dated range must be ignored rather than
    /// clamped, because clamping would invent a boundary the band never sent.
    static func isFuture(strapClock: TimeInterval, reference: TimeInterval) -> Bool {
        guard let drift = seconds(strapClock: strapClock, reference: reference) else { return false }
        return drift > futureToleranceS
    }

    /// Whether a strap-reported range/record timestamp is usable at all.
    /// Rejects non-finite, implausible, and future-dated clocks.
    static func isAcceptable(strapClock: TimeInterval, reference: TimeInterval) -> Bool {
        guard seconds(strapClock: strapClock, reference: reference) != nil else { return false }
        return !isFuture(strapClock: strapClock, reference: reference)
    }

    /// The largest strap timestamp in `clocks` that is still acceptable, or nil
    /// when none qualify. Callers use this to bound a history/range request to
    /// observed, non-future evidence instead of the band's claimed frontier.
    static func newestAcceptable(in clocks: [TimeInterval], reference: TimeInterval) -> TimeInterval? {
        clocks.filter { isAcceptable(strapClock: $0, reference: reference) }.max()
    }
}