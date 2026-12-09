# Causal Metric Engine: Carbon Integration Contract

Status: integration contract for the causal metric execution engine on
`feat/causal-metric-engine-primitives-20261209`. Carbon's active production
integration files are not modified by this branch. This document defines what
those files must do before any production metric is routed through the engine.

## 1. Ownership

- The engine owns: revision ledger, leaf-input revisions, snapshot capture,
  dependency states, atomic publication, settlement, scheduling, restore verification.
- Carbon owns: the production calculation formulas, BLE acquisition, raw archive
  writes, and the persistence store that backs `MetricPublicationPersistence`.
- The engine never contains physiological formulas. Compute closures are injected
  and must call the existing validated algorithms.

## 2. Recording leaf inputs

Every change to an input a calculation reads directly MUST go through
`MetricExecutionScheduler.applyLeafInput(_:payload:)` (or
`MetricPublicationGate.applyLeafInput(_:payload:)` when no scheduler is used).

- Each call is a new committed mutation with a new revision. Recording the same
  payload again is still a mutation and invalidates dependent results.
- Never write leaf values into a compute closure's own state. A value that is
  not recorded through the ledger is invisible to the revision system.
- A refused call (`rejection` non-nil) means the node is unknown; a durability
  failure (`persistenceError` non-nil) means nothing was recorded. Retry it.

Raw-archive changes that touch a time range use `applyChecked` with
`recordLateArchive(range:)`, as before.

## 3. Scheduler initializer (changed)

```swift
MetricExecutionScheduler(gate: gate, memoLimit: 256) { snapshot, context in
    // Compute only from `context.leafInput` and `context.upstreamOutcome(_:)`.
    // Never read the live store for an input that has a revision.
    try computeWithExistingFormula(snapshot, context)
}
```

The former `payloadDigest:` argument is removed. Digest-based payload checks are
replaced by leaf revisions, which detect A -> B -> A mutations.

## 4. Dependency states

Each upstream stamp carries one state:

| State | Meaning | Blocks settlement |
| --- | --- | --- |
| `available` | Fresh published value, its own settlement pending | yes |
| `missing` | Required upstream with no published result | yes, never settled |
| `stale` | Published, built against superseded inputs | yes |
| `provisional` | Queued, or resting on history not yet settled | yes |
| `notApplicable` | Optional upstream with no published result | no |
| `settled` | Fresh and canonical all the way down | no |

Required and optional dependencies are declared on each node spec
(`MetricNodeSpec.optionalUpstream`). Baseline prior-night dependencies are
optional; the current night's own metrics are required.

## 5. Atomic publication

- Publish a Sleep/Recovery group with `runGroup`. Every member, including reused
  members, is validated against the complete causal vector under the commit lock.
- Nothing is partially published. A stale member rejects the whole group and
  only affected members are requeued.
- Readers use `consistentView()` to observe one generation across related metrics.

## 6. Persistence contract

A conforming `MetricPublicationPersistence` must:

1. Store `persist(results:ledger:)` atomically. Any partial failure throws and
   leaves prior state untouched.
2. Store `persistLedger(_:)` atomically before the change becomes visible. The
   ledger includes its lineage epoch and every leaf record.
3. Never reorder calls, and never call back into the gate or scheduler.
4. Reload only through `MetricPublicationGate.restore(graph:ledger:results:)`.

A throw means nothing was stored. The engine then commits nothing and requeues
the work. Results are never marked settled unless their write succeeded.

## 7. Process restoration

- Restore the ledger and results together. Restored results are accepted only if
  they belong to the restored lineage epoch and do not exceed the restored ledger.
- A result that fails verification is returned in `rejected` and must be recomputed.
- A new ledger always starts a new epoch, so revisions from an earlier lineage
  never match by accident.

## 8. Cancellation

- `cancelAll()` and every superseding input cancel running work. Cancelled work
  never publishes and is requeued only when the epoch has not been reset.
- A cancel that arrives after the commit point is refused and the publication
  completes. This makes the outcome deterministic.

## 9. Remaining integration requirements (not done in this branch)

- Carbon must route its leaf inputs through `applyLeafInput` in its production
  integration files. Those files are intentionally untouched here.
- A durable `MetricPublicationPersistence` implementation backed by the existing
  history store, with transactions matching section 6, is required before the
  engine is wired to production data.
- Compute closures for every production metric must be mapped onto the existing
  validated formulas without changing their outputs.
- Shadow-mode comparison against retained captures is required before any
  published metric is switched to engine output.
