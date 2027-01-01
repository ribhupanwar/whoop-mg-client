# STRAP visual regression

The `visual-regression` workflow runs navigation and screenshot checks on iPhone 17 Pro and iPhone Air simulators using Xcode 26.2 and iOS 26.2. It captures the PR head revision directly. Each artifact contains the capture SHA, runtime build, Xcode version, language, appearance, screenshot dimensions, measured element frames in points, native test output, and a comparison report.

The current coverage batch requires 47 iPhone fixtures through 17 native visual methods, plus 14 other native UI methods (31 total). They exercise expanded/collapsed Home and W refresh, historical Home date ownership, Tonight’s Sleep, Dashboard, full Health headings/detail, Recovery green/yellow/red, dated trends, populated saved-activity detail/HR and empty activity history, in addition to welcome and entry without a band, Home with and without sample data, Sleep details and timeline selection, Recovery, Strain, Health, live Monitor, Healthspan week navigation, Stress, device status, pairing entry, Connection & Sync, Humans, More, profile, Sleep Planner, Journal, Training Plan, Settings and App Preferences. The two settings captures use actual More routes and read-only shared-preference assertions. Shared component galleries add eight battery states, eight connection states, three refresh stages and five Sleep card/action states. Follow-up native execution is pending; see the [execution ledger](../STRAP_VISUAL_REGRESSION_REPORT.md).

Captures use a new simulator with synthetic design-preview data where appropriate. Pairing entry and empty views use the simulator's actual unavailable/disconnected state. DEBUG component galleries use direct sample presentation inputs in the same production views; they never seed a band connection, change sleep lifecycle/session data or persist samples. Physical band events, actual charging/bonding, active GPS workouts, ongoing overnight operation and real Watch recording/delivery remain outside these fixtures. A separate native Watch screenshot lane is described below. The populated saved activity is an explicit DEBUG-only in-memory fixture and is never saved to history; its map is omitted to avoid network tile nondeterminism.

The capture runner sets dark appearance and a fixed status bar, and the test selects English (US) and UTC. Capture mode requests reduced motion. Journal date, Humans streak text, and Healthspan’s current week range and countdown are masked. Their semantic anchors bound the masks independently on each render. The sampled fixture list and masks live in [fixtures.json](../../tools/visual_regression/fixtures.json).

Current source/local evidence is in [CAPTURE_EXTENSION_VALIDATION_20261208.json](../research/ui_parity_v3/CAPTURE_EXTENSION_VALIDATION_20261208.json). This batch builds on published `253325d1c1b14f6cd2b6b1c35a645ca441c71128`. Native acceptance for the extension commit remains pending; that predecessor's CI is listed separately in the execution ledger.

## Run locally on macOS

```sh
python3 -m venv /tmp/strap-visual-venv
source /tmp/strap-visual-venv/bin/activate
python -m pip install -r tools/visual_regression/requirements.txt
python -m unittest discover -s tools/visual_regression -p 'test_*.py' -v
tools/visual_regression/run_ios_capture.sh iPhone-17-Pro /tmp/strap-visual-run
python tools/visual_regression/compare.py \
  --captures /tmp/strap-visual-run/captures \
  --baseline docs/visual-regression/baselines/iPhone-17-Pro \
  --report /tmp/strap-visual-run/report
```

Run a second capture with `iPhone-Air` in a new output directory to check the other device profile. Install XcodeGen and select Xcode 26.2 with iOS 26.2 before running. The runner creates and deletes its own simulator. Use a new output path for each run so Xcode does not encounter an existing result bundle.

## Watch screenshot lane

The workflow also defines compact and large Watch jobs with [nine named fixtures](../../tools/visual_regression/watch_fixtures.json): prestart, metrics top/sensor windows, stale-GPS top/sensor windows, missing HR, paused controls, last summary and save retry. The runner selects a compatible installed Watch model (prefer 42/46 mm) and records its actual identity and runtime. Use fresh output directories:

```sh
tools/visual_regression/run_watch_capture.sh compact /tmp/strap-watch-compact
tools/visual_regression/run_watch_capture.sh large /tmp/strap-watch-large
```

These DEBUG simulator samples reuse production page bodies and the pager but branch before `WatchWorkout.shared`; they cannot start HealthKit/GPS/audio/recording/sync or mutate production storage. The readiness receipt is temporary capture metadata. It records viewport/scale/safe area/Dynamic Type and sample inputs; artifacts also include source and binary identity. Validation checks complete nonblank native-size PNGs and input receipts, returning **captures-only**. It does not inspect rendered text, measure per-control geometry, approve a baseline or execute taps.

The selected top/lower scroll windows are partial. Three uncaptured pager pages are clear placeholders, so no Effort/Route/Pacing/Coach, live GAP gate or whole-Watch coverage is implied. Real authorization/sensors/Always On/save/delivery still need runtime and hardware acceptance. All nine captures on both profiles remain pending for the next published batch; prior-head Watch model tests do not validate this new runner or extraction.

## Review and approve baselines

Review each native capture and its source SHA. For a first baseline, copy the reviewed STRAP fixture PNG and JSON files and `environment.json` into `baselines/<device>` and add `approval.json` with the approved capture's full `source_sha` and `reviewed_by`. Commit the baseline through ordinary human review. For an intentional change, review the report and images and repeat the approval on the replacement captures. The workflow only reads the baseline. A profile with an installed baseline fails CI for missing captures, incompatible environments and out-of-threshold comparisons.

Until a profile has a baseline, CI checks capture coverage and records `captures-only`. The strict local command exits with an error for an absent baseline. The workflow never approves a baseline, and `captures-only` does not establish a pixel regression result. No approved native baselines were available. The main-branch XCTest run provides legacy Home screenshots on iPhone 16 with iOS 18.5. Those captures lack the dedicated fixture anchors and use a different profile than these CI captures.

Use `compare.py --reference <before-captures>` in place of `--baseline` to generate an advisory report from comparable before and after STRAP captures. This reports measured differences and neither approves a baseline nor treats the before revision as a regression gate. A historical revision needs a capture harness with matching fixture surface, coordinate anchors, and profile. When the revision lacks a screen altogether, a paired visual measurement is unavailable.

## Read the results

Matching device, runtime build, Xcode, appearance, language, timezone, viewport dimensions, and display scale are required. Matching native captures normalize safe areas and layout without resampling. ICC-tagged PNGs are converted to sRGB before comparison. The comparator rejects incompatible profiles. It does not infer crop offsets or scale differently sized screenshots.

The report includes Gaussian-window luminance SSIM, CIEDE2000 mean, 95th percentile, maximum, fraction above 2, changed pixels, and maximum edge displacement for each named accessibility frame. SSIM excludes a window when any pixel in it is masked. The default STRAP baseline gate requires SSIM at least 0.98, a CIEDE2000 95th percentile at most 2, and a maximum named-edge shift of 1 point. This is a comparison against a reviewed STRAP render. Accessibility frames measure selected control bounds and the report covers those measured edges.

Each measured fixture includes a 50/50 overlay and a difference heatmap. Black means no measured colour error, red intensity rises with CIEDE2000 difference, and blue marks excluded dynamic pixels.
