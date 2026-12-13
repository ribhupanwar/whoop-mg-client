"""Raw R18 byte-74 writer compatibility, not clinical oxygen validation."""


def classify_v18_oxygen_writer(raw: int | None) -> str:
    """The pinned writer may emit 98 without computing an optical ratio.

    Preserve that ambiguity. The diagnostic mask represents known writer
    bits, not proven physical causes. Other values remain opaque.
    """
    if raw is None:
        return "missing"
    if type(raw) is not int or not 0 <= raw <= 255:
        return "opaque"
    if raw == 0:
        return "unavailable"
    if 1 <= raw <= 3:
        return "rangeDiagnostic"
    if raw == 98:
        return "ambiguous98"
    if 70 <= raw <= 100:
        return "numericCandidate"
    return "diagnosticMask" if raw & ~0xBC == 0 else "opaque"


def v18_oxygen_writer_flags(raw: int | None) -> tuple[str, ...]:
    """Count raw mask bits and a pinned-writer inconsistency, never reject.

    The 50.41.1.0 reference clears 0x08 when 0x04 is set. Other firmware
    and opaque values are not assigned physical fault names by this check.
    """
    if classify_v18_oxygen_writer(raw) != "diagnosticMask" or raw is None:
        return ()
    flags = tuple(f"bit{bit:02x}" for bit in (0x04, 0x08, 0x10, 0x20, 0x80) if raw & bit)
    return flags + (("referenceInconsistent0408",) if raw & 0x0C == 0x0C else ())
