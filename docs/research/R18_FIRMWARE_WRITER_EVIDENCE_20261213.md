# R18 firmware writer evidence — 2026-12-13

## Pinned source and mapping

Maverick 50.41.1.0 expanded image, SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Static map: file offset + 0x49000; no runtime or firmware authenticity claim.
STRAP-PC V1.4.1 direct Thumb disassembly and owner's
firmware-sensor-result-v3-20261213-204352-799462.log /
firmware-sensor-reference-probe-20261213-210515-668416.log
identify the writer path at file offset 0x4f294 (static 0x98294).
The writer takes packet type as an argument; it explicitly writes AA01,
declared length 0x74, inbound direction [1,0], revision 0x12 at frame
offset 9, and frame-relative fields. Subtract the eight-byte envelope
to obtain inner offsets.

## Verified raw representations

| Inner offset | Frame offset | Internal source | Writer evidence |
|---|---|---|---|
| 97 | 105 | +0x448 | load/store at 0x4f44c/450; upstream 0x5a1a4..1ae calls 0x5fb24 on u32 at +0x300, capped at 255 |
| 98,99 | 106,107 | +0x44c,+0x44b | halfword load at 0x4f458, rev16 at 0x4f45e, store at 0x4f460; upstream 0x5a13a..14e unsigned quantizer 0x5fb3c |
| 100,101 | 108,109 | +0x44a,+0x449 | halfword load at 0x4f454, rev16 at 0x4f45c, store at 0x4f464; upstream signed quantizer 0x5fb88, signed reads at 0x5a16c/172 |
| 67–72 | 75–80 | +0x202,+0x204,+0x206 | three independent halfword loads/stores at 0x4f3e0..3f4 |
| 73 | 81 | +0x208..+0x20b | four packed 2-bit groups, 0x4f3f8..420 |

Explicit paired 0x80 branch at 0x5a3c8..3ce stores both signed
fields. Byte 97 uses a capped unsigned integer; 255 cannot distinguish
exactly 255 from a larger source. The source at +0x300 has no verified
physical meaning. Do not interpret it as SpO2, validity, or a named
counter. The unsigned quantizer clamps to [0,255]; the signed path
includes an absolute-value transform and a factor of 20, but the
transformation function and physical units are not established. No
new calibrated optical measurements are inferred.

Known zero stores from this writer agree with previous CRC-verified
corpus observations at inner 13, 52, 57–60, 75–95, 102–104, 109–111.
Inner 96 is sourced from another byte (0x4f446/448), not a hardcoded
constant, even though all retained corpus observations reported 1.
Differences in any comparison must be counted, never discarded.

## Independent capture cross-check

post-firmware-research.log, device-reported session firmware 50.44.1.0:
independent per-characteristic reassembly of 134 FD4B chunk rows
validated both CRCs for 133 frames, including all 46 exact R18 records
also listed by the logger. No header/payload checksum failures or
unsupported-format headers were observed in this replay. There were
94 discarded bytes and 7 pending bytes (not a complete clean stream).
All 46 R18 records matched the static zero regions; inner 96 was 1
and inner 97 was 0 in all 46. The session firmware does not prove
the firmware under which each historical sample was generated.

## Implemented

A raw typed view preserves signed and unsigned representations, state
groups, status words, source-byte 96 and mismatched zero regions.
The existing CRC-verified archive audit now accumulates comparison
counts by capture cohort; no change to its acceptance/completeness
policy. Source-image identity is explicit in reports and does not
assert record provenance. Five standalone synthetic regression tests
passed locally. A sixth integration test exercises CRC-verified ZIP
reassembly, aggregate accounting, and mismatching-record retention;
that integration test awaits CI. No app scoring, UI, BLE, history
storage, authentication or firmware installation change. No capture
payload or full firmware binary is committed.

Still needed: source producer for +0x300, signal transform semantics,
matched WHOOP IPA reader, newer image identity and broader cohort
replay. These findings are structural, not a new production metric.

## Native integration follow-up

The native snapshot exposes the retained raw R18 writer fields in existing diagnostic
state and Health diagnostics. No new validity gate or metric is introduced.
