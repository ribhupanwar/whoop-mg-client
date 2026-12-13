# WHOOP ZIP Accuracy Lab (AI CORE V2)

Moves Home's manual same-day reference JSON importer to AI CORE's reference-only
ZIP/CSV workflow. Uses existing archive parser and source merge. Existing legacy
Settings history import remains available, with its original behavior. The new
archive does not call importWhoopHistory, refreshWhoopImportedHistory, or
recalculate scoring. Existing imported sources are read-only inputs; a separate
atomic local archive retains new references. No external provider sharing.

Compare HRV/RHR/respiration, sleep duration and sleep performance on same-date
nights with explicit reference timestamps and >=75% window overlap. Exclude
ambiguous duplicate references, known STRAP exports, unqualified HRV/RHR/respiration
and incomplete sleep. Coverage counts and MAE are descriptive, not independent
clinical validation. No automatic training: existing baseline imports can affect
derived scores; Recovery, strain, SpO2 and stage labels need additional source
provenance and alignment. No fake JSON or synthetic reference values. New local
archive is not yet explicitly included in backup manifest. User must supply actual
WHOOP export. Native CI and device import not yet verified.


## AI CORE V3 phase 1 — retrospective physiological shadow lab

The existing qualified WHOOP reference pairs can now be used in an offline
per-metric experiment (HRV, RHR, respiratory rate, sleep duration, sleep
performance). Distinct reference nights with valid values and nonoverlapping
intervals are required. The latest 120 eligible nights are bounded; train on
the earlier nights, validate on the next 14, and evaluate on the later 14 only
if validation passes. Minimum 42 pairs. Fit one median residual on training
only, with provisional engineering offset caps. No learned weight, coefficient,
or calibration is asserted to be WHOOP-derived. Require at least 3% MAE
improvement, no more than 5% worst-error growth and no increased absolute bias
on both validation and later test partitions. A perfect baseline cannot be
improved. Invalid predictions are rejected, not clipped.

The new section in WHOOP Accuracy Lab reports partition sizes and date
boundaries, shadow offset, MAE, worst error and bias. This is retrospective
and repeated inspection of a later test is not fresh prospective validation.
No model artifact is activated or persisted, no automatic recalibration,
no production metric replacement, and no new background computation.
Existing local manual sleep-boundary learning/rollback remains unchanged.
Only the existing reference pairing qualification is used; WHOOP export
authenticity and independent physiological ground truth are not established.

Five synthetic test cases cover sample sufficiency, split boundaries, test
leakage, validation rejection, conflicting/overlapping nights and invalid
predictions. Exact-head CI pending. No paired personal data or model
benchmark was available in this implementation. Next phase: independently
verified epoch-level reference labels for sleep classifier training, candidate
metric estimators rather than only additive offsets, frozen prospective
evaluation manifests, versioned artifact storage and rollback, real replay
benchmarks and optional local PC training. Do not change production scores
until the evidence meets the repository regression policy.

### Optional free-first research review

Reuse existing Keychain-backed Gemini, Groq, Ollama, OpenAI, Claude and custom HTTPS compatible endpoints. OpenRouter Free is restricted to openrouter/free (https://openrouter.ai/openrouter/free), no paid fallback. Free model quotas vary; no claim of unlimited or guaranteed free third-party calls. Model IDs configurable except the free router. V3 cloud review sends a generic research prompt only; opt-in aggregate counts/status permitted for explicitly configured Ollama HTTPS endpoint. No raw observations, dates, physiological values or automatic model changes. Local V3 learner works without any API. New tests cover free model restriction and cloud summary exclusion. Live provider credentials and native CI still required.
