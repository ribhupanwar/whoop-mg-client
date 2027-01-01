# Sleep availability, boundaries and respiratory diagnostics

**Integration status:** the tested corrections are preserved as executable
research evidence in `tools/research/reliability_handoff/candidate.patch`.
Production application belongs to `fix/sleep-recording-reliability`, not
classification PR #516. The isolated candidate runner and copied regression
files let that worker review and reproduce the changes without altering this
branch's production code. Historical run provenance below remains unchanged.

Date: 2026-12-07 (Asia/Kolkata). Repository: `ribhupanwar/whoop-mg-client`.

The owner expanded the original classification-only assignment to investigate wrong sleep start, delayed recording, missing sleep score, and unavailable SpO₂/respiratory displays. This report covers that extension. It does not assert a complete audit of the application, BLE transfer, persistence, the installed IPA, or the owner's private nights.

Unless explicitly described as the patched implementation, source line references in this report refer to baseline commit **`7fc6ddee`**. This is the locally committed classifier-hardening checkpoint based on the requested `c9ebda6626ad8a70894ae9a84acac088692b3539` reference. Remote checkpoint `87dae547c78f28668c7702e56892540724a6d6bd` has the identical source tree and is used in the permanent source links below. Exact compiled-file hashes accompany each native experiment. The research patch for `Respiration.estimate` is confined to its unavailable-reason branch; detector and timezone candidates are included in the same handoff bundle for independent integration.

## Findings and disposition

| Observation | Evidence classification | What was established | Disposition |
|---|---|---|---|
| A continuous 300- or 1,800-second constant-RR recording is described as shorter than 150 seconds | Confirmed source fact; reproducible synthetic failure | Native Swift returns the contradictory reason while correctly withholding the rate | Corrected the explanation only; identical five-test suite fails before and passes after |
| A separately delimited 50-minute first nocturnal fragment never reaches the detector's later merge allowance | Confirmed source fact; reproducible synthetic failure against intended fragment policy | Native full detector starts at 00:00; the existing merge helper retains 23:00 using the same input | Full detector result supplied to the detector workstream; see its regression and before/after outputs |
| An overnight window can be visible while its sleep score remains unavailable | Confirmed source fact | Boundary publication and completeness gates precede report/UI availability | Preserve the gates; determine the particular failing gate from the owner's capture and diagnostics |
| The main SpO₂ card shows a dash even when an uncalibrated candidate exists | Confirmed source fact | The UI explicitly uses `value: "—"`; the monitor reserves its measured value as `nil` | Intentional separation of candidate telemetry from a calibrated reading; no numerical promotion |
| A missing respiratory rate may result from absent RR, fragmented/invalid timing, insufficient coverage, no accepted peak, or consensus rejection | Confirmed source fact; selected native synthetic controls | Known synthetic modulation returns a rate; absent/constant RR does not | Preserve acceptance criteria; expose accurate failure reasons |
| The owner's particular missing score, late start, or absent respiratory value is caused by one of these paths | Unverified research hypothesis | No installed-build SHA, private capture, persisted session, or matching event log was provided in this subtask | No claim of owner-night repair or hardware validation |

There is no PSG-validated finding in this report. The tests are engineering evidence about software behavior.

## 1. Three times must be distinguished

The detector chooses a **session interval**. `SleepStager` labels epochs inside that interval and may force early epochs Awake until its sustained-onset rule passes. The publication pipeline separately decides **when a confirmed result may appear**. A session beginning too late and a correctly bounded session appearing later on the screen are different failures and require different reproduction inputs.

The native detector example below establishes a particular start-boundary problem. The foreground and wake-confirmation rules establish possible publication delays. Neither establishes which occurred on the owner's phone. `SleepAnalysisView` reads the canonical session and stored analysis rather than deriving a new night from its rendered chart (`ios/Strap/SleepAnalysisView.swift:29–42,410–422`).

## 2. Tested candidate fix: respiratory unavailability named the wrong cause

**Source:** [`ios/Strap/Analysis/Respiration.swift:39–75,91–106`](https://github.com/ribhupanwar/whoop-mg-client/blob/87dae547c78f28668c7702e56892540724a6d6bd/ios/Strap/Analysis/Respiration.swift#L39-L106).

The implementation counts eligible analysis windows before rejecting a constant detrended signal:

```swift
attemptedWindows += detrended.count / windowSamples
if detrended.count % windowSamples >= minSamples { attemptedWindows += 1 }
guard Stats.populationStdev(detrended) > 1e-9 else { continue }
```

When no spectral rate remained, the original fallback always said:

```swift
"no usable RSA peak train — longest unbroken stretch \(longestUnbrokenS) s, short of \(minRequiredS) s ..."
```

This statement can be numerically false. The signal can have adequate continuous duration and no accepted respiratory peak. The result `nil` is appropriate for constant RR; inventing a rate would be the wrong fix.

### Native reproduction and fix

Every row is a unique worn one-second `V18Sample`, with HR 60 BPM, finite motion `0.007`, gravity `(0,0,1)`, and coarse state 2. RR input is specified below. These are generated software fixtures, not device measurements.

| Input | Original result | Patched result |
|---|---|---|
| 300 seconds, one RR=1,000 ms each second | Rate `nil`, 300 beats, 0 accepted windows; reason says `300 s, short of 150 s` | Same numerical result; reason says no accepted respiratory peak in eligible RR windows |
| 1,800 seconds, RR=1,000 ms | Rate `nil`, 1,800 beats, 0 windows; reason says `1800 s, short of 150 s` | Same numerical result; accurate no-peak reason |
| 150 observed seconds, RR=800 ms each second | Rate `nil`; 120 seconds cumulative beat duration; reason says `150 s, short of 150 s` | Rate remains `nil`; explains that no continuous RR segment met the 150-second analysis requirements |
| 90 seconds, RR=1,000 ms | Rate `nil`; genuinely short-window reason | Unchanged |
| 600 seconds, empty RR arrays | Rate `nil`, 0 beats; needs at least 30 RR beats | Unchanged |
| 600 seconds, `RR=1000+round(50 sin(2π·0.25·t))` ms | 15.0 breaths/min, 600 beats, 2 windows, no unavailable reason | Unchanged |

The patch checks `attemptedWindows` and continuous span only when constructing an unavailable explanation. It does not alter segmentation, artifact handling, spectral search, window qualification, consensus, physiological acceptance bounds, rate estimates, or the number of accepted windows. Existing overcount and undercoverage explanations retain their precedence.

**Regression:** `tools/research/reliability_handoff/tests/RespirationUnavailableReasonTests.swift`.
The identical file originally executed from `ios/StrapTests`; it is now retained
outside automatic test discovery for the independent integration branch.

The same test-file SHA-256 was compiled before and after: `83600fccbe66f209cf5693bc92cae18c83d5983f1e2e4215461fea70fa8e5c43`.

- Before (`7fc6ddee`): five native XCTest methods executed; two methods failed, with five failed assertions.
- After: all five native XCTest methods passed.
- The source manifests differ only for `Respiration.swift`.
- The compiler was Swift 6.2.1 on Linux, executing a Foundation-only source slice. This does not replace the iOS target or UI tests.

Evidence files: `tools/research/respiration_reason_before.txt`, `respiration_reason_after.txt`, and their corresponding `_manifest.json` files. The original executable probe output is `tools/research/sleep_reliability_before.json`.

## 3. Independently reproduced: first nocturnal fragment is discarded

The separate `SLEEP_LIFECYCLE_REVIEW_2026_12_07.md` proposed this fixture but had not run it. This review ran the exact detector and its actual dependencies in native Swift.

**Source:** [`SleepDetect.swift:95–138`](https://github.com/ribhupanwar/whoop-mg-client/blob/87dae547c78f28668c7702e56892540724a6d6bd/ios/Strap/Analysis/SleepDetect.swift#L95-L138), [`446–450`](https://github.com/ribhupanwar/whoop-mg-client/blob/87dae547c78f28668c7702e56892540724a6d6bd/ios/Strap/Analysis/SleepDetect.swift#L446-L450), and [`686–688`](https://github.com/ribhupanwar/whoop-mg-client/blob/87dae547c78f28668c7702e56892540724a6d6bd/ios/Strap/Analysis/SleepDetect.swift#L686-L688).

The early `guard fullDuration >= minSleepS` uses the default 3,600-second minimum. The later nocturnal allowance uses `45 * 60`, and the final merged result again enforces the full minimum. The early guard prevents a separately delimited 50-minute full run from reaching the allowance. A short fragment created *inside* an already admitted longer run follows a different control-flow path.

All times below use `Asia/Kolkata`; intervals are end-exclusive. Every second is observed, worn and has constant finite gravity.

| Interval | HR | Dynamic acceleration | Coarse state |
|---|---:|---:|---:|
| 2026-12-05 22:30–23:00 | 90 | 0.20 | 0 |
| 23:00–23:50 | 55 | 0.007 | 2 |
| 23:50–2026-12-06 00:00 | 80 | 0.10 | 3 |
| 00:00–04:00 | 55 | 0.007 | 2 |
| 04:00–04:30 | 90 | 0.20 | 0 |

**Observed native results:**

- Full `SleepDetect.detect`: one interval, Unix **1796495400–1796509800 exclusive**, corresponding to **00:00–04:00**, 14,400 seconds.
- The trace contains `preSplitMinSleep`, verdict `dropped`, duration 3,000, minimum 3,600 for the first fragment.
- Passing the same two intervals and the same sample stream directly to `mergeNocturnalPeriods` returns **1796491800–1796509800 exclusive**, **23:00–04:00**, 18,000 seconds.
- Running the isolated first fragment without the second returns no detected night.

The full-window difference is 60 minutes: 50 minutes of qualifying first-fragment evidence plus the observed ten-minute interruption. This is **not** a claim of 60 additional minutes asleep; the separate stager classifies the interruption. The subsequent detector candidate was exercised through the full entry point, with isolated-short, daytime, missing/off-wrist gap and active-workout negative controls: one of nine tests fails before, all nine pass after. See `SLEEP_FRAGMENT_ADMISSION.md` and the copied `SleepNocturnalFragmentAdmissionTests.swift` in the handoff. Production integration remains with the independent reliability workstream.

## 4. Why the score can be absent when a night is visible

The availability path has multiple explicit gates:

| Layer | Exact source | Behavior |
|---|---|---|
| Boundary confirmation | `CaptureAnalysis.swift:34–49,75–91` | Unedited latest sessions are pending until onset and wake evidence match the session lifecycle ID |
| Provisional display | `Band/BandLink.swift:2252–2349` | Publishes a provisional session while either boundary is pending; clears mismatched prior scores/recovery |
| Complete staging | `SleepSession.swift:59–69` | Classified asleep plus Awake time must match the selected interval within one second; unknown time prevents a complete duration |
| Narrow displayed estimate | `SleepSession.swift:81–91` | Allows only stageable windows with at least 95% HR coverage, positive classified sleep, at most 120 seconds unknown and at most 1% unknown |
| Report construction | `SleepReport.swift:190–229` | Requires complete duration/efficiency or explicitly enabled near-complete display estimate and a positive finite need |
| Home ring | `HomeView.swift:594–605` | Hides the score while upgrade reconciliation or boundary publication is pending; otherwise reads the stored report or labelled estimate |
| Sleep detail | `SleepAnalysisView.swift:31–36,243–253,313–328` | Uses the same pending guard; displays separate pending, updating, duration-only and unavailable explanations |
| Recovery input | `Band/BandLink.swift:2397–2401,2528–2534` | Near-complete estimated scores do not feed production DayMetrics/Recovery; pending sleep withholds recovery |

The absence of seven previous nights is **not itself a universal sleep-score blocker**. `SleepReport.analyze` starts with duration sufficiency and efficiency and adds consistency/stress only when available (`SleepReport.swift:209–221`). `SleepPerformanceSPC2.select` falls back to that legacy composite when its required consistency value is missing (`SleepPerformanceSPC2.swift:15–30`). Seven-night requirements apply to particular baseline-relative metrics; they must not be used as a generic explanation for every missing sleep score.

The preserved unknown-time and provenance gates are appropriate software safeguards. This review did not replace unknown epochs with Light or fabricate an available score.

## 5. Publication delay is not automatically a start-time error

`SleepDetect.hasObservedFinalWake` requires at least 600 quiet pre-wake reference seconds, at least 180 valid seconds in the first five-minute bucket, and at least 900 valid seconds distributed across sufficiently dense buckets in the first twenty minutes (`SleepDetect.swift:900–942`). Thus fifteen minutes of valid one-Hz post-wake evidence is a lower bound, not a guarantee of publication after fifteen minutes. Other gates still apply.

If that first twenty-minute interval permanently lacks enough valid rows, simply collecting later activity does not bypass the early coverage guard. Backfill, a justified changed boundary, or the separate manual acknowledgment path may change eligibility. This is a source fact about a conservative policy; its calibration is not independently established here.

The bounded morning pass also waits for foreground activity (`Band/BandLink.swift:2061–2077`). Foreground activation forces a new bounded pass and resumes eligible processing (`1285–1300`). The same-tail optimization reuses complete sessions and can skip a detector rerun; full retained-history recalculation is a separate route, so it would be incorrect to infer that earlier backfill is permanently ignored (`SleepReliabilityV5.swift:89–120`; `BandLink.swift:2219–2249`).

No changes were made to these policies in this review. A valid end-to-end regression must capture raw-data arrival, complete-history availability, foreground state, candidate and retained session bounds, generation/revision checks, persisted result and rendered state. Function-level observations alone do not prove a publication race or repair.

## 6. SpO₂: a dash is explicitly implemented

`HealthView.swift:50–58` passes `value: "—"` to the main blood-oxygen card. `HealthMonitor.swift:133–137` at the baseline sets `HealthReading.value` to `nil` for oxygen, storing any compatible same-night candidate separately in `nightlyOxygenCandidate`. The status can therefore become `candidate` without producing a measured number in that card.

`Recovery.spo2Summary` accepts eligible worn candidate values in 70–100, de-duplicates by recorded second and returns their mean or a specific no-candidate reason (`Recovery.swift:175–223`). The decoder reads the candidate byte at V18 offset 74 (`Protocol/V18Record.swift:330–336`). These are implemented candidate interpretations, not clinical calibration established by this audit. The main-card dash alone cannot distinguish failed transfer from the intended product policy.

The review did not promote an uncalibrated byte to a measured percentage. Raw candidate counts, saturated/diagnostic counts, capture provenance and same-night matching should be used to determine whether candidate telemetry exists. The separate timezone-availability workstream is verifying day/session lookup; its tests and source changes are reported separately.

## 7. Respiratory rate: availability has its own signal requirements

The native V18 decoder deliberately sets `nativeResp` to `nil` rather than reading a byte that overlaps acceleration (`V18Record.swift:330–336`). The displayed rate is derived from RR by `Respiration.estimate`; a present heart-rate integer alone does not establish a usable RR tachogram.

Baseline estimator source requirements include:

- At least 30 RR beats overall (`Respiration.swift:23–31`).
- Worn records, finite motion in `0...0.10`, valid decoded RR, duplicate handling and continuity/empty-second segmentation (`207–257`).
- RR cumulative duration between 80% and 105% of the observed segment span (`39–55`).
- At least 150 seconds of cumulative beat duration for an analysis window, followed by nonconstant detrended signal (`56–75`).
- A plausible spectral candidate and adequate agreement; thin spectral evidence requires peak-train corroboration (`78–125`).

These conservative rules can withhold a rate at low HR or with empty-RR seconds. The source does **not** prove that every empty second is a missing physical beat; packet semantics remain a hardware question. Conversely, a measured HR record with empty RR does not establish beat continuity. No continuity gate was relaxed to manufacture a respiratory result.

Nightly rates are stored for the exact selected session (`Band/BandLink.swift:1616–1625,2372–2375`). The Health Monitor requires a matching sleep-window row and a positive accepted-window count (`HealthMonitor.swift:103–112,164–178` at baseline). Pending sleep also blocks the monitor's current-night input (`AppStoreHealthMonitorPipeline.swift:8–26`). Consequently the capture-wide diagnostics can contain a respiratory estimate while the confirmed nightly monitor is still unavailable; they are different windows and publication states.

## Reproduction

Install a Swift toolchain and Python 3.12 or newer. No third-party Python packages are required.

```bash
export SWIFTC=/path/to/swiftc
python tools/research/sleep_reliability_probe.py \
  --source-ref 87dae547c78f28668c7702e56892540724a6d6bd \
  --test-file tools/research/reliability_handoff/tests/RespirationUnavailableReasonTests.swift \
  --output /tmp/respiration-before-manifest.json
# Expected nonzero exit: two methods, five assertions fail.

python tools/research/reliability_handoff/run_candidate.py \
  --output /tmp/strap-reliability-candidate-results
# Reconstructs the exact research patch in a temporary source directory.
# Expected: 33 native XCTest cases and 13 separate timezone subset checks pass.

python tools/research/sleep_reliability_probe.py \
  --source-ref 87dae547c78f28668c7702e56892540724a6d6bd --output /tmp/reliability-baseline.json
```

The runner copies the actual decoder, HRV and detector sources, extracts the complete actual `Respiration` enum and exact supporting declarations, and compiles Swift. The only historical-recovery function used here is its exact `merged` implementation; SQLite replay is not mocked or purportedly tested. File hashes identify the source. The XCTest mode accepts the same supplied test file against baseline or candidate implementation. The isolated handoff runner archives `87dae...`, validates and applies the four-file patch there, and verifies all candidate hashes. Original runs retain `7fc6ddee` provenance; the relevant baseline source blobs match the reachable checkpoint used by these commands. The synthetic executable probe writes raw decisions and detector trace to JSON. The timezone subset uses explicit fixture-only dependency types; the six bundled full HealthMonitor XCTest cases still require iOS CI.

## Required owner-night evidence

An actual installed-build reproduction still needs the build SHA and the original private retained capture; counts of raw, worn and valid-HR seconds; stageable and unknown epoch counts; decoded RR counts and segment failures; raw oxygen candidate counts; detector trace; retained versus candidate session bounds; boundary IDs; revision/generation rejection and persistence acknowledgments; foreground state; and the corresponding UI snapshot. Keep those private captures outside public commits.

The completed software correction makes the respiratory explanation accurate. The native detector case demonstrates a specific path that can lose an early fragment. Source inspection explains several legitimate availability gates. None of those facts establishes that a particular person's stage classification is correct or that the reported device problems are all resolved.
