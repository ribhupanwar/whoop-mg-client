# Third-party UI reference audit — v3 baseline

Snapshot: **2026-12-08 01:26 UTC**. STRAP comparison baseline: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. This is an inspection record for the UI parity work, not a claim that any app has been run or visually matched.

## Method and evidence boundaries

All eleven requested repositories were accessible through the GitHub primary-source connector. Their branch heads, complete recursive trees, license files where present, and the specific implementations cited below were inspected. None of the trees was truncated. No third-party app was built or executed in this lane. A test source is evidence of an intended check, not evidence that it passes here. [The machine ledger](THIRD_PARTY_REFERENCE_LEDGER.json) records exact commits, Git blob identifiers, inspected ranges, release/PR metadata and source classifications.

Use **source-observed** for code/control flow, **author claim** for README/design-document descriptions, **release metadata** for tags/merge status, and **runtime unverified** for appearance/interaction not executed. A fork is not an independent observation of WHOOP. Third-party color constants prove what that project defines; they do not prove WHOOP's original tokens.

Under the task’s required tags, exact source observations are **VERIFIED** within their cited scope; proposed visual targets are **INFERRED**; exact vendor/runtime parity is **NOT VERIFIED**. No third-party runtime execution is marked **TESTED** here.

No code, assets, fonts, screenshots or private data were copied into STRAP. The license inventory is for adoption planning, not a conclusion that every dependency or asset has been cleared. Implementation recommendations below mean independently written behavior using STRAP's own data and UI components.

## Pinned repository inventory

| Repository | Inspected head | License file at that head | Actual relevance |
|---|---|---|---|
| TrapstarKS/troop | [`ca5aa64cd78522d43f00c9dccdf097fcef0fe227`](https://github.com/TrapstarKS/troop/tree/ca5aa64cd78522d43f00c9dccdf097fcef0fe227) | [PolyForm Noncommercial 1.0.0](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/LICENSE) | iOS/Android UI fork; shared NOOP lineage |
| ryanbr/noop | [`2a1de7609843b095505274ad6fc811757210be80`](https://github.com/ryanbr/noop/tree/2a1de7609843b095505274ad6fc811757210be80) | [PolyForm Noncommercial 1.0.0](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/LICENSE) | iOS/macOS/Android app and design package |
| OpenStrap/edge | [`94e5a61d95c60c51065c2e24acb7631fe3c191f1`](https://github.com/OpenStrap/edge/tree/94e5a61d95c60c51065c2e24acb7631fe3c191f1) | [AGPL-3.0](https://github.com/OpenStrap/edge/blob/94e5a61d95c60c51065c2e24acb7631fe3c191f1/LICENSE) | Flutter app with its own design system |
| OpenStrap/protocol | [`c8f2d792dad14b1946e45509d34523615787fa03`](https://github.com/OpenStrap/protocol/tree/c8f2d792dad14b1946e45509d34523615787fa03) | [AGPL-3.0](https://github.com/OpenStrap/protocol/blob/c8f2d792dad14b1946e45509d34523615787fa03/LICENSE) | Dart protocol library; no screen implementation |
| OpenStrap/analytics | [`b5a5badbfe3ff9cbf020ac1784f17cd09f8bfe01`](https://github.com/OpenStrap/analytics/tree/b5a5badbfe3ff9cbf020ac1784f17cd09f8bfe01) | [AGPL-3.0](https://github.com/OpenStrap/analytics/blob/b5a5badbfe3ff9cbf020ac1784f17cd09f8bfe01/LICENSE) | Dart analytics library; metric-state contract only |
| LeonardSEO/wearable5.0 | [`a43505fa7357675ae4e48250188ce875cccf38b6`](https://github.com/LeonardSEO/wearable5.0/tree/a43505fa7357675ae4e48250188ce875cccf38b6) | [MIT](https://github.com/LeonardSEO/wearable5.0/blob/a43505fa7357675ae4e48250188ce875cccf38b6/LICENSE) | Protocol/schema tooling; no app screen implementation in inspected tree |
| rudra5417/whoop5-protocol | [`769b8c3707e426c55516cd90a790bf0bb6dffb95`](https://github.com/rudra5417/whoop5-protocol/tree/769b8c3707e426c55516cd90a790bf0bb6dffb95) | [MIT](https://github.com/rudra5417/whoop5-protocol/blob/769b8c3707e426c55516cd90a790bf0bb6dffb95/LICENSE) | Swift protocol package; no app screens |
| iAlMosawi/Loop | [`1acbcc34855aedee465533c1491145ff21e382fe`](https://github.com/iAlMosawi/Loop/tree/1acbcc34855aedee465533c1491145ff21e382fe) | [PolyForm Noncommercial 1.0.0](https://github.com/iAlMosawi/Loop/blob/1acbcc34855aedee465533c1491145ff21e382fe/LICENSE) | NOOP fork; inspected range primitive identical to NOOP |
| Asherlc/whoop-ble-swift | [`1b87100099f49a35b3596501a06f26ff33a18fcb`](https://github.com/Asherlc/whoop-ble-swift/tree/1b87100099f49a35b3596501a06f26ff33a18fcb) | [MIT](https://github.com/Asherlc/whoop-ble-swift/blob/1b87100099f49a35b3596501a06f26ff33a18fcb/LICENSE) | Swift BLE lifecycle library; no app screens |
| Jayanth-reflex/reflex-whoop | [`842651736fde61c5feee1d13594fce64c63ede9c`](https://github.com/Jayanth-reflex/reflex-whoop/tree/842651736fde61c5feee1d13594fce64c63ede9c) | [MIT](https://github.com/Jayanth-reflex/reflex-whoop/blob/842651736fde61c5feee1d13594fce64c63ede9c/LICENSE) | SwiftUI app with WHOOP API and direct-BLE source distinctions |
| mitchellfgibson/apollo-hacked | [`67b17262b68c80a7a5a407cfb024a2be2b2e6e6c`](https://github.com/mitchellfgibson/apollo-hacked/tree/67b17262b68c80a7a5a407cfb024a2be2b2e6e6c) | No LICENSE/NOTICE found in complete pinned tree | Swift/Android app with Strand/NOOP-derived structure; no license grant established |

GitHub identifies TROOP and Loop as forks of `ryanbr/noop`, itself descended from `muftiarfan/noop`. Their LICENSE Git blob is identical. The inspected Loop `TypicalRangeBar.swift` is also byte-identical to NOOP's (`b9bf63ac3da7a64ee53d68eb0e37f86afe173267`). Apollo shares Strand/NOOP paths and 45 identical path/blob pairs with pinned NOOP, but its repository is not marked as a fork. That is shared-source evidence, not proof of a separate design lineage or permission to copy.

## 1. TROOP: useful state ownership, explicitly reconstructed visuals

[WHOOP_UI.md](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/docs/WHOOP_UI.md#L1-L27) explicitly describes a local reconstruction of public reference families and says its colors/geometry are not vendor runtime specifications. Its hypnogram vocabulary is retained as unverified. The inspected implementation does define dark canvas `#101518`, canvas top `#283339`, surface `#202528`, card radius 16 and page padding 20 in [NoopVisualStyle.swift](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/Packages/StrandDesign/Sources/StrandDesign/NoopVisualStyle.swift#L9-L38). These are **implemented TROOP choices**, not measured STRAP targets.

Three transferable patterns are supported by actual source:

- [ScoreDial](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/Packages/StrandDesign/Sources/StrandDesign/WhoopComponents.swift#L20-L109) accepts resolved display text plus nullable progress; nonfinite progress draws no value arc, the unit has a separate baseline-aligned size, and the component exposes one accessible description. STRAP already has nullable/finite ring rendering and split percent typography in `Components.swift:191–239`; preserve that behavior while changing geometry.
- [RootTabView](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/StrandiOS/App/RootTabView.swift#L126-L137) has four stable tab identities, and [its navigation host](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/StrandiOS/App/RootTabView.swift#L533-L548) registers routes once per stack. The documentation's selected-day and sheet-dismissal rules are useful requirements, but were not all runtime-verified here.
- [HealthMonitorSnapshot](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/Strand/Screens/HealthMonitorSnapshot.swift#L45-L80) resolves a day and passes a missing value into assessment when a reading is not current. This is a useful presentation ownership pattern. Its thresholds and physiological assessments are not proposed for import.

## 2. NOOP and Loop: do not confuse an old design spec with current source

The [June design-language document](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/docs/superpowers/specs/2026-06-22-whoop-design-language.md#L1-L65) says it sampled screenshots and lists canvas `#121518` and raised surface `#25292C`. The underlying screenshot files and measurement procedure were not obtained here. Current [NoopVisualStyle.swift](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/Packages/StrandDesign/Sources/StrandDesign/NoopVisualStyle.swift#L9-L36) instead defines dark canvas `#1D1E23`, surface `#2A2C34` and card radius 22. Those differing values must not be collapsed into a single “verified WHOOP palette.”

[TypicalRangeBar](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/Packages/StrandDesign/Sources/StrandDesign/TypicalRangeBar.swift#L47-L128) draws a supplied typical range only when non-nil and nonzero. The caller owns the range; the component does not invent one. That separation is reusable. Do not reproduce its minimum-width value fill blindly: line 111 uses at least the bar height even for a zero fraction. STRAP must retain honest zero/absent semantics and supply a personal range only when its own historical data supports one.

[ChartAxisDays](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/Packages/StrandDesign/Sources/StrandDesign/ChartAxisDays.swift#L23-L75) constructs calendar-day tick dates and adds a year when labels would collide. This is a presentation test pattern, not permission to change stored day boundaries. [SleepHRChart](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/Strand/Screens/SleepHRChart.swift#L65-L99) breaks traces across gaps and distinguishes signal-quality branches. Its gap duration and confidence threshold are not STRAP defaults.

Recent public history inspected:

| Source | What is actually established | Transferable lesson |
|---|---|---|
| [Release v12.0.0](https://github.com/ryanbr/noop/releases/tag/v12.0.0), published 2026-10-04; target `7acce06c3d22cb5dfe959f2c4a43902471d21332` | Release notes describe selectable ring/liquid gauges and Reduce Motion. No binary inspection in this lane. | Respect saved appearance and accessibility choices; do not claim a release screenshot is current WHOOP. |
| [testing-latest](https://github.com/ryanbr/noop/releases/tag/testing-latest), published 2026-10-25; target `b450dfb93c43740eda71f5d86f83e9142db454bb` | Rolling staging release metadata, not the current inspected main head. | Pin commits rather than citing a moving testing tag as immutable evidence. |
| [PR #2718](https://github.com/ryanbr/noop/pull/2718), merged `24b73c4d7a1fa2ddd5f4e40a74011d594b9a0296` | One shared sleeping-HR chart and pointer hover. Its author explicitly excludes iPhone touch from the change. Current source uses `onContinuousHover`. | Reuse one chart model per signal; iPhone scrub needs its own interaction test. |
| [PR #2741](https://github.com/ryanbr/noop/pull/2741), merged `351b57c3b791a7fbf430ac6a225f312cf0a2b125` | Author reports sidebar/onboarding battery rounding unified with device-card display. | A single resolved battery display value should feed every surface. This is not a new battery algorithm. |

The API's recent closed-PR list also contains unmerged experimental PRs. Closed is not merged; they are not counted as shipped UI or validated sensor features. Loop adds no independent evidence for the range primitive inspected here.

## 3. OpenStrap: state transitions and coverage, not a WHOOP visual oracle

Edge uses its own warm light/dark palette in [tokens.dart](https://github.com/OpenStrap/edge/blob/94e5a61d95c60c51065c2e24acb7631fe3c191f1/lib/theme/tokens.dart#L108-L145). Its [app shell](https://github.com/OpenStrap/edge/blob/94e5a61d95c60c51065c2e24acb7631fe3c191f1/lib/ui2/app_shell.dart#L175-L212) lazily constructs visited tabs and retains them. The useful idea is stable screen state under navigation and incoming data; adopting Flutter implementation is unnecessary.

The strongest directly relevant example is [sleep load handling](https://github.com/OpenStrap/edge/blob/94e5a61d95c60c51065c2e24acb7631fe3c191f1/lib/ui2/screens/sleep_detail.dart#L553-L750): it separates loading, successful absence and failed reads, uses a generation check to reject stale asynchronous results, and treats date changes explicitly. [Widget test source](https://github.com/OpenStrap/edge/blob/94e5a61d95c60c51065c2e24acb7631fe3c191f1/test/ui2_sleep_detail_load_failure_test.dart#L102-L137) checks a failed read is retryable rather than “no night,” including a failed date step. These tests were read, not run. A UI parity pass should preserve STRAP's own pending/upgrading states rather than hide them behind a completed-looking score.

[Unknown stage mapping](https://github.com/OpenStrap/edge/blob/94e5a61d95c60c51065c2e24acb7631fe3c191f1/lib/ui2/screens/sleep_detail.dart#L116-L127) returns no stage for unrecognized/unobserved entries. STRAP already preserves unclassified sleep and chart gaps. Do not import Edge's staging assumptions, timing bands or thresholds.

Protocol and Analytics are separate non-UI libraries. The [protocol barrel](https://github.com/OpenStrap/protocol/blob/c8f2d792dad14b1946e45509d34523615787fa03/lib/openstrap_protocol.dart#L1-L65) exports transport records, not screen layouts. Analytics' [Metric type](https://github.com/OpenStrap/analytics/blob/b5a5badbfe3ff9cbf020ac1784f17cd09f8bfe01/lib/src/onehz/types.dart#L73-L121) carries nullable value, confidence, provenance inputs and note. That is a useful conceptual contract for an explanation sheet; its confidence values are not calibrated probabilities transferable into STRAP.

## 4. Other required repositories: narrow, concrete relevance

| Project | Source actually inspected | Usable UI/state concept and limitation |
|---|---|---|
| LeonardSEO/wearable5.0 | [Schema.swift](https://github.com/LeonardSEO/wearable5.0/blob/a43505fa7357675ae4e48250188ce875cccf38b6/Packages/Whoop5Protocol/Sources/Whoop5Protocol/Schema.swift#L1-L27) | Named command/event/packet identifiers, with unknown names retained. Useful for diagnostics labels; no WHOOP screen geometry. |
| rudra5417/whoop5-protocol | [DeviceFamily.swift](https://github.com/rudra5417/whoop5-protocol/blob/769b8c3707e426c55516cd90a790bf0bb6dffb95/Sources/Whoop5Protocol/DeviceFamily.swift#L1-L61) | Explicit generation identity and separate wire profiles. Device UI should name the connected generation rather than assume one. No screen implementation or pixel proof. |
| Asherlc/whoop-ble-swift | [WhoopBleConnectionState.swift](https://github.com/Asherlc/whoop-ble-swift/blob/1b87100099f49a35b3596501a06f26ff33a18fcb/ios/WhoopBleConnectionState.swift#L1-L62) | Separates scanning, connecting, discovery, subscription, ready and streaming, with specific errors. UI state labels can reflect existing STRAP state; no new BLE commands or copied lifecycle. |
| Jayanth-reflex/reflex-whoop | [RootView](https://github.com/Jayanth-reflex/reflex-whoop/blob/842651736fde61c5feee1d13594fce64c63ede9c/ReflexWhoop/UI/RootView.swift#L13-L61), [SourceState presentation](https://github.com/Jayanth-reflex/reflex-whoop/blob/842651736fde61c5feee1d13594fce64c63ede9c/ReflexWhoop/UI/DesignSystem/SourceState+Presentation.swift#L3-L20), [GappedLineMarks](https://github.com/Jayanth-reflex/reflex-whoop/blob/842651736fde61c5feee1d13594fce64c63ede9c/ReflexWhoop/UI/DesignSystem/GappedLineMarks.swift#L4-L37) | Distinguishes source availability, source footers and chart gaps. Its account/membership states apply to its API mode; do not add them to STRAP's direct-band path. Not a WHOOP visual clone. |
| mitchellfgibson/apollo-hacked | [Palette](https://github.com/mitchellfgibson/apollo-hacked/blob/67b17262b68c80a7a5a407cfb024a2be2b2e6e6c/Packages/StrandDesign/Sources/StrandDesign/Palette.swift#L37-L58), [NightHRChart](https://github.com/mitchellfgibson/apollo-hacked/blob/67b17262b68c80a7a5a407cfb024a2be2b2e6e6c/Strand/Screens/NightHRChart.swift#L122-L139) | An alternate light UI, not authoritative dark reference. The inspected trace joins successive points without a gap check in that function; replacing STRAP's gap-preserving plot would regress behavior. No license grant established. |

## Adoption decisions for this work

| Pattern | Existing STRAP baseline | Decision |
|---|---|---|
| Shared semantic tokens and nullable score arcs | `Theme.swift`, `StrapDesign.swift`, `RingView` already exist | Adjust presentation centrally against owner references. Preserve missing/finite handling. |
| Stage rows with optional personal range | A current stage-row view exists; personal range availability is explicitly limited | Restore familiar geometry independently; never manufacture a reference range to complete artwork. |
| One source of truth for selected date | Home history currently changes activities; scores explicitly remain latest | Treat full dated-score/detail navigation as a genuine open scope item, not a cosmetic rename. |
| Gap-preserving, scrubbable HR chart | Already implemented in `SleepHeartRateChart.swift:25–84,114–128` | Retain native logic and tests; alter only styling if needed. |
| Compact card plus detail explanation | Health already has a diagnostics drill-in; verbose reasons currently grow the cards | Keep summary concise and make the existing full reason reachable. Do not suppress unavailable state. |
| Tab/route stability during live updates | Root owns a non-subscribing AppStore owner and independent navigation stacks | Preserve state; test re-tap, back, sheet dismissal and sync updates. |
| Connection and battery attribution | Existing device and sync screens | Use the actual band status/freshness; do not display “Connected” from a stale measurement. |
| Third-party palettes, scoring weights, clinical labels or assets | Not required for source-independent STRAP | Do not import. Measure the supplied visual reference and preserve frozen algorithms. |

## Remaining limits

No access failure blocked this repository audit. The material limits are unverified third-party screenshot provenance/runtime, shared fork lineage, absent Apollo licensing, and license-specific reuse conditions. The public sources cannot establish exact WHOOP font metrics, animations or build-specific layouts. Those require the separately owned official/reference/IPA inspection and matched STRAP captures.

This research lane has not completed the overall 23-phase mission. [The screen inventory](SCREEN_INVENTORY_DRAFT.md) separates existing source, owner-observed differences, missing reference states and runtime verification still required.
