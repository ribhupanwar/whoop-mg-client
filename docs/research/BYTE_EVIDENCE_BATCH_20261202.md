# Byte evidence batch — 2026-12-02

Independent read-only Python capture-analysis helpers; no production metric changes.

Sources:
- https://github.com/ryanbr/noop/issues/103 (optical tail observations; HR correlation did not reproduce)
- https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md (R18/R22/51/52; documented baseline 50.42.1.0)
- https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_TRANSPORT.md (format-2 prefix; negotiation unresolved)

Changes: CRC-checked exact V18 and R22 frame layouts; raw optical bytes, unknown float bits, status words, R22 v9/sub0 metadata subfields and untouched tail; separate packet-number 51/52 variable count/span candidate with raw unsigned words; format-2 prefix recognizer with explicitly unverified remainder. Format-2 never enters normal framing or acknowledgement logic. No guessed physical units. Full frames retained by the returned objects in memory only; no new persistent raw archive.

Overlap: #435 owns production V18 diagnostics; #450 owns Swift R22 layout gate; #443 owns experimental live bridge; #440 owns Type51 routing. This batch modifies none of their files. Compare #443's fixed-array candidate with the documented variable span before promoting either; no real 51/52 output was validated. Unknown event IDs, Rev10 physical fixtures, ECG HRV units, LED wavelengths, physical scales and calibration remain open. Synthetic tests are not physiological validation. No real hardware or Swift/iOS replay performed.
