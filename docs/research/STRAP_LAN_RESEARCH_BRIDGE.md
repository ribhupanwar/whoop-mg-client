# STRAP Research Bridge — draft integration contract

Status: research-only scaffold. NOT wired to live BLE, UI, background tasks or production metrics.

## Verified local smoke test
The user reports Windows Python 3.13 collector at 192.168.29.9:8765 and an iPhone Safari GET /health response with status ready. This verifies LAN reachability only; it does not verify any WHOOP sensor streaming.

## Collector API (existing local prototype)
POST /ingest, header X-STRAP-Token: <random secret>, JSON:
```json
{"device_id":"strap-iphone","events":[{"timestamp_ms":1796110000000,"type":"hr_rr","heart_rate_bpm":65,"rr_intervals_ms":[920,910]}]}
```
Response: {"accepted":1}. Data is stored in SQLite on Windows. The current prototype is **HTTP and is not suitable for real health data transport**.

## Before enabling real sensor streaming
1. Add authenticated TLS to Windows collector and trust/pin its certificate in the app. Do not disable ATS globally or transmit RR/HR in plaintext.
2. Add explicit opt-in Start/Stop, pairing secret stored in Keychain, and NSLocalNetworkUsageDescription. Handle local network denial.
3. Hook existing decoded LiveSample events in BandLink without changing decoder, HRV/RHR, Recovery, Sleep, Stress or protected algorithms.
4. Use a bounded durable queue, idempotency IDs, batch limits, retry/backoff, timestamps and dropped-event counters. Respect iOS background execution limitations.
5. Add unit tests for opt-in default-off, TLS rejection, token redaction, event serialization, duplicate/retry and UI state. Validate with synthetic data first, then user-approved live data.
6. Build/test IPA on macOS CI; device validation is still required.

Swift scaffold at ios/Strap/Research/ResearchBridgeSender.swift requires HTTPS and is intentionally not instantiated. This PR alone does NOT make the existing HTTP collector stream sensor data.
