# Sleep Phase 3: component ablations and native parity fixture

## One-component comparisons

The offline tool `tools/sleep_phase3_ablation.py` takes a closed native
SQLite export and a digest-pinned private cohort. It validates the existing
chronological split, then evaluates **development only**. Previously scored
holdout rows are not read from the SQLite archive as evaluation cases. It
compares legacy Python and V4, then toggles exactly one V4 option per arm:
quiet-wake corroboration, sustained state-3 override, autonomic-ratio weight,
neutral treatment of missing flatness, or strict RR continuity. The midnight
and end boundary for each arm is identical. Removing an option for diagnosis
is not a recommendation to weaken evidence gates.

Report absolute per-night errors, signed awake error, worst awake case,
and contiguous awake/light transitions in a local-only file outside Git.
A wake/light transition is not a confusion-matrix entry: aggregate durations
cannot label any particular epoch. Existing within-night physiological
baselines remain fixed across these comparisons. No new personalization,
label fitting, threshold tuning, or production change takes place.

The separate flag-independent activity sensitivity arm estimates an
alternative change point using a robust quiet HR baseline and sustained
motion plus HR corroboration, with guarded forward coverage and a later
quiet-rest veto. It is evaluated only on development with onset fixed;
it is not a sleep boundary promotion or a timed extension.

## Native parity

`sleep-phase3-parity.yml` runs the actual iOS target in XCTest on a generated,
hash-matched **synthetic** snapshot. It checks row observations and canonical
duplicate choice before native detector results, asserts designated stable
contracts, and records native publication separately from detector-only
Python results. A fixed common-window stage report is diagnostic, not a
claim of equivalent native stagers or real-capture parity.

On a local real-night replay, retain complete native Codable V18 blobs in
ordered immutable form and verify the snapshot digest and explicit timezone.
Comparing an existing saved native session to detector-only Python does not
identify the first divergent native decision. Native detector trace and
publication/cache/prior inputs are still needed locally. Never place a real
capture, local trace, personal cohort, or individual metrics in CI.

## Independent labels

A new WHOOP aggregate export could improve external device agreement testing
but not supply clinical epoch labels. For external clinical evaluation,
[DREAMT 2.2.0](https://www.physionet.org/content/dreamt/2.2.0/) offers aligned
wrist PPG and movement with PSG under a data use agreement. The open
[Multi-Night Instantaneous Heart Rate and Accelerometry Dataset](https://www.physionet.org/content/bidsleep-dataset/1.0.1/)
is suitable for an external HR/motion-only check with EEG reference; it
cannot supply STRAP firmware flags or substitute for the exact R18 RR input
contract. Neither source is automatically considered a WHOOP-native heldout
night. Do not fill unsupported features or claim clinical accuracy without
a separately qualified protocol and a participant-level test split.
