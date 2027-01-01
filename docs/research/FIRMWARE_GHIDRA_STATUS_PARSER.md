# STRAP-PC 1.4.0 firmware status framing

The installed Windows MCP bridge is outside this repository's scoped write
surface. Its firmware status command returned query_failed with returncode 0
even though Ghidra 12.2 emitted complete STRAP_FW records inside its INFO
logger prefix and (GhidraScript) suffix. The companion parser in
tools/firmware_ghidra_status.py is a read-only implementation for the bridge
maintainer to import at the status-query boundary, using the actual process
return code, complete stdout and independently pinned firmware digest.
It does not modify the installed bridge, execute Ghidra, or parse function
decompilations or xrefs. Do not treat truncated diagnostic output as complete.

Example integration at the status boundary (adapt to the local bridge's
actual source, which was not exposed):

    result = parse_status(completed.stdout,
                          returncode=completed.returncode,
                          expected_sha256=pinned_image_sha256)

Keep the existing busy/timeout/permission checks and error handling.
An invalid frame raises ValueError; preserve query_failed in that case.

Regression: python -m unittest tests.test_firmware_ghidra_status

The observed image SHA-256 and function count are test fixtures, not trust
roots. Both vector address candidates tested in the 13 December session
landed on implausible reset/exception instructions; the runtime mapping is
unverified. The installed firmware function/xref calls returned busy.
No packet-field semantics, firmware URLs, download authority, production
decoder changes, or authorization to install have been established.

## Xref follow-up

A complete refs query later returned query_failed despite exit 0 and two
Ghidra UNCONDITIONAL_CALL records. The project opened by this query is
Maverick 50.41.1.0, not the owner's restored 50.44.1.0 firmware. The
companion parse_references function in tools/firmware_ghidra_refs.py
accepts only complete hash-matched frames bound to the queried address;
it identifies addresses as Ghidra import addresses, not runtime addresses.
Use the actual process stdout and pinned digest. Keep raw pointer candidates
separate. The function-query diagnostic was truncated, so no function
output parser or serializer mapping is asserted.

Local exact-file regression: python -m unittest tests.test_firmware_ghidra_status tests.test_firmware_ghidra_refs
