# Static sensor reference probe (2026-12-13)

Pinned image: 50.41.1.0 expanded image, SHA-256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80,
1734960 bytes. Static mapped base 0x49000. Current band firmware differs.

## Evidence recovered
- File 0x69830 calls the noise-model routine 0x697d0 and divides a second internal field by its result. File 0xac148 calls 0xacec0, whose instruction is VSQRT.F32. File 0x5f9d0 adds the float32 epsilon at 0x5f9ec, calls 0xac018 and multiplies by 20. The latter calls 0xac574; constants at 0xac61c..0xac627 are approximately 1/ln(10) and a two-part log10(2). This corroborates a base-10 logarithm, not natural logarithm.
- File 0x697d0 indexes the six-group, four-float coefficient table through absolute pointer 0x154330 at 0x69828. Under the static translation the table is at file 0x10b330. One complete row, group 1, was read: 375a1a93, 38f59395, 3827c5ac, 3f800000. The noise constant word at file 0x6982c is 2ab46399. Other rows have unread bytes in the Thumb instruction reader; do not extrapolate them.
- The new tools/firmware_psnr_math.py reference uses double precision, does not emulate binary32 FMA/truncation, and only accepts the fully observed group 1. Five synthetic tests executed successfully; repository source/test blobs match the executed copies.
- File 0x985bc allocates an internal message and writes the numeric event ID from its third argument to the message's first halfword. File 0x9830c reads the ID and selects subscribers via a runtime bitset and indirect virtual calls. The registration routine 0x983d4 sets a subscriber bit; Thumb instructions 0x4ae60..0x4ae64 register event 7. This establishes a subscriber lead, not the final handler, serializer, or BLE packet number. The corresponding runtime subscriber table is not resolved.

## New probe
tools/firmware_sensor_reference_probe.py reads only the exact pinned expanded image,
reports all six coefficient rows as raw words and finite floats, scans aligned
Thumb-2 immediate forms for accesses to output offsets 0x448..0x44c,
and searches PC-relative literal-load encodings and aligned pointer words for
0x10091ce0 and 0x154330. This is a bounded candidate scan, not a disassembler.
It can match data or overlapping instructions and miss other encodings,
adjusted bases, computed addresses, indirect references, and runtime-generated
values. The report explicitly retains false runtime, authenticity,
installation and sensor-wire validation flags. No firmware or project writes,
no BLE commands, no new physiological validity or acceptance rules.

Five isolated tests passed for exact table bits, known instruction encodings,
literal addressing, candidate caps and rejection of wrong images. Repository
blobs match tested files. Actual execution against the owner-PC image remains
pending. Use existing Ghidra function boundaries and executable references to
verify candidates before any production change.
