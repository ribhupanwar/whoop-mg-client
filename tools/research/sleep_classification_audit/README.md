# Classification audit reproduction

All generated records are synthetic. No health capture or PSG ground truth is included.

From the repository root:

```bash
python -m unittest discover -s tests -p test_sleep_classification_correctness.py -v
python tools/research/sleep_classification_audit/run_audit.py
python tools/research/sleep_classification_audit/parity.py --write-input /tmp/strap-parity-input.json
SWIFT=/path/to/swift SWIFTC=/path/to/swiftc python tools/test_sleep_classification.py \
  --probe /tmp/strap-parity-input.json --output /tmp/strap-parity-native.json \
  --manifest /tmp/strap-native-source-manifest.json
python tools/research/sleep_classification_audit/parity.py --swift-output /tmp/strap-parity-native.json
```

`run_audit.py` needs NumPy for stationary-distribution calculation, otherwise standard-library Python. The original run used Python 3.12.16, NumPy 2.3.5 and native Swift 6.2.1 (Linux). No network or private data is needed to regenerate the fixtures or experiments. `--only quiet|hr|priors|motion|rr` runs one group. The full HR factorial takes several minutes. Python outputs are not Swift execution unless compared with the separately executed native probe.

The JSON files contain numerical inputs or complete deterministic generation parameters, actual output features/labels, limits and experiment-specific assumptions. Original all-feature traces are retained for the quiet sequences. Large outputs (`quiet_awake.json.gz`, `hr_plateaus.json.gz`, `rr_rsa.json.gz`) use lossless gzip with stable metadata. Read them with `gzip.open(path, 'rt')` and `json.load`; no trace rows are omitted. This is not a tuning dataset; names such as “quiet Wake” describe the constructed challenge, not PSG labels.

## Native V1 baseline equivalence

This is separate from Python parity. Run both actual Swift snapshots on the same
generated input, then compare stage summaries, segments and every original trace
field exactly. Additional diagnostic fields are explicitly reported.

```bash
python tools/research/sleep_classification_audit/parity.py --write-input /tmp/strap-parity-input.json
python tools/test_sleep_classification.py \
  --ref c9ebda6626ad8a70894ae9a84acac088692b3539 \
  --probe /tmp/strap-parity-input.json --output /tmp/strap-reference.json
python tools/test_sleep_classification.py \
  --probe /tmp/strap-parity-input.json --output /tmp/strap-current.json
python tools/research/sleep_classification_audit/verify_v1.py \
  --reference /tmp/strap-reference.json --current /tmp/strap-current.json \
  --output /tmp/strap-v1-equivalence.json
```

The recorded outputs in `../sleep_classification_native/results/native_{reference,current}.json.gz`
are complete, compressed JSON. `verify_v1.py` accepts either JSON or gzip. All
21 executed fixtures match; this does not prove equality on every possible input.

## Actual standalone replay compilation and execution

```bash
# Before: expected compilation failure caused by the unrelated archive dependency.
python tools/research/sleep_classification_audit/replay_smoke.py \
  --source-ref 5ef3e32d442843d3a469af88110c03565fad90c8 \
  --output-prefix /tmp/replay-before
# After: executes the shipped shell wrapper, all 21 variants, clipped boundaries.
python tools/research/sleep_classification_audit/replay_smoke.py
```

Set `SWIFTC=/absolute/path/to/swiftc` if needed. The 907-second synthetic input
has identical bytes before/after. The baseline fails with unresolved
`HistoryDatabase` (and Linux's unavailable `autoreleasepool`). The corrected
dependency list builds and executes; V2 defaults reproduce V1, every variant
conserves duration, and the full CSV traces are retained in
`results/replay_smoke_traces.json.gz`. This validates the tool, not stage accuracy.

## Reproduce the original failing Python tests without resetting a branch

This command uses a temporary archive of the original branch head and copies only the new regression file into it. It does not modify any Git branch:

```bash
python - <<'PY'
import io
import pathlib
import shutil
import subprocess
import tarfile
import tempfile
baseline = '5ef3e32d442843d3a469af88110c03565fad90c8'
archive = subprocess.check_output(['git', 'archive', baseline])
with tempfile.TemporaryDirectory(prefix='strap-python-before-') as temp:
    root = pathlib.Path(temp)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(root, filter='data')
    shutil.copyfile('tests/test_sleep_classification_correctness.py', root / 'tests/test_sleep_classification_correctness.py')
    run = subprocess.run(['python', '-m', 'unittest', 'discover', '-s', 'tests', '-p', 'test_sleep_classification_correctness.py', '-v'], cwd=root)
    print('Baseline exit:', run.returncode, '(expected nonzero: 8 failing cases, 1 passing)')
PY
```

The current branch's same nine tests must pass. The older four-hour championship test's expected epoch count must include both clipped boundary epochs (481, not 480) while retaining exact duration/HRV/RHR assertions.

## Interpretation

Read `docs/research/SLEEP_MATHEMATICAL_EXPERIMENTS.md` and `docs/research/SLEEP_PYTHON_SWIFT_PARITY.md`. The latter explicitly records remaining differences in HR acceptance, worn checks, duplicate selection, dynamic motion, RR construction and firmware overrides. Label agreement alone cannot establish feature parity or PSG accuracy.

## Deliverable integrity

From the repository root, run
`python tools/research/sleep_classification_audit/manifest.py --check`.
`MANIFEST_SHA256.txt` covers this task's source changes, new tests, scripts,
reports and complete raw outputs. After an intentional reviewed change, run the
same command without `--check` to regenerate the inventory. Unrelated concurrent
agent files and private raw captures are excluded.

Archived compiler/XCTest logs and the executable unified patch retain their
original whitespace (including patch context prefixes and assertion-message
trailing spaces). Source-only whitespace verification excludes those verbatim
records; it does not alter any assertion or algorithm guard.
