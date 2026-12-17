# Android 5.483.0: sensor upload body provenance

Date: 2026-12-15. Research only; independent offline examination of the user-provided APKM, SHA-256 7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0. No application execution, HTTP requests, device identifiers, or proprietary model weights. Locations below are DEX file offsets, not runtime addresses. The pinned APKM is not included in Git.

## Raw-data path

In classes2.dex, Log2/d;.a reads Lpv0/h;.g0 at 0x43b41e, passes the resulting ByteBuffer to RawDataDto (Lfw0/a; constructor at 0x43b426), and invokes RawDataDao.insertList at 0x43b448. In classes.dex, g0 calls Lnv0/k;.a at 0x2aeff4 and FramedPacket Lov0/b;.f at 0x2aeffc. That accessor returns PacketFrame Lnv0/i;.g at 0x2ae94c, which is the stored frame buffer. A separate Lov0/b;.c constructs a payload-only buffer by removing the header size and four trailing bytes (0x2ae86e–0x2ae8d6). The observed raw DTO route uses the framed accessor rather than this payload-only accessor. This establishes app-buffer provenance, not byte-for-byte equivalence to an uncaptured BLE transmission.

RawDataDao_Impl selects rows by raw_data_version in ascending timestamp order with a count limit (classes.dex 0x3e5e28). The payload BLOB is read at 0x3e60e2 and wrapped at 0x3e60ea. In classes4.dex, Ltz0/c;.a obtains the DTO buffer at 0x5c930e and calls Ltz0/a;.a at 0x5c931e. This builder opens a GZIPOutputStream at 0x5c9120; it writes each ByteBuffer backing array at 0x5c91bc/0x5c91c4, accounts for buffer limit at 0x5c91ca, and finishes batches at 0x5c9154. The request content type is application/octet-stream. No extra per-row JSON serialization appears in this loop. Because the code writes array() rather than a bounded slice, do not silently assume limit equals backing-array length for all possible inputs. Room's ByteBuffer.wrap(blob) path does produce a full-array view.

The metadata builder (classes.dex 0x51a3d0) has Content-Encoding: gzip and hardware, firmware, DSP, strap ID, binary version, binary flags and raw binary version header keys. The previously identified dispatch in classes6.dex calls the R20 method at 0x5b0f66, R21 at 0x5b0fa4, and the generic raw-data method at 0x5b0fd6. Static routing does not establish that every revision is available on every band or that any specific request was transmitted.

## Processed-metrics path

Leh2/a;.d (classes2.dex) accepts a processed packet buffer; it reuses the backing array when offset is zero and limit equals array length, otherwise copies limit bytes starting at arrayOffset (0x2406b0–0x240714). The bytes are wrapped and passed to Lpw0/a at 0x24072e/0x240748. This traces storage of the supplied processed buffer, not the upstream BLE framing transformation.

In classes.dex, Low0/e;.k selects the oldest version_id for a revision (0x4c8388); Low0/e;.p selects rows by revision and version_id in timestamp order with a limit (0x4c8678). Low0/e;.z reads packet_data BLOBs at 0x4c8840 and wraps them at 0x4c8848. The export helper Lxv0/a;.a reads each buffer array (0x2b1956/0x2b195e) and writes it to an output file (0x2b1a3a). The exporter tracks counts, bytes and min/max timestamps and stops at version changes. In classes2.dex, export is invoked at 0x240224. Lxf2/b;.j builds an application/octet-stream file-backed body and wraps it at 0x22a298. Lxf2/b$c;.invokeSuspend supplies gzip and calls SensorDataApi.uploadMetricsData at 0x22a96c. Raw and processed routes therefore have distinct staging paths.

## Verification and unresolved boundaries

Run python tools/research/verify_android_54830_sensor_upload.py <local APKM> on the exact pinned archive. Actual offline run: 48 static checkpoints verified across classes.dex, classes2.dex, classes4.dex and classes6.dex. The verifier resolves DEX identifiers and opcodes; it is a regression check for selected static references, not a proof of runtime reachability, argument correctness in every branch, full call-graph coverage or successful server processing. The archive identity is pinned; no live upload or server response was captured.

Remaining: upstream processed-packet frame stripping and any prior raw buffer transformations; exact metadata units and all routing alternatives; live on-device capture to compare stored and transmitted bytes; whether server-side general activity classification consumes these streams, and its features, timing, labels and model. No production decoder or physiological algorithm changes. Keep research shadow-only.
