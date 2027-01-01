# Jetsam optimization batch 2 — derived cache retention

Baseline: e23d869225621a16fadd38ca11fe1b60062c1a8d on draft #645.

## Source-confirmed allocation paths

- HistoryAnalysisCache limits L1 by 96 entries, regardless of encoded payload size; a large result could displace substantial memory. Retained encoded payload bytes now have a default 16 MiB budget in addition to the existing entry limit, with LRU eviction before admission. Oversized values remain durable SQLite checkpoints and are decoded on demand, not retained in L1. A zero-byte budget disables L1. Cache fingerprints and recipe remain unchanged.
- MetricTimelineMemoizer used complete day/live/manual arrays, calorie dictionary and imported overlays in each of 12 cache entries. Changed inputs caused old complete generations to stay retained. Keep only one exact input generation and its window results; invalidate on data changes; use full calendar equality. An in-flight result cannot reinsert itself after generation invalidation.
- Both derived caches now discard their memory-only contents upon iOS memory warnings. No SQLite rows, captures, backup evidence or physiological formulae are deleted or modified.

## Limits and validation

16 MiB is an initial retained JSON payload budget, not a measured total process limit. It excludes decoder transients and dictionary overhead; SQLite still encodes the value separately. Timeline retention is one full generation, not a byte-limited replacement for the main AppStore. Older cache hits can become misses; CPU tradeoff must be measured. These changes do not bound the startup legacy JSON decoder or the pending durable sensor write queues. The previous batch and independent exporter refactor remain required.

Four regression tests cover byte budget, LRU and disk continuity; oversized replacement and selective invalidation; timeline multi-window behavior and generation invalidation; and memory warnings. iOS native compilation, tests, exact-head algorithm-freeze and actual device RAM measurements are required. No physiological algorithm formula, schema, or input selection changed; HistoryAnalysisCache is a shared-review path and needs its existing behavioral gates. No merge before verification.
