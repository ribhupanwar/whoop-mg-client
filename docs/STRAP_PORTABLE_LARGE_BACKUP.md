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
not yet an external backup: the source ZIP is
locally validated, but Save to Files hands the same immutable ZIP to the system
export picker. STRAP does not verify the destination bytes or remote upload.
Verify it was saved to the intended provider before explicitly discarding
preparation. Earlier builds lacking portable ZIP support cannot
restore this new transport; use an app build with this feature. Neither ZIP64
large physical archive behavior nor Files/iCloud provider performance is
certified by a sparse/compressible local >2 GiB logical-history test. Native
Apple and representative physical external round-trip/retention gates remain.

## Optional Save to Files cloud handoff

Local automatic backups stay the default. For a manual backup, enable the
default-off **Open Save to Files after the next manual backup**, confirm the
private ZIP handoff, then choose the destination using the system document
export picker. Google Drive, Dropbox or iCloud Drive appear only when the
provider is installed/enabled and exposes a Files location. The system picker
exports a copy. Choose the destination each time; previously saved folder
bookmarks are not reused. STRAP does not directly write provider directories
or retain new provider URLs/bookmarks. No provider login, credential or upload API is used.

The exact verified app-private portable ZIP identity comes from its prepared
archive receipt (ordinary ZIP identity is captured before and after the local
inspector only for the opted-in Files pathway). STRAP compares that exact local
ZIP length and SHA-256 in 256 KiB buffers before presenting the picker, then
rechecks the local file after the delegate reports the system handoff. An
informational local receipt contains only the request ID, source bytes/digest,
snapshot date and accepted delegate callback date (captured before source
reverification). It is **not** evidence that the destination
contains a complete file or that it uploaded to the cloud. A cancelled picker,
missing/modified local ZIP or stale callback cannot record a new handoff.
The returned destination URLs are not dereferenced or stored. Check the file
in the selected provider. To validate a saved provider ZIP use the existing
Restore preview, which coordinates the selected read, validates the backup into
private staging and requires explicit confirmation before staging a restore.
No current ZIP, preparation, automatic backup or live raw archive is removed
after handoff. The local output ZIP is temporary and iOS may purge it; it is
not a guaranteed persistent backup. The existing explicit
discard-preparation control remains.

This replaces the earlier path-directed folder copier and its automatic
preparation cleanup: a system-owned export choice avoids making unproven
provider-directory identity or rename guarantees. Automatic destination
read-back is not claimed; the user may select the exported file for a validated
restore preview. The former external copy path unpacked a second full local
restore preview of the provider partial. That optional extra extraction is
avoided by system handoff of the locally validated source. For the prior dense
synthetic 2.28 GB logical / 2.284 GB encoded fixture, the old check held both
the encoded chunk repository and the expanded tree, roughly 4.56 GB of
additional logical staging plus the 512 MiB admission reserve (not allocated
data). Whole-app peak and actual provider cache overhead are not thereby
established; Files itself may keep cached bytes on the iPhone.

The existing limits remain: 16 GiB expanded logical input, classic portable
ZIP below 4 GiB physical, and entry limits. A 20 GB app container is not
necessarily a 20 GB raw backup. Nothing here promises automatically freeing
that storage, supporting ZIP64, or running background uploads.

A future incremental, optionally encrypted provider backup needs a separately
opted-in repository protocol: commit a validated snapshot identity, stream
content-addressed chunks or bounded packs, record exact partial progress,
publish a verified manifest last, recover the same committed snapshot after
interruption, retain older snapshots, and test recovery-key restore after
reinstall. Do not send credentials or silently reuse local retention to delete
the only known copy. A platform/provider handoff does not provide a universal
remote-upload completion API. Native Files provider round-trip, quota/offline,
relaunch, representative retained-history and restore gates are required
before such an automatic external mode can be claimed.
