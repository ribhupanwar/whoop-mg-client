# Live stress continuity (first repair)

The Home tile previously consumed the legacy estimator even when the detail view
used V2. Both now use the same presentation selector. A bounded source-separated
RR window produces a provisional live estimate independent of history analysis.
It uses the existing HRV deviation model, not a reconstructed WHOOP formula.
Unverified motion is explicitly low confidence; known workouts and off-wrist
states block this path. Provisional points are not committed as historical
minutes or included in day distributions. Recent verified personal calibration
can survive partial history replay. The archive writer already retains failed
RR writes by ID; a delayed retry is now scheduled even if packets stop.

WHOOP's disclosed example model: WO2024129679A2, US20240188865A1.
A future research candidate should compare percentile HRV, personalized HR and
adaptive motion correction with paired minute-level reference scores. No
production weights are inferred from patents. Full rolling 24-hour historical
chart, motion-qualified live ingestion, historical upsert/reconciliation, and
on-device background/reconnect validation remain separate work. No claim of
WHOOP parity or device verification is made. Recovery V3 remains separate.
