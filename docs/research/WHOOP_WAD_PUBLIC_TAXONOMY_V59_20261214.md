# V59 — public 45-sport automatic taxonomy and placement evidence boundary

Scope: owner-requested original activity ID and selection mechanism, independent of local/cloud placement. No new production classifier, thresholds or inferred model weights.

## New public taxonomy reconciliation

WHOOP's May 20, 2026 explanation lists 45 examples of automatic activity classification:
https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/
May 4 support separately states 45 recognized activity types:
https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection
The legacy ID table is at https://developer.whoop.com/docs/developing/user-data/workout/ (current workout API prefers sport_name, deprecates sport_id; the example JSON has a stale running/id=1 mismatch; use the explicit table).

Added research-only whoop_auto_sport_taxonomy_v59.json. Reconciled all 45 named examples to the explicit legacy taxonomy and actual STRAP ActivityIconRegistry.importedSports in ios/Shared/ActivityKind.swift at 0f00331ff82a3b3b06b213c7683485f2d6950a18, blob 883aef09dacd6b0d37a1efddaacc410a5534a25e. Executed exact source-text census and uniqueness/name matching in JS: 121 registry rows / 121 unique IDs, 45/45 documented automatic names mapped, two explicit aliases (Hiking -> Hiking/Rucking ID 52; Ultimate Frisbee -> Ultimate ID 82). The other 76 registry entries are not explicit matches to this list, not proven manual-only. The generic legacy -1 Activity is separate from the 121 presentation entries. The table is sorted by legacy ID for readability, not trained model output order. In particular elliptical 65, spin 97, cycling 1, running 0, weightlifting 45, walking 63 are distinct. Strength Trainer 123 and Assault Bike 126 are catalog entries but not explicit names in the May 20 automatic examples; do not claim they cannot be auto-detected or equate them to other classes. No production caller or confidence rule added. This is public label vocabulary evidence, not extraction of deployed output layer or automatic classifier.

## Placement is a relevant input, not sport ID

US10548513B2 claims 1–7 describe combined acceleration/HR interval detection, aggregating placement probabilities and conditional CNN inference, then posterior class selection across chunks. https://patents.google.com/patent/US10548513/en . WHOOP's new European divisional EP4740845A2 was published May 13, 2026, same 2017-04-24 priority family as EP3614917B1; listing confirms family/date only, full text unavailable on this pass. https://patents.google.com/patent/EP4740845A2/en . No claim this is a new deployed algorithm. Current public guidance also describes personal context and supports alternative wear locations; do not impose historical patent wrist-only example as current product restriction.

Source inspection: whoop/packets.py decodes Type40 wearing/location candidates from inner[18]/[19]; GET_BODY_LOCATION_AND_STATUS 0x54 success body with length>=4 labels body[3] as location_raw. Older NOOP-derived protocol docs (https://github.com/Binnacle-Tech/noop-refit/blob/main/docs/PROTOCOL.md and https://github.com/kv1sidisi/vup/blob/main/docs/PROTOCOL.md) instead describe 4.0 body order revision/location/confidence/status and explicitly decline a Gen5 semantic decode because its envelope differs. Independent Android analysis https://github.com/hunterchen7/openwhoop/blob/main/docs/whoop-sensor-replication.md identifies body-location command and WRIST=1 but does not resolve the Gen5 payload offsets. Those are external reverse-engineering claims, not original pinned iOS/firmware validation. Existing repository's older 5.80-era location claims differ. Therefore body[3] is a potential semantic mismatch, not a verified bug or permission to move it to body[1]. Need actual pinned 5.83.0 decoder and 50.41.1.0 producer or qualified retained response before change. Type40 raw site and contact are separate from sport taxonomy and hardware gait. No location gate, enum conversion, calibration or decoder change promoted. No command sent to band.

## Original executable evidence and stop boundary

Rechecked existing full 6753-member IPA inventory and prior qualified model-path reports. Only previously documented four named CoreML artifacts in retained report; known exercise/rep call paths do not establish general-sport predictor. Fresh archive summary confirms member count; a larger inventory-page request failed. Not a new exhaustive binary or asset census. No new prediction weights, ID assignment function, feature thresholds, or general model discovered. V58 region/catalog and generic response routes remain retired. Public NOOP describes independent local approximations, not original recovered WHOOP predictor. No reason to replay the same archives or add another generic scanner. Further exact mechanism work needs a distinct original model or sensor-to-result producer; the public taxonomy now supplies a correct target vocabulary without pretending model column numbers are legacy IDs. No BLE, firmware, production physiology or private data change, native CI or new hardware run. Keep #640 draft.


## V60 addendum — retained placement evidence check

Fresh public verification: WHOOP's May 20, 2026 article explicitly enumerates the same 45 example automatic labels. The independent historical patent US10548513B2 describes aggregating placement probabilities before conditional classification. These do not specify the current Gen5 packet offset or prove that reported hardware placement is the classifier's placement input.

Source at 78c5721db7b74a7ca3b7bb248893690ac41e6721: ios/Strap/Band/LiveHeartRateState.swift Type40HeartRate.Envelope keeps wearing: Bool? and locationRaw: UInt8? separate; parseEnvelope reads inner[18] as nonzero contact and inner[19] as raw location. Python whoop/packets.py has the corresponding raw fields and reads response body[3] for successful 0x54. A source-code field label is not independent proof of wire semantics. GitHub indexed search found the raw field definition and a test with nil location; this search is not exhaustive consumer reachability analysis.

Read four complete retained owner diagnostic logs in contiguous bounded windows. Counted parsed JSON frame-report rows, not new independently CRC-verified raw frames or unique physical observations. Overlap between sessions not ruled out.

| Log | Bytes | Reported firmware/model | Frame rows | 0x54 command rows | 0x54 response rows | Type40 rows |
| --- | ---: | --- | ---: | ---: | ---: | ---: |
| sync-name-test.log | 9744 | 50.43.1.0 / 5.0 | 8 | 0 | 0 | 0 |
| r22-hello-first-20261214-004845.log | 15234 | unknown | 11 | 0 | 0 | 0 |
| mg-r22-readback.log | 14147 | 50.44.1.0 / MG | 11 | 0 | 0 | 0 |
| r22-activation-20261214-010317_20261214_012227.log | 159501 | 50.44.1.0 / MG | 230 | 0 | 0 | 0 |

All four logs parsed with zero JSON line failures; one decoded HELLO acknowledgement containing a wrist_on field in each. Total 260 reported frame rows across these selected logs. No direct placement observation available in this limited cohort. HELLO contact is not wrist/bicep/garment classification. This is not absence of Type40/0x54 across all backups or devices. Initial windows of ble-diagnostics.log and live-optical-r20 log were also inspected, not full reports and not included in the census. No band connection, command, device mutation, private row export, new full archive replay or new classifier scan. No decoder change: conflicting offset interpretation still unresolved. Further work on original placement-to-sport input requires actual qualified source bytes or a distinct static producer/consumer lead; do not infer wear-site from contact or hardware gait. Existing general-sport classification remains unresolved, not promoted. No native test run or production change.
