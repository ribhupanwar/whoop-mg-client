# Strain and metric readiness

Date: 2026-12-07. Baseline audited: **c1cb5705ef41f977037aa6eb47303398c9928a93**. This is a bounded read-only review of Strain, adjacent energy calculations, their callers, persistence and display. The root agent owns integration of the narrowly proposed UI patch. No production formula, weight or remote branch was edited by this review.

## Outcome

**Cardiovascular Strain is implemented locally from direct-band HR, but “all working” must mean conditional calculation with known coverage and input provenance—not guaranteed WHOOP-equivalent values.** One concrete calendar-ownership defect was reproduced in two consumers: Home and AI Coach can use the previous day's live Strain after midnight before another HR notification arrives. The proposed change adds the existing day-key check to those two consumers only.

A controlled native Swift source-slice check reproduces both affected consumers and preserves same-day behavior. The report does not establish installed-device operation, full Xcode test success, complete daily sensor coverage, or physiological accuracy.

## 1. Confirmed defect: stale live Strain crosses midnight in two consumers

At the reference commit:

- Home obtains today's saved Strain, then reads any non-nil live Strain and returns the larger value, without checking the live value's date. [HomeView.swift 610–621][S1]
- AI Coach similarly combines any live value with today's saved value before constructing its context. [StrapAICoachView.swift 43–51][S2]
- The live date resets inside the next HR accumulation call. There is no automatic midnight reset in those lines. [BandLink.swift 3098–3112][S3]
- Other consumers already gate live values by today's key: AppStore's widget snapshot, GPSRunView and live-activity routes. The patch follows that existing ownership rule. [AppStore.swift 281–285][S4]

**Reproduction:** live key is yesterday, live value is 8.0, no fresh packet has arrived. With no saved value for today, both original consumers return 8.0 instead of unavailable. With today's saved value 2.0, both return 8.0 instead of 2.0.

**Minimal correction:** use live Strain only when its date key matches today. Same-day maximum selection is unchanged. The candidate patch is in **strain_midnight.patch**; the root agent may integrate it. This review does not claim it is already committed.

The controlled native harness includes seven scenarios for each consumer:

| Scenario | Original consumer | Candidate consumer |
|---|---|---|
| Yesterday's live 8; today has no saved value | Incorrectly 8 | Unavailable |
| Yesterday's live 8; today's saved value 2 | Incorrectly 8 | 2 |
| Today's live 8; saved 2 | 8 | 8 |
| Today's live 8; saved 10 | 10 | 10 |
| Missing live; saved 2 | 2 | 2 |
| All data missing | Unavailable | Unavailable |
| Fresh packet invokes existing day reset and today's saved base | Correct reset | Same correct reset |

**Native result: 10/14 expectations pass before; 14/14 after.** These are seven controlled states checked through two consumers, not 14 independent device trials. The exact BandLink resting-reference and accumulation methods execute for the fresh-packet case. Only lightweight input types and a controlled day-key provider replace unavailable app infrastructure.

No change is proposed to the same-day max/recomputation policy. Its interaction with lower recomputed batch scores and overlapping live samples needs a separate capture-backed state-reconciliation investigation; it is not part of this proven midnight defect.

## 2. Actual Strain calculation and gates

The production helper is **WhoopDerivedStrain.swift**, not a separate Strain.swift. For valid anchors:

    reserve = clamp((HR - restingHR) / (maxHR + 3 - restingHR), 0, 1)
    weight  = 0                         when reserve <= 0.30
              16 / (1 + exp((1-reserve)/0.15)) otherwise
    raw    += weight × boundedSeconds / 691200

The batch path requires both adjacent records to be worn and HR-valid in 35–220 BPM, sorts and collapses same-second records, caps each interval at three seconds, and assigns no duration to a terminal sample. A 211-entry bundled lookup maps raw load to a 0–21 display score by nearest-entry midpoint; ties select the lower value. These are source facts, not independently established vendor coefficients. Source comments attribute the recovered formula/table to prior binary research, which was not re-audited here. [WhoopDerivedStrain.swift 10–56, 165–197][S5]

The three-second cap limits the load bridged across missing records; it does **not** establish full-day coverage. A non-nil score can be computed from a small valid sample set. The result itself has no observed-duration denominator or confidence field.

Daily batch analysis groups samples by local calendar day, excludes canonical sleep windows, and uses a measured five-minute quiet **awake** HR reference. Missing that reference can withhold daily batch Strain even when overnight RHR exists. Sleep stages and RR are not required for the cardiac load formula. [CaptureAnalysis.swift 383–410, 505–531][S6]; [Hrv.swift 699–722][S7]

Live accumulation uses phone receipt time, not the band record clock. It uses configured or measured resting references where available, then permits a fallback of 60 BPM; the missing maximum fallback is 190 BPM. AppStore normally supplies the profile maximum or age-predicted maximum. The first live packet contributes one second; subsequent intervals are capped at three. This differs from batch's no-terminal-duration policy and previous-sample integration. It explains why live and replay are not proven identical simply because they call the same weight function. [BandLink.swift 3072–3138][S3]; [Karvonen.swift 57–93][S8]; [AppStore.swift 455–456][S4]

Detected activity Strain also uses the cardiac helper, with baseline/fallback anchors. A detected strength activity label does not establish muscular-load measurement. Manual entries explicitly remain self-reported and are not converted into Strain or Recovery. [Activities.swift 266–284][S9]; [ActivityLoggerView.swift 43][S10]

## 3. Saved values, history and independence

Daily Strain is saved in DayMetrics inside the authoritative metrics snapshot. The live running accumulator is an in-memory value; the inspected snapshot persists days and summary rather than that raw accumulator. A fresh batch value may validly replace an older score; merging does not sum display scores. [BandLink.swift 4616–4629][S3]; [CaptureAnalysis.swift 603–609][S6]

Imported WHOOP history is optional. MetricTimeline uses local Strain first and imported Strain only to fill a missing history value, with explicit provenance. The local direct-band calculation does not require a WHOOP API account or a subscription check in this path. This does not prove that every acquisition mode works on the user's firmware. [MetricTimeline.swift 20–45][S11]; [AppStore.swift 461–476][S4]

Home uses live/current band data; detailed history reads saved days and optional imported values. Therefore before a completed history analysis, a live Home number and a saved history bar need not be synchronized. That is a publication distinction to expose accurately in acceptance testing, not a reason to tune a coefficient.

## 4. Energy calculations: useful, but not a verified daily expenditure total

The displayed last-capture active-energy estimate uses per-minute mean HR values. Its caller requires weight, height, confirmed age, selected sex and a measured resting HR; the detail text explicitly says last capture only and not daily total. Session energy callers require body data/resting HR, but permit unspecified sex to use the helper's explicitly non-published mean coefficients. [AppStore.swift 737–802][S4]; [Calories.swift 41–47, 147–169][S12]

A concrete coverage limitation remains: CaptureAnalysis keeps the mean of every populated minute without retaining the number of observed seconds in that minute. Calories.activeKcal bills each retained bin as one minute. A populated bin therefore does not prove a full minute was observed. [CaptureAnalysis.swift 169–173][S6]; [Calories.swift 147–169][S12]

The native arithmetic probe, using male age 30, 70 kg, 175 cm, RHR 55, maximum 187 and HR 150, yields:

- One populated minute bin: **13.077094951667732 active kcal**.
- One observed one-second interval through the existing timestamp-aware helper: **0.2179515825277955 active kcal**.
- Ratio: **60**, reflecting the duration assumptions.

This is a reproducible synthetic duration comparison, not a claim of 60-fold real-world error or evidence for changing the energy coefficients. The timestamped helper is not the AppStore capture-calorie path. Any correction needs observed-duration propagation and replay, not a guessed multiplier.

The production calorie model is separate from WhoopRecoveredCalories and the shadow validator. The latter exposes recovered arithmetic for research and has explicit tail-policy and coverage controls; its existence does not mean the user receives an independently validated WHOOP-equivalent total. [WhoopRecoveredCalories.swift 3–6, 24–40][S13]

## 5. Why nearby WHOOP values need like-for-like comparison

WHOOP's official definition describes personalized nonlinear 0–21 Strain incorporating cardiovascular and muscular effort. It distinguishes whole-day from activity Strain. STRAP's inspected helper uses HR load and does not measure sets, load or rep mechanics. Agreement in cardio sessions cannot establish equivalent strength-training Strain. [Official WHOOP Strain](https://support.whoop.com/s/article/WHOOP-Strain?language=en_US).

WHOOP's developer documentation explicitly organizes scores by **physiological cycles**, which need not match midnight-to-midnight calendar days. STRAP's audited daily grouping is calendar-based. Comparisons must align exact time bounds before interpreting a difference. [Official Cycle definition](https://developer.whoop.com/docs/developing/user-data/cycle/).

The previously pinned OpenStrap analytics source is another independent estimator, not a vendor oracle: it maps baseline-adjusted net TRIMP through a logarithmic 0–21 curve. Its behavioral tests construct day-long constant/bout HR sequences despite introductory language referring to “real” minute HR. They do not supply independent physiological labels. [load_trimp.dart 243–266][P1]; [strain_calibration_test.dart 20–52][P2].

Its calorie bout path supplies default anchors and profile values, caps elapsed gaps, and adds a terminal representative second. These choices differ from STRAP's measured-body gate and interval-only helper. Matching a competitor's number would not by itself establish accuracy. [calories.dart 665–731][P3]. No third-party formula or arbitrary weight was imported.

## 6. Working-matrix row material

| Metric/path | Status supported by source/tests | Required input or gate | Honest limit / acceptance check |
|---|---|---|---|
| Daily cardiac Strain | Implemented, conditional local estimate | Valid captured HR, max HR, five-minute quiet awake RHR; bundled lookup | Verify actual covered intervals and exact date; no full-day completeness guarantee |
| Live cardiac Strain | Implemented with permitted anchor fallbacks | Accepted live HR notifications; receipt clock; table available | Midnight ownership patch required at c1; distinguish estimated anchor from measured reference |
| Detected activity Strain | Implemented cardiac estimate | Activity confirmation, run HR, supplied/baseline/fallback anchors | Activity label is not measured muscular load |
| Muscular/strength load equivalent to WHOOP | Not established | External load, movement/rep evidence and independently validated model | Manual sets/reps remain self-reported; no promise of WHOOP-strength agreement |
| HR zones | Implemented conditional HRR classification | Usable RHR/max HR and observed samples | Inspect coverage and above-max policy; not a replacement for Strain calibration |
| Last-capture active kcal | Implemented estimate | Confirmed body/profile fields, measured RHR, populated HR bins | Partial-minute duration limitation; explicitly not daily total |
| Session active kcal | Implemented estimate | Body data, resting/max HR, duration/mean HR or walking evidence | Mean-HR/session-duration assumptions; no indirect calorimetry validation |
| Whole-day measured energy expenditure | Not established by these paths | Complete data plus independently validated energy model | Do not relabel active session/capture totals as full-day measured calories |
| Imported WHOOP values | Optional display comparison | User-provided import; local value missing | Keep provenance; not direct-band calculation or independent ground truth |
| All-metric device readiness | Not established by formula tests | Signed install, actual capture, background/reconnect/replay checks | Build success and arithmetic correctness are separate from hardware success |

## 7. Tests and reproduction

Inspected existing suites include WhoopDerivedStrainTests, CaloriesTests and WhoopRecoveredCaloriesTests. They cover lookup integrity, midpoint behavior, three-second caps, duplicate/invalid/off-wrist behavior, shadow subsecond/smoothing candidates, BMR/Keytel anchors, missing profile data and recovered-calorie coverage/tail behavior. Those complete XCTest suites were **not rerun by this bounded harness**. Their presence is not a clinical validation claim.

New native evidence:

    python3 check_strain_readiness.py \
      --repo /absolute/path/to/whoop-mg-client \
      --ref c1cb5705ef41f977037aa6eb47303398c9928a93 \
      --swiftc /absolute/path/to/swiftc \
      --output strain_readiness_native.json

Swift 6.0.3 executed the exact full arithmetic files and extracted consumer methods against controlled adapters. The bundle table loaded with **211 entries**. Three-second cap and invalid-sample continuity controls passed. The JSON records source hashes, compiler, 14 consumer outcomes, duration probe and explicit instrumentation limits.

Artifacts: **strain_midnight.patch**, **check_strain_readiness.py**, **strain_readiness_native.json**, this report and **STRAIN_READINESS_MANIFEST_SHA256.txt**. No BLE, network account, SwiftUI rendering, actual midnight timer, SQLite persistence or installed iPhone execution is claimed.

The supported next production action is the narrow consumer date guard after root integration and UI/build verification. Physiological coefficients, fallback policy, muscular load, calorie duration semantics and same-day live/batch reconciliation remain separate decisions requiring their own evidence.

## Pinned source ledger

[S1]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/HomeView.swift#L610-L621
[S2]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/StrapAICoachView.swift#L43-L51
[S3]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Band/BandLink.swift
[S4]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/AppStore.swift
[S5]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Analysis/WhoopDerivedStrain.swift
[S6]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Analysis/CaptureAnalysis.swift
[S7]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Analysis/Hrv.swift#L699-L722
[S8]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Karvonen.swift#L57-L93
[S9]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Analysis/Activities.swift#L266-L284
[S10]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/ActivityLoggerView.swift#L43
[S11]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Analysis/MetricTimeline.swift#L20-L45
[S12]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Analysis/Calories.swift
[S13]: https://github.com/ribhupanwar/whoop-mg-client/blob/c1cb5705ef41f977037aa6eb47303398c9928a93/ios/Strap/Analysis/WhoopRecoveredCalories.swift
[P1]: https://github.com/OpenStrap/analytics/blob/26034e908977a4d727f03b20b4d1c2b1e6671f88/lib/src/onehz/clinical/load_trimp.dart#L243-L266
[P2]: https://github.com/OpenStrap/analytics/blob/26034e908977a4d727f03b20b4d1c2b1e6671f88/test/onehz/strain_calibration_test.dart#L20-L52
[P3]: https://github.com/OpenStrap/analytics/blob/26034e908977a4d727f03b20b4d1c2b1e6671f88/lib/src/onehz/workout/calories.dart#L665-L731

Public comparison blobs: P1 **9b78a236dc124cab2857d7ece61b7e1a36416dd5**; P2 **5f0e25a350b7dd0dc2a0090c4f3b9cd5b07566d6**; P3 **ff5a3e83a030b8fb20413e66c50ed0df71f97518**. These are read-only AGPL project source comparisons; no public implementation was copied into STRAP. WHOOP pages were retrieved on 2026-12-07; the support page text was accessible through search retrieval, while direct open returned its CSS-error shell. The developer Cycle page opened directly.

