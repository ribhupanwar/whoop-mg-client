# STRAP direct-band capture: evidence needed for sleep and missing vitals

Inspected source: `87dae547c78f28668c7702e56892540724a6d6bd`, 2026-12-07.
STRAP is an independent client using the owner's band data. No WHOOP account,
cloud API, proprietary score or vendor-generated sleep label is required for
this investigation. No device, BLE session or live bridge endpoint was reached
in this audit; previously reported captures are not available raw data here.

## Start with one affected night

The most useful first bundle is **one original affected-night capture, the saved
STRAP result for that same night, and its build/timezone context**. A second
apparently normal night is useful as a control, but is not needed to start.

| Item | Required content and purpose |
|---|---|
| Original capture | Existing PC bridge/session JSONL or retained app raw archive covering the whole night. Keep raw notification bytes, characteristic, record timestamps, subsecond values, duplicates and rejected/unknown records. Include earlier evening and morning data when available; a delayed detected onset can exclude the very fragment being investigated |
| Saved-night exports | On builds containing these controls, Sleep details → **Export sleep + wake context** and **Export Sleep Staging Diagnostics**. Include the generated CSV files and `provenance.txt`, plus the displayed sleep/Health values or screenshots. The first exporter includes available data from 30 minutes before the saved onset to three hours after the saved end; the second replays only the saved sleep window |
| Identity and clocks | App build SHA/version, PC collector SHA, band model/hardware/firmware/sigproc, OS, local timezone on the night and at viewing, UTC start/end of collection, any clock/travel change, whether sleep bounds were edited, and whether the displayed result was pending/recalculating |
| Brief event notes | Approximate attempted sleep, remembered awakenings/bathroom/return-to-bed, final wake, removal/charging and sync time. Mark these as recollection, not PSG labels. Record the actual complaint, such as “recorded onset one hour late” or “respiration unavailable” |
| Matching metric provenance if available | Exact saved `SleepSession` bounds/timezone/version; corresponding `DayMetrics` date key and sleep bounds, respiratory rate/window count/reason if that build retains it, and oxygen candidate availability. Export Recovery diagnostics if the missing score is also being investigated |

The source for the visible controls and bounded export is
`ios/Strap/SleepAnalysisView.swift:656–735` and
`ios/Strap/Band/BandLink.swift:696–786`. Staging-export provenance uses the current
viewer timezone; it does not substitute for the session's recorded timezone.
If the reported onset error exceeds the export's 30-minute lookback, the retained
raw archive is particularly important. An export cannot recreate unrecorded data.

## What the existing PC bridge actually supports

`windows_bridge.py` is a local Windows/Bleak BLE CLI. It is **not an HTTP server
or a remote-control endpoint**. It verifies the CLIENT_HELLO response, can query
the clock/data range, collect bounded live HR/RR and IMU phases, and retain raw
notifications/decoded diagnostics privately. HR and IMU phases run sequentially.
Their default 20-second and 15-second windows are a channel-availability check,
not a synchronized whole-night staging recording.

The separate `docs/research/STRAP_LAN_RESEARCH_BRIDGE.md` describes a research
scaffold that is not wired to live BLE/production metrics. Its historical report
of a reachable `/health` endpoint proves neither current availability nor sensor
streaming. Do not send health data or tokens to an assumed endpoint.

### Verified CLI commands

Run on the owner's Windows PC from the checked-out repository, using its existing
Python/Bleak environment (`requirements.txt` declares `bleak>=3.1.0`). These exact
flags were checked against the CLI and `--help`; no command below was run against
hardware here. Replace `YOUR_BAND_ADDRESS` with the owner's selected device.
Temporarily release the phone/other central's BLE connection for the PC session,
then reconnect the app afterward. No reset, unpairing or undocumented command is
needed for this workflow.

```powershell
New-Item -ItemType Directory -Force C:\STRAP-private
py windows_bridge.py --help

# Handshake/device-info only; no live stream or history request.
py windows_bridge.py --address YOUR_BAND_ADDRESS --hello-only --out C:\STRAP-private\hello.jsonl

# Clock/data-range query without either live stream.
py windows_bridge.py --address YOUR_BAND_ADDRESS --probe-modes --hr-seconds 0 --imu-seconds 0 --out C:\STRAP-private\range.jsonl

# Optional bounded packet-availability peek; no history-result ACK is sent.
py windows_bridge.py --address YOUR_BAND_ADDRESS --probe-modes --hr-seconds 0 --imu-seconds 0 --history-peek-seconds 10 --out C:\STRAP-private\history-peek.jsonl

# Optional current channel check: 20 s HR, then 15 s IMU, then cleanup.
py windows_bridge.py --address YOUR_BAND_ADDRESS --hr-seconds 20 --imu-seconds 15 --out C:\STRAP-private\live-check.jsonl

# Offline only; use a capture that actually contains V18 history.
py decode.py C:\STRAP-private\affected-night.jsonl --csv C:\STRAP-private\affected-night.csv
Get-FileHash C:\STRAP-private\affected-night.jsonl -Algorithm SHA256
```

Important control-flow details:

- `--hello-only` bypasses `--probe-modes` and every capture phase. Use the separate
  control-only command above when clock/range evidence is wanted.
- History peek sends `SEND_HISTORICAL_DATA`, waits, and sends `ABORT`; it never
  sends `HISTORICAL_DATA_RESULT` (`0x17`). A first chunk or a successful ACK does
  **not** establish complete overnight coverage. Repeating a peek may show the
  same unacknowledged chunk.
- The previous legacy `session.py` ACKing drain did not have a durable
  exact-burst receipt and is now disabled. Its explicit `--hello-only`
  and `--realtime` workflows remain; use the non-trimming bridge peek for
  diagnostic history access, or the verified native STRAP pipeline for
  normal offload. Prefer the already-retained affected-night archive.
- Existing bridge output paths are preserved by choosing a new filename. Keep
  console output too: the final summary identifies the actual path and exit code.
  Cleanup attempts to stop streams/unsubscribe/disconnect and closes the file;
  source cleanup logic does not prove hardware accepted a stop after link loss.

Source: `windows_bridge.py:28–77`,
`whoop/windows_bridge.py:396–410,1322–1425,1515–1648`,
`session.py` history-send guard. No bridge/protocol code is changed by this document.

## Fields to retain and what they resolve

| Evidence | Necessary fields / observation | Question it can answer |
|---|---|---|
| Transport | JSONL `chunk` bytes, `uuid`, relative `t`; parsed `frame.inner`, packet type/version; command ACK result; final per-characteristic chunk/frame/CRC-drop/rejection counters | Did bytes arrive, reassemble and decode? Was the stream merely acknowledged or actually observed? |
| Historical V18 | `unix`, record index, `subsec_q15`, header flags, HR, declared RR count and original slots, decoded RR, cardiac/HR flags, padding/quality, dynamic acceleration, gravity, band-state, wearing evidence | Raw/valid sample counts, per-second/30-second coverage, missing or duplicate seconds, RR qualification, motion/HR normalization and exact Swift replay |
| Respiratory availability | Contemporaneous RR plus observed motion/wear; exact night bounds; estimator beat/segment coverage, attempted/accepted windows and reason | Whether missing rate follows missing input, an eligibility gate, no accepted modulation, consensus, or downstream date/window mismatch |
| Oxygen availability | Original V18 candidate byte/status and quality/wear; any already-captured V26/unknown optical payloads retained as raw bytes | Whether candidate/optical data exists and where it becomes unavailable. This cannot establish a calibrated oxygen percentage |
| Published state | Saved final labels/unclassified intervals and durations, original bounds, manual edits, session timezone/date key, build, available diagnostics | Whether source/decoder output differs from saved or displayed result, rather than only from a fresh replay |

Bridge `t` is elapsed monotonic receipt time, not UTC or a beat timestamp. Keep
the PC UTC clock context and native record times; do not infer first/last-beat
anchoring or RR order from packet receipt alone. The bridge writes V18 raw frames
but does not emit every V18 field as a separate `decoded` row.

`decode.py --csv` is useful for inspection but omits subsecond and oxygen fields
and reports a simple pooled-RR summary; it is not production Swift HRV validation.
The staging `sensor.csv` rounds gravity to four decimals and omits the oxygen
candidate. **Neither replaces original raw bytes for quantization, rejected-RR
or oxygen investigations.** The sleep/wake-context CSV does include oxygen
candidate fields, wearing and subsecond values, but still follows decoding.

Source: `whoop/windows_bridge.py:676–790,969–993,1060–1109`,
`tools/capture_reader.py:48–114`, `decode.py:229–234,298–316`,
`ios/Strap/Analysis/SleepDiagnostics.swift:47–90`, and
`SleepStagingDiagnosticsExport.swift:25–30,62–83` in the same Analysis directory.

## Private handling and evidence limits

Keep original captures outside the repository and share them only through the
owner's chosen private channel. Keep an untouched original and its SHA-256;
anonymize copies separately. Raw packets and console logs can contain identifiers
even when the displayed serial is partially masked. Do not commit captures,
personal screenshots, addresses, tokens or derived personal golden results.
Do not remove gaps/duplicates or replace missing values with zeros during export.
The capture reader already avoids counting a chunk and its adjacent parsed-frame
mirror twice while retaining distinct real notifications.

One raw night can establish reproducible input availability, hardware precision,
decoder/qualification behavior and software failure boundaries. It cannot by
itself establish sleep-stage accuracy, a universal HR floor, calibrated SpO₂,
respiratory accuracy or generalization. Stage validation needs independently
synchronized PSG labels; respiratory validation needs an independent respiratory
reference. Vendor labels are optional comparison data, not required truth.

Existing optical probe notes report `0x3F [01]` unsupported on one documented
firmware; the original capture is absent here. This is no basis for opcode
sweeps, assumed red/IR mapping or invented calibration. Preserve passive optical
records if available and evaluate their actual content before adding a candidate.

Validation performed here: CLI `--help` for bridge and decoder; **18 existing
bridge/capture-reader tests passed using synthetic/fake transport fixtures**.
No BLE call, LAN probe, firmware command or physical measurement was executed.
See also `ios/docs/hardware-capture-validation.md`,
`docs/STRAP_HARDWARE_VALIDATION_CHECKLIST.md`, and
`docs/research/WG50_5043_AFE_3F_HARDWARE_RESULT_20261202.md`.
