# December 12 capture inventory coverage audit

Read-only inspection of two owner-provided diagnostics archives. No original database, private waveform, device identifier or sample payload is included.

The newer archive manifest identifies firmware 50.44.1.0, build 7a4ccb8, and the same preferred/checkpoint band identity as the preceding backup (firmware 50.43.1.0). History row count increases by 76,358; live RR record count by 644. This establishes resumed data acquisition, not complete recovery of every missing second or a firmware root cause.

## Census completeness

The locally authorized PC worker uses fixed commit dbc9c5bd661072c9836d5f5ef02bc8a0a382f68c. Its corpus discovery selects only JSONL and its capture reader predates compact capture support. Preserve the worker's authorization and existing running job; do not repoint it automatically.

Inventory of the new ZIP contains 2,023 JSONL captures (1,985 nonempty, 1,613,011,562 bytes) plus 195 nonempty STRAPCAP containers (17,618,202 bytes), including 111 dated December 12 and 40 passive-live files (35 dated December 12). The older worker cannot establish coverage of those 195 containers. Its file counters therefore cannot be interpreted as all capture files. This is an audit coverage gap, not proof that the iOS app discarded those records.

Current main already supports the compact format. Add explicit expected nonempty file counts for each format, canonical-path deduplication, strict compact-envelope validation separate from salvage, and nonzero exit status for incomplete inventories or damaged files. Salvaged observations remain counted with partial-coverage labels. Matching file counts alone do not prove unique physical observations, device attribution, archive authenticity, or clinical accuracy.

## Next authorized run

After review, CI and explicit local authorization of a new audit commit, use the complete capture tree from a private extracted COPY:

```powershell
python tools/full_corpus_replay.py --capture-root $CaptureRoot --expected-jsonl-count 1985 --expected-compact-count 195 --out "$env:TEMP/strap-dec12-census.json"
```

The expected counts apply only to this archive's capture tree, not a broader corpus. Check the report coverage object, protocol CRC provenance, revision counts and errors. The prior worker remains a JSONL-only baseline. The new guard is research tooling only; no BLE, firmware, production storage or physiological calculations are changed.
