# Offline validation for labelled WHOOP MG cardio

The public DSADS and REALDISP models use a five-second descriptor.
This benchmark fits a separate research comparison on the existing
ten-second live R21 hybrid descriptor. The three policies are refit
V2-style ranking and rejection, elliptical rescue, and causal
two-window confirmation of elliptical rescue. A new confirmed label
needs adjacent ten-second windows and is emitted at the end of the
current window. The five-second public-data timing results do not
carry over to this descriptor.

## Prepare local input

Use one consented capture stream per JSONL file from an existing
STRAP recording. Keep both the files and the manifest local.
Use the existing AA01 chunk and matching decoded-frame log format.
Separate recordings at source boundaries before preparing annotations.

The manifest's clock is milliseconds relative to the first
CRC-qualified live R21 header with a valid Q15 subsecond in that
file, including a warmup header if present. Align independent
annotations to that acquisition clock. Annotate observed rest
explicitly. Coverage between or outside annotation intervals is
unscored. The provenance value is declared by the manifest author.

```json
{
  "format": "strap-mg-labelled-cardio-v1",
  "clock": "first_live_r21_header_relative_ms",
  "annotation_source": "independent",
  "captures": [
    {
      "participant": "participant-01",
      "split": "training",
      "capture": "session01.jsonl",
      "annotations": [
        {"start_ms": 15000, "end_ms": 45000, "label": "rest"},
        {"start_ms": 50000, "end_ms": 120000, "label": "elliptical"}
      ]
    }
  ]
}
```

This example shows one manifest entry. Paths are relative to the
manifest. Supported labels are `cycling`, `elliptical`, `rowing`,
`stepper`, `rest` and `other`. Annotation intervals are sorted,
half-open and non-overlapping. Use the same pseudonym for each
participant across all their sessions, and assign that participant
to only one of `training`, `calibration` or `test`. The tool rejects
reused capture paths and exact live R21 frames shared across files.

## Run

From the repository root:

```sh
python -m tools.benchmark_activity_mg_labelled /private/path/manifest.json --qualify-only
python -m tools.benchmark_activity_mg_labelled /private/path/manifest.json
```

The qualifier verifies AA01 integrity and the existing strict
live R21 profile. It forms disjoint ten-second windows before
looking at annotations. A complete window receives truth only if
one independent interval covers that entire window. Gaps, invalid
blocks and file boundaries break inference continuity. Each split
must have participant coverage. The research comparison additionally
requires at least five qualified training windows of each target
and stepper, at least three qualified calibration windows for each
target plus labelled rest and stepper, and all five labels present
in test. The aggregate qualification report lists missing coverage.
These counts are entry requirements for this research comparison.

On sufficient coverage the default command fits normalization
and exemplars on training only and selects the distance and margin
gates on calibration only. Test sessions produce pooled confusion,
negative exposure, and coverage-aware episode metrics in seconds
at ten-second window edges. Mixed or unlabelled windows can provide
inference context during a test session and are excluded from
truth-based counts. The report omits participant identifiers, capture
locations, raw samples, timestamps, feature vectors and fitted weights.

## Validation status

The automated replay uses synthetic AA01 fixtures to exercise the
whole path from CRC-qualified packets and annotations through
subject-disjoint scoring. Tests cover incomplete evidence, duplicate
motion across files, annotation-independent timing, and episode edge
units. No retained, independently labelled MG recordings were
available in the research workspace for this run. Real MG classifier
performance and native app integration remain pending.
