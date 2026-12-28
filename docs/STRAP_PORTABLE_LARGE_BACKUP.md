# Portable large backup (chunked ZIP)

Use **More → Backup & Restore → Create large backup ZIP** when a retained file
exceeds the ordinary 1 GB ZIP member limit. This is the full private STRAP
backup, not a date-scoped diagnostic or a nutrition diary export. The original
small ZIP and automatic local backups remain separate and readable.

A fresh large backup uses the existing strict manual capture/writer fence,
streamed settings and online SQLite committed snapshot (including committed WAL
rows). It saves the snapshot's serialized creation date and manifest SHA-256 in
one app-private pending preparation. The existing 256 KiB content-addressed
backup repository verifies/reuses chunks; an interrupted creation can resume the
same previous date explicitly, not silently export it as current. An incomplete
snapshot that did not reach the preparation marker cannot be resumed. The ZIP
itself or interrupted external file copy may need to be rebuilt; the saved
snapshot/chunks remain available. Pausing may wait for the current file-copy or
verification step. Before starting a different large snapshot, save the prior
ZIP externally and discard its temporary preparation using the explicit button.
No live history or independently published backup is removed by that action.

The portable ZIP is recognized by a bounded first entry
`portable-snapshot.json`: version 1 of the existing plaintext chunk repository
snapshot layout, containing logical file path, full byte size, SHA-256 and
ordered chunk names. The only remaining ZIP entries are the referenced
`chunks/<two hex characters>/<64-character SHA-256>` files, one existing
compressed chunk record each. Unknown/duplicated paths, non-file entries,
unsupported versions, source-layout aliases, impossible sizes/counts, extra or
missing chunks and damaged data fail closed. Logical file expansion remains
capped at 16 GiB and requires available local staging space plus reserve. The
encoded ZIP uses strict classic stored ZIP records (no comments/extra entries,
physical size below 4 GiB and at most 65,534 entries). ZIP64 is deliberately
rejected until independently validated; large logical histories may still fit
when the existing chunk compression and deduplication reduce their size. Export
reads back the actual packaged entries and verifies complete logical file hashes
using the existing repository decoder before publication. Restore materializes a
new disposable tree, verifies the original full manifest and preferences, then
uses the existing reviewed restore preview, confirmation, staging and startup
merge path. It never overwrites existing live raw rows.

The ZIP is **not app-encrypted**, includes private health data, and must be saved
only to a trusted user-selected destination. Before fresh preparation, STRAP
uses a short read-only SQLite page-count/page-size observation (including
committed WAL growth) and checks the current database copy plus 512 MiB reserve
against the observed temporary and saved-preparation storage capacities. These
may be the same local volume and are never added together. Already verified
required capture bytes contribute only to the logical input advisory: cloning,
deduplication and compression make actual physical allocation uncertain. Other
captures and preferences are not counted. Unknown estimates continue with the
existing actual per-stage checks, and resume uses only its selected prepared
snapshot. There is no end-to-end free-space guarantee. In one deliberately
dense synthetic 2.28 GB host test, the physical ZIP was 2.284 GB and sampled
additional working allocation was about 10.70 GiB, including local restore
preview but not a same-device external destination copy. That is planning
context, not a device requirement. A device/provider may need additional free
storage for the staged snapshot, verified chunks, ZIP and restore preview;
failures retain existing backups. A local verified ZIP is
not yet an external backup: the selected external copy is read-back verified
and its final bytes checked before it is described as verified. If using the
system Share menu, verify it was saved to the intended destination before
discarding preparation. Earlier builds lacking portable ZIP support cannot
restore this new transport; use an app build with this feature. Neither ZIP64
large physical archive behavior nor Files/iCloud provider performance is
certified by a sparse/compressible local >2 GiB logical-history test. Native
Apple and representative physical external round-trip/retention gates remain.
