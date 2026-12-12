# Physical MG R16/R17 acquisition — 2026-12-11 (IST)

Owner-run bounded live capture, WHOOP MG WS50_r00, firmware 50.44.1.0,
signal processor 12.0.6. The advertised name was "WHOOP MG", not the serial
prefix used by earlier failed scans. Those empty files are not evidence of
sensor refusal. Do not commit private raw waveform data or device identity.

Source: one completed private JSONL capture, 212,071 bytes / 365 JSON rows.
Read every byte through the scoped PC bridge, reassemble raw notification
chunks per characteristic, independently verify Format-1 CRC16/CRC32.
Ignore explicit frame mirrors. 71 complete valid protocol frames, zero CRC
failures, zero dropped protocol bytes, zero unfinished tails. Types: 9 x 36,
44 x 43, 14 x 48, 4 x 54. All 44 ECG payloads distinct.

## Command and lifecycle evidence

Five notification subscriptions; successful CLIENT_HELLO. Correlated SUCCESS
for 123 wrist selection (revision 1, left=2), 139 filtered live on,
126 raw live on, 124 generation start (argument 2). At cleanup, 124 stop
(argument 1), 126 off, 139 off each returned correlated SUCCESS.
No history pull, trim ACK, save-gate modification or persistent feature SET
was requested. Cleanup ACKs do not prove any internal deferred state.

Source contract: https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_ECG.md

## Full waveform replay

| Observation | R16 raw | R17 filtered |
| --- | ---: | ---: |
| CRC-valid strict layout | 22 | 22 |
| Empty startup blocks | 1 | 1 |
| Nonempty blocks | 21 | 21 |
| Flatline blocks | 13 | 21 |
| Varying-code blocks | 8 | 0 |
| Total declared samples | 10,241 | 2,048 |
| Distinct sample codes | 1,166 | 1 |
| Unavailable HRV word 0xffff | 22 | 22 |

All 22 R16 inner payloads are 1572 bytes; all R17 228 bytes. No strict shape,
sample-capacity or trailer violations, zero timestamps absent. R16 declared
counts: one 0, one 245, one 496, nineteen 500. Lead I/Q counts: one 0,
fourteen 10, seven 11. All nonempty lead arrays are not jointly all-zero.
R17 counts: one 0, one 49, one 99, nineteen 100. All declared R17 codes
are zero. R16 high-byte flag combinations 0/64/128/192 all observed.
21 exact timestamp/subsecond pairs; declared-count ratios agree with a
nominal 500:100 Hz producer relationship (partial blocks allowed).
This is not a physical-clock calibration or proof of readable ECG.

R16 has changing ADC codes in eight blocks, not a medically validated
waveform. R17 packet acquisition is now proven, but filtered signal is
not usable in this session. The last received ECG records preceded the
end of the 60-second listen window; no cause for the early silence
or zero filtered output is established. No rhythm or HRV conclusion.

## Integration

PR #574 routes the previously unhandled live R16 shape to existing native
telemetry and bounded source-scoped revision persistence. Do not convert
raw R16 codes into R17 values. Swift/Python and owner-run acquisition now
distinguish empty, flatline and varying signal codes; changing raw flags
alone do not qualify a constant ADC block. All valid raw payloads retained,
including empty or flatline blocks with valid record identity. The script
requires varying codes in both revisions for full capture success; this is
still not a clinical quality test. Regression coverage includes actual
BandLink test ingress and SQLite persistence with synthetic R16 frames,
strict malformed capacity rejection and both signal-shape classifications.

Prior PR head passed Python CI and algorithm guard; latest commit sequence
requires fresh CI. No native physical iOS replay or import of the private
PC capture into the user's production database performed. Existing metric
formulas and protected UI unchanged. R22 and other absent families are
separate acquisition targets; no persistent flag changes in this session.
