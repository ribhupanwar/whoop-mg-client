# Phase 5 diagnostic integration

Independent implementation based on supplied research reports, not an exact recovered WHOOP algorithm. Production scores unchanged.

- V4: bounded nonoverlapping 120-second windows, wall-clock placement, observed quiet empty seconds, fail-closed missing packets, conflicting replays, measured motion and RR coverage. Goertzel unweighted spectral power; harmonic guard.
- Separate estimated-NREM, stable-HR candidate; breath cycle zero-crossing/RMSSD corroboration of the same signal, not independent validation.
- Existing V26 optical comparison remains separate; no automatic 10% blending. Supplied four paired-night benchmark outputs show optical fusion worsened MAE relative to RSA alone. Results not independently replayed in Swift; no personal raw captures or paired readings committed.
- Uncalibrated oxygen quality candidate with no missing-quality fallback. No red/IR mapping, calibrated SpO2 or HealthKit promotion.
- Steps packet type correction is offline only; no hardware activation, no daily step injection.
- Diagnostic export adds separate Phase 5 candidates only for complete sleep sessions. No live sync hot-path changes.
- Still required: raw-data replay, exact comparator parity, independent held-out nights, hardware steps fixtures, unresolved Format-2 evidence. Candidate availability is not accuracy.
