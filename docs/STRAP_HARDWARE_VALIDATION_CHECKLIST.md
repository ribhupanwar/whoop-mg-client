# STRAP hardware validation checklist

All physical cases are **not run / hardware validation required**. Simulator success does not close these cases. Use a dedicated test device where unpairing or destructive operations would be required; no automatic unpair or new BLE commands. Record only redacted timestamps, firmware/model, app SHA, OS, expected/actual state and pass/fail. Keep private captures local.

| Scenario | Expected observation |
|---|---|
| Fresh launch; deny/allow permission; Bluetooth off/on | Native permission prompt; accurate availability; recover without data loss |
| Scan; two bands; cancel search; prior association | Correct identity and no unintended saved-device replacement |
| Transport connected; service discovery; subscription; HELLO acknowledgement | Distinct progress; readiness only with verified callbacks; OS pairing dialog stays native |
| System pairing rejection; missing ACK; timeout | Actionable failure, no fabricated bonding success |
| RF loss; return; foreground/background; app restart | Reconnect saved identity; no false readiness |
| Battery current, cached, stale, absent, low | Correct labels; stale value not current |
| Pack attached idle; charging starts; removal | Independent attachment and charging evidence |
| Wrist on/off; table; charging | Actual telemetry only |
| Sync normal/interrupted/resumed | Durable ACK order, checkpoint and real progress; last sync only after completion |
| Large archive, repeated navigation and overnight sync | Measure peak footprint, CPU, allocations, frame latency, duration on same data; compare with baseline |
| Sleep provisional, bathroom gap, manual edit, unclassified | Immediate duration, estimated score disclosure, End Sleep visible, edits persist; no fabricated stages |
| Watch Elite GPS, HR, pace, cadence, route, save/sync | Real workout, durable save, idempotent phone sync |
| SideStore IPA install and launch | Verify both variants, entitlement and packaging on owner device |
| Accessibility, Dynamic Type, Reduce Motion | Usable controls and labels; actual iPhone19,7 / iOS 27 validation required |

Code starting points: ios/Strap/Band/BandDevicePresentation.swift, BandLink.swift, PairDeviceView.swift, ios/Strap/SleepAnalysisView.swift, ios/StrapWatch/StrapWatchApp.swift. See [full feature matrix](WHOOP_COMPLETE_FEATURE_PARITY_MATRIX.md).
