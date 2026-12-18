# Android 5.483.0 — exact research, PIP and raw collector revision contracts

2026-12-15. Offline research of the same pinned owner-provided APKM (101826972 bytes, SHA256 7c2bc7d118d8735058344c6ef15958df833bb5d8fcfdd6139d00b948b6e311e0). Addresses are DEX-local file offsets. No app execution, network transaction, physical BLE interaction, protected weight access, or production changes.

## 1. Positive executable collector membership

The following are actual short-array payloads referenced by fill-array-data instructions in classes9.dex constructors, passed to Lnv0/g$a;.a, whose implementation constructs one Lnv0/g$b per short value and returns a set (0x4268ea..0x42690a).

| Collector | Instruction / array location | Ordered revision entries |
| --- | --- | --- |
| Lop2/m; research | 0x435988 / 0x43599c | 19, 22 |
| Lop2/j; pulse information | 0x434e60 / 0x434e74 | 25, 26 |
| Lop2/k; raw | 0x435566 / 0x435590 | 7, 10, 11, 20, 21 |

The raw collector separately adds the format-2 RAW_DATA_STREAM enum (0x435578..0x435582). Its collect method branches on Lnv0/g$b and Lnv0/g$c at 0x435600/0x435618, dispatching to distinct helpers at 0x435610/0x435628. Earlier verified raw upload dispatch handles R20 and R21 specially. These are observed memberships of three collectors, not an exhaustive global list or the classifier feature vector.

## 2. R19 and R22 expected frame-size evidence

Lop2/m;.d checks the decoded revision via Lnv0/b;.X and branches on 19 and 22, creating Lpv0/c or Lpv0/f (classes9.dex 0x435a0c..0x435a32). The R19 wrapper constructor (classes5.dex 0x4a3358/5c) stores 180 in v; its f0 getter (0x4a332c) reads that field. The R22 wrapper constructor (classes.dex 0x2aef60/64) stores 184; its f0 getter (0x4e4064) reads that field. The shared Lpv0/h;.i0 compares full-frame buffer limit against f0 at 0x4e40ac..0x4e40b4, reads a trailing int at f0 minus four, then invokes the existing validation helper at 0x4e40c8. Thus these constants are expected full-frame buffer lengths in this Android wrapper, not universal inner payload sizes, nor proof the validator is invoked for every collection path. Both wrapper bodies otherwise delegate to the base class and do not expose detailed motion or sport-ID fields. Do not guess R19 field semantics or apply 180/184 to another protocol variant.

## 3. Research and pulse-information stored bytes and uploads

Research collector passes wrapped records into Lge2/a;.a (classes9.dex 0x435a32); its buffer list is passed to Lge2/b;.c at 0x435874. In classes2.dex Lge2/b;.d uses b0().j() packet time, X() revision and g0() full framed buffer at 0x228672..0x22868a, constructs Ltw0/a (ResearchPacketDto) at 0x228698, and the repository passes the resulting list to Lsw0/a;.a at 0x2285d0. SQL in classes.dex 0x5071b8 selects the research rows by revision in ascending timestamp order with a limit; the BLOB is read at 0x507252 and wrapped at 0x50725a. Lee2/a;.c calls the shared file exporter at 0x227510, constructs an octet-stream body and wraps it via Lzr0/a;.a at 0x227572. Actual upload callback passes the body and metadata to ResearchMetricsApi.uploadResearchPackets at 0x227e34, with literal application/octet-stream and gzip arguments. This static path establishes research transport, not inference.

The pulse-information collector passes decoded wrappers to Lpp2/b;.a at classes9.dex 0x434edc and flushes into Lic2/a;.a at 0x434d4c. Its DTO mapper (classes2.dex 0x22223a..0x22225c) takes b0().j(), X(), V(), and a version ID. Lnv0/b;.V returns field c at classes.dex 0x2acef8; the prior verified constructor stores the second, full-frame buffer into c at 0x2ace9e. SQL at 0x476548 selects sensor_data_packets by packet_revision and ascending timestamp. Lkc2/c;.f exports a file through the shared exporter at classes2.dex 0x22335c and wraps its octet-stream body at 0x2233be. The actual callback invokes uploadPipRawData at 0x2239a6 with the mapped metadata, including the revision header (0x222d36..0x222d46) and gzip (0x222c80). No classifier probability or sport field was identified in these DTO creation paths.

Format-2 data/settings are independent upload calls: classes6.dex 0x5f24be uploadRev2RawData and 0x5f18f6 uploadDataSettings. Their metadata builders each contain gzip, hardware/firmware/DSP, binary version and flags headers; no inferred exact Rev2 body layout from that observation.

## 4. Verification and implications

Actual local execution of tools/research/verify_android_54830_revision_routes.py against the pinned APKM verified 31 checkpoints (3 arrays, 26 named references, 2 wrapper size/field identities). Three synthetic unittest methods passed, checking ordered array values and rejection of bad width, truncation and out-of-bounds targets. The verifier resolves DEX members and follows the relative array pointers; it is a selected static regression, not a full semantic or runtime proof.

This gives distinct evidence for R19/R22 and R25/R26 upload routing, and a new size discriminator for genuine R19/R22 specimens. It does not decode R19 or R25 contents, establish that the cloud uses these streams for general activity classification, recover its first decision producer, or prove that either wrapper length applies to all firmware. A static client route alone cannot establish server execution or physical packet prevalence. Keep draft and research-only; no changes to #640/#644, physiological formulas, BLE, or persistence. 
