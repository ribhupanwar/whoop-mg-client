# STRAP final UI parity report — acceptance ledger

Mission branch: `feat/ui-pixel-parity-v3-max`. Base main: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. Status at this checkpoint: **IMPLEMENTED presentation restoration; native verification in progress; full WHOOP 5.81.0 parity NOT VERIFIED**.

## Delivered source changes

- Central V3 palette, geometry/chart/motion roles, charcoal canvas and stage colors reconciled against owner-identified older STRAP screenshots and the official generic guide. Licensed system-font fallback remains; no proprietary fonts/assets returned.
- Floating four-tab navigation and a separate independently drawn STRAP Coach action, preserving existing routes and preferences.
- Sleep's HR-first hours/stage card, circular badges/hatched stage tracks/restorative row, with interactive hypnogram preserved separately. Timestamp mapping, HR gaps, chart reduction, editors, exports and publication gates are retained.
- Selected-day activity browsing now filters naps and the latest sleep row by the actual selected calendar day, preserving exclusive end timestamps. This prevents a current-night row appearing under a past date.
- Specific ongoing Sleep Detected presentation now wins over the broader pending-wake banner. Previously the broader condition swallowed it. This is a display resolver; detector, lifecycle, staging and storage code are unchanged. Available duration/start values are shown; edited sessions do not gain an automatic End Sleep action.
- Compact equal-width Health cards with wrapping titles and detailed reasons reachable by tapping. Source-specific availability/freshness and experimental labels remain visible. A native share action prepares a clearly labeled text summary from the same qualified snapshot; no fake oxygen or clinical PDF.
- Stress and Healthspan disclosure/layout cleanup; wrapping trend/contribution controls; existing models and particle behavior preserved.
- Discoverable dated Recovery/Strain controls and responsive metric history header. Source points, missing buckets and comparisons are preserved.
- Saved activity history/detail with retained summary metrics, timestamped HR, pause/gap-aware routes, splits, available zone time and existing TCX export. Unsupported legacy fields are explicit.
- Device/running labels use actual connection and battery freshness. Unknown charging/contact remains unknown. Relevant animations respect Reduce Motion. Production recording, BLE commands, history ACK/storage, Watch models and packaging strategy are unchanged.
- Draft avatar preview updates before Save without changing persistence/cancel semantics.
- Twelve additional native visual fixtures and focused presentation regressions.

## Validation status

Local Swift parsing and 44 exact-source synthetic device/activity presentation checks are available. Native SwiftUI typechecking, simulator captures, all six protocol CI jobs, iOS/IPA packaging, Watch tests, algorithm guard and applicable accessibility/navigation tests must be evaluated on the final exact head. Detailed evidence is maintained in [the visual report](STRAP_VISUAL_REGRESSION_REPORT.md). No native result is inferred from Linux parsing.

## Why full acceptance is not asserted

The exact WHOOP 5.81.0 IPA bytes, controlled reference capture set, all hardware states and Watch renders were not available. Existing visual CI has no approved native baselines and can legitimately report `captures-only`; that status does not prove pixel parity. Existing policy calls for ordinary human review of baseline approval. Whole-app 60 FPS and battery performance require physical profiling.

Home's selected past date still intentionally changes activity history while scores show the latest recorded day, with an explicit disclosure. Full historical Home score ownership is a separate presentation/data-routing gap; this patch does not relabel latest values as past values. Proprietary community services, unsupported clinical metrics and unretained historical samples are not simulated. A working UI cannot establish sensor calibration or PSG accuracy.

## Source boundaries

No production physiological algorithms, decoder semantics, historical synchronization, AI learning/accuracy gates, raw archives or freeze-policy files are intentionally modified. The reproducible `check_ui_scope.py` comparison verified 178 protected implementation/guard files unchanged against the base. Native guard results belong in the final execution ledger. Other active PRs and worktrees are preserved. No merge is allowed while required exact-head gates or the baseline-review condition remain unresolved.

## Required documentation

1. [Master parity matrix](STRAP_WHOOP_UI_MASTER_PARITY_MATRIX.md)
2. [Design System V3](STRAP_DESIGN_SYSTEM_V3.md)
3. [Visual regression report](STRAP_VISUAL_REGRESSION_REPORT.md)
4. [Complete state matrix](STRAP_COMPLETE_STATE_MATRIX.md)
5. This report

Pinned third-party references, official-reference limits, owner screenshot measurements, per-lane source-preservation notes and reproducible presentation checks are under `docs/research/ui_parity_v3/`.

## Exact-head delivery

Pending native CI and review. No final-build, merge or whole-app parity success is claimed at this checkpoint.
