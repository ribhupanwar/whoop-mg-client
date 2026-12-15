# V325–V330: original continuous RecoFit held-out transfer evaluation

Data source: Microsoft Exercise Recognition from Wearable Sensors, [source and CDLA-Permissive-2.0 licence](https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors/tree/fd4c44508c0f76118d8e8234a2832acafc64e767). Morris, Saponas, Guillory and Kelner, RecoFit, CHI 2014, doi:10.1145/2556288.2557116. The continuous LFS object is 1,571,881,721 bytes; SHA-256 d14a8fa3a6ddb6740ff09f7aa4a3039d3ee5524513a8d4b65ac66e00d14ab509. No redistribution of data; aggregate reports only.

- V325: acquire exact original archive with size and SHA-256 checks, bounded CI download. No placeholder acceptance.
- V326: MATLAB nested struct and original five-column annotation parser; require exact original-to-converted subject identity mapping for all 43 prior people.
- V327: pair accel and gyro timestamps within 5ms, one-to-one, preserve measured timestamps, split clock gaps/invalid rows; no resampling or synthetic rest.
- V328: deterministic metadata-only choice of up to 12 previously unseen subjects with target labels, up to 24 visits, 180,000 rows per visit resource bound. Exclude every previous subject, including prior development. Report exclusions and actual cohort coverage. Three target classes retained; other exercises and explicit non-exercise intervals evaluated separately; unknown gaps unscored.
- V329: reuse V324 training and calibration functions without retraining on original visits. Frozen set detector and prior/rescue comparison, actual time IoU matching, abstention on long mixed segments. No production promotion.
- V330: report all target-set denominators, wrong/unmatched names, explicit negative and other-exercise false acceptance, and joint rep-count metrics. A partially observed annotation cannot qualify a count. No individual rep timing claim because only set counts are supplied.

At authoring 4 direct JS checks passed; Python/Node tests and actual archive acquisition/replay are pending CI. Original source shape and identity mapping must verify; failure stops inference. New source code only, no raw captures committed. Actual native MG labelled validation remains separate and blocked.


First actual run [49550974908](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49550974908): original 1,571,881,721-byte archive successfully acquired and verified; 4 Python + 1 Node tests passed. Extraction stopped at no unseen target participants before scoring. Original mapping had passed. Added aggregate annotation schema/label/error census, exact case/whitespace canonicalization, zero-length non-target handling and conservative ambiguous-negative removal; conflicting exercise truth is still rejected. If no valid unseen target subjects are found, a separate clearly labelled reused-development cohort may run (prior train/calibration excluded; not independent-person validation). No accuracy result claimed until replay completes.
