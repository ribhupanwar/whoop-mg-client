# Offline sleep-export replay: native compile fix

The existing `tools/replay_sleep_export.sh` failed before reading a sensor export because it compiled the entire `HistoricalCaptureRecovery.swift` file. That file also contains archive recovery I/O requiring the app's `HistoryDatabase` and Darwin `autoreleasepool`, neither of which belongs in this standalone Linux command.

The shell now compiles the exact unchanged Foundation prefix containing `HistoricalCaptureRecovery.merged()` and appends only the enclosing enum's closing brace. It also includes `SleepStagerPersonalization.swift` and `SleepStagerReplay.swift` when those files exist. This supports both the main source layout and the shadow-staging layout without modifying Swift algorithms or the CSV parser/replay body.

## Actual before/after result

All three commands were executed with Swift 6.0.3 on Linux, using the same explicitly synthetic sparse input and `TZ=UTC`.

| Shell and Swift inputs | Result | Parsed records | Returned sleep windows |
|---|---|---:|---:|
| Original shell; main-based working Swift sources | Compile failure: undefined `HistoryDatabase` and `autoreleasepool` | Not executed | Not executed |
| Fixed shell; same main-based working Swift sources | Exit 0 | 8 | 0 |
| Fixed shell; exact `5ef3e32d442843d3a469af88110c03565fad90c8` Swift sources, including both optional shadow files | Exit 0 | 8 | 0 |

The main-based working checkout was based on `8d226f5c7a53ac6d262edb821a5755a4a39b8e09`. Its existing uncommitted reliability changes are identified by per-file hashes; HEAD alone is not used to identify the executed code. The main before/after Swift source hashes are identical. Only the shell's compiler source selection changed in this fix. The full detector and stager are compiled in each successful build.

The actual successful stdout in both after runs is:

```json
{"kind":"capture","records":8,"timezone":"GMT"}
```

No `kind: sleep` result is emitted. No synthetic sleep interval or stage total is inferred from the sparse rows. GMT is Foundation's reported identifier for the supplied UTC process timezone.

## Fixture

`synthetic_context.csv` contains eight records at 30-minute intervals, starting December 5, 2026 at 23:00 in Asia/Kolkata. Each test row has HR 55 BPM, dynamic acceleration 0.007 g, finite gravity `(0, 0, 1)`, band-state test value 2, and empty RR. These are invented software-test inputs, not device captures, user health values, PSG labels or expected consumer-app scores. Their long gaps deliberately prevent continuous sleep evidence.

Regenerate the exact CSV bytes:

```bash
python3 tools/research/sleep_reliability/offline_tools/replay/generate_fixture.py
```

The repository's broad CSV ignore rule may also ignore this generated test file. It is the only CSV in this bundle and is explicitly synthetic; preserve it deliberately when packaging, or regenerate it with the command above. Do not commit private exports.

## Reproduce from any directory

Requirements: Python 3, Bash, `sed`, Git, and a Swift compiler with Foundation. Supply the repository and compiler paths for your environment; no sandbox path or downloaded toolchain is included in this bundle.

```bash
STRAP_REPLAY_REPO=/path/to/whoop-mg-client
STRAP_REPLAY_SWIFTC=/path/to/swiftc
STRAP_REPLAY_BUNDLE="$STRAP_REPLAY_REPO/tools/research/sleep_reliability/offline_tools/replay"

# Expected exit 1: the genuine compiler failure is preserved.
python3 "$STRAP_REPLAY_BUNDLE/reproduce.py" before \
  --repo "$STRAP_REPLAY_REPO" --swiftc "$STRAP_REPLAY_SWIFTC" \
  --output /tmp/strap-replay-before

# Expected exit 0: eight parsed records and zero sleep windows.
python3 "$STRAP_REPLAY_BUNDLE/reproduce.py" after \
  --repo "$STRAP_REPLAY_REPO" --swiftc "$STRAP_REPLAY_SWIFTC" \
  --output /tmp/strap-replay-after

# Exercise both optional shadow dependencies from the exact inspected revision.
python3 "$STRAP_REPLAY_BUNDLE/reproduce.py" after \
  --repo "$STRAP_REPLAY_REPO" --swiftc "$STRAP_REPLAY_SWIFTC" \
  --source-ref 5ef3e32d442843d3a469af88110c03565fad90c8 \
  --output /tmp/strap-replay-shadow
```

Use new output directories for reruns: the harness refuses to overwrite evidence. A shell using `set -e` must capture the intentionally failing baseline's status before continuing. The harness copies exact source inputs to a disposable directory and invokes the real shell; it never rewrites the repository. Generated sources, executable and module cache are removed automatically.

`before` uses the bundled exact original shell. `after` defaults to the current checkout shell. To reproduce the specifically reviewed patched shell after a later repository edit, add:

```bash
--script "$STRAP_REPLAY_BUNDLE/patched_replay_sleep_export.sh"
```

The working-source mode uses the current Swift files; `--source-ref` selects immutable Git contents. The optional dependency-layout smoke requires that the named Git object is available in the repository. Other than the locally supplied toolchain and repository, no network service or private capture is needed.

The repaired tool itself may be run directly against the same synthetic input:

```bash
TZ=UTC SWIFTC="$STRAP_REPLAY_SWIFTC" \
  bash "$STRAP_REPLAY_REPO/tools/replay_sleep_export.sh" \
  "$STRAP_REPLAY_BUNDLE/synthetic_context.csv"
```

## Evidence and boundaries

Each `evidence/*` directory preserves actual stdout, stderr and a manifest recording compiler version and binary SHA-256, every source SHA-256, shell and fixture hashes, exact helper-prefix lines/hash, timestamps, exit code, optional source selection and observed counts. `source_selection.patch` is the exact reviewed shell-only diff. `baseline_replay_sleep_export.sh` and `patched_replay_sleep_export.sh` preserve both shell versions.

`summarize_evidence.py` rebuilds `validation_summary.json` from those real logs and verifies the same-input comparison. `MANIFEST_SHA256.txt` covers the package files, excluding itself and disposable Python bytecode. Verify it with:

```bash
python3 "$STRAP_REPLAY_BUNDLE/summarize_evidence.py" --check
```

This result is a confirmed tooling compile defect and a reproducible native synthetic smoke result. Because the sparse input produces no accepted sleep period, it does not exercise nonempty stage outputs at runtime. It does not prove affected-night accuracy, hardware recovery, iOS build success, persisted upgrade behavior, UI publication or PSG agreement. No app Swift file, replay algorithm body, production physiological threshold, freeze protection, or private capture was changed by this fix.
