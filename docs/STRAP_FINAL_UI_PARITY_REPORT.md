# STRAP final UI parity report — acceptance ledger

Mission branch: `feat/ui-pixel-parity-v3-max`. Base main: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. Updated 2026-12-08 for the **follow-up commit containing this ledger**. Status: **source implementation checkpoint; exact-head native verification pending; full WHOOP 5.81.0 parity NOT VERIFIED**. The real follow-up SHA and native results will be recorded in the PR body after the consolidated commit exists.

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
- The original V3 checkpoint added twelve fixtures, reaching 32. This follow-up reaches 43 required fixtures and 15 native visual methods; captures are not yet executed on the follow-up revision.

## Follow-up source changes

The original [PR #520](https://github.com/ribhupanwar/whoop-mg-client/pull/520) head `161bda82ca8363c5f3e287c30e45ae2c7b9528c3` built successfully but failed [visual-regression #37](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485837) on both phone profiles. The two control failures are addressed in source, not yet proven fixed by a new native run:

- Health metric cards retain readable heading/value children and explicitly expose their containing button role/action. All five metric detail routes now have native open/dismiss assertions.
- Saved Activities is visible in the prestart header instead of existing only in its hidden navigation toolbar. Picker/history round trips remain testable without starting a GPS workout. Prestart X now closes the picker or leaves idle prestart, with tests for both push and sheet presentation.
- Shared battery rendering distinguishes a true zero from missing data, keeps stale readings explicit, and draws charging presentation from the existing observation. The independently drawn W is complete before the refresh arc appears; the letter is never trimmed by pull progress. These are STRAP-owned drawings, not a verified proprietary asset match.
- Historical Home scores use the existing dated metric pipeline and route the selected day into Recovery, Strain and metric history. Date controls have 44-point targets. Health/Stress and Day in Review retain explicit latest-state disclosures. Current-day publication and physiological scoring are preserved.
- Sleep status uses the same shared card and End Sleep control in production and isolated DEBUG samples. Detected/pending cards display available duration/start, missing duration is `—`, manually edited sessions have no End Sleep action, and processing disables duplicate requests. Resolver, confirmation, session identity validation, automatic finalization and persistence stay with their existing owners.
- Journal's displayed date follows the loaded draft date, preventing a midnight header from relabeling yesterday's answers. Avatar/profile persistence is unchanged. Discover now opens More instead of a no-op. Settings explain pairing and an iOS pairing prompt only when presented, and remove an unsupported promise that every metric unlocks after wear time.
- Watch Grade-Adjusted Pace uses the existing GPS freshness display gate already applied to primary pace. The GAP computation, recorder and Watch models are unchanged. Native Watch rendering is still unverified.

New visual fixtures cover expanded/collapsed refresh, historical Home, eight battery states, eight connection states, three refresh stages and five Sleep card/action states. Device and Sleep sample galleries use the shared production views with local presentation inputs; they do not fabricate live band state or persist sample sessions.

## Validation status

The original head's verified native results were 1,591 iPhone unit tests plus 14 selected UI tests, 23 Watch tests, all six protocol jobs and the algorithm guard passing. Its visual suite still failed two of nine methods on each device and skipped comparison. These are historical results, not acceptance for the follow-up.

The current local follow-up protocol run passed 856 tests with 2 skips and 7 expected failures. All seven comparator unit tests passed with isolated pinned dependencies. The host has no Swift/Xcode runtime; it cannot typecheck or render the new SwiftUI changes. Native SwiftUI compilation, 43 fixture captures, 15 visual methods, all six protocol jobs, iOS/IPA packaging, Watch tests, guard checks and release exclusion must be evaluated on the final exact head. Detailed run IDs and scope are maintained in [the visual report](STRAP_VISUAL_REGRESSION_REPORT.md).

The retained machine-readable evidence is [FOLLOWUP_LOCAL_VALIDATION_20261208.json](research/ui_parity_v3/FOLLOWUP_LOCAL_VALIDATION_20261208.json) and [FOLLOWUP_SCOPE_PRESERVATION_20261208.json](research/ui_parity_v3/FOLLOWUP_SCOPE_PRESERVATION_20261208.json).

## Why full acceptance is not asserted

The exact WHOOP 5.81.0 IPA bytes, controlled reference capture set, all hardware states and Watch renders were not available. Existing visual CI has no approved native baselines and can legitimately report `captures-only`; that status does not prove pixel parity. Existing policy calls for ordinary human review of baseline approval. Whole-app 60 FPS and battery performance require physical profiling.

The earlier gap where Home's selected past date changed only activity rows is addressed in source using dated scores and routes; its new native navigation assertions remain pending. Proprietary community services, unsupported clinical metrics and unretained historical samples are not simulated. A working UI cannot establish sensor calibration or PSG accuracy. Sample component galleries do not establish actual paired-band, ongoing-night, charging, GPS or Watch behavior.

## Source boundaries

No production physiological algorithms, decoder semantics, historical synchronization, AI learning/accuracy gates, raw archives or freeze-policy files are intentionally modified. The original checkpoint's source comparison found all 178 audited files unchanged against the base. The follow-up comparison finds **176 unchanged and two changed UI files**: `ios/Strap/Band/BandDeviceComponents.swift` and `ios/StrapWatch/StrapWatchApp.swift`. These contain the documented battery-rendering and Watch GAP display changes. The strict source-equality tool returns **exit 1**; that result is retained and is not relabeled a pass. Its manifest and the actual algorithm guard are untouched. Native guard results belong in the exact-head execution ledger. Other active PRs and worktrees are preserved. Required exact-head checks and baseline review remain open acceptance gates.

## Required documentation

1. [Master parity matrix](STRAP_WHOOP_UI_MASTER_PARITY_MATRIX.md)
2. [Design System V3](STRAP_DESIGN_SYSTEM_V3.md)
3. [Visual regression report](STRAP_VISUAL_REGRESSION_REPORT.md)
4. [Complete state matrix](STRAP_COMPLETE_STATE_MATRIX.md)
5. This report

Pinned third-party references, official-reference limits, owner screenshot measurements, per-lane source-preservation notes and reproducible presentation checks are under `docs/research/ui_parity_v3/`.

## Exact-head delivery

Pending native CI, artifact inspection and review on the follow-up commit containing this ledger. Record that real SHA and run links in the PR body after the commit exists, retaining the tested source head. Do not substitute old green build artifacts, the prior PR #519 visual run, local protocol success or comparator unit tests for this revision's native evidence. No final-build, merge, baseline approval or whole-app parity success is claimed.
