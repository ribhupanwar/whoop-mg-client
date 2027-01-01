# R16, V22 and V26 archive-copy replay parity — 2026-12-13

## R16 verified archive gate defect

The Python reference replay previously compared the exact wire length to R16_MIN_INNER_LEN (1571), then accessed frame[1571]. Thus every 1572-byte R16 was rejected in both transport branches; a 1571-byte candidate could raise IndexError. The native HistoryDatabase.validateRevisionFrame and MGRawECGPacket.decodeVerifiedInner require exactly 1572 bytes, final padding zero, sample count <=500, lead count <=11, and (archive policy) a nonzero epoch. The flexible raw decoder's minimum 1571 is intentionally unchanged.

Physical evidence: independently checked owner MG firmware 50.44.1.0 capture missing-ecg-r16-r17_20261211_235120.log; 71 valid wire frames, 22 R16 of 1572 bytes (21 with waveform; 10,241 declared sample codes and 217 declared lead I/Q pairs), 22 R17 of 228 bytes. All R16 final padding bytes were zero, all ECG timestamps nonzero. These are one live capture's observed occurrences; no claim of a historical R16 capture. The historical gate is aligned to the native policy. No device acquisition or medical inference is performed. Detailed physical evidence is in PR #622.

Reference replay now uses an explicit 1572-byte verified length and safely checks final padding only after the length gate. R16 hydration is actually decoded and counted separately, including status-only frames and unavailable variability. No native consumer execution is inferred.

## Optical forensic coverage

- V26: existing Python decoder intentionally drops the suffix beginning at the first int16 rail; native Swift computes the full approximate cumulative codes, identifies the ambiguous index and counts out-of-range codes. The new research-only accumulator independently reads the transmitted deltas and reports aggregate full approximation range/rail counts, declared sample count, retained prefix count, ambiguous suffix count and rate histogram. It never returns the poisoned suffix or changes the existing waveform, pulse/respiration acceptance or ADC scaling. Approximate codes after a delta rail are not qualified samples.
- V22: existing Swift and Python agree on reference tags 1..6/sub0 and queued layout 9/sub0 with channel <=5. The new aggregate differentiates recognized reference layouts and opaque subversion/tag/channel cases and counts ambiguous optical windows. It does not promote any new layout or claim physical R22 availability. Tag 8 and unknown subversions remain opaque and preserved.
- Both reports apply only to the explicitly selected attributed source, otherwise null, and do not publish waveform values or identifiers. Storage and source attribution rules remain unchanged. V26 shape-only storage may retain undecodable anchors; the report counts rejected decodes separately. V22 raw envelope hydration is distinct from recognized body layout.

Tests cover exact live/historical R16 length, padding and count bounds, truncated input, source attribution and archive copy isolation; V26 rail suffix / invalid anchor, V22 known and opaque layouts and retention. All new fixture data are synthetic. CI must pass before merge. Native physiological algorithms and firmware security gates unchanged. No fresh physical V22/V26 capture, new calibrated sensor offset or firmware serializer-to-IPA mapping is claimed by this patch.
