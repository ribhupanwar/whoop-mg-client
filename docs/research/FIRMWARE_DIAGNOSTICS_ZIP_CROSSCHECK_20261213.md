# Diagnostics ZIP cross-check of firmware research (2026-12-13)

Archive: STRAP-diagnostics-95D19041-FE64-4838-A013-E7A20E3F29CF.zip.
The bridge inventory reports 8074 members and 4,462,579,663 uncompressed
bytes, including history.sqlite (1,341,288,448 bytes) and 2023 legacy
capture files (1985 nonempty, 1,613,011,562 bytes). Legacy capture range
2026-11-16 to 2026-12-11; the inventory also contains passive-live
.strapcap files through 2026-12-13.

## Reassembled original chunks, not duplicated parsed-frame summaries

Read exactly the initial 96000 bytes of each of the following two
archive members through scoped archive_member_read. Discarded the final
potentially partial JSONL line; only FD4B0005 raw chunk lines contributed
to frame assembly. Checked format-1 header CRC16 and payload CRC32
independently and counted frame occurrences, not unique sensor seconds.

| Capture basename | CRC-valid frames | V18 exact length | V18 state mirror match | Console fragments | Complete-shaped console prefixes |
|---|---:|---:|---:|---:|---:|
| capture-20261211-052815-411B2D11-4C4E-44C9-B0DC-65C41F6B3B78.jsonl | 148 | 115 | 115 | 25 | 14 |
| capture-20261211-013800-BE14E03D-BC93-47B1-86C4-0060DA331AA1.jsonl | 147 | 118 | 118 | 23 | 13 |
| Total inspected | 295 | 233 | 233 | 48 | 27 |

Zero CRC rejects, skipped reassembly bytes or pending wire bytes in
these bounded sections. The comparison was ((inner[27] >> 5) & 3)
versus ((inner[73] >> 4) & 3). This corroborates a redundant raw bit
relationship, not its physiological semantics, freshness or full-archive
coverage.

Console fragments were joined in arrival order only; a discontinuity
in console-only sequence numbers cleared the incomplete line (three
such discontinuities, not necessarily lost packets because other frame
types may intervene). The reconstructed complete-prefix examples include
`54, 144754639: BLE_CMD: Command Get Data Range` and
`54, 130940329: BLE: hist transfer start response ack, start burst`.
The observed prefix has two numeric fields. No complete pSNR or
SLEEPFLAG message was found in these bounded sections. There is still
no independently aligned pSNR/V18 physical pair.

## Repair from archive evidence

The pSNR evidence parser previously accepted only one numeric prefix
field or none. It now accepts the observed optional prefix ID and clock
pair, preserving both raw integers, with explicit uint32/uint64 bounds.
Existing single-field/no-prefix support remains. No automatic timestamp
alignment or semantic interpretation of the prefix ID is introduced.
Six isolated Python regression tests passed; the source and test Git
blobs match a locally executed copy. The new pSNR regression uses the
observed console prefix shape with synthetic pSNR values, not a claim
of a physical pSNR observation.

## Full archive replay status and limits

A request to start strict-copy replay on the latest archive returned
busy with existing job b8803f09ad5d4188aba63e4cf0cfce91. Its status is
capture_census_running, mode census, on the earlier
STRAP-diagnostics-6A13A522-505D-4CE3-A315-18B4A51DCFCB.zip, at fixed
authorized source commit dbc9c5bd661072c9836d5f5ef02bc8a0a382f68c.
The earlier and latest inventories have the same legacy capture counts
and total bytes, but that does not prove identical content or database
state. Do not claim the older census validated the latest archive.
No cancellation, original database write or live-band operation was made.

The current bridge only permits approved fixed-commit replay/census jobs,
not execution of newly authored research code on the owner PC.
Full latest-archive replay, same-firmware capture provenance, final
sensor serialization and production validation remain outstanding.
