# Observed cycle intervals and additional continuous validation (V271–V276)

15 December 2026 • Research only • [V270 baseline](https://github.com/ribhupanwar/whoop-mg-client/commit/474b5f83a58ae37bced0e522102630485b31f2a8).

- V271: individual observed complete low-high-low / high-low-high sensor cycles, paired by interval overlap and duration across accel/gyro. No invented timestamps; reported sensor extrema are not validated anatomical repetition timing.
- V272: local nonoverlapping eight-second periodicity evidence for recovery of correct names when global recurrence abstains.
- V273: calibrated exercise-specific event-count fallback, preserving every V270 accepted count. Standalone comparator and supplied-name diagnostic separate.
- V274: fine175/fine200 boundary diagnostics remain experimental, fine policy frozen for name selection.
- V275: compare name gates using previously observed 23 trial1 sessions and separate positive calibration. Require no more false workouts, no reduction in calibration joint hits or correct names, and no added wrong names. Trial2 does not participate in selection.
- V276: 23 new second-trial recordings from the same TUG participants; not 23 new people. In parallel, replay five genuine continuous uLift development workouts via a fixed accelerometer-only sample-order motion detector. No gyro synthesis or transfer of RecoFit naming/counting claims to uLift.

CLI validates 48 pinned Git blobs in RecoFit/TUG, same participant split, V270 count and recurrence results. uLift uses existing V40 hash verification, no reserved final cohort. At authoring 9 direct synthetic checks passed; full CI pending. Neither dataset provides per-rep anatomical timestamps for this comparison. Production algorithms unchanged, MG validation pending.

```sh
node --test tests/activity_events_v276.test.cjs
node tools/research_activity_events_v276.cjs "$RECOFIT_ROOT" "$TUG_ROOT" open-set-v270.json
node tools/research_activity_ulift_stream_v276.cjs "$ULIFT_ROOT"
```
