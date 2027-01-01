# Batched IPA packet consumer lookup

The 50.41.1.0 firmware store candidates for R19/R24/R28 have been rejected; R25 returned no recognized store candidate. Exact-name queries against the pinned WHOOP 5.83.0 Ghidra analysis for ProcessedStepsData, ProcessedStepsDataPacket, ResearchPacket, SpectrumInformationPacket, SpectrumInformationPacket.init and SIPPacket returned name_not_indexed. The complete 84692-byte activity index contains no matching packet terms. This is an indexing limitation, not evidence of absent decoders.

Run tools/ghidra/StrapPacketIndex5830.java once from Script Manager on the already analyzed, hash-matched WHOOP main binary. It reuses the repository's bounded, read-only symbol/string and two-hop reference indexing implementation with 18 fixed packet search labels. The report is C:/STRAP-MCP/diagnostics/ipa-packet-index-5830.log (create-new only). No binary bytes, code, arbitrary strings or account data are exported. The labels are hypotheses, not verified type names. Inspect completion and cap flags and verify executable references before making any wire-layout claim.

No Ghidra runtime execution or Java compilation of the adapted script has been performed here. No new serializer, physical frame, production change or band action. The bridge exposes exact queries but not arbitrary script execution.
