# RecGym + Hevy + Boostcamp: offline evidence batch — 2026-12-16

Research only. Base commit 7243d7974aa9dc609401bed7c6d1b6476456e8fb.
No vendor API credentials, accounts, private records, native app or firmware
changes, model deployment, or physiological formula changes.

## Actual predecessor benchmark

Run https://github.com/ribhupanwar/whoop-mg-client/actions/runs/49755295432
completed both jobs successfully (23 focused tests). The author-linked
RecGym archive matched SHA-256
0abc140fd2e60ef0edb25a97656eb78a6fbe12c83318fa367646b1b0811e6f92,
116851172 bytes, CSV CRC32 992da308. Parsed 4703320 source rows,
1625960 wrist rows, 50 sessions, 10 people. Published metadata row count
4432070 does NOT match this source. No inference of missing records.
Normalized 20 Hz source, not native MG 100 Hz.

Frozen hybrid segment baseline vs global class recovery on reused people 9/10:
precision 0.9704052780 vs 0.9701296262, recall 0.7749510763 vs
0.7773596267, correctly named segments 196/262 unchanged, F1
0.7762376238 unchanged, false workout windows on Null 153 vs 155.
18 recovered windows, 16 correctly named Running; not a production
promotion. Low baseline class recalls include RopeSkipping 0.5545,
Squat 0.5657 and Adductor 0.5849.

New anchor-edge arm uses the frozen segment baseline, not global recovery.
Only adjacent abstentions near a sustained accepted activity can be recovered,
with raw/smoothed winner agreement, a fixed maximum extension and no
accepted label overwrite. Calibration selects on people 7/8, requires
each person's correct-window improvement and no false-Null/precision/
segment regression, plus strict pooled segment F1 gain. Reused development
9/10 is explicitly not an independent holdout. Actual new result pending CI.

## External log use

Hevy official export: https://help.hevyapp.com/hc/en-us/articles/43708290987415-Exporting-Your-Data-from-Hevy
Hevy API information: https://help.hevyapp.com/hc/en-us/articles/44834585028375-How-to-Access-and-Use-the-Hevy-API
Observed public CSV schema reference: https://gymlog.info/analyze/hevy-workout-data/
Boostcamp workout structure: https://www.boostcamp.app/workout-tracker
Boostcamp public aggregate study: https://www.boostcamp.app/state-of-lifting-2025

Hevy CSV workout start/end are session envelopes; set_index is an ordinal,
not a timestamp. No equal-duration interpolation. Explicit timezone required
for naive dates; ambiguous or nonexistent local timestamps fail closed.
Boostcamp support is a STRAP-defined owner-transcribed JSON format, NOT a
verified vendor CSV/API export. Plans/skips are not completed reps.
No downloading private or other users' data. No Boostcamp aggregate records
are claimed to have been acquired. Unknown exercise names remain unknown;
exercise variants are not silently flattened into a different movement.
No external log can by itself generate a native training annotation.

Run locally with user-owned inputs outside this repository:

    python -m tools.research_activity_workout_log_bridge /private/hevy.csv --source hevy-csv --timezone Asia/Kolkata

Example Boostcamp manual file schema (synthetic illustration, not a workout):

    {"format":"strap-boostcamp-manual-v1","provenance":"owner-transcribed","sets":[
      {"exercise":"Squat","status":"completed","actual_reps":10,"set_index":0,
       "workout_start":"2026-12-16T07:00:00+05:30","workout_end":"2026-12-16T08:00:00+05:30"}
    ]}

    python -m tools.research_activity_workout_log_bridge /private/boostcamp.json --source boostcamp-manual-v1

Optional cross-check against an existing independent, consented V306 native
manifest. The owner/observer explicitly associates the set log row (1-based
data-record ordinal excluding CSV header) with the native manifest capture
and annotation indices (both 0-based). Hash the exact log/manifest bytes
with SHA-256. Do not link automatically from workout title or time.
Example link structure (replace hashes with actual hashes; synthetic):

    {"format":"strap-workout-log-links-v1","consent_confirmed":true,
     "link_source":"independent-observer","log_sha256":"<sha256>",
     "manifest_sha256":"<sha256>",
     "links":[{"row":1,"capture_index":0,"annotation_index":0}]}

    python -m tools.research_activity_workout_log_bridge /private/hevy.csv --source hevy-csv --timezone Asia/Kolkata --manifest /private/native.json --links /private/links.json
    node tools/research_activity_native_strength_v306.cjs /private/native.json --qualify-only

The bridge checks declared provenance, exact input hashes, native annotation
bounds, participant split isolation, link uniqueness, exact exercise-family
and positive repetition agreement. It emits aggregate counts only. A
corroborated match does not prove timing alignment or sensor coverage;
the native qualifier independently verifies raw CRC/frame evidence, coverage,
rep markers and cohort floors. Only that preexisting native pathway may
qualify data. No real Hevy/Boostcamp export or paired MG recording was
supplied for this batch; tests of those adapters are synthetic.
