# V25 — WHOOP 5.83.0 upstream caller candidates

The bridge and pinned read-only Ghidra job were reachable, same SHA-256 as V24. Re-read the existing ipa-activity-index.log and ipa-activity-deep-batch.log via bounded windows. The latter's 40 focused linker candidates identify enclosing function-start spans for the four previously verified incoming call sites. This is retained linker evidence, not a new executable decompilation of the callers.

| Call site | Enclosing entry candidate | Upper span bound | Verified callee in V24 |
|---|---|---|---|
| 0x106ac0564 | 0x106ac03bc | 0x106ac05d0 | 0x106ac0640 |
| 0x106ac0614 | 0x106ac05d0 | 0x106ac0640 | 0x106ac0640 |
| 0x106ac1e90 | 0x106ac1e4c | 0x106ac1ec0 | 0x106ac1f2c |
| 0x106ac1f04 | 0x106ac1ec0 | 0x106ac1f2c | 0x106ac1f2c |

Model initialization candidate spans: 0x106ac4e04..0x106ac5228 and 0x106ac5288..0x106ac579c. Both have branch and asset-reference leads, not verified roles. The first references the classifier asset cluster and a candidate call to the ActivityClassifierCoreML metadata accessor; the second references the rep cluster and RepDetectorCoreML accessor. Metadata access alone is not model initialization proof.

Ghidra read queries for 0x106ac14fc and 0x106ac1d44 initially returned instruction_without_indexed_function; the 0x1069ac58c accessor was readable and only supplies class metadata. Subsequent function and xref queries failed with tool execution errors, including a previously readable V24 function. No new upstream decompilation, channel semantics, resampling or repetition state machine recovered.

## Alternate local static caller census

tools/research/trace_whoop_motion_callers.py verifies the exact pinned main executable SHA256 and size, parses ARM64 Mach-O __text and LC_FUNCTION_STARTS, and enumerates direct B/BL encoding references to the six exact start candidates listed above. Bounded 1–3 reverse levels, at most 96 targets per level, 64 stored hits per target (full direct-hit counts still reported). Capped targets are not expanded. The output contains only addresses, counts and limitations, no vendor code, weights or model features. Linker spans and direct branches are candidates, not proof of a function's semantics, control-flow reachability, indirect dispatch, or complete call graph.

Seven synthetic unittest cases executed successfully in the local Linux container; tested Git blobs 504915abaa59b9bb8e8284b9d6e5ed6e156ff86e and 8976a38c82a55f05ed8b0013d21e61f598687737. No actual IPA execution here because the bridge does not run arbitrary local scripts or expose the binary. Run from the repository root:

    python -m unittest discover -s tools/research -p test_trace_whoop_motion_callers.py
    python tools/research/trace_whoop_motion_callers.py PRIVATE_WHOOP_5830.ipa --depth 3

Use the report to identify upstream input producers and investigate channel ordering, units, resampling and orientation; do not infer extra channels from dimensions alone. No production code, firmware, models, thresholds, BLE or physiological algorithms changed. PR remains research draft.
