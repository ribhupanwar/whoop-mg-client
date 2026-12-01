# Stress Engine V3 research

Reference: US20240188865A1, equation 1 and accompanying examples.
https://patents.google.com/patent/US20240188865A1/en

An independently authored candidate uses a five-minute cardiac window,
one-minute historical cadence, empirical mid-rank HR and inverted log-RMSSD
percentiles, adaptive HR weighting near a personal quiet HR, and explicit
measured-motion attenuation. All numeric gates and mappings are STRAP
research choices, not recovered WHOOP coefficients. No population values
are substituted. Training uses up to fourteen days strictly before the
displayed 24-hour interval; at least three eligible days and six disjoint
windows per day. Known activities are conservatively excluded. Historical
motion/HR coverage is required; missing RR can produce low-confidence HR-only
historical estimates. Live RR remains source-separated and provisional with
unverified motion; it is not added to durable history.

V3 is computed on the existing background analysis path after corrected sleep
windows are resolved, retained in the optional version-labelled app snapshot,
and displayed in an explicitly separate Stress Monitor research panel with
a 24-hour chart. V2 remains the production headline and distributions.
No private data committed. Full motion-qualified live ingestion, minute-store
upsert/reconciliation, performance profiling and paired WHOOP minute-level
accuracy validation remain before promotion. Parent PR #394 must be reviewed
and merged first, followed by retarget/rebase and fresh CI.
