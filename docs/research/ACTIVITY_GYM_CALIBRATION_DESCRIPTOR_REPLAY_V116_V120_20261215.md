# V116–V120 — actual calibration-cohort descriptor replay

2026-12-15 IST. Independent STRAP activity research, PR #640. Recovered the existing V33/V37 feature and parser implementations at pinned commit f2f5a0be4b3706f1675cf282ef21f004c69c7867. Direct local public GitHub DNS resolution remained unavailable, and opening the public blob API for container download did not provide an accessible download. Used the GitHub connector to obtain full public blob content directly inside a JavaScript isolate instead. No personal band data, raw public recordings, vendor executable or weights committed.

## V116 — exact data and source integrity

Five predesignated calibration participants (IDs 11–15) only. Every complete recording's Git blob SHA-1 was independently recomputed over the actual UTF-8 bytes with the Git blob header; all five matched the pinned manifest. Independently checked the SHA-1 implementation against the standard abc vector. Source Git blob SHA-1 checks likewise passed for exact pilot parser (826ebd1feac6861f5997b6e4cd52777d67cab79d), V33 fixed-cycle implementation (5a3ba390b69acff9347fd7a9267b4ec82b2b522f), and V37 variable-cycle implementation (29684891f79cd2c9eca179cff70c7dc0e6546cbc). Loaded these exact sources in an isolated JS module environment, with unused Node/other modeling dependencies stubbed. Called the actual parseSession, alignCycles and alignment functions, not manually recreated descriptor arithmetic. This is not a full Node application test.

| ID | Source blob SHA1 | Bytes | Samples | Windows | Truth sets |
|---|---|---:|---:|---:|---:|
| 11 | b1db64bd3b7c719043c21e71bf746afc6e0a288c | 3505756 | 110588 | 442 | 15 |
| 12 | 287f3a1f03032571f5057093de96cb5fadd87503 | 2987027 | 93448 | 373 | 15 |
| 13 | 9c7ad6635e744c0d26d8aaa01f9de1b047b2e32a | 2755824 | 85270 | 341 | 15 |
| 14 | afd76dd6a1c0658f15163af3bd72ff522e06fd53 | 2458227 | 76912 | 307 | 15 |
| 15 | 3d6b6a7bbf16a2843254ad4637820a2821f1c5d6 | 3056174 | 95823 | 383 | 15 |
| Total | 5/5 matched | 14763008 | 462041 | 1846 | 75 |

No development IDs 16–20 or held-out final IDs 21–35 were accessed for this replay.

## V117–V118 — actual annotated-set feature availability

On the 15 oracle sets for label indices 0 (squat), 7 (push press), 10 (military press), all 15 had matching start/end block IDs. Apply existing, unchanged V33 fixed-period and V37 variable-tempo functions to windows inside the known set boundaries. A hybrid is available if either unchanged descriptor is available; this is a census, not fitted name classification.

| Exercise | Fixed | Variable | Hybrid |
|---|---:|---:|---:|
| Squat | 4/5 | 3/5 | 4/5 |
| Push press | 1/5 | 3/5 | 3/5 |
| Military press | 2/5 | 3/5 | 3/5 |
| Total | 7/15 | 9/15 | 10/15 |

Per participant (fixed / variable / hybrid label availability):
- 11: [0] / [0,7] / [0,7]
- 12: [0] / [10] / [0,10]
- 13: [0] / [0] / [0]
- 14: [0,7,10] / [0,7,10] / [0,7,10]
- 15: [10] / [7,10] / [7,10]

All six variable-descriptor rejections returned insufficient-coherent-coverage. Five of those had neither fixed nor variable evidence. Hybrid adds three oracle sets relative to fixed only, without changing prior fixed availability. Selected variable coverage values for qualified sets range from approximately 0.538 to 0.940; neither this fraction nor the 10/15 availability is exercise classification accuracy, set-detection recall, or repetition accuracy. Do not infer that detected/predicted set boundaries will have identical coverage. No thresholds tuned, no fitted name gate qualified, and no model promoted.

## V119–V120 — next gate and limitations

Attempted the frozen V17/V31/V40 predicted-set calibration with exact source modules and all 15 required whole recordings (original ten plus calibration five). The first attempt stopped before evaluation on an unused imported dependency; a revised attempt with explicit unavailable dependency functions stopped at the connector's maximum tool-call limit. No full calibration result, native test, repetition count evaluation, or new production code claim. Do not substitute oracle descriptor availability for the full V40 gate. The tested V111–V115 dataset preparation helper remains the reproducible network-enabled path. Its full CLI/download and complete V40 run still need execution. Next use a network-enabled clean checkout with the pinned 50-file plan, run actual predicted-set calibration and development, and reserve final participants until model lock. No final cohort access.

Independently rehashed expanded firmware and main IPA files in local container (74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80 and c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e). No fresh firmware or IPA disassembly this batch; original multi-sport classifier and R24/R28 writers remain unresolved. All production BLE, physiology, scoring, archive and classifier algorithms unchanged. Documentation-only commit. Keep #640 draft.
