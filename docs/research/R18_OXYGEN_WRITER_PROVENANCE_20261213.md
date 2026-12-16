# R18 byte-74 oxygen producer provenance

Pinned expanded Maverick 50.41.1.0 SHA256:
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Static file offsets, not runtime addresses. Evidence was documented in
PR #631 comment 7676395361 before implementation.

- At 0x6073a..0x6074e, the producer forms an optical ratio from absolute
  products of averaged terms. At 0x6082c..0x6083e it computes approximately
  110.6446 - 18.8995 * ratio, rounds, and converts to an unsigned code.
  Exact float32 constants are 110.64459991455078 and 18.899499893188477.
- At 0x60842..0x60864, results <=69 become 1; 101..103 become 2;
  >=104 become 3. 70..100 remain candidate codes.
- At 0x60814..0x6085c a zero averaged term can cause a direct 98 return.
  A raw 98 may also be a computed candidate. No record is conclusively
  labelled a fallback on this byte alone.
- Diagnostic branches OR mask bits 0x04, 0x08, 0x10, 0x20, 0x80.
  Exact physical causes are not established. Combinations outside this
  mask, candidate/range codes, and zero remain opaque.
- The caller stores the byte at internal +0x20e, and R18 writer copies it
  to inner 74. No wavelength, runtime provenance, calibration or clinical
  accuracy is established by the static reference.

The existing candidate estimator and qualified-window recipe are unchanged.
A native unique-second census reports raw worn observations, exact replay
deduplication, conflicting raw/wear observations, and ambiguous 98 separately.
The existing Health Monitor blocker text already reaches native diagnostics.
An optional census field permits legacy assessment decoding. The Python
archive verifier records raw occurrences (including replays), not native
unique seconds. Neither census promotes a diagnostic to measured oxygen.
The current PR #631 head is intentionally untouched.

Local hardware-free tests: two Swift XCTest cases and two Python unittest
cases passed; all 256 byte values, unknown/missing values, duplicate/wear
conflicts and Codable roundtrip covered. The four exact locally tested
Git blob hashes are checked before publication. Full native and archive
integration tests await CI. No physical validation or merge claim.

## Additional producer control-flow checks

The same pinned image clears five diagnostic slots at entry 0x605d8..0x605e0.
At 0x606a4..0x606cc and 0x607ca..0x607f0, 0x10 indicates either internal
count-like result word is zero; 0x20 and 0x80 follow separate group status
bytes. 0x04 follows a combined internal-byte/halfword condition and a hold
counter initialized to four. On otherwise-clear subsequent calls at
0x60806..0x60812 that counter decrements and still sets 0x04. These are
producer calls, not seconds. A floating threshold controls 0x08, but the
0x04 path clears it at 0x60792..0x60794. The nonzero OR of the slots overrides
candidate/fallback output at 0x60796..0x607b8.

Preserve all 31 raw mask-family combinations, including the eight with
both 0x04 and 0x08. The native unique-worn-second census and Python raw
occurrence audit count individual raw flags and the pinned-reference
inconsistency separately. No new validity gate, fault name, physiological
formula, measurement, or firmware-provenance assertion. Legacy native
censuses decode with absent flag counts rather than invented zeros.
Hardware-free standalone Swift and Python checks passed for all 256 bytes,
mask counts, native replay/conflict/wear handling and legacy Codable. Full
application integration, retained physical capture, and CI remain pending.
