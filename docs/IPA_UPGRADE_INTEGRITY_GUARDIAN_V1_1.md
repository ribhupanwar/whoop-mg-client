# Guardian V1.1 — align existing V1 to STRAP native persistence

Supersedes PR #535 without a second implementation: retains the existing CLI, comparison engine, report models and original acceptance tests.

Compare locally extracted native STRAP Diagnostics/full backup exports of the same device and historical period, with sync quiesced. Verify the manifest, canonical history seconds, native RR/revision records, persisted sleep summary, day metrics, manual corrections and vault. Exported standalone history.sqlite only; live WAL/SHM inputs are refused. Missing required evidence means INCONCLUSIVE.

```
python tools/ipa_upgrade_integrity_guardian.py pre post --json
python tools/ipa_upgrade_integrity_guardian.py pre post --authorize-migration 14 15
```

Authorization is an explicit operator-supplied version pair, not a flag in a snapshot. It cannot waive changed physiology or manual corrections. PASS certifies the scoped persisted evidence only: runtime Recovery is derived, not a stored score; native replay/UI verification remains necessary. The database checkpoint identifies the snapshot's band, not the origin of every historical second. Physical BLE completeness and sleep-stage accuracy are not certified. Keep exports/reports private. No production Swift or algorithm changes.

Schemas inspected at main 9a12dad446fcf4275c35da635441747a29603b31. Original V1 parent 4a00c041b5ae8a43b3371288d7c2dbac62dc3b62. Regression cases are synthetic; real device exports and exact-head CI have not yet been executed. Do not merge V1 independently of this superseding PR.
