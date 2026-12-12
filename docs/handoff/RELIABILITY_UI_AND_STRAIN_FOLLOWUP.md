# Reliability follow-up: actual screenshots and current-day Strain

Date: 2026-12-07 IST. Parent source: `c1cb5705ef41f977037aa6eb47303398c9928a93`, draft PR #517. This follow-up preserves the sleep/Recovery formulas and algorithm guards. No merge is performed.

## Why the follow-up is needed

The owner requested inspection of the whole UI, Strain and actual data paths. The original final-head Actions failures were cancelled jobs with `runner_id: 0`, an empty runner name and no executed steps. Retrying those jobs was appropriate; no compiler defect was inferred from an absent log. Both PR #516 and #517 then had all six protocol jobs succeed. Their iPhone results still need the exact-current-head check.

The existing visual workflow checks fixed native fixtures on iPhone 17 Pro and iPhone Air. There is no approved pixel baseline, so its report is `captures-only`. That status verifies capture/geometry coverage and navigation assertions, not agreement with reviewed pixels or physiological accuracy.

The downloaded iPhone 17 Pro artifact for parent `c1cb5705` is artifact `16079200106` from run `47856191580`. Its SHA-256 is `196f0d894b9fe94d48213bf4eb349722f015c41fad701d43ee15cbba2eed77fc`. All twenty screenshots were inspected; sample-preview data is clearly marked. The raw screenshot evidence is kept in the independent delivery, not private user captures in Git.

## Changes

1. **Empty-state fixture isolation.** `home-empty.png` and `home-scores.png` were byte-identical and both contained the design-preview banner. Omitting a positive launch flag did not clear saved preview state. A DEBUG-only negative flag now explicitly requests live/empty mode. The UI test seeds preview mode, relaunches without preview and checks both absence of the sample banner and unavailable score labels before saving the fixture. Ordinary saved user preferences are unchanged when no override is supplied.
2. **Selected timeline evidence.** The previous timeline screenshot occurred before its selection tap. The interaction assertion was already present; the capture now follows the successful value-change assertion. Identical old images were not evidence that the interaction itself failed.
3. **Metric heading space.** Health Monitor headings were truncated in the actual native capture even though the source allowed two lines. Their titles now retain vertical intrinsic size and receive the available horizontal space. The native capture checks narrow-profile wrapping, title/value separation and captures their geometry.
4. **Stress dial/readout separation.** The dial needle crossed the numeric value and caption in the old capture. The readout now occupies separate vertical space below the dial. The score and needle arithmetic are unchanged; the UI fixture asserts geometric separation.
5. **Detail-row numeric space.** Long detail labels competed with the trailing metric/indicator. Labels can wrap; numbers retain their intrinsic width. Recovery/Strain captures now include title/value bounds and assert separation.
6. **Current-day Strain ownership.** Home and AI Coach used `liveDayStrain` without checking its date key. After midnight and before a fresh HR packet, an old value could be shown/sent as today's. Both consumers now require today's key, matching existing widget/GPS safeguards. Same-day maximum selection and all Strain calculations remain unchanged.

## Strain regression evidence

The read-only native runner uses exact parent Home, AI Coach, BandLink accumulation/resting-reference and complete Strain arithmetic source, with explicit input-only adapters. Seven controlled scenarios are evaluated through each of the two consumers: parent passes ten of fourteen expectations, proposed date guards pass fourteen of fourteen. The failures are yesterday's live value overriding today's saved value or filling a day with no observations. Same-day maximum behavior, next-packet reset, the 211-entry lookup, three-second gap cap and invalid-sample continuity controls are retained. These are controlled native tests, not fourteen device nights.

Reproduction and source hashes are included under `tools/research/sleep_reliability/strain_readiness/`. The physiological-cycle versus calendar-day comparison and unverified muscular-load equivalence remain research questions. No coefficient was changed to match another app.

## Acceptance still required

Inspect the new revision's iPhone build/archive/native tests, Watch tests, protocol matrix, guard and fresh native UI captures. Verify the empty fixture contains no sample banner, long metric titles are readable, the selected timeline is visible and the stress needle does not cross text. The source parser alone does not establish SwiftUI rendering.

Device acceptance remains a retained-night/upgrade/background/late-sync check. The existing public one-second optical fixture and synthetic regression inputs do not substitute for the owner's complete night. Calibrated oxygen, proprietary score equivalence and PSG stage accuracy are not established by this follow-up.
