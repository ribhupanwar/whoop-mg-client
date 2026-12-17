# V19 deferred naming replay - actual development cohort

2026-12-14. The original V19 naming fallback was implemented but its complete actual development replay was blocked by whole-session access. Retrieved the exact pinned whole-session blobs in two separate connector JS runs (original IDs 1-10 plus fitting IDs 11-15; original IDs 1-10 plus evaluation IDs 16-20). All 20 distinct input hashes independently reproduced; 30 whole-session blob reads in the successful runs including repeated original inputs. First run 1,696,435 samples, 6,778 windows. Second run original 1,234,394 samples, evaluation 529,269 samples and 2,114 windows. Total distinct 2,225,704 samples, 8,892 windows across 20 subjects. Reserved final IDs 21-35 untouched. No random-row split.

Exact prior source blobs independently hash-verified in each run: set decoder 747cd1ec239ca28bcc0325226a9526feeba4bc55; V14 pilot 826ebd1feac6861f5997b6e4cd52777d67cab79d; V15 156a24ace4ae98ba05789f5f36777d4e7d6b7ee8; V17 643c97f051b4d9bd498f3b0281ecd1c9466d5de4; V19 8b346da4ad9a65378e7876c793dfd526844fb91b. CLI-only filesystem and fresh selector imports not used in executed model code; cohort hashes selected by the existing manifest selector separately. Frozen V14 threshold .9 and V17 repeat15 naming policy reproduced exactly. V19 fit on IDs 11-15 produced zero accepted fallback rules. Evaluation used that frozen empty rules list without retuning. V17 and V19 predictions/aggregate metrics therefore identical.

| Metric | Fit IDs 11-15 | Evaluation IDs 16-20 |
| --- | ---: | ---: |
| Pure exercise windows | 481 | 572 |
| Named predictions | 191 | 239 |
| Correct names | 142 | 203 |
| Wrong names | 49 | 36 |
| False names on rest | 9 | 6 |
| False names on mixed | 22 | 12 |
| Precision | 74.35% | 84.94% |
| Correct-name recall | 29.52% | 35.49% |

Evaluation squat (0) 0/45 correct, push press (7) 0/39, military press (10) 0/39. The existing work/rest detector and repetition algorithms remain separate; the failed naming fallback cannot claim their coverage. Do not deploy it.

V17 set policy independently reproduced: mix .25, enter .8, exit .8, on 2, off 3. Evaluation 80 eligible truth sets, 78 completed predictions, 68 matches, 10 false sets, 12 missed, 1 censored; set F1 .8607594937, precision .8717948718, recall .85. Absolute start/end errors summed 348090/225530 ms across 68 matches. Rest interval absolute error 409075 ms across 50 matched rest pairs (8.1815 s mean). This is development receipt-clock replay, not new unseen-participant accuracy or native live timing.

No V24-V26 joint rep-annotation accuracy claimed: the combined whole-session+annotation connector run exceeded the call limit; direct archive download failed DNS. An earlier evaluation reporting call used a non-exported helper and was rerun with the existing exported aggregate function. The V25 prefix parity replay remains separately documented. Full actual dataset CLI replay remains available on owner machine.

Concurrent branch update at 77b18275e8e99036e944c0cc6370dce315b98570 already connected V24/V25 gym streaming in V26 and added V27 spectral/HR/gait research. An independently developed local overlapping spectral/context candidate passed nine synthetic tests against exact old hybrid/magnitude/directional modules, but was NOT pushed: the guarded branch check detected the update. Preserve the existing V27 implementation and avoid parallel duplicate feature domains. Those local candidate test results are not V27 validation. PAMAP2 source access failed DNS; no dataset training, MG paired replay, calories or production changes. Final IDs 21-35 remain reserved.
