# Reference packet-builder dispatch candidate scan — 2026-12-14

Scope: pinned expanded Maverick 50.41.1.0 image, length 1734960,
SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Reference mapping hypothesis: file offset + 0x49000. No proven runtime
map or installed 50.44.1.0 equivalence.

## Evidence retained and outstanding

Parent 5cc316d3 includes the direct R21 source-array linkage, complete
91-occurrence IMU replay and native R21 writer evidence. This patch
does not duplicate or replace that work. Seven wrapper-to-writer calls
were independently observed in the prior pinned-image Thumb reads:

| Revision | Direct BL file offset | Serializer target |
|---|---|---|
| 16 | 0x5022a | 0x4f9c8 |
| 17 | 0x5033c | 0x4f83a |
| 18 | 0x4fc80 | 0x4f294 |
| 20 | 0x4fd98 | 0x4f56c |
| 21 | 0x4feb8 | 0x4f694 |
| 22 | 0x4ffd6 | 0x4f7e0 |
| 26 | 0x500fa | 0x4f79e |

Prior complete base-zero Ghidra queries did not establish callers to
the wrapper entries. The base-zero project has known missing calls.
Do not query a rebased numeric address against that project and
interpret an unrelated reference as one to the original wrapper.
The correct static address space is explicit in this scanner.

During this follow-up, both the connection test and a bounded Thumb
read returned the tunnel-client-did-not-poll error. No new live
firmware disassembly, indirect dispatch table or new R28 serializer
was qualified. A complete reference-image scan has not run.

## New read-only scanner

Run from the repository root against the existing local expanded image:

    python -m tools.firmware_dispatch_reference_scan --image PATH_TO_EXPANDED_IMAGE

The tool rejects any image with the wrong size or pinned hash. It
checks 14 known entries (seven wrappers and seven serializers):
direct BL/B.W/B.n candidates, halfword-aligned little-endian Thumb
pointer words, even address words kept separately, PC-relative LDR
literal references, MOVW/MOVT address materialization and nearby
same-register BX/BLX hints within 32 bytes. A recognized immediate
or literal-load overwrite invalidates stale register hints. It
retains bounded offsets with separate total and truncation counts.
Seven exact known BL control locations are checked independently
of the output budget. It never executes instructions or writes
the firmware image.

All matches are raw encoding candidates, including possible data
words and second-halfword matches. Conditional branches, full
register liveness, table-index arithmetic, split address construction,
runtime pointers and other indirect forms are not resolved by this
tool. A missing match is not evidence that a writer is absent.
Inspect actual function boundaries, callers, control flow, dispatch
table indexing and the eventual serializer/checksum path before
assigning an unknown revision. This does not introduce an R28 layout.

## Verification

Six local isolated Python unittest methods passed. The first run
found a duplicate keyword parameter in the emitter; it was fixed
before the passing run. The call-control fixture contains the seven
previously observed exact short BL encodings at their original
offsets; all other pointer/literal/materialization cases are
synthetic. Tests include lost control, address-space separation,
alignment, wrong register, known overwrite, even pointer negative,
bounded/truncated output and wrong-image rejection.

Exact tested source/test blobs:
94ce37229f05ef334b92d36b5db82c9124edcb20
c2a61d23b5543466ebbf52971585743c69118779

Full-image execution and repository CI pending. No production
decoder, scoring, BLE behavior, raw archive, firmware security,
or device configuration changes. No raw capture or binary committed.
