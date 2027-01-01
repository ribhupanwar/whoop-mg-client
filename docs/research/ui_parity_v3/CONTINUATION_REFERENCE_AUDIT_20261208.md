# UI parity continuation: references and secondary-screen findings

Inspection: **2026-12-08, approximately 02:45–03:00 UTC / 08:15–08:30 IST**. Starting STRAP revision: `161bda82ca8363c5f3e287c30e45ae2c7b9528c3`, PR [#520](https://github.com/ribhupanwar/whoop-mg-client/pull/520), on top of main `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. Requested visual target remains **WHOOP iOS 5.81.0**. This document supplements the prior evidence; it does not replace the earlier audit, relabel its images, or certify the continuation build.

Read before work: `AGENTS.md`, `STRAP_MASTER_MEMORY.md`, `docs/ALGORITHM_FREEZE.md`, the [third-party audit](THIRD_PARTY_REFERENCE_AUDIT.md), its [source ledger](THIRD_PARTY_REFERENCE_LEDGER.json), the [official/reference audit](OFFICIAL_AND_VISUAL_REFERENCE_AUDIT.md), and the screen/state matrices. No third-party source, fonts, artwork, personal screenshots or external binaries were imported into the product in this lane.

## 1. All eleven upstream source pins were rechecked

The primary GitHub API's `branches/main` response was fetched for every repository. **All eleven current heads exactly match the preceding ledger.** The earlier file/blob evidence therefore remains applicable to those immutable revisions. This is a freshness check, not a second execution of the other applications.

| Repository | Rechecked main commit | Commit date (UTC) | Delta from preceding ledger |
|---|---|---|---|
| [TrapstarKS/troop](https://github.com/TrapstarKS/troop) | [`ca5aa64cd78522d43f00c9dccdf097fcef0fe227`](https://github.com/TrapstarKS/troop/commit/ca5aa64cd78522d43f00c9dccdf097fcef0fe227) | 2026-10-08 | None |
| [ryanbr/noop](https://github.com/ryanbr/noop) | [`2a1de7609843b095505274ad6fc811757210be80`](https://github.com/ryanbr/noop/commit/2a1de7609843b095505274ad6fc811757210be80) | 2026-10-25 | None |
| [OpenStrap/edge](https://github.com/OpenStrap/edge) | [`94e5a61d95c60c51065c2e24acb7631fe3c191f1`](https://github.com/OpenStrap/edge/commit/94e5a61d95c60c51065c2e24acb7631fe3c191f1) | 2026-12-08 | None |
| [OpenStrap/protocol](https://github.com/OpenStrap/protocol) | [`c8f2d792dad14b1946e45509d34523615787fa03`](https://github.com/OpenStrap/protocol/commit/c8f2d792dad14b1946e45509d34523615787fa03) | 2026-12-07 | None |
| [OpenStrap/analytics](https://github.com/OpenStrap/analytics) | [`b5a5badbfe3ff9cbf020ac1784f17cd09f8bfe01`](https://github.com/OpenStrap/analytics/commit/b5a5badbfe3ff9cbf020ac1784f17cd09f8bfe01) | 2026-12-07 | None |
| [LeonardSEO/wearable5.0](https://github.com/LeonardSEO/wearable5.0) | [`a43505fa7357675ae4e48250188ce875cccf38b6`](https://github.com/LeonardSEO/wearable5.0/commit/a43505fa7357675ae4e48250188ce875cccf38b6) | 2026-12-05 | None |
| [rudra5417/whoop5-protocol](https://github.com/rudra5417/whoop5-protocol) | [`769b8c3707e426c55516cd90a790bf0bb6dffb95`](https://github.com/rudra5417/whoop5-protocol/commit/769b8c3707e426c55516cd90a790bf0bb6dffb95) | 2026-10-01 | None |
| [iAlMosawi/Loop](https://github.com/iAlMosawi/Loop) | [`1acbcc34855aedee465533c1491145ff21e382fe`](https://github.com/iAlMosawi/Loop/commit/1acbcc34855aedee465533c1491145ff21e382fe) | 2026-10-15 | None |
| [Asherlc/whoop-ble-swift](https://github.com/Asherlc/whoop-ble-swift) | [`1b87100099f49a35b3596501a06f26ff33a18fcb`](https://github.com/Asherlc/whoop-ble-swift/commit/1b87100099f49a35b3596501a06f26ff33a18fcb) | 2026-12-07 | None |
| [Jayanth-reflex/reflex-whoop](https://github.com/Jayanth-reflex/reflex-whoop) | [`842651736fde61c5feee1d13594fce64c63ede9c`](https://github.com/Jayanth-reflex/reflex-whoop/commit/842651736fde61c5feee1d13594fce64c63ede9c) | 2026-09-27 | None |
| [mitchellfgibson/apollo-hacked](https://github.com/mitchellfgibson/apollo-hacked) | [`67b17262b68c80a7a5a407cfb024a2be2b2e6e6c`](https://github.com/mitchellfgibson/apollo-hacked/commit/67b17262b68c80a7a5a407cfb024a2be2b2e6e6c) | 2026-09-09 | None |

The prior license and shared-lineage findings remain unchanged. In particular, TROOP and Loop do not supply independent vendor measurements, the protocol-only repositories do not supply UI layouts, and no Apollo license grant was established. Root licenses are not blanket clearance of bundled assets or dependencies.

## 2. October/November releases and recent PRs

Release collections were read for all eleven repositories, using eight latest entries per collection. The seven repositories other than TROOP, NOOP, Edge and Asher's BLE library returned empty release collections. This says nothing about Git tags or unpublished builds.

| Published source | Fresh metadata / author-described scope | UI implication for STRAP |
|---|---|---|
| [TROOP 12.0.0](https://github.com/TrapstarKS/troop/releases/tag/v12.0.0), Oct 8 | Four-tab shell, floating Coach, selected-day details, compact health reporting and date-owned drafts. Notes explicitly exclude the Watch app from that iOS artifact and do not claim physical-device acceptance. | Useful state/route concepts. Do not treat the release as a tested WHOOP or Watch reference. |
| [NOOP 12.0.0](https://github.com/ryanbr/noop/releases/tag/v12.0.0), Oct 4 | Gauge choice, Reduce Motion, aligned ring labels, active-device battery, chart and UI responsiveness work. | Consistent component semantics and preserved user preferences matter more than copying the alternative palette. |
| [NOOP testing-latest](https://github.com/ryanbr/noop/releases/tag/testing-latest), Oct 25 | Rolling prerelease targeting `b450dfb93c43740eda71f5d86f83e9142db454bb`; different from the audited main pin. | A moving prerelease tag cannot be the immutable reference for a parity claim. |
| [Edge 0.11.3](https://github.com/OpenStrap/edge/releases/tag/v0.11.3), Oct 13 | Four tabs, labeled HR zones, account/profile entry, explicit missing-score reasons and battery-pack display. | Supports coverage of label, source and availability states; different navigation remains an independent design. |
| [Edge 0.12.2](https://github.com/OpenStrap/edge/releases/tag/v0.12.2), Nov 16 | Guided help, shared pairing flow, retryable failed reads, dated strain, improved chart-scrub/scroll interaction, large-text fixes and visible freshness. | High-value acceptance cases: selected day, missing versus failed load, disabled actions, large text and stable scroll gestures. Release claims were read, not re-executed. |
| [Edge 0.13.0](https://github.com/OpenStrap/edge/releases/tag/v0.13.0), Nov 29 | Per-type integration permissions, workout sharing, optional maps, interval presentation and date-bound sleep display changes. | Show the actual retained route/export options and permission state. Its new models and optional sensor behavior are outside this UI patch. |
| [WhoopBLE 0.1.48](https://github.com/Asherlc/whoop-ble-swift/releases/tag/0.1.48), Dec 7 | Current library release; release note links a source comparison. | A BLE library release does not establish screen geometry or strap acceptance for STRAP. |

The latest closed-PR collections for TROOP, NOOP and Edge, and Edge's latest open-PR collection, were read. Relevant metadata:

- [NOOP #2741](https://github.com/ryanbr/noop/pull/2741), merged Oct 9, unifies battery rounding across sidebar/onboarding/device presentation. Its author describes a macOS observation and explicitly does not claim a locally compiled iOS result. Preserve one resolved display value across STRAP surfaces.
- [NOOP #2718](https://github.com/ryanbr/noop/pull/2718), merged Oct 13, is the previously audited pointer-hover sleeping-HR chart work. It is not proof of iPhone touch scrubbing.
- [Edge #1030](https://github.com/OpenStrap/edge/pull/1030), merged Dec 7, describes dated habit backfill and a bounded calendar strip with date-specific accessibility. The author says simulator interaction was not run. The applicable requirement is that a draft's visible date and save destination agree.
- [Edge #1043](https://github.com/OpenStrap/edge/pull/1043), merged Dec 7, describes a check control whose width changed from its 44-point hit area to a 28-point display-only footprint while writing. The proposed fix retains stable geometry. Its author also does not claim simulator reproduction. This informs a geometry invariant for STRAP busy/disabled controls; no Flutter implementation was copied.
- Edge [#1036](https://github.com/OpenStrap/edge/pull/1036), [#1029](https://github.com/OpenStrap/edge/pull/1029) and [#1039](https://github.com/OpenStrap/edge/pull/1039) are merged settings/profile changes. They do not make a profile photo a requirement for STRAP's existing avatar editor.
- NOOP #2819–#2828 are visible as closed but **unmerged**, including experimental oxygen/history proposals. Edge [#1140](https://github.com/OpenStrap/edge/pull/1140), firmware in paired-device detail, was **open** at inspection. These are not counted as released or validated functionality.

## 3. Official current information versus the requested version

The live [US App Store listing](https://apps.apple.com/us/app/whoop/id933944389) again lists **5.81.0 on November 30** and now presents **5.83.0** as current. Its October/November entries have generic maintenance notes, so their dates cannot establish exact layout changes. The listing identifies iPhone/iPad compatibility; a global App Store Watch navigation link is not evidence of an installed standalone WHOOP Watch app. STRAP's production Watch app must be evaluated on its own target and artifacts.

The [official 2026 update page](https://www.whoop.com/us/en/thelocker/2026-whats-new/) describes the November Humans/Moments release, additional activity types and estimated strength records, plus October GLP-1 guidance and Zwift integration. The [November 12 Humans announcement](https://www.whoop.com/us/en/press-center/whoop-launches-whoop-humans-the-most-verifiably-human-social-network/) confirms availability and continued Teams support. This supports current product taxonomy, not permission to present STRAP's local records as an operating social network.

The [October 14 roadmap](https://www.whoop.com/us/en/thelocker/2026-whats-next-september/) separately proposed a new live-activity presentation with targets, zone accumulation, map controls, pause/resume, splits and Moving Time. This is **roadmap evidence**. The announcement alone does not prove a particular 5.81.0 screen shipped. Preserve recorded metrics and explicit absent fields in STRAP's existing workout flow.

The [official charging overview](https://support.whoop.com/s/article/Battery-Pack-and-Charging-Common-Questions?language=en_US) distinguishes 4.0 chargers from 5.0/MG options. It also explains that the app's lightning indicator can appear with a charger connected while battery percentage is not increasing in the documented Meridian-band situation. Consequently, attachment, reported charging and a rising battery percentage must not be conflated in the UI. This observation does not authorize a new decoder inference.

The [official setup instructions](https://support.whoop.com/s/article/Setting-Up-Your-WHOOP-4-0?language=en_US) distinguish app-based discovery/selection from Bluetooth permission and the system pairing request. The [official connection troubleshooting guide](https://whoop.my.site.com/whoopsupport/s/article/3-0-Sensor-Troubleshooting-Steps?language=en_US) describes the top-right device entry and Advanced pairing path. Indexed text was accessible; it does not provide measured animation duration or pixel geometry.

## 4. Public visual references actually rendered again

Search retrieval did not expose PixlPin's rendered image, so its public collection was inspected in the browser. It advertises **772 screens**, displays **20 public entries**, and asks the visitor to join/log in for the remainder. The accessible views below were opened and visually inspected. No account was created, no restricted collection was accessed and no image was copied into the repository.

| Public screen | Observed visual pattern | Limit |
|---|---|---|
| [Healthspan onboarding](https://pixlpin.com/apps/whoop?screen=01M6297YZB9KDZPP8VG1QVGEYC) | Blue/cyan particle orb, separate multicolor scale with marker, explanatory content, back/skip and a circular next control. | Still image; exact app version, original point scale and animation unverified. |
| [Loading state](https://pixlpin.com/apps/whoop?screen=01M6297YZB9KDZPP8VG1QVGEYT) | Complete centered W glyph inside a separate dark circular track, with a brighter rounded arc. | Full-screen loading reference, not a recorded pull-refresh gesture. It cannot establish reveal sequencing, easing or cadence. |
| [Pairing success](https://pixlpin.com/apps/whoop?screen=01M6297YZB9KDZPP8VG1QVGEYS) | Phone and band illustrations linked by a green success mark, device identity, confirmation and Continue control. | Illustrations not copied. A reference success still is not evidence that STRAP completed pairing. |
| [Supplied Mobbin screen](https://mobbin.com/explore/screens/30ae8bec-dabc-4b99-9428-f1b656577e93) | Video player with close/AirPlay/mute, pause, skip and timeline controls. | Public screen rendered. Save/Copy leads to signup. It is not a Sleep/Home reference and has no established 5.81.0 provenance. |

The loader's displayed outer circle was approximately 74 pixels across in a displayed phone image about 367 pixels wide; the W was about 29 by 22 pixels. These are **visual estimates at the browser's current scale**, useful only for relative composition. They are not native point measurements, pixel-diff results or a prescribed 30-point refresh size. Bright arc coverage was approximately one quarter to one third of the circle; timing remains inferred. The independent refresh implementation owner received this distinction.

Focused Figma Community searches did not establish an accessible WHOOP 5.81.0 component specification. Search found a first-person [November discussion](https://www.reddit.com/r/Whoop_India/comments/1y50aqf/the_bar_is_lower_than_you_think_30_days_with_whoop/) and public WHOOP community feedback, but no controlled same-device image set suitable for acceptance. Neither discussion is used as technical measurement evidence.

The [official WHOOP YouTube channel](https://www.youtube.com/@WHOOP) and [wake/pair demonstration metadata](https://www.youtube.com/watch?v=-kBbgM5IIxo) were discoverable. Direct retrieval of that video and the prior [pairing demonstration](https://www.youtube.com/watch?v=RskQ9qQEt3U) failed in the search tool. Playback frames, transitions and durations were not inspected in this lane. Historical observed material in the preceding audit is retained; no new playback claim replaces it.

## 5. Secondary-screen source finding and bounded correction

The continuation source sweep read Journal and Plan and searched the current More, Settings, Profile and Coach surfaces for incomplete actions and display ownership. It found a concrete Journal label issue at starting revision `161bda82`:

- `JournalView` rendered its heading from `Date()` on each view update.
- `loadIfNeeded()` selected `entry.dateKey` once and retained that draft; Save uses that key.
- Therefore, a retained view redrawing after local midnight could display the new date while saving the previous day's draft. This is a source-proven disagreement, not a claim of a captured device failure.

After root authorization, [JournalView](../../../ios/Strap/JournalView.swift) now formats the loaded draft's `entry.dateKey` using the current calendar and its timezone. The pure display helper rejects invalid/noncanonical keys rather than relabeling them as today. Load, save, answers, notes and the `journal.date` accessibility identifier remain unchanged. No historical navigation or dirty-draft workflow was added.

[JournalDatePresentationTests](../../../ios/StrapTests/JournalDatePresentationTests.swift) cover a draft spanning midnight in Kolkata, DST dates and distant timezones, invalid keys and a valid leap day. `git diff --check` passed when the change was produced. The current shell did not expose a `swift` executable; native XCTest and rendered header acceptance must be attached by the integration owner. Presence of the test is not recorded as a pass.

Other source limits are retained: Plan still labels its fixed week as a skeleton; Coach's selected-file path says the contents are not included in answers; source flexibility in other screens does not prove large-text or keyboard fit. No fake schedule, attachment-analysis result, cloud service or physiological value was added to fill those gaps.

## 6. Acceptance boundary

The original 41-row surface matrix includes 23 implementation-tagged rows, 17 retained/source-reviewed rows and one blocked community row. These are overlapping, unequal surface/feature entries and must not be divided into a completion percentage. Native coverage, exact-head CI, artifact identity, approved baselines, paired-device states and same-device reference comparisons are independent requirements.

This continuation supplies fresh upstream availability, actual public visual observations and one bounded display correction. The root execution ledger owns the current build/capture outcomes and remaining mission acceptance. No merge, release, whole-app WHOOP SSIM, one-point geometry, calibrated sensor accuracy or 60-FPS success is claimed by this document.
