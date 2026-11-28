# STRAP algorithm freeze

Owner directive: 2026-11-28. Accepted source baseline: `3d3d5d01f71453912b3efb37c500289976a748ed` (merged #324). This is a code-change freeze, not a runtime freeze. Automatic sleep, HRV, RHR, steps and recovery continue using live and historical observations. No clock times, metrics or thresholds may be fitted to one user's night.

## Protected behavior

- HRV/RHR algorithms and input identity, RR quality/deduplication, window coverage and nocturnal measurement selection.
- Recovery scoring and existing validated historical step counting and ledger behavior.
- Shared BLE, archive, cache and app paths still require review when changes can affect protected metrics. The shared-path notice is advisory.

The manifest pins protected source and regression test blobs. Experimental live gait, optical, respiratory, SpO₂, temperature, stress, strain, VO₂ max and Healthspan changes remain independent.

## Sleep change and regression policy

The owner revoked the freeze on sleep detection, onset and wake logic, resumption, staging, lifecycle, persistence, and sleep-specific reconciliation and caching. Those changes go through ordinary review. Sleep implementation and test files are no longer pinned. Evidence-based changes must retain regression coverage and report automatic replay results against the affected retained captures and earlier correct nights. Preserve genuine timestamp edits and measured missingness, and justify changed boundaries and any downstream Recovery differences. Do not change protected HRV/RHR or Recovery calculations indirectly.

The owner-authorized transition removes only the former sleep pins. For PR #355, the migration check independently compares both manifests to the prior base, requires identical remaining pins and blobs, and rejects changes outside the policy files. All later pull requests use the trusted base checker as usual.

## Validation

Run the native suite, including sleep pause/resume, midnight partial drains, late history, relaunch, edit ownership and canonical Recovery inputs. Run all six protocol jobs and native IPA checks. Keep exact personal timing, measurements and raw captures private. Verify that changes to sleep windows account for any resulting change to HRV/RHR inputs.

## Enforcement and limits

The algorithm-freeze CI workflow checks the exact checked-out Git tree against the manifest, and on PRs compares the manifest and guard to the base versions when present. Shared-file changes produce explicit review notices. Require the algorithm-freeze check in GitHub branch protection/rulesets, restrict bypasses and require owner review for approved exceptions. This PR does not change repository permissions or branch protection; administrators can still override or edit CI. Review-sensitive changes and newly introduced paths require human review. The policy starts when this PR merges.
