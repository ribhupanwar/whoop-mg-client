# Explicit context support for the offline sleep CSV audit

`tools/analyze_sleep_export.py` now supports the app's unstaged prefix/tail rows through **`--allow-context`**. It remains a local, read-only Python tool. No Swift production source or existing protected tests were changed for this correction.

```bash
python tools/analyze_sleep_export.py /private/path/sleep-context.csv \
  --allow-context --timezone Asia/Kolkata
```

Without the flag, out-of-window rows retain their original rejection. With the flag, context rows must have an empty `estimated_stage`; single window/version, valid bounds and unique seconds are still required. `exported_window` remains the declared canonical window. `context_observations.observed_prefix_seconds` and `observed_tail_seconds` count actual unique observed seconds, not elapsed time between endpoints. Optional `--reference-start` and `--reference-end` (ISO timestamps with explicit offsets) may audit available context, while missing intervals remain missing.

## Reproduced outcomes

`synthetic-context.csv` is a generated engineering fixture, **not hardware data**. It contains a 600-second saved window, plus two widely separated prefix observations and two tail observations. HR values deliberately differ outside the saved window to test clipping. Context stages are blank.

| Run | Expected and observed |
|---|---|
| Original main `8d226f5c7a53ac6d262edb821a5755a4a39b8e09` | Exit 1: context rows rejected |
| Patched current tool, no flag | Exit 1: same rejection |
| Patched current tool, `--allow-context` | Exit 0; canonical observed 600 seconds, missing 0; prefix observed 2, tail observed 2 |
| Explicit 1,200-second reference window with opt-in | Observed 604 seconds, missing 596; two 298-second missing intervals; four unstaged observations |

The canonical HR/HRV/stage/missing-data results are tested against the same canonical rows without surrounding context. The `contiguous`, `rmssd`, and `audit` function ASTs are also identical to the baseline; this correction changes CSV acceptance and reporting, not physiological calculations.

Raw evidence is in `before-strict.*`, `context-baseline-strict.*`, `context-current-strict.*`, `context-current-allowed.*`, `context-reproduction.manifest.json`, and `context-tests.*`. The first `before-strict` run occurred before the source edit. The later reproduction reads the immutable baseline directly from Git and does not switch branches.

## Reproduce from any working directory

Requirements: Python 3 standard library and Git; no BLE adapter, network service, or credentials.

```bash
STRAP_CONTEXT_REPO=/absolute/path/to/whoop-mg-client
python3 "$STRAP_CONTEXT_REPO/tools/research/sleep_reliability/offline_tools/reproduce_context.py" \
  --repo "$STRAP_CONTEXT_REPO" --output-dir /tmp/strap-context-evidence
python3 -m unittest discover -s "$STRAP_CONTEXT_REPO/tests" -p 'test_sleep_export*.py' -v
```

The reproduction script was run from `/tmp` with an explicit repository argument. Its manifest records baseline commit, source/fixture/runner hashes, commands, exits and unchanged-function checks. The test command passed **15 tests: eight new context tests and seven existing export-audit tests**. The new tests also cover nonblank context stages, duplicate context or canonical seconds, mixed windows/versions, empty/reversed bounds, context-only input without invented canonical coverage, and unchanged strict canonical JSON structure.

`CONTEXT_MANIFEST_SHA256.txt` hashes this correction's evidence files only; sibling replay evidence belongs to its separate native replay check. No clinical accuracy, device capture success, complete-night coverage, or Python/Swift physiological parity is claimed.
