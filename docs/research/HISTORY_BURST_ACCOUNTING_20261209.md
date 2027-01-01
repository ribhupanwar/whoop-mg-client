# Historical burst accounting regression — 2026-12-09

User-reported build 221d688 stopped after 45 saved historical records and
reported "Unvalidated burst (missing 53 packet(s), unique=0); trim ACK withheld".

Private diagnostics analyzed locally (no user captures or identifiers committed):

- 771 complete START/END windows across 82 same-day capture files: all 771
  declared totals equal the number of data-characteristic 0x2F, 0x30 and 0x32
  frames; all 771 have distinct complete inner packets within each window.
- 12 stuck drains repeat the same ordered 45 V18 + 8 console-log frame payloads.
  Independent reassembly of the original notification bytes validated all 53
  CRC-16 headers and CRC-32 payloads per stuck burst, with no dropped bytes in
  those windows.
- The legacy validator counts only 0x2F: it falsely reports a deficit of 8,
  withholds ACK, receives repeated END markers with no new payload, then falsely
  reports 53 missing. This blocks subsequent historical offload.
- Type 0x30 on the data characteristic belongs to historical transport counts;
  Type 0x30 on the separate events characteristic does not. Live HR, command
  responses and metadata markers are excluded. These findings are scoped to
  captured Gen5 traffic; other firmware/unknown routes require new evidence.

Fix: independently account for distinct CRC-validated transport frames inside
explicit data-route START/END boundaries. Reject missing, overcounted, duplicate,
corrupt, interrupted and unscoped bursts. Preserve the deficit across repeated
END-only retries. Existing raw capture fsync, SQLite commit, revision evidence,
generation/writer checks and trim ACK ordering remain unchanged. The only
production scope is BLE/history transfer; no formulas or UI changes.

The manifest reports 1,442,169 SQLite history rows; full SQLite extraction from
the supplied ZIP encountered EOF in this environment, so its actual contents
and the manifest hash are NOT claimed verified here. Native tests and a real
band retry are required. Regression fixtures are synthetic and contain no
private captures or biometric history.
