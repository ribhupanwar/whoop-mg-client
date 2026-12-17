# MG ECG on firmware 50.44.1.0 — independent wire validation

Read-only replay of the entire 212,071-byte local missing-ecg-r16-r17_20261211_235120.log capture via the repaired STRAP-PC 1.4.1 bridge. Chunks reassembled by characteristic and header CRC16 and body CRC32 independently verified. Two overlapping read windows split at byte 108000; count only complete JSONL lines in each partition, with the second recovering any crossing line. No trailing reassembly bytes, discarded bytes, header or payload CRC failures. 71 complete format-1 wire frames, of which 44 are live ECG. This is an occurrence count for one capture, not a unique multi-session population. Session marker: MG, firmware 50.44.1.0. No raw physiological values or device identifiers committed.

| Revision | Route/inner length | Frames | Declared sample counts | Total declared samples |
| --- | --- | ---: | --- | ---: |
| R16 | 0x2B / 1572 | 22 | 0 (1), 245 (1), 496 (1), 500 (19) | 10241 |
| R17 | 0x2B / 228 | 22 | 0 (1), 49 (1), 99 (1), 100 (19) | 2048 |

All ECG frames have nonzero timestamps and zero verified tail padding (R16 byte 1571, R17 bytes 226..227). R16 lead I/Q declared counts: 0 (1), 10 (14), 11 (7), yielding 217 lead pairs. Both revisions have variability word at inner[21:23] equal to 0xffff in all 44 frames. Waveform presence is not evidence of a calibrated HRV measurement. Prior status-only captures and this waveform-bearing capture are different sessions.

Existing whoop.records decoders and Swift verified-inner guards already implement the field layouts. No new scale, physical units, lead interpretation, ECG classification or HRV algorithm is asserted.

Root cause in the Windows diagnostic bridge: the realtime raw-data branch attempted V21 for every type 0x2B frame, so these exact ECG packets became wrong-length IMU rejections. The change adds a dedicated live ECG route before IMU dispatch. It applies the observed exact lengths and zero-tail guards, then the existing bounded R16/R17 decoders. It preserves raw JSONL before dispatch; counts accepted, malformed, status-only, samples, lead pairs and unavailable variability separately. No raw sample values are emitted by the new decoded diagnostic row, and it does not invoke the IMU or HR callbacks. Historical routing and production iOS algorithms are unchanged. Synthetic regression cases use the observed count combinations and reject malformed length, padding and counts.

Scope: Windows bridge source in PR #622, not the installed STRAP-PC MCP launcher; deployment or CI validation is still required. Existing capture integrity, authentication, firmware install gates and all device command paths remain unchanged.
