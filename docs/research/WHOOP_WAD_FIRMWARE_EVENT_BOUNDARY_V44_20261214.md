# V44 — distinguish firmware internal messages from workout classification

Fresh bounded Thumb reads on the reference expanded image, SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80 (50.41.1.0). Base-zero file offsets, not verified runtime addresses. No installed 50.44.1.0 equivalence or live device observation.

## Internal message distinction

Allocator wrapper 0xa3c7c calls 0x985bc at 0xa3c82. In 0x985bc, incoming r2 is saved in r6 at 0x985c0, then stored as a halfword at returned message +0 at 0x985ec. Adjacent bytes +2/+3 are initialized at 0x985ee/0x985f0. Dispatcher 0x9830c reads the halfword at message +0 and selects an 8-byte subscription-table row; registration helper 0x983d4 likewise uses the supplied signal number to select a subscription-table row. This supports internal message routing, not wire packet IDs.

At 0xfef8, incoming r0/r1 saved in r4/r5. The fresh instruction window confirms:
- 0xff3c..0xff44: allocate 0x14-byte message, r1=0xffff, r2=0x26.
- 0xff48..0xff4a: store 0x4a at returned message +0x0d.
- 0xff4e: store r6 and supplied r4 at +4/+8.
- 0xff52: store supplied r5 at +0x0c.
- 0xff54: zero word at +0x10.
- 0xff5c: tail-dispatch to 0x9830c.
Therefore this message has internal header 0x26 and payload byte 0x4a, not an allocator header of 0x4a. Do not identify these as the same event namespace or infer a BLE event mapping.

The fresh base-zero Ghidra xref result for 0xfef8 reported 3 unconditional-call candidates, no truncation. Direct Thumb reads confirmed 0x10138 (r0 read from object +0x1f4, tested equal to 1; r1=2), 0x10380 (r0=3, r1=2), 0x1058e (r0=7 stored at object +0x1f4, r1=5). These are state/argument values with unknown higher-level semantics. A further bounded window beginning at 0x10358 contains a possible BL encoding at 0x1035c but its enclosing entry/control flow was not qualified; it was not counted as a verified fourth caller. No mapping to sports, session boundaries or elapsed durations.

## Acquisition-context path

- 0x47380..0x4738e registers internal signal IDs 0x4a and 0x61 using 0x983d4.
- Consumer 0x473b4 reads incoming message header (0x473b6), dispatches 0x4a at 0x473c6..c8 to 0x47414. Through the state/counter branches at 0x4746e..0x474a6, 0x47484 reads message +4 and 0x47486 stores it via the previously verified pointer slot literal 0x4754c (0x1009213c). State/counter limits 0x27 and 0x12c are not established time units or workout thresholds.
- Another handler at 0x47564 also reads the header and has cases 1, 0x4a, 0x7e, 0x7f; semantics not promoted to wire events.
- 0x47644 reads incoming header and dispatches 0x19a at 0x47658..5c to 0x476d8, which reads the saved acquisition context via the pointer-slot literal 0x479bc, calls 0x1ea0 on context+0x1c, sets context+0x1a40, and conditionally calls processing function 0x58dd8 at 0x476fa. This corroborates the earlier R22 tag-6 route, not a direct 0x4a-to-0x19a publisher edge or observed workout execution.

The actual allocator/publisher of internal header 0x4a and 0x19a remains unqualified. Retain existing firmware_event_publisher_scan_v37.cjs rather than adding another generic scanner. Its whole-image result has not yet appeared in the scoped diagnostics. Its signal-argument and static-header candidates require instruction-boundary and value-flow verification; 0xff44 is an allocation control, NOT a positive 0x4a header control. The observed 0x26 payload case is an important negative control.

## Model and product boundaries

Rechecked prior full 6753-member IPA inventory documentation and V24 actual executable model report. Known bundled local activity/exercise artifacts have 245 and 206 distinct class labels respectively, not 45 confirmed general sport labels. Their verified CoreML prediction/centroid and repetition paths are not a verified general WAD producer. No new full model inventory claimed.

WHOOP May 2026 support documentation (https://support.whoop.com/s/article/Automatic-and-Manual-Activity-Detection) describes 45-way classification and post-exercise HR baseline/processing; its FAQ lists 12 minutes and strain 0.1 as missed-detection considerations. Separate WHOOP technical guide (https://www.whoop.com/us/en/thelocker/how-whoop-detects-and-labels-your-workouts-activities/) describes a typical roughly 15-minute sustained effort and personalized HR/movement/history context. The troubleshooting guide (https://support.whoop.com/s/article/WHOOP-Troubleshooting-101) describes 10-minute elevated-HR detection. These are differing public behavior descriptions, not recovered firmware constants; do not hardcode or treat as a single exact gate. WHOOP's privacy policy identifies AWS sensor/app cloud storage and data processing, but does not establish that general WAD inference exclusively runs on a remote server. Patent US10912495B2 describes staged activity recognition, not proof of deployed 5.83.0 algorithm.

No new proprietary model extraction, raw vendor code, personal records, live capture, device connection, firmware modification, vendor API call or production changes. Keep #640 draft. Original multi-sport classifier and exact start/end algorithm unresolved. Next evidence gate is actual full-image event-publisher candidate report and bounded validation of real header producers; no more generic request or metadata scans.
