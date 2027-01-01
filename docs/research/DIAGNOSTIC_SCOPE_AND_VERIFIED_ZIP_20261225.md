# Date-scoped diagnostics and verified manual ZIP publication

## User-facing behavior

Both diagnostic entry points default to the last seven local calendar days (today
plus six previous dates). Last 24 hours, inclusive custom From/To dates, and
explicit Full history are available. Full backups remain separate and unfiltered.

Range membership is half-open UTC Unix time [start, end), with the next local
calendar midnight as the inclusive To date's end. Rolling 24 hours is elapsed
time, not a calendar day. SQLite retains its integer ceiling endpoints to
select whole Unix-second rows; BLE log membership uses the exact fractional
start and end-exclusive instants, also recorded in the scope receipt.
Day intervals use the calendar's actual first and
end instants, including midnight-skipping DST transitions. Per-day summaries preserve their already-published
wake-date/day attribution; rolling intervals do not claim a partial calendar
day's whole metrics. No score is recomputed.

## Scope and privacy

The scoped history file is a **diagnostic projection**, not a restorable SQLite
backup. The strict restore validator refuses any scope-marked manifest even if
its purpose is edited to say full backup. Its fresh tables contain committed timestamp-keyed rows only, including
raw V18, live RR, raw revisions and conflicts, sequence evidence, IMU/firmware
summaries and stress minutes. A read-only attached source and pinned transaction
avoid copying a multi-year database into an output file and then deleting
unwanted pages. No source rows or archive metadata are modified.

Opaque or mixed-duration caches cannot be safely selected by timestamp. They
are omitted and named in the manifest's scoped receipt. Raw capture files have
relative elapsed ticks and may contain sensor records acquired long before the
file's creation time. We deliberately do **not** cut their chunks by modification
date, manufacture a complete replay, or silently share out-of-range history.
Share the existing complete incident capture separately or explicitly select Full
history when such evidence is needed. BLE text logs are filtered by recorded
receipt timestamp from both rotated and current files; untimed or incomplete
lines are counted and omitted. Raw sensor records and BLE log text can still identify devices;
paired identity in the summary may be withheld. In particular, an anonymized
summary may contain a hardware model number but not an advertised or preferred
device display-name fallback. Export locally and share only
with trusted recipients.

## Backup safety

The previous ZIP writer returned a final filename after adding entries, even when
the ZIP's entries exceeded restore admission limits. Manual backups now use the
same entry count, 1,000,000,000-byte per-entry, and 16-GiB absolute expanded-size
limits as the existing strict restorer, including its file-path allowlist. This does not guarantee free disk space
on a future destination. Larger full exports require the existing automatic
chunked snapshot workflow; restore restrictions are not weakened.

A ZIP is written to a uniquely named unpublished sibling, reopened, verified
entry-by-entry against the manifest (byte counts and streamed SHA-256), and only
then moved to the final filename. Cancellation or failure removes only the
unpublished output, not existing backups or raw data. The automatic chunked
packager and older backup format remain unchanged.
