# STRAP Design System V3

Original base: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. The 2026-12-08 continuation starts at PR #520 head `161bda82ca8363c5f3e287c30e45ae2c7b9528c3`; its follow-up publication SHA and native CI are **PENDING**. Implementation lives in `ios/Shared/StrapDesign.swift`, `ios/Strap/Theme.swift`, `StrapTypography.swift` and shared `Components.swift`. Evidence is separated from implementation; current source is not itself proof of WHOOP pixel parity.

### Final capture-coverage batch — 2026-12-08 IST

Current source counts, local tests, scope result and unchanged-file hashes are recorded in [CAPTURE_EXTENSION_VALIDATION_20261208.json](research/ui_parity_v3/CAPTURE_EXTENSION_VALIDATION_20261208.json); this is not native execution evidence.

The next commit builds on published `253325d1c1b14f6cd2b6b1c35a645ca441c71128`. Its SHA and native results are **PENDING** and will be recorded in the PR body after publication. Current source defines **45 iPhone capture names / 16 visual test methods**, plus **14 other UI methods (30 total)**, and **nine isolated Watch captures on compact and large profiles**. Settings/App Preferences use real More navigation and read-only preference assertions. Watch fixtures enter before `WatchWorkout.shared`, reuse production presentation with sample values, and do not start HealthKit/GPS/audio/recording/sync or write production storage. The [execution report](STRAP_VISUAL_REGRESSION_REPORT.md) separates this pending batch from the observed protocol/freeze/23-test Watch success and partial iPhone build evidence at `253325d1`.

Watch images cover partial top/lower scroll windows, not complete pages. Three uncaptured pager pages are clear placeholders; tap navigation, Effort, Route, Pacing/GAP and Coach are not validated by those captures. Readiness receipts describe supplied values, not OCR or a full live gate test. Native images, manual review, approved baselines and hardware acceptance remain separate gates.

## Design decisions and provenance

| Role | Dark value | Evidence | Implementation |
|---|---|---|---|
| Canvas top / bottom | `#283339` / `#101518` | VERIFIED official generic design guide | Shared palette; one continuous screen gradient |
| Mid canvas | `#191F23` | INFERRED independent blend | Shared palette |
| Card / elevated card | `#202528` / `#2C2F34` | INFERRED independent surfaces, reconciled with owner references and third-party source | Shared Panel / adaptive theme |
| Recovery | Green `#16EC06`, yellow `#FFDE00`, red `#FF0026` | VERIFIED generic guide | Separate from general positive-status mint |
| Strain / Sleep | `#0093E7` / `#7BA1BB` | VERIFIED generic guide | Rings and metric charts |
| Positive state / accent | `#00F19F` / `#67AEE6` | VERIFIED generic guide roles | Qualified status chips / interaction emphasis |
| Awake / Light / Deep / REM | `#C9C9C9` / `#A4A3F1` / `#FA96F9` / `#AA5CEA` | Owner's older STRAP appearance; WebP samples recorded separately | IMPLEMENTED shared stage palette; not asserted as recovered native WHOOP constants |
| Track / grid | `#353D40` / `#4B555C` | INFERRED reconstruction | Central ring/chart tokens |
| Healthspan orb accents | `#54D7E9` / `#9DE5F0` | Existing STRAP choices | Preserved; on-orb text remains light in either appearance |

Light-mode values are independent STRAP accessibility choices. The owner reference and current capture profile are dark. Light-mode WHOOP pixel parity remains NOT VERIFIED.

## Typography

The official guide describes Proxima Nova for text and DIN Pro for numbers, with platform sans-serif fallback. The distributable app uses system typography and tabular digits. No extracted or restricted font files are bundled. This deliberately leaves differences in numeral widths, cap shapes, tracking and wrapping versus a licensed-font reference. UIKit navigation titles use scaled system fonts; existing view-specific font sizes are retained unless a concrete layout defect required a change. Full Dynamic Type rendering still requires native checks; a wrapping view alone does not prove all text scales.

Uppercase section/metric labels, first-baseline-aligned units and split percentage signs are reusable patterns. Body copy wraps. Technical explanations belong in an accessible detail or disclosure, while availability, confidence and experimental status remain visible beside the value.

## Geometry

**Owner native-size supplement (2026-12-08):** the [redacted measurement audit](research/ui_parity_v3/OWNER_NATIVE_REFERENCE_20261208.md) supersedes the old Home/detail estimates below for those specific roles. 264 px Home and 780 px detail outer diameters, 18 px/48 px strokes, and 48 px insets were measured; conditional 3× points are 88/6 and 260/16. New Home and detail roles adapt to available content width (capped at reference size), while legacy generic ring tokens are retained for other components. Native verification remains pending; these measurements do not establish exact WHOOP 5.81.0 parity. The old table is retained as the pre-supplement source record.

| Component | Tokens / decision | Evidence |
|---|---|---|
| Screen inset / card inset | 16 pt | Existing STRAP grid retained |
| Card radius / spacing | 12 pt / 14 pt | Restoration / existing spacing; not a universal vendor measurement |
| Minimum control target | 44 pt | Platform accessibility target |
| Home compact ring | 84 pt outer diameter, 6 pt stroke, 8 pt inter-column spacing, 26 pt value, 11 pt label | Exact pre-redesign STRAP source at `9e73b9d47397b28fde603f4706e5756db01e6c5b`, and existing regression expectations |
| Recovery / Strain hero | 180 pt diameter, 12 pt stroke, 48 pt value | Existing separate hero geometry preserved |
| Sleep summary hero | 108 pt / 8 pt | Existing specific Sleep role; not conflated with Home |
| Floating navigation | 52 pt minimum content height, 28 pt pill radius, separate 52 pt Coach target | Independent restoration from historical STRAP shell |
| Sleep stage distribution | 15 pt track, 24 pt circle badge | Independent layout matching owner's visual hierarchy |
| Main Sleep HR plot | 160 pt, 26 pt axis slot | Restored compact HR-first hierarchy; original time mapping unchanged |

The user's 104 pt / 8 pt / 18 pt ring values were investigated, not blindly applied. Historical docs also claimed 84/5 and later 79 pt experiments, often with provisional screenshots. Latest pre-redesign source and current tests agree on 84/6/8/26; that stable geometry wins until a controlled reference proves a replacement.

## Shared chart architecture

V3 reuses the existing chart families rather than adding a second competing renderer. `StrapDesign.Chart` centralizes line width (1.5 pt), grid width (0.5 pt), opacity (0.22), axis size (10 pt), selection markers and fills. Sleep, metric history and the shared chart component use their appropriate styles; live HR deliberately retains a stronger trace. Canvas renderers, original timestamps, missing buckets, gap splitting, scrub lookup and extrema-preserving reduction remain intact. New saved-activity detail uses recorded sample timestamps and splits route/trace gaps; no metric is reconstructed to fill missing history.

Canvas samples and fixture traces do not establish clinical or physiological accuracy. The common `LineChart` is used for explicit sample series and for production trends only after the existing continuous-data gate; the existing dashboard guard was checked before considering changes.

The continuation adopts the same grid/line/selection tokens in `SleepReferenceCharts`, `SleepHeartRateChart`, `SleepTimelineChart`, `StressView` and `HomeTrendCharts`. It preserves their date positions, original-data selection, missing intervals, exact stress cadence, stage colors and source values. Healthspan's separate glow and Watch route strokes retain their own roles; neither was flattened into the generic line style.

## Battery and refresh components — continuation

`BandBatteryGlyph` now draws an independent 21 × 10.5 pt nominal battery with a 19 pt body, terminal, continuous fill and optional charging bolt. Missing remains a dash, measured zero remains empty, and stale readings retain muted last-reading semantics. The existing currentness interval and source percentage are unchanged. `BandBatteryReading` updates freshness when the display interval expires without issuing a Bluetooth read; Settings now uses that same presentation. Charging animation is optional and stops for Reduce Motion or capture mode. See the [geometry and provenance record](research/ui_parity_v3/BATTERY_REFRESH_FOLLOWUP.md).

Home refresh now uses a complete independently drawn W with a dark track and bright arc. The whole letter reveals before the circle; progress never trims the letter. Existing 30 pt frame/1.6 pt arc geometry, 0.84 active arc and one-second rotation are retained or explicitly inferred STRAP choices, not measured WHOOP 5.81.0 timing. A schedule requesting up to 60 updates per second is not a measured 60 FPS result. The real refresh/reconnect/history predicates, cancellation and completion handling remain the owners of sync state.

## Navigation, states and motion

Four tabs remain Home, Health, Humans and More. Coach is a separate STRAP-branded action using a platform symbol and independently drawn ring. All advanced routes stay reachable. Native back navigation and its operating-system appearance are retained; back-swipe behavior is not sacrificed to remove a system control background.

Sleep uses HR-first hours/stage presentation plus a separate interactive hypnogram. Health cards use equal width, wrapping headers, aligned value slots and reachable detailed reasons. Metric dates have discoverable previous/next actions; trend headers stack when horizontal content does not fit.

Native animation durations are engineering choices (0.18 / 0.28 / 0.32 seconds), not measured WHOOP timing. Ring updates, navigation, activity reveal and relevant running presentation respect Reduce Motion or capture mode. No animation delays data publication. Healthspan particle/low-power behavior is preserved.

## Validation and remaining differences

IMPLEMENTED source changes are reviewable in the branch. Native build, screenshots and gate evidence are recorded in [STRAP_VISUAL_REGRESSION_REPORT.md](STRAP_VISUAL_REGRESSION_REPORT.md) and [STRAP_FINAL_UI_PARITY_REPORT.md](STRAP_FINAL_UI_PARITY_REPORT.md). Exact 5.81.0 fonts/assets, animations, same-device reference scale, Watch pixel references and whole-app performance measurements are not inferred from source.

At this continuation checkpoint, the manifest contains **45 iPhone capture names / 16 native visual methods**, plus 14 other UI methods, including isolated DEBUG presentation fixtures. Execution and approved visual baselines are **PENDING**; fixture composition is not a physical-device result. The exact 5.81.0 IPA/resource inspection remains unresolved in accessible evidence, and no licensed vendor font or extracted asset was added. The [reference continuation](research/ui_parity_v3/CONTINUATION_REFERENCE_AUDIT_20261208.md) preserves the older-STRAP owner images and distinguishes newer/unversioned sources.

The [follow-up scope record](research/ui_parity_v3/FOLLOWUP_SCOPE_PRESERVATION_20261208.json) must be read literally: 176 of 178 inspected paths are unchanged; `BandDeviceComponents.swift` and production `StrapWatchApp.swift` are deliberate presentation-only exceptions, including shared Watch view extraction and the isolated capture entry. The broad read-only guard exits 1 and was not weakened. Physiological/core, transport, persistence and recorder behavior remain outside this UI change; Apple CI, algorithm-freeze and production Watch rendering are still pending. The new nine-state Watch screenshot runner is not an interactive UI-test target and does not render the Pacing/GAP page or prove the live stale-GPS gate.

See [reference audit](research/ui_parity_v3/OFFICIAL_AND_VISUAL_REFERENCE_AUDIT.md), [third-party audit](research/ui_parity_v3/THIRD_PARTY_REFERENCE_AUDIT.md), [owner measurements](research/ui_parity_v3/OWNER_SCREENSHOT_MEASUREMENTS.json) and [master matrix](STRAP_WHOOP_UI_MASTER_PARITY_MATRIX.md).
