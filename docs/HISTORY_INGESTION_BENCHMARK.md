# Historical ingestion benchmark

The December 11 BLE log recorded peak completed-pass rates of 20,036 B/s and 155.3 records/s. The tests below use generated 124-byte Gen5 frames and 60-record batches. The 10× target satisfies both observed rates. These runs characterize Linux capture and SQLite capacity. An iPhone and paired band are needed to measure CoreBluetooth delivery, firmware ACK latency, and sustained device memory.

## Production Swift capture writer

Each writer received 120,000 generated records in 60-record batches. The driver verified the flush callback before submitting the next batch, and the Python reader verified every replayed frame and its order. The baseline writer is from commit `081d005`. Both compact capture and JSONL preserved all 120,000 records.

| Writer | Records/s | Capture size | CPU seconds | Peak RSS | p95 flush after enqueue |
| --- | ---: | ---: | ---: | ---: | ---: |
| Prior JSONL | 10,903 | 80.51 MB | 10.58 | 24.36 MiB | 7.59 ms |
| Batched JSONL | 11,189 | 80.51 MB | 9.60 | 23.97 MiB | 6.52 ms |
| Batched compact | 58,706 | 21.60 MB | 1.28 | 23.73 MiB | 0.91 ms |

Compact capture wrote **73.2% fewer bytes** and processed **5.38×** as many records per second as the prior JSONL writer. Output write throughput was 10.57 MB/s for compact and 7.32 MB/s for the prior writer. The compact queue peaked at 49,920 admitted bytes.

## SQLite and full replay model

The Python workload used a real SQLite database with the production history primary key, WAL, and `synchronous=FULL`. It synced each raw batch, verified and decoded the wire frames, committed the corresponding database rows, and only then measured a simulated ACK. It read a fixed eight-hour window via the primary-key range at each database size.

All nine combinations of 1, 5, and 10 million retained rows and 2×, 5×, and 10× incoming rates passed with zero missing frames and database rows. The 10 million row database was 4.11 GB. Eight-hour window reads decoded 28,800 rows in 137–146 ms in the three-size sweep. Peak process RSS was 19.0 MiB. These measurements exclude the iOS app and its physiological workloads.

A second 10 million row run held each rate for about 40 seconds.

| Target | Wire throughput | Records | Missing | p95 simulated ACK | p95 SQLite commit | CPU seconds | Peak queue |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 2× | 40,066 B/s | 12,900 | 0 | 5.47 ms | 1.36 ms | 0.65 | 2 / 16 |
| 5× | 100,163 B/s | 32,340 | 0 | 5.29 ms | 1.29 ms | 1.55 | 3 / 16 |
| 10× | 200,322 B/s | 64,620 | 0 | 6.09 ms | 1.70 ms | 3.13 | 2 / 16 |

At 10×, capture writes averaged 13.30 MB/s of active capture time, p95 raw fsync was 1.55 ms, and the SQLite WAL peaked at 4.15 MB. No paced workload hit the queue limit. The 40-second suite peaked at 18.9 MiB RSS.

## Reproduce

```sh
python3 -m tools.benchmark_history_ingestion
python3 -m tools.benchmark_history_ingestion --sizes 10000000 --seconds 40 --compare-records 30000
swiftc -O tools/benchmark_capture_writer.swift \
  ios/Strap/Band/CaptureRecord.swift ios/Strap/Band/CaptureWriter.swift \
  ios/Strap/Protocol/BandChecksums.swift ios/Strap/Protocol/Gen5Frame.swift \
  -o /tmp/strap-capture-bench
/tmp/strap-capture-bench /tmp/strap-capture-run 120000 compact
```

Use `jsonl` for a same-build comparison. To reproduce the prior writer, use its `CaptureWriter.swift` from `081d005` and build the driver with `-D LEGACY_WRITER`. The Swift driver writes only generated packets. The Python workload creates and removes disposable databases.

## Capture compatibility

The `.strapcap` file starts with `STRAPC01`. Each record has a sync marker, record kind, routing key, byte length, monotonic relative timestamp, and local checksum. History notifications retain their original bytes. Recovery independently verifies the Gen5 checksums when reassembling them. Existing JSONL files remain readable, and both formats are handled by backup and replay. Use `python decode.py path/to/capture.strapcap` for offline decoding.
