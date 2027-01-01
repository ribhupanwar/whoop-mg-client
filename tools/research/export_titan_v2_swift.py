"""Generate `ios/Strap/Analysis/TitanV2DefaultBundles.swift` from `whoop/titan_v2_bundle.json`.

Splits the compact validated JSON into small Swift string segments so Swift 5.9 compiles
in <0.2s with zero expression type-checker blowup and zero Bundle path resolution issues.
"""

from __future__ import annotations

import hashlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IN_JSON = ROOT / "whoop" / "titan_v2_bundle.json"
OUT_SWIFT = ROOT / "ios" / "Strap" / "Analysis" / "TitanV2DefaultBundles.swift"


def main() -> None:
    raw = IN_JSON.read_text(encoding="utf-8")
    digest = hashlib.sha256(raw.encode("utf-8")).hexdigest()
    # Chunk into ~65 KB raw strings concatenated in Swift via array joined()
    chunk_size = 65536
    chunks = [raw[i : i + chunk_size] for i in range(0, len(raw), chunk_size)]

    lines = [
        "import Foundation",
        "",
        "/// Auto-generated compact TITAN V2 JSON forest + Mahalanobis OOD bundle.",
        "/// Exact parity with `whoop/titan_v2_bundle.json` (SHA-256: " + digest + ").",
        "enum TitanV2DefaultBundles {",
        f'    static let bundleSHA256 = "{digest}"',
    ]
    for idx, ch in enumerate(chunks):
        # Use raw string delimiter #"..."#; raw JSON from json.dumps contains no `"#` or backslash issues except none in numbers/keys
        # Double-check delimiter safety
        if '"#' in ch or '#"' in ch:
            delim = "##"
        else:
            delim = "#"
        lines.append(f'    private static let part{idx}: String = {delim}"{ch}"{delim}')

    joined_parts = ", ".join(f"part{idx}" for idx in range(len(chunks)))
    lines.extend([
        "",
        "    static let decoded: TitanV2Bundle? = {",
        f"        let json = [{joined_parts}].joined()",
        "        guard let data = json.data(using: .utf8) else { return nil }",
        "        return try? JSONDecoder().decode(TitanV2Bundle.self, from: data)",
        "    }()",
        "}",
        "",
    ])
    OUT_SWIFT.write_text("\n".join(lines), encoding="utf-8")
    print(f"Wrote {OUT_SWIFT} ({len(chunks)} chunks, {OUT_SWIFT.stat().st_size / 1024:.1f} KB, sha256={digest})")


if __name__ == "__main__":
    main()
