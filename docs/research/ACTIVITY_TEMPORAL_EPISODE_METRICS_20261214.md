# Frozen temporal confirmation — episode-level evaluation extension

The existing placement study improved correctly accepted elliptical windows
but not the count of detected elliptical runs (ideal 6/12, induced 4/10
for both V2 and confirmed rescue). A single correctly labelled window
does not establish an accurately detected full workout.

This change adds a separate offline episode report to each of the three
existing policies (V2 refit, rescue, confirmed rescue). No decisions,
features, calibration, thresholds or production inference are modified.

## Scoring contract

- Per sport, count contiguous truth and prediction runs, detected truth
  runs, fragmented truth runs, and predictions overlapping multiple
  truth runs. Any same-label overlap counts as a detected truth run,
  not an exact boundary match.
- Distinguish predicted runs wholly on labelled wrong activity, runs
  with no matching known truth but some unscored windows, and runs
  entirely on unscored windows. Report wrong, correct and unscored
  prediction duration in five-second windows.
- Mixed/unlabelled windows are not rest. They break truth runs but
  need not break predictions. Apparent splits/merges around unknown
  annotations are diagnostic only, not confirmed physical splits/merges.
- Never join streams or timestamp discontinuities. Start and end errors
  are measured separately for one-to-one overlapping runs with
  observed adjacent labelled edges; missing/unlabelled boundaries and
  fragmented or merged matches are censored. Report signed and
  absolute median seconds and the count, not zero when unavailable.
  These are five-second grid proxies, not exact physical workout edges.
- Existing pooled window-level promotion criteria remain unchanged.
  Episode metrics must be considered separately before promotion.

## Validation and reproduction

Seven synthetic standalone unittest methods passed locally on Python
3.13.5. Source blob b4dcdceabdf5ff6ac135520ac16f14f392643b73 and test
blob 5da6ff40d81cefa94240ee69d060462ad4c72c38 were computed from the
executed files. A report-level integration regression is also added;
the full repository suite and the real-data report were not run in
this session. Downloading the official UCI archives failed at DNS
resolution. No new measured public or MG accuracy, start/end latency,
or workout detection improvement is claimed.

Run from the repository root:

    python -m unittest tests.test_activity_episode_metrics tests.test_activity_temporal_elliptical
    python -m tools.activity_temporal_elliptical --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip
    python -m tools.benchmark_activity_temporal_placement --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip --placement ideal
    python -m tools.benchmark_activity_temporal_placement --dsads /path/to/dsads.zip --realdisp /path/to/realdisp.zip --placement mutual

Inspect pooled.<policy>.episodes for the new diagnostic fields.
Keep the PR in research draft pending labelled MG and native validation.
