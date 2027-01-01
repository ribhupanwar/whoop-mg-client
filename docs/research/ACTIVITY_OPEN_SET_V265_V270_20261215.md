# Open-set strength rejection and new negative participants (V265–V270)

15 December 2026 • Research only • [V264 baseline](https://github.com/ribhupanwar/whoop-mg-client/commit/dc41cc509d3d313283e28ba0908a7e35e50ac5b1) • [Verified CI](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49536736622).

- V265: local acceleration-magnitude gait ambiguity and explicit count-confirmed naming comparison. Do not conflate a count candidate with a calibrated count.
- V266: fine-window bridge range (3, 3.5, 4 seconds) versus previous fine and bridge; rank on training, veto on disjoint calibration if misses, extras, boundary error or rest intrusion worsen.
- V267/V268: dual-sensor vector autocorrelation, matched period and phase-anchor recurrence; participant-balanced exercise-specific selection from expanded count candidates. Frozen V264 counts preserved in combined arm. Standalone and oracle-name diagnostics separately reported.
- V269: compare original names, gait rejection, recurrence corroboration, both and count-confirmed names. Policy selection uses separate RecoFit calibration (at least 80% original correct names, no reduction in correct joint counts) and already observed TUG participants 1–10 only. The 80% floor and engineering thresholds are prespecified research decisions, not release criteria.
- V270: new TUG participants 11–23, first wrist trial each, pinned to [tree 673a2cc4](https://github.com/GeoTecINIT/sp-sw-har-dataset/tree/673a2cc426707706c8a2578951b6b61b88777d78/DATA). Same 4 unit/interpolation arms; new cohort cannot affect selection. This is fresh participant evaluation within an existing negative source, not independent natural strength-workout or native MG validation.

At authoring: 10 direct synthetic JS checks passed. Node and CI replay pending. Replay verifies 25 Git blobs (2 RecoFit + 23 wrist files), identical split, V264 baseline count metrics and original fine/bridge boundary results. No production modifications or model activation. Reused RecoFit development results are exploratory; no final-cohort access.

```sh
node --test tests/activity_open_set_v270.test.cjs
node tools/research_activity_open_set_v270.cjs "$RECOFIT_ROOT" "$TUG_ROOT" continuous-v264.json > open-set-v270.json
```
