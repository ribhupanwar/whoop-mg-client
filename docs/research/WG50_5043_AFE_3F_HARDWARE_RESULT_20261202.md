# WG50 50.43.1.0: bounded optical AFE 0x3F probe

## Hardware result — 2026-12-02

User-run Windows/Bleak probe on **WHOOP 5.0**, hardware **WG50_r45**,
firmware **50.43.1.0**, sigproc **12.0.4**, battery **24%**.

- Five notifications subscribed: fd4b0003, fd4b0004, fd4b0005,
  fd4b0007, standard 2A37.
- CLIENT_HELLO 0x91, seq=1: correlated **SUCCESS** ACK.
- Experimental AFE 0x3F body [01]: correlated **UNSUPPORTED** result.
- Cleanup STOP_RAW_DATA 0x52 [01], seq=3: correlated **SUCCESS** ACK.
- Local private capture: `whoop5_afe_3f_test2.jsonl` (not committed).

**Conclusion:** On this exact firmware/hardware, the tested 0x3F [01]
command is unsupported. No raw optical PPG/AFE unlock is demonstrated.
Do not retry the same command or treat a GATT write as an ACK. This does
not establish that all optical access methods are impossible.

## Follow-up

Inspect firmware-specific documented optical stream activation and available
passive/historical data before proposing another bounded hardware test.
Do not sweep undocumented opcodes or alter production decoder allowlists.
