# HyperSync native benchmarks

Native synthetic benchmarks use the production Swift framing, decoding and SQLite paths.

- Reassembly/CRC/decode: repeated valid V18 wire frames, in 180-byte chunks. This is offline processing, not Bluetooth throughput.
- Durable persistence: WAL and synchronous=FULL, bounded batches, SQL row counts, integrity and boundary-payload verification, rows/s, latency p50/p95/max, CPU and process-lifetime peak resident memory.
- Input ordering: current sorted versus reversed input to the same production path, bounded exact payload comparison. This is normalization overhead, not a before/after comparison of old and new engines.

Normal CI runs a **1,000-record smoke benchmark**. Explicit sizes are 100K, 1M, 10M and 50M. No speed threshold, no extrapolation. Incomplete runs report the actual rows and completed=false. Resource checks reserve disk headroom; benchmark databases are disposable and never point to production history. Time budgets apply between batches; correctness verification and cleanup can take additional time. Memory high-water is for the whole test process, not an isolated per-case allocation measurement.

From the repository root after generating the iOS project, on a macOS runner:

```sh
TEST_RUNNER_STRAP_BENCH_RECORDS=100000,1000000 \
TEST_RUNNER_STRAP_BENCH_BATCH=1024 \
TEST_RUNNER_STRAP_BENCH_MAX_SECONDS=600 \
xcodebuild -project ios/Strap.xcodeproj -scheme Strap \
  -destination 'platform=iOS Simulator,id=<simulator UDID>' \
  -parallel-testing-enabled NO -only-testing:StrapTests/SyncThroughputBenchmarkTests \
  CODE_SIGNING_ALLOWED=NO test
```

The TEST_RUNNER_ environment forwarding is unverified on this project's runner; inspect STRAP_BENCH JSON lines or the XCTest attachments to confirm the actual requested size. The default smoke run does not depend on environment forwarding. For large runs select one size per run (10000000 or 50000000), with adequate storage, a dedicated runner and an explicit time budget. STRAP_BENCH_OUTPUT is optional and must be writable inside the test process sandbox. No private captures are included.

Record the exact commit, device, OS, build configuration and actual completed counts. Compare before/after on the same device using equivalent benchmark code. Physical BLE throughput, recovery time, connection latency, battery and retained-history correctness are separate acceptance tests. No measured performance results yet.
