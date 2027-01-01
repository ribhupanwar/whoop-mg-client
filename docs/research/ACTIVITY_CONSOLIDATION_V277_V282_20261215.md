# Research consolidation V277–V282

15 December 2026 • [V276 baseline](https://github.com/ribhupanwar/whoop-mg-client/commit/c549fac664aca0d52f71082ff84d579696a256e1) • [Verified V276 CI](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49541037932).

V276 actual: both replays passed; 5/5 Node tests; 48 RecoFit/TUG blobs verified; 50 uLift input blobs. TUG first and second trials had 11 and 12 baseline false named workouts, recurrence rejected all. Event-only counts had 0/16 exact versus previous 4/16; 6/16 within one. The simple uLift continuous detector matched 2/80 sets at IoU 0.5 (529,269 samples, 5 people). No candidate promoted.

- V277: separate edge-supported correction and +1 empirical bias comparator; both set-count estimates only, never fabricated repetition events.
- V278/V279: invariant/sensor ranker agreement for missing names; require recurrence or observed event support and refuse disagreement. Preserve prior accepted recurrence labels, calibrate selection on positive cal and TUG trial1 only; trial2 reused, trial3 new recordings of same 23 people.
- V280: bridge policy calibration across 4/6/8-second artificial rests, train rank and separate calibration veto.
- V281: reproduce actual natural uLift baseline and compare frozen V40 work/rest classifier with strict IoU 0.5 over all 80 eligible truth sets. Do not mix original V40 IoU 0.3 / coverage-filtered metrics with this denominator.
- V282: select decoder grid on separate five extra calibration sessions, protect matched sets, false sets and false-rest windows. Run end-to-end name/count metrics with exact-linked annotations. All candidates research-only, no final cohort access.

At authoring 8 direct synthetic JS checks passed. Node and actual dataset replay pending. No physiological changes. Natural uLift data lacks gyro; exact anatomical repetition event truth and MG validation remain unavailable. TUG third trial is new recording, not new participant or new source. No post-hoc activation on reused development evidence.
