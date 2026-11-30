# Late-night HRV candidate

Research-only native recovery export integration, with the same deduplication,
motion, RR-duration, and clean-beat gates as production. The weighting is
independently defined as 1 + normalized midpoint within the confirmed night.
It is not the undisclosed WHOOP stage-probability algorithm. Missing or incomplete
sessions and single-window fallbacks do not produce a weighted candidate.
No private health data or fitted user coefficients are committed.

Retrospective paired replay: linear late weighting is promising for HRV but the
same reference sleep boundaries were supplied to all models. Independent native
session validation and consistent baseline migration are required before selection.
Existing RHR rolling median was stronger than minima or lower percentiles.
Keep current production HRV, RHR, Recovery and Strain unchanged until qualified
evidence supports a replacement. Algorithm evolution is allowed, with regression
checks and versioning retained. Recovery calibration is a separate experiment.
