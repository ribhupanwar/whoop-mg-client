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
