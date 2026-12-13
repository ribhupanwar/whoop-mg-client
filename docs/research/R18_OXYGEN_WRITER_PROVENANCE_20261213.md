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
