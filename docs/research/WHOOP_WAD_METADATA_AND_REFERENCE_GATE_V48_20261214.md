# V48 — detected-result schema and retained reference gate

Read the complete 7034-byte owner-run wad-ipa-detected-metadata-v47.log. Main executable hash c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e matches the pinned reference. Nominal census: 31519 records and 31510 unique nominal candidates; chained import count 9737. The exact forward graph has four root models with ten selected fields, then one nested model with one field; no cap or unsupported segment reported. At each level 871926 chained slots visited; the first level's one requested slot resolved.

## Actual schema finding

PillarActivityModel.detectedActivityMetadata resolves via a verified format-6 local rebase to WhoopDesignModels.PillarActivityDetectedMetadataModel. Owner descriptor 0x10a9b67ec, chained slot 0x10bac2658, target descriptor 0x10a9b672c, target accessor 0x1031e8374. The field type-ref includes Sg (Optional). The nested nominal declares exactly one field, startAt, with Swift symbolic type fragment SSSg (optional String). No ranked sport predictions or confidence vector declared in this specific model. Other models or runtime data remain outside this statement.

Root field fragments: Workout source/state SS and sportId Si; NewWorkoutDTO sportId SiSg, autoDetected SbSg, source/state SSSg; ActivityDetectedModel sportId Si and source SS. These qualify result representation, not the original classifier, source value semantics, transport direction, execution location, or runtime activity timestamps. In particular, optional metadata presence cannot independently prove automatic detection rather than manual/edited activity.

## Retained archive selection and replay blocker

Fresh scoped archive inventory: my_whoop_data_2026_12_12.zip, 4 members, workouts.csv 8308 bytes. Three existing STRAP diagnostics ZIPs have embedded history.sqlite sizes:
- 6A13A522-505D-4CE3-A315-18B4A51DCFCB: 1265692672 bytes; 7538 members, 1985 nonempty captures.
- 7284D758-DE44-40BE-ABAA-C64B63B01685: 1204817920 bytes; 6725 members, 1940 nonempty captures.
- 95D19041-FE64-4838-A013-E7A20E3F29CF: 1341288448 bytes; 8074 members, 1985 nonempty captures.

Select the third archive for a first owner-local V47/V45 coverage replay because its database is largest, not because file size proves freshness, integrity, or better overlap. All three inventory summaries report capture dates 2026-11-16 through 2026-12-11. Avoid merging overlapping snapshots or summing their counts. Existing V47 ZIP wrapper and V45 evaluator already passed synthetic and actual SQLite fixtures in prior work. No duplicate scanner introduced. Current bridge can read archive metadata, allowed logs/captures, and fixed audit jobs, but cannot execute this arbitrary local replay or return arbitrary workout CSV/database rows. Actual overlap still unmeasured in this pass. No automatic-detection provenance or source-key device mapping assumed. Owner should run existing scripts locally against the two private archives and share aggregate output only. Default CSV header schema and conflict-table availability remain to be verified on real input. If there are no qualified contiguous R21 blocks, report that limitation rather than claim accuracy.

No device connection, vendor network calls, production code, scoring changes, native test or original classifier recovery. PR remains draft. Only metadata result and archive selection verified this turn.
