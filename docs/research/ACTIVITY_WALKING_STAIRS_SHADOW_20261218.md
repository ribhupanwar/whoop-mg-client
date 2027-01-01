# STRAP: walking vs. stairs/stepper, inert research shadow

## State
- STRAP main has automatic workout boundaries, walking/running user-facing, and richer multi-sport and gym analysis behind confidence/publication gates. Native #678 specifically addresses movement gaps corrupting gym rep and set timestamps; it is separate from this candidate.
- This module is a **research-only** walking label candidate. Do not install these weights in the app, suppress a workout, or enable user-facing labels based on these results. It does not label an activity as "stairs"; it tests whether there is enough evidence to keep a proposed Walking name.
- WHOOP's public description distinguishes finding an activity from naming it and may leave it generic. No WHOOP model, data or code is used here.

## What is new
Features preserve the temporal shape of acceleration and gyro without requiring known absolute scale across independent public sensors. A nominal validated R21 full 100 Hz run is downsampled to 25 Hz for the candidate. Require ten consecutive seconds of complete paired, CRC-qualified, unclipped data. Preserve acquisition time; do not stitch across gaps or double-count transport copies. No change is made for running, cycling, elliptical, rowing, gym or an unknown recommendation. Missing evidence does not create a positive or negative label.

## What was measured
The DSADS training cohort (people 1–6) and calibration cohort (7–8) were separate. Training labels were walking vs stairs/stepper; the cutoff was fixed before scoring **MHEALTH**, an independent dataset and ten different people. The frozen model retained 59/60 level-walking windows and withheld Walking on 60/60 stair windows. These are controlled, correlated ten-second windows, not independent workout events. Earlier on eight-person DSADS open-set replay, exposing stairs/stepper reduced false accepts on four challenging activities from 153 to 33, while known correct naming declined from 1,418 to 1,105 (out of 1,920). Calibrating a walking-only follow-up moved those false accepts 33 to 29 and correct labels 1,105 to 1,102; other sport outputs were unchanged in that test. Do not infer device-accuracy parity from these development numbers.

One unlabelled real MG trace contributed 31 CRC-verified live R21 frames and two qualified disjoint ten-second shadow inputs. This exercises ingress, not actual activity accuracy. No user sample values, raw traces, timestamps, sensor UUIDs or readings are included in this change.

## Next product gates
1. Work on detection and naming separately. Measure event precision/recall, false events per annotated non-workout hour, start/end errors, and named precision with named coverage. For gym also measure exact set boundaries and rep error. A generic label is an explicit abstention, not a correct sport name.
2. Compare against the same independently annotated MG sessions, keeping participant/day boundaries between training, calibration and test. Retain owner corrections as actual edit evidence, never label unedited predictions as truth.
3. Include flat walk, stairs up and down, stepper, running, steady cycling, elliptical, rowing, strength circuits, pause/resume, commuting, and normal movement negatives. Run Swift/native parity and battery/memory tests before exposing any new per-sport label.
4. Additional signals should be optional and explicitly sourced: e.g. Apple altimeter data could help confirm vertical motion where available, but absence of altitude is not proof of level walking. No new permission or physiology changes in this candidate.

## Reproduce
Run from the repository root. NumPy is required; public-data reproduction also needs scikit-learn.
- `python -m tools.test_walking_stairs_shadow -v`
- `python -m tools.research.benchmark_walking_stairs_shadow <DSADS.zip> <MHEALTH.zip>` reproduces the frozen-cutoff transfer experiment. Scripts verify original public archive hashes.
- `python -m tools.research.benchmark_walking_stairs_shadow --freeze <DSADS.zip>` reproduces the public-data-only cutoff model.

Sources: [DSADS](https://archive.ics.uci.edu/dataset/256/daily%2Band%2Bsports%2Bactivities) and [MHEALTH](https://archive.ics.uci.edu/dataset/319/mhealth%2Bdataset), both attributed under CC BY 4.0. Data archives are not included.
