# Firmware static mapping and frame envelope — 2026-12-13

## Scope and direct evidence

Pinned expanded Maverick 50.41.1.0 image SHA-256:
`74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`.
STRAP-PC 1.4.1 returned a complete status, xref and function query.
Existing base-zero project: 1,828 functions. Owner's hash-matched
rebased report: 2,820 functions, mapped base 0x49000; the Ghidra
metadata image base is still zero. Do not confuse these coordinate systems.

Direct Thumb disassembly on pinned file offsets:
- Vector table 0x200, reset pointer 0x4a4d9, reset file offset 0x14d8.
- Reset literal pool 0x1520 = 0xe000ed08 (VTOR), 0x1524 = 0x49200.
  Reset loads those literals, writes VTOR, then loads SP from the table.
- Five exception wrappers at 0xa24ec, 0xa250c, 0xa252c, 0xa254c, 0xa256c
  select MSP/PSP from EXC_RETURN and branch to file offset 0xa2410.
  The common handler has a stack-saving prologue.
- This validates the static mapping hypothesis for this pinned image,
  not the live runtime map. No device access, write, flash or signature claim.

The new offline checker verifies the independently pinned hash, VTOR
literal values and write, distinct Thumb exception wrappers and shared
branch target. It rejects other instruction shapes rather than guessing.
Run it on the existing expanded image locally:

    python -m tools.firmware_static_map PATH_TO_EXPANDED_IMAGE --base 0x49000 --expected-sha256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80

The fixture is synthetic. No full image or decompiled source is included.

## Envelope finding and implementation

Complete firmware function at base-zero file offset 0x4a4ec (rebased
0x934ec) confirms four-byte payload alignment, zero padding, declared
length = aligned payload + 4, 8-byte header, inbound marker [1, 0],
header checksum over first six bytes and trailing checksum over aligned
payload. These agree with STRAP's existing format-1 envelope. The
header checksum helper at file offset 0x126f0 starts at 0xffff and uses
a reflected lookup update. Existing captured-frame tests establish the
checksum algorithms; no new polynomial inferred from this routine.

The actual discrepancy in main e6d159b3 is that Python parse_frame could
accept a CRC-valid frame above the 65535-byte cap that its own streaming
reassembler and native Swift parser reject. The Python builder could
produce such frames (or an unparseable empty Gen5 frame). Centralize
length validation in BandProfile and apply to direct parse, streaming
parse and builder. Regression tests cover both generations at the
largest accepted aligned size, CRC-valid oversized input, recovery of
a following valid frame, and the empty Gen5/Gen4 distinction.
No change to valid frames, checksum algorithms, sensor decoding,
physiological algorithms, native UI, firmware security or archive writes.

R18/R20/R21/R22/R26/R16/R17 field mappings are not established by this
envelope function. 50.41.1.0 findings must be scoped to that image;
50.44.1.0 compatibility still needs matching evidence. No authorized
download provider established. No manufacturer authentication bypass.
