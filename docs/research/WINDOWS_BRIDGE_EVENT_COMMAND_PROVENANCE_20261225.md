# Windows bridge: archive event provenance and command correlation

Base: d32283104a2afe3cc273e3844c0543311fa85680. Independent clean overlay,
no inherited native or other draft changes. Primary research reference:
[ha-whoop-ble v0.3.2](https://github.com/ciaran-png/ha-whoop-ble/releases/tag/v0.3.2),
[commit d55f5d5cabedd6e879cab110ba4fd0d98881e949](https://github.com/ciaran-png/ha-whoop-ble/commit/d55f5d5cabedd6e879cab110ba4fd0d98881e949),
2026-12-24. Its published WHOOP 5.0/ESPHome evidence motivates synthetic
41-count-window, 40 ordered token, interleaved live data and archived
event-copy challenges. MG was not tested there. No upstream capture,
identifier, source code or weaker ACK policy was imported.

## Confirmed defects on actual Python bridge

1. **Stored events rewound live state.** In main the Type48 event handler
   applied wrist/charging changes and invoked the live callback regardless
   of characteristic. Actual synthetic source witness: archived
   EID10 changes current wrist from true to false; archived EID7 changes
   charging from false to true; five stored copies produced five event
   callbacks. Existing R22State restored wrist/charging in its research
   subclass, but did not independently fence the observer.
2. **Stale nonzero command reply falsely completed a new request.** Main's
   fallback documentation allows only origin sequence zero with a single
   same-op waiter, yet the actual implementation matched all unmatched
   origins. Cancel opcode 0x43 seq18, expect seq19, deliver origin18; actual
   new waiter settled with stale success. In a separate hardware-free
   real send_command_and_await_ack test, a stale GET_DATA_RANGE reply
   returned success rather than the expected timeout.

## Narrow correction

Only a notification on the event characteristic can apply a Type48
wrist/charging transition or invoke the existing live event observer.
DATA-route copies stay in original raw and decoded logs (the existing
record kind is unchanged); their source is annotated and an optional
separate archive observer is available. Other characteristics are
diagnostic/unqualified, never live-event authorities. Current Windows
bridge capture constructs a state for the connected capture and binds
notification callbacks to the subscribed characteristic. This does not
assert physical peer authentication or cross-reconnect timestamp safety.

Restrict the existing unmatched-response fallback to the documented
origin-zero compatibility case. Exact correlation including wrap to zero
takes priority; two unmatched same-op waiters stay ambiguous, PENDING
remains nonterminal, stale nonzero cannot settle future. Stale raw ACK
observations remain available for diagnostics. This does not claim
unsolicited diagnostic field freshness or physical firmware proof of
the zero-origin fallback; no new wire assumption, alarm operation,
firmware command, ACK/trim change, or physiological algorithm change.

## Actual tests

Before: archive rewind test failed; two of three command correlation
tests failed (including fake actual transport timeout control).
After: locally constructed 41 matched-count windows with separate live
and stored event notifications and distinct same-second archival event
bytes; an ordered 40-token, 120-frame SQLite research backup with exact
readback and explicit trim_authorized=false; duplicate, unknown and
incomplete scope rejection; actual CRC-reassembled Windows event route
and raw/decoded retention; current vs stale command responses, bounded
mock timeout, exact zero sequence and existing ambiguous-zero behavior.

The initial held validation passed 2,123 Python tests. Exact clean main
overlay: focused 51/51 in 1.583 seconds; complete Python suite 2,123
tests in 120.361 seconds, OK (12 skipped, 6 expected failures, zero
unexpected); algorithm-freeze guard 16 protected regression tests
present; git diff --check clean. Additional native
test-only proposals stay in a separate held workspace, not this branch.
No physical BLE operation, raw third-party data, or native test claim.
