# Guarded SP-C2 production sleep performance

User explicitly requested the sleep score be implemented in the actual scoring path.
Reference: https://github.com/LeonardSEO/wearable5.0/blob/fd3e087970cbff236fee5dae7371b4bda0e6e3d7/re/score_formulas.py
The numerical relationship is independently expressed in Swift; no upstream source is copied.

The canonical SleepReport session path now selects the guarded duration/consistency candidate.
The existing legacy composite remains a fallback for missing consistency, invalid or out-of-domain
inputs, and disabled selection. Incomplete sessions remain unavailable. STRAP's measured zero
consistency is not a missing-value sentinel. Stress minutes are omitted because the measurement
definitions are not equivalent; this is a partial SP-C2 adaptation, not WHOOP's proprietary model.
The diagnostic SleepAnalysis records the selected version and prior composite. Existing stored
scores are not directly migrated; the normal analysis path can recalculate covered nights.
The same canonical path feeds Home and dated Recovery inputs, so Recovery may change indirectly
even though its formula is untouched. The useSPC2 parameter supports code-level rollback.
Sleep lifecycle, stage classification, BLE, HRV/RHR and strain algorithms are unchanged.

Prior personal replay used WHOOP-derived inputs, not end-to-end native STRAP inputs; prospective
paired native validation remains required. No private measurements are committed. This change
must pass native CI and regression tests before merge. Research PR #379 remains separate.
