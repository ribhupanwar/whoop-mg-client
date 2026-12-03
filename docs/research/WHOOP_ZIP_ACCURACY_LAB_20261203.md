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
