# Health Monitor, Stress, Healthspan and metric-history presentation review

## Scope and evidence

Implementation base: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`, on the isolated `feat/ui-pixel-parity-v3-max` branch. This review owns `ios/Strap/HealthView.swift`, `ios/Strap/StressView.swift`, `ios/Strap/HealthspanView.swift`, `ios/Strap/MetricHistoryView.swift`, and the narrow draft-avatar presentation change in `ios/Strap/ProfileView.swift`. Global navigation, palette, typography and UI tests are coordinated separately.

The owner explicitly identified `IMG_3301.webp` (Health Monitor) and `IMG_3297.webp` (Sleep) as old STRAP screenshots. They are the approved visual references. `IMG_3300.webp` and `IMG_3299.webp` show the current app. All four supplied images are 707 × 1536. Screenshot contents alone do not identify a source commit or prove a metric's correctness. The files remain outside Git; no private screenshot or captured night was added to the repository.

The earlier native `e5f7d0c` preview captures were also inspected for Stress and Healthspan. They establish the previous rendered gauge/readout separation and particle-orb presentation. They are synthetic previews from an older source, not new renders of this patch. There is no new owner-supplied Stress/Healthspan screenshot baseline in this review.

## Health Monitor mapping

| Approved reference / observed difference | Current implementation | Preserved meaning |
|---|---|---|
| A compact connection strip appears before the live HR plot. | `HealthView.connectionStrip` uses `band.connectionPresentation`, the same presentation model as Device Settings, and navigates to the existing device page. | Handshake, synchronization, permission and disconnected states remain distinct. A Bluetooth link alone is not presented as ready. Preview is explicitly identified. |
| The current respiratory and oxygen cards are taller because of technical paragraphs; their value baselines differ. | `healthMetric` uses shared title, value and status regions, consistent padding and a common minimum height. Long reasons appear in a metric detail sheet. | `HealthReading` remains the source. The exact stored respiratory failure reason and personal range text are retained in the detail view. |
| The skin-temperature heading is visibly truncated in the current screenshot. | `skinTemperatureCard` uses the same wrapping title layout as the other four cards. It retains the existing delta/candidate distinction. | A baseline deviation still requires the existing seven-night qualification. Candidate temperature remains explicitly unverified. |
| Compact personal-range badges appear below the numbers. | Existing `verifiedWithinRange`, `monitorShowsPositiveDirection` and `monitorShowsWarning` drive the badge without changes. | A green badge is not substituted for unavailable, candidate, or insufficient-baseline states. The existing very-low-RHR caution remains in the model. |
| The reference contains a health-report sharing action. | Native `ShareLink` presents a **health summary** built only from the existing qualified snapshot. It contains generation time, selected sleep window, timezone, freshness, values, status and reference/reason text. | This is a text summary, not a clinical report or PDF. SpO₂ is always unavailable as a measured percentage. Temperature is labeled as a candidate or unverified baseline deviation. Sharing is disabled in design preview; the user chooses the destination. |
| Primary cards contain developer-oriented signal prose. | The packet count/last-packet diagnostic moved into the existing R–R diagnostics screen; the general range explanation moved into “About health metrics.” | No diagnostic route or failure reason was deleted. Live HR selection, history exclusion and freshness checks are unchanged. |
| Old cards and screen use charcoal rather than the newer blue palette. | Health cards consume `LinearGradient.dashboardCard` and shared layout/color tokens. Historical palette restoration is owned by the central theme change. | This file adds no replacement palette or third-party assets. |

The live chart still uses the actual fresh live series. Missing live HR remains a dash. The oxygen card does not copy the reference screenshot's percentage. Respiratory, HRV and RHR values also remain the app's own qualified readings.

Implementation locations are `connectionStrip`, `fiveMetricGrid`, `skinTemperatureCard`, `temperatureValue`, `healthMetric`, `metricStatus`, `metricDetails`, `healthInformation`, `shareSummary`, and `healthSummaryText` in `HealthView.swift`. The original `health.metric.<vital>.title/value`, `health.skinTemperature.delta` and `health.live.*` accessibility identifiers are retained. Added identifiers include `health.connection.status`, `health.metric.<vital>.open/status/detail` and `health.shareSummary`. Headings remain 10-point bold with 0.6 tracking. The metric buttons contain their child accessibility elements; the native run must verify both the button target and original title/value queries.

## Stress mapping

`StressMonitorPresentation`, the V2/legacy/provisional source selection, timestamps, confidence, thresholds and `StressDayChart` remain unchanged. The previously corrected gauge/readout separation also remains.

The method explanation is available from the new “About stress estimates” information action. The current source/freshness/confidence text remains visible under the gauge. The synthetic preview is described as sample data instead of presenting a live legacy-method explanation beneath its sample score. V3 research and signal diagnostics remain accessible through named disclosures. Existing refresh behavior, research data, sleep stress and distribution semantics are retained.

No stress model, cadence, missing-gap handling, band threshold or observed-duration rule changed. The native render must confirm that the information sheet, disclosures and existing gauge/readout anchors remain accessible.

## Healthspan mapping

Healthspan uses the central `appHealthspanAccent` and `appHealthspanText` tokens. The orb remains a dark illustration; its caption token must retain sufficient contrast on that dark surface in both app appearances. The central theme owner handles that token.

The trend title and period picker use a horizontal layout when they fit and a vertical alternative when they do not. Contribution names and values have the same responsive fallback. Week labels and baseline labels can wrap. Numeric age labels can scale down within their allocated region rather than escaping the card or orb. Model coefficients remain available under “Model details”; readiness, coverage and profile requirements remain visible.

Snapshot inputs, `rebuildTrend`, historical reconstruction, age calculations, trend/scale geometry, missing-data gaps and date navigation are unchanged. `HealthspanParticleField.swift` is untouched, including its Reduce Motion, visibility, scene activity and low-power animation guards. No proprietary aging score, new contributor or fabricated chart point was added.

## Metric history mapping

The prior history header allocated a fixed 178 points to its period selector and date arrows. Two 44-point arrow targets and two 8-point gaps left only 74 points for a complete date range. This is a source-level layout constraint; no new screenshot in this review demonstrates a particular clipped date.

The header now uses `ViewThatFits`: the average and period controls sit side by side when their ideal widths fit, and otherwise stack with full-width controls. Date text can wrap. The numeric average and its unit remain separate. The period choices, selected metric, previous/next closures, current-period disabling, and all date/range functions are unchanged.

The history line and endpoint outline use `StrapDesign.Chart.lineWidth`; grid color/opacity/width and axis font sizes use the shared chart tokens. The entire chart implementation matches the base after reversing only these explicit style substitutions. Plot coordinates, bounds, typical-range calculations, gap-breaking paths, isolated points, inspection gestures, selected date, duration buckets, averages and source precedence have not changed. The live Health chart deliberately keeps its distinct trace width.

New accessibility identifiers are `metricHistory.header`, `metricHistory.average`, `metricHistory.unit`, `metricHistory.dateRange`, `metricHistory.previousPeriod`, `metricHistory.nextPeriod`, and `metricHistory.period.<days>`. Period values are 7, 30 or 28 for duration metrics, and 180. Existing navigation reaches this view by tapping a metric in Recovery or Strain's Weekly Trends section. In a DEBUG fixture, the existing `--preview-chart=hrv` argument opens it when `MetricDetailView` appears; `vo2`, `strength` and `zonesLow` exercise long units and duration modes without adding a new production route.

## Profile editor feedback

The editor previously updated only `draftAvatar` while the avatar artwork continued reading the saved `@AppStorage` values. The selected draft therefore had no matching visual preview before Save. `ProfileAvatarView` now accepts optional presentation-only avatar and name overrides, and the editor passes its existing draft values. Other callers retain the stored-value defaults.

The `@AppStorage` declarations, one-time draft loading, Save assignments, display-name limit and dismissal are unchanged. Back navigation still leaves unsaved drafts uncommitted. The decorative artwork remains hidden from accessibility; the actual Change avatar menu has `profile.draftAvatar` and the selected avatar title as its accessibility value. Menu choices use `profile.avatar.<rawValue>`, such as `profile.avatar.mountain.2.fill`. These identifiers allow native tests to verify immediate selection feedback and persistence separately.

## Validation status

Completed locally:

- Swift 6.0.3 Linux `swiftc -frontend -parse` accepts the five changed source files. This is syntax validation; it is not SwiftUI/UIKit typechecking or an iOS build.
- `git diff --check` passes for the owned files.
- Source comparisons against the implementation base confirm unchanged Health Monitor qualification and publisher, connection presentation, live HR selection/freshness, Stress presentation/source selection and chart, Healthspan snapshot inputs/rebuild and chart/scale code, the particle component, MetricTimeline and all metric-history data/path logic. Separate exact comparisons retain the Profile storage declarations, draft-loading block and Save block.

Native iOS build, XCTest, actual device-profile captures and pixel/geometry inspection of this revision are **pending**. This document does not claim pixel-perfect parity or new screenshot approval.

Required native checks:

1. At supported standard widths, confirm all five Health headings are complete, number/status regions align, and unavailable or unverified states do not inflate cards with paragraphs.
2. Verify card taps open the matching detail, exact long respiratory reasons remain readable, and Done dismisses the sheet. Check VoiceOver and the existing static-text identifiers after wrapping cards in buttons.
3. Check connection states, including authentication, sync, disconnected, permission denial and preview; the strip must use the actual connection presentation.
4. Open the share action from a non-preview fixture, verify the native sheet, and dismiss without sending. Confirm it is disabled for preview. Inspect a summary containing missing RR/oxygen and candidate temperature before any release claim about export formatting.
5. Keep the existing live/stale HR tests and Stress gauge/readout non-overlap test. Check Stress method/research/diagnostic disclosure navigation.
6. Inspect Healthspan's trend picker, long contribution labels, previous/next week controls, empty history and both appearance modes. Retain Reduce Motion and particle tests.
7. Open HRV, VO₂ and duration history at both supported phone widths. Verify the full date range fits between separate arrow targets, the unit remains readable, the current-period Next control is disabled, and previous/next returns to the original range. Check the 7/28-or-30/180 selectors and preserved chart gaps; do not require one fixed header arrangement.
8. In Edit Profile, select a different avatar and inspect the immediate artwork and `profile.draftAvatar` value. Back out and reopen to confirm the old saved choice; then select and Save to confirm persistence. Existing name edit/save tests remain applicable. No change to health-profile settings is involved.

## Limits and remaining app-wide review

This change does not restore unavailable proprietary computations, calibrated SpO₂, a clinical/PDF report generator, or a historical stage reference that is not present in measured data. It restores presentation around existing data and a truthful native text-sharing action. App-wide header/back-button styling, the persistent custom bottom bar, Sleep layout/colors, and other metric/settings/exclusive screens are handled by their assigned owners. Findings from the remaining read-only screen review are recorded in `REMAINING_SCREEN_SOURCE_REVIEW.md`, without changing those owners' files.
