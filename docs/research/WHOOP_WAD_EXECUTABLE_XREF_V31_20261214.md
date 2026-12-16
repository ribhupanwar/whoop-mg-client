# WAD V31 — executable reference census independent of Ghidra's index

Prior WAD sensor-cloud boundary findings: WHOOP_WAD_SENSOR_CLOUD_BOUNDARY_20261214.md. Cross-check of #627 at ffb2773a2fa349a01723c230a9ddcbf14fb42b5c and #639 at f04223580533848dc137dae1f21ec79198db038b confirms the prior R28 writer match was a false halfword boundary and the R24 match was countdown state. No new qualified R24/R28 serializer or automatic workout event. The public WHOOP activity-recognition patent describes segment classification, not proof of current implementation.

STRAP-PC Ghidra readiness verified. Fresh xref requests for SIP upload request descriptor 0x10a985024, SIP string 0x109e84190 and sensor envelope descriptor 0x10a976d78 failed; these failures do not mean zero executable references. The known hardware event tables contain no established dedicated workout start/stop event; unknown events are not declared absent.

New read-only Node scanner requires the exact extracted WHOOP 5.83.0 executable size and SHA-256. Parses ARM64 Mach-O text and LC_FUNCTION_STARTS, scans aligned text positions for direct ADR, adjacent same-linker-span ADRP/ADD and B/BL candidates to 13 fixed WAD-related metadata/transport/accessor addresses. Reports total matches, capped address-only evidence and enclosing linker spans. No raw code bytes, account data, model weights, network requests or executable modifications. Does not reconstruct control flow, indirect dispatch, nonadjacent arithmetic or prove runtime upload/response.

Eight synthetic fixture groups executed in JavaScript using the same selfTest function serialized into the module: page addressing, negative ADR, BL/B, register mismatch, cross-span rejection, shifted ADD, capped counts and duplicate targets, malformed inputs, synthetic Mach-O and malformed ULEB128 termination. Node CLI, full pinned executable scan and repository CI not executed here; scoped bridge does not expose executable bytes or arbitrary local execution.

Run on the authorized local extracted executable, not the band:

    node tools/research/wad_ipa_xrefs.cjs --self-test
    node tools/research/wad_ipa_xrefs.cjs PATH_TO_EXTRACTED_WHOOP_EXECUTABLE

Review returned entry candidates in Ghidra. Keep result decode, transport and processing paths separate. Original workout type/start/end producer unresolved. No classifier, BLE or physiological algorithm change.
