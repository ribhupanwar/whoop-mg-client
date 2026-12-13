# OpenStrap Gen5 V18 / clock / sleep / HRV differential audit (2026-12-02)

## Source and licensing
- OpenStrap/edge v0.9.25 WHOOP5 experimental release: https://github.com/OpenStrap/edge/releases
- Source identifies real Gen5 V18 rejection, decoded_onehz persistence, unix gate alignment, and SET_CLOCK revision-byte correction. Newer v0.13.0 describes wake-frontier, DST, overnight HRV and fragmented-sleep fixes.
- Edge is AGPL-3.0; **do not copy implementation into STRAP** without licensing review. This is a clean-room behavior-level audit.

## STRAP main audit (observed code, not inferred functionality)
1. `ios/Strap/Protocol/V18Record.swift` already implements a tolerant V18 parser: `inner.count >= 109`, type `0x2F`, revision `18`, per-field optional validity, declared RR count up to four, invalid padding diagnostics without rejecting declared beats, and record-index/unix/subsecond extraction. **Do not duplicate OpenStrap's leniency change.**
2. `ios/Strap/Analysis/HistoryFrontierClock.swift` gates implausible/future newest history timestamps through `ClockDrift.isAcceptable`. **Do not blindly port clock gating.** Verify SET_CLOCK payload/revision separately at the BLE command builder/call site against captured ACK plus subsequent GET_CLOCK, not ACK alone.
3. `ios/Strap/Analysis/SleepNightSensorCoverage.swift` deduplicates replay by timestamp for worn-HR and motion coverage; `SleepBathroomBreakMergingTests`, `SleepShortBathroomRegressionTests`, `SleepWakeTailBoundaryTests`, `ClockDriftTests`, and `HRVRetransmissionValidityTests` already exist. Check them before adding another policy.
4. **Important unresolved overlap:** V18 `dynamicAccelG` reads `f32(inner, 33)` (bytes 33–36), while `nativeRespRateRPM` reads `inner[35]`. These cannot be independent measurements without firmware/layout-specific evidence. Treat the byte-35 respiration interpretation as **unverified provenance**; do not calibrate, promote, or feed it to production based only on an in-range byte. Establish evidence from real captures first.
5. `ios/Strap/Analysis/Respiration.swift` already has a quality-gated RSA estimator and a research-only 60-second spectral candidate. Do not replace with unvalidated byte-35 or optical fusion.

## Immediate regression plan
- V18: real inner 112-byte fixture, tolerant optional fields, nonzero opaque RR tail, repeated timestamp, declared beat count, and persist-through-replay.
- Clock: firmware-aware SET_CLOCK revision byte, GET_CLOCK post-write correlation, future-dated newest frontier, clock jumps, DST, and local-day sleep assignment.
- Sleep: 2–3-minute bathroom resumption, 12-minute premature wake, 18.5/37.5-minute awake intervals, late-sync-after-wake and cross-midnight correction.
- HRV: gaps and repeated seconds must not inflate NN count; require paired WHOOP overnight reference before changing scoring.
- V20: descriptor valid-count, padding, signed ADC, saturation and missing-channel tests.
- R22: version-9 retained-channel freshness and unknown-subversion opacity (PR #450).
- Respiration: distinguish decoded bytes, shadow candidates, and validated physiological estimates.

## Promotion gate
No production metric change from this document alone. Require raw hardware fixture + reproducible failing test + independently supported wire layout + CI protocol matrix, algorithm-freeze and iOS/watchOS checks. Merge conflict-free green PRs with verified HEAD SHA only.
