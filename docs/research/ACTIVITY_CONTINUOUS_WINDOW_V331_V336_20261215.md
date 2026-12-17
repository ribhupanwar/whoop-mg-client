# V331–V336: original continuous activity recognition

V330 real result on 12 natural visits from 8 reused development people: 1,366,550 paired samples, 17 target sets, one IoU match, zero correct exercise names and zero correct qualifying counts. Baseline and trajectory rescue equal. Source census: 94 identities, 126 visits; all 43 prior converted-subset participants verified and all three previous target classes confined to those people. [Actual V330 CI](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49551615660). Stitched-set success did not transfer.

- V331: exclude all 43 prior people, use remaining original subject rows with participant-disjoint modulo-five train/cal/test. Exact identity mapping and archive hash enforced.
- V332: class support decided only by train/cal annotations (4 train and 2 cal people); exact source exercise names, explicit non-exercise/background, unsupported exercise category and unscored acquisition markers kept distinct.
- V333: 4s measured windows, 1s stride, 10Hz derived features. Pure annotated windows only in training. Raw 48-feature and combined 96-feature random forests, participant/class balanced weighting. No data from an incomplete run joined.
- V334: calibration-only class rejection gates require zero wrong pure-window accepts and at least five correct windows from two people. Segment minimum chosen on actual natural calibration sessions. No unknown bridging. Frozen before held-out preparation.
- V335: train-only exercise-specific axis/sign repetition count candidates; calibration on inferred intervals, at least 3 sets from 2 people, no wrong routes and no >1 rep errors. Unknown count remains unknown. Original data supplies set counts, not per-repetition completion events.
- V336: full annotation denominators, IoU matches, correct/wrong labels, explicit background and unsupported-exercise false names, unscored intervals and joint counts. Both arms reported; selection from calibration only. No production model export or MG accuracy claim.

Scientific dependency fix: generic protocol tests run without numpy/scipy; the V330 and V336 scientific tests skip only for those missing optional packages in that generic suite. Focused CI explicitly imports and tests the pinned dependencies. Prior iOS cancellation is not a diagnosed compiler error. Full real replay pending.

Follow-up integrity guard: an inferred segment can match a partially observed annotation geometrically, but count calibration and scoring require the entire annotated set to lie in the same qualified sensor run. Added a regression test.
