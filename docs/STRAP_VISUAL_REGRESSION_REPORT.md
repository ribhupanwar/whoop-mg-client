# STRAP Visual Regression V3 — execution report

Base: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. Current implementation branch: `feat/ui-pixel-parity-v3-max`. This report distinguishes capture/navigation success, STRAP-to-STRAP differences and actual WHOOP reference parity.

## 2026-12-08 follow-up status

The source changes below belong to the **follow-up commit containing this ledger**. Its SHA and exact-head native results will be recorded in the PR body and workflow artifacts after that commit exists, avoiding a documentation-only new head after testing. Native verification is pending; no fresh iOS, Watch or visual result is inferred from the original PR head.

At original PR [#520](https://github.com/ribhupanwar/whoop-mg-client/pull/520) head `161bda82ca8363c5f3e287c30e45ae2c7b9528c3`, [visual-regression #37](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485837) failed on both iPhone 17 Pro and iPhone Air. Each profile ran nine methods: seven passed and two failed. The failures were the `health.metric.respiration.open` and `running.history` button hittability assertions. Each log recorded 29 fixture attachments from 32 required fixtures; capture comparison was skipped. Those failures remain historical evidence.

The follow-up addresses the source causes without deleting the assertions:

- Health cards retain accessible heading/value children and explicitly restore the containing button role and default action. Native accessibility-tree behavior is still to be verified.
- Prestart previously hid the navigation bar that contained its only Saved Activities button. The action now lives in the visible custom header, with the same history sheet and a 44-point target. Live activity retains toolbar access.
- The prestart X closes an open picker, otherwise dismisses or pops idle prestart. Native tests cover both the pushed route and the Home sheet without starting a workout.
- Expanded and collapsed Home refresh use a complete independently drawn W followed by the surrounding arc. Shared battery rendering covers known, zero, missing, stale and charging presentation; fixture mode and Reduce Motion suppress continuous animation.
- Home past-day score routes preserve the selected date into Recovery and Strain. The disclosure identifies Health/Stress and Day in Review as latest-state sections. The current-day metric publication path is retained.
- Detected and pending sleep cards share the production `HomeSleepStatusCard`/`HomeEndSleepButton`. Available duration/start are presented, absent duration is `—`, manually edited sessions keep no automatic End Sleep action, and processing disables duplicate UI requests. Home retains the resolver, identity validation, confirmation and existing handler.

### Required capture surface

The follow-up defines **43 required fixtures and 15 native visual test methods**. Eleven fixtures are added to the original 32:

| Area | New required fixtures | Evidence provided by a successful future capture |
| --- | --- | --- |
| Home refresh | `home-refresh`, `home-refresh-collapsed` | Full control bounds, header separation and deterministic W/arc rendering |
| Historical Home | `home-history` | Selected date and recorded-score presentation; tests also traverse Recovery/Strain and return to Today |
| Device components | `device-battery-states`, `device-connection-states`, `refresh-sequence` | Eight battery presentations, eight connection presentations and three refresh stages using shared production components |
| Sleep components | `sleep-state-detected`, `sleep-state-wake-pending`, `sleep-state-processing`, `sleep-state-unavailable`, `sleep-state-edited` | Shared card/control rendering and enabled/disabled/absent action states |

Device and Sleep component galleries are explicitly labeled samples, gated by DEBUG + design preview + visual capture, and use local presentation inputs. They do not seed a band connection, create production sleep sessions, mutate lifecycle/store data or persist fixtures. Enabled End Sleep fixture callbacks affect only a local sample indicator; they do not exercise a real band action. These captures are component evidence, not real overnight or hardware acceptance.

## Acceptance contract

A valid static-region comparison requires identical device, OS runtime/build, Xcode, appearance, language, timezone, viewport, safe areas, display scale and fixture content. Approved STRAP baselines require explicit review under [the existing workflow policy](visual-regression/README.md). There were no approved native baseline directories at the starting revision. A green `captures-only` workflow is **not** an SSIM or WHOOP parity pass. No baseline is automatically accepted because a test failed.

The comparator retains SSIM >= 0.98, CIEDE2000 p95 <= 2 and named geometry-edge deviation <= 1 pt. It refuses incompatible capture profiles. It produces overlays, color heatmaps and geometry metrics without resizing inputs. Dynamic fields are declared in `tools/visual_regression/fixtures.json`; no unrecorded physiological value is filled to improve similarity.

## Original V3 capture additions (32-fixture checkpoint)

The existing 20 native fixtures are retained. Twelve additional fixtures cover Home collapsed, HR-first Sleep hours, Sleep distribution, Health metric detail, lower Health cards, green/red Recovery, metric history, activity prestart, empty saved activity history, and populated activity detail/HR using an isolated in-memory fixture. The existing Recovery fixture covers yellow. Tests verify floating Coach/tab separation, full Health headings and value separation, metric detail reachability, date navigation, chart selection, and the ability to reach saved activity history without starting a fabricated workout.

Recovery state overrides accept only fixed explicit fixture scores, under DEBUG + design preview + visual-capture. They never mutate the store or persist values. Preview-only detail/history dates are fixed to avoid a changing calendar invalidating chart images. Live views use real time. Device entry still uses the simulator's actual empty state.

## Historical local evidence before this follow-up

- Changed/new Swift files parse with the installed Swift 6.0.3 compiler. This is not Apple SDK typechecking or rendering.
- Actual Foundation-only device presentation source passes 31 synthetic cases; saved-activity display helpers pass 13 cases. Scripts and raw JSON are in `docs/research/ui_parity_v3/`.
- Home sleep presentation has dedicated native tests for specific ongoing-card priority, provisional wake, onset, completed, past-day and preview behavior. A direct exact-source Swift execution also checked the overlap and past-day cases.
- The intended local protocol suite passed: 856 tests, 2 skipped, 7 expected failures. All 7 comparator unit tests passed after installing the existing pinned requirements in an isolated dependency directory. Exact-head native results are recorded below after completion. An initial `pytest` attempt could not run because pytest is absent; the repository's actual gate uses standard-library `unittest`. Initial comparator execution lacked scikit-image and is not counted as a pass.

## Reference comparison limits

The four owner-provided images are 707×1536 compressed WebP files with unknown original logical scale/font settings. They guide hierarchy and color restoration. Reproducible modal color measurements are in `OWNER_SCREENSHOT_MEASUREMENTS.json`. They cannot honestly be compared to a differently sized simulator render and called a 1-point/0.98 acceptance pass. No personal screenshots are committed.

Public WHOOP sources establish some semantic colors and visible screen patterns. The exact 5.81.0 IPA bytes and a complete same-device reference capture set were unavailable. All accessible named repositories were inspected with pinned commits. PixlPin public preview and the supplied Mobbin screen were actually viewed; restricted collection content was not bypassed.

## Uncaptured states

Actual paired/bonding/charging/off-body/history streaming, active physical GPS/Watch workouts, paused/resumed workouts, ongoing real sleep and hardware-triggered processing require controlled device fixtures or real hardware evidence. Source checks alone do not establish their rendered correctness. The production Watch target and standalone-save/sync paths are preserved, but Watch screenshots and 60 FPS/Instruments measurements remain separate requirements.

## Execution ledger

### Original exact-head results: `161bda82ca8363c5f3e287c30e45ae2c7b9528c3`

| Check | Verified original result | Evidence |
| --- | --- | --- |
| iPhone build, IPA and tests | Success; 1,591 unit tests and 14 selected UI tests, zero failures | [iPhone job](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485699/job/147138163885) |
| Watch build and tests | Success; 23 tests, zero failures | [Watch job](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485699/job/147138163459) |
| Protocol matrix | All six jobs successful | [Protocol run](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485659) |
| Algorithm guard | Success | [Guard run](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485891) |
| Visual iPhone 17 Pro | Failure; two failed methods, comparison skipped | [Visual job](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485837/job/147138164810) |
| Visual iPhone Air | Failure; same two failed methods, comparison skipped | [Visual job](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485837/job/147138165127) |

The original visual run completed on 2026-12-08 at 02:13:55 UTC / 07:43:55 IST. An older green visual run [#36](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47921728795) belongs to PR #519 head `b233d57fe654f95893fa8308af4576095eafbb4b`; it does not verify V3 or this follow-up.

### Local follow-up evidence

Machine-readable evidence: [local validation](research/ui_parity_v3/FOLLOWUP_LOCAL_VALIDATION_20261208.json) and [scope comparison](research/ui_parity_v3/FOLLOWUP_SCOPE_PRESERVATION_20261208.json).

- Protocol suite: **856 tests, successful; 2 skipped and 7 expected failures**. This is one local run, not six CI platform outcomes.
- Comparator suite: **7/7 passed**, with the pinned requirements installed in an isolated scratch environment. This tests comparison behavior, not application screenshots.
- `git diff --check` and the fixture manifest JSON validation pass.
- The source-preservation audit checks 178 tracked paths: **176 unchanged; two changed UI paths**, `ios/Strap/Band/BandDeviceComponents.swift` and `ios/StrapWatch/StrapWatchApp.swift`. Its strict equality command returns **exit 1**, accurately reporting those differences. It is not reported as a green scope check or bypassed by editing its manifest. The exceptions are battery rendering and the Watch GAP display freshness gate; production algorithms and the algorithm-guard implementation remain untouched.
- This follow-up host has no native Swift/Xcode runtime. Historical Linux parsing above does not validate new SwiftUI source. New native tests, release exclusion, both device captures and IPA packaging remain pending exact-head Apple CI.

Human-reviewed native baselines and exact-target WHOOP references remain prerequisites for declaring the full mission accepted. Neither this ledger nor a future `captures-only` result approves a baseline or proves WHOOP pixel parity.
