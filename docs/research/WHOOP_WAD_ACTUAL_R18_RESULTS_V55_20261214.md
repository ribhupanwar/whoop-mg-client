# V55 — actual R18 reference coverage and original WAD evidence boundary

Read the complete owner-run 4099-byte wad-r18-reference-v54.log (STRAP_WAD_R18_REFERENCE_V54). Owner command selected the 95D19041 diagnostic ZIP and December 12 vendor export; the report does not contain input hashes. This is a verified aggregate report, not a new independent archive read. V54 checks decoded history_sample JSON header/version/epoch consistency and field plausibility; it is not source-attributed raw-wire or conflict-qualified R21 evidence.

| Exact V54 label group | Reference intervals | Reference seconds | Stored and header-qualified R18 rows | Intervals with complete HR and motion row coverage |
| --- | ---: | ---: | ---: | ---: |
| running | 16 | 55166 | 0 | 0 |
| strength | 13 | 24767 | 0 | 0 |
| walking | 9 | 16740 | 0 | 0 |
| elliptical | 4 | 1828 | 0 | 0 |
| other_or_unmapped | 17 | 18714 | 9711 | 11 |
| Total | 59 | 117215 | 9711 | 11 |

All 9711 rows have plausible HR, dynamic acceleration, three gravity fields, step counter and raw cadence; zero unqualified JSON/header rows. Longest consecutive joint integer-second coverage 1481 seconds. Gait counts: unknown 7504; walk 2207; run 0; unavailable/other/missing 0. Counts are decoded rows, not independent sensor samples or authenticated device-attributed seconds. Unknown is not stationary. Raw cadence is not SPM. V54 exact-name mapping leaves 17 reference intervals in other_or_unmapped, 11 of which account for all the available rows. This does not establish the actual activity labels in that bucket, absence of all cycling or rowing workouts, or a gait-to-sport mapping. Do not silently relabel unknown or unmatched sessions. No sport accuracy, false-positive rate, detection timing, or model comparison has been measured.

## Cross-check and stop condition

V53 raw overlap: 21556 R21 occurrences in the selected recognized streams, zero acquisition-time overlap with the 59 positive vendor intervals. V51 stored overlap: 197 rows in reference span, all outside selected workouts. Distinct legacy SQLite schema guard remains correctly fail-closed. V54 coarse R18 attempt now establishes zero stored summary overlap for the four explicitly matched target groups. This is not an indication of missing data on every device or all backups. Do not re-run the same scans or use unmatched vendor sessions as independent labeled target examples. The parallel V54 source-aware R21 reconciliation is a separate data-integrity investigation, not a method for recovering original WAD or manufacturing missing motion samples. Actual label names for other_or_unmapped would require a new owner-local label census; they are not necessary to conclude that named target-group validation is presently unsupported.

Original-mechanism findings remain: hardware gait producer on the 50.41.1.0 reference; distinct sensor acquisition, contact and DSP paths; IPA sensor upload, result codecs and prepared-data request routes; two known exercise inference callers of the exact inspected CoreML selector. No verified general multi-sport prediction producer, precise automatic workout start/end rule or exclusive execution placement. Main executable scans do not cover every dynamic dispatch, extension/framework, downloaded model or custom/remote inference path.

Next discriminating original-mechanism evidence is a genuinely new labeled ordinary official-app observation with documented clock/sync state, optionally comparing separate comparable online and network-disabled trials while retaining Bluetooth (see WHOOP_WAD_EXECUTION_BOUNDARY_V54_20261214.md). This is optional owner choice, not performed or claimed here; no PC band connection. Network-dependent result delivery alone cannot prove exclusively remote inference. Alternatively a distinct original executable/model lead or independently qualified labeled retained sessions could reopen the research. No new training, production change, firmware/device operation, vendor requests, native CI or promotion. Keep #640 research draft; avoid presenting another generic scanner as recovered classifier progress.
