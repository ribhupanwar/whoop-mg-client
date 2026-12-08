# Native visual capture tools

These tools capture STRAP UI on controlled iOS simulators and compare equivalent renders. They do not approve a baseline or certify WHOOP parity. See the [execution ledger](../../docs/STRAP_VISUAL_REGRESSION_REPORT.md), [acceptance ledger](../../docs/STRAP_FINAL_UI_PARITY_REPORT.md) and [baseline review policy](../../docs/visual-regression/README.md).

Current local results are retained in [FOLLOWUP_LOCAL_VALIDATION_20261208.json](../../docs/research/ui_parity_v3/FOLLOWUP_LOCAL_VALIDATION_20261208.json) and [FOLLOWUP_SCOPE_PRESERVATION_20261208.json](../../docs/research/ui_parity_v3/FOLLOWUP_SCOPE_PRESERVATION_20261208.json). Exact-head native results belong in the PR body and workflow artifacts after the follow-up commit exists.

The final Settings/Watch extension has its own [CAPTURE_EXTENSION_VALIDATION_20261208.json](../../docs/research/ui_parity_v3/CAPTURE_EXTENSION_VALIDATION_20261208.json) for current counts, local validation and unchanged-file hashes; the earlier follow-up JSON remains historical.

## Current follow-up surface

As of the follow-up commit containing this ledger, [fixtures.json](fixtures.json) requires **45 iPhone captures**. `ios/StrapUITests/VisualCaptureTests.swift` defines **16 native visual methods**; 14 other UI methods bring the iPhone UI total to 30. Native execution is pending on that follow-up commit.

The added surface includes historical Home date ownership, expanded/collapsed W refresh, battery/connection/refresh components, five shared Sleep presentation states, and Settings/App Preferences through actual More routes. The Settings test reads and compares shared appearance/preference state without changing it. DEBUG component routes require both design preview and visual capture:

| Route | What is sampled | Production behavior preserved |
| --- | --- | --- |
| `--preview-device-glyphs` | Eight battery states, eight connection states, three refresh stages | Direct presentation inputs only; no fake band or persisted telemetry |
| `--preview-sleep-states` | Detected, wake pending, processing, unavailable and manually edited cards | Shared production card/control; local fixture callback only; no lifecycle/session mutation |
| `--preview-home-refresh` | Expanded/collapsed Home refresh | Existing Home indicator in explicit preview; no firmware or synchronization command |

The native suite keeps real button lookup, hittability, geometry, navigation and dismissal assertions. It checks selected-day Home → Recovery → Home → Strain → Home → Today. Captures do not start a sensor/GPS workout or invoke a production End Sleep action.

## Run on macOS

Select Xcode 26.2 with the iOS 26.2 simulator runtime and install XcodeGen. From the repository root:

```sh
python3 -m venv /tmp/strap-visual-venv
source /tmp/strap-visual-venv/bin/activate
python -m pip install -r tools/visual_regression/requirements.txt
python -m unittest discover -s tools/visual_regression -p 'test_*.py' -v
tools/visual_regression/run_ios_capture.sh iPhone-17-Pro /tmp/strap-visual-pro
tools/visual_regression/run_ios_capture.sh iPhone-Air /tmp/strap-visual-air
```

Use new output directories for every run. The runner creates and deletes its own simulator, captures dark appearance with a fixed status bar, and records the full source SHA and environment. Test launch selects English (US), UTC and deterministic fixture motion.

Compare a profile against its independently reviewed STRAP baseline:

```sh
python tools/visual_regression/compare.py \
  --captures /tmp/strap-visual-pro/captures \
  --baseline docs/visual-regression/baselines/iPhone-17-Pro \
  --report /tmp/strap-visual-pro/report
```

Repeat with the Air capture and Air baseline. The strict command fails when no baseline exists. CI's existing `--allow-unapproved` mode can validate complete captures and explicitly report `captures-only`; it cannot approve those screenshots. Advisory before/after STRAP comparisons use `--reference` according to the baseline policy.

## Native Watch captures

[watch_fixtures.json](watch_fixtures.json) defines nine names: `prestart`, `recording`, `recording-sensors`, `stale-gps`, `stale-gps-sensors`, `missing-heart-rate`, `paused-controls`, `last-summary`, `save-retry`. Run on macOS with an available watchOS simulator runtime:

```sh
tools/visual_regression/run_watch_capture.sh compact /tmp/strap-watch-compact
tools/visual_regression/run_watch_capture.sh large /tmp/strap-watch-large
```

The runner creates fresh simulators and selects a compatible installed model, preferring 42 mm for compact and 46 mm for large, with documented fallbacks. The artifact records the actual model/runtime/Xcode, source SHA, executable/debug-library hashes, native pixel dimensions, scale/layout/safe-area/Dynamic Type, locale/timezone and status-bar override result. Do not label a fixed Watch Series before inspecting that metadata.

The DEBUG simulator-only entry requires `--watch-visual-capture` and a known `--watch-fixture`. It branches before `WatchWorkout.shared`; the recovery delegate also avoids that owner. Shared `WatchStartPage`/summary, `WatchMetricsPage`, `WatchControlsPage` and pager receive sample values/local callbacks. Only a temporary readiness receipt is written to the new simulator's cache; no HealthKit/GPS/audio, production storage, Keychain, recording or sync operation is started.

`verify_watch_captures.py` verifies exact SHA, nine PNG/receipt pairs, native pixel dimensions, nonblank images and expected **app-reported inputs**. Success is **captures-only**, not OCR, interaction or baseline acceptance. Inspect the actual PNGs. Top and targeted lower scroll frames are partial; the three uncaptured pager pages are clear placeholders. Tap navigation, Effort/Route/Pacing/Coach, live GAP gating, Always On, actual authorization/sensors/save/delivery and full Watch parity remain outside this fixture.

## Acceptance and evidence

- Identical device, runtime/build, Xcode, appearance, language, timezone, viewport and display scale are required. Do not resize a screenshot to manufacture compatibility.
- Existing thresholds remain SSIM ≥ 0.98, CIEDE2000 p95 ≤ 2 and named geometry-edge deviation ≤ 1 point. Dynamic masks remain explicit in the fixture manifest.
- Reports provide overlays, difference heatmaps and named geometry. A whole-screen source screenshot or successful navigation test is not independently approved pixel parity.
- Original PR #520 head `161bda82ca8363c5f3e287c30e45ae2c7b9528c3` failed [visual run #37](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47965485837) on two methods per phone profile. The follow-up addresses Health card accessibility and hidden prestart history in source; exact-head native proof is pending.
- The retained earlier local evidence is 856 protocol tests successful with 2 skips and 7 expected failures. The final capture batch reports 13/13 local comparator/Watch-validator tests (seven existing and six new) plus 15 bounded source/UI checks; these do not execute native SwiftUI captures.
- The strict scope script reports 176 of 178 audited files unchanged and two UI-file differences, returning exit 1. Keep that result and its documented exceptions; do not change the manifest or guard to hide differences.
- Published `253325d1c1b14f6cd2b6b1c35a645ca441c71128` has observed six-job protocol and freeze success, plus 23 Watch tests passing. Its iPhone Debug compile passed while archive and phone visual run #38 were still pending at the recorded checkpoint. See the execution ledger for exact run links; none of those results certifies the next commit's Settings/Watch additions.
- No approved native baseline has been added or approved by this follow-up. Exact WHOOP 5.81.0 reference captures, physical-band states, Watch rendering and performance profiling remain separate acceptance work.
