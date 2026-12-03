"""Offline-first Decoder V2 research assistant.

Only summarized packet statistics are sent to an explicitly configured local
Ollama endpoint. No automatic internet access, BLE writes, code edits or merges.
The model response is untrusted research text, never a decoder verdict.
"""
from __future__ import annotations

import json
import math
import urllib.request
from collections import Counter
from dataclasses import dataclass
from typing import Iterable

from whoop.accuracy.decoder_v2_shadow import DecodeEvidence, Verdict, inspect_wire


@dataclass(frozen=True)
class BatchReport:
    total: int
    verdicts: dict[str, int]
    revisions: dict[str, int]
    unknown_offset_variability: dict[str, int]
    invalid: int

    def to_dict(self) -> dict:
        return {
            "total": self.total, "verdicts": self.verdicts,
            "revisions": self.revisions,
            "unknown_offset_variability": self.unknown_offset_variability,
            "invalid": self.invalid,
        }


def analyze_batch(wires: Iterable[bytes], firmware: str | None = None,
                  max_frames: int = 10000) -> BatchReport:
    if not 1 <= max_frames <= 100000:
        raise ValueError("invalid max_frames")
    verdicts: Counter[str] = Counter()
    revisions: Counter[str] = Counter()
    unknown: list[bytes] = []
    total = 0
    for wire in wires:
        total += 1
        if total > max_frames:
            raise ValueError("batch exceeds limit")
        evidence = inspect_wire(wire, firmware)
        verdicts[evidence.verdict.value] += 1
        revisions[str(evidence.revision) if evidence.revision is not None else "unknown"] += 1
        if evidence.verdict in (Verdict.KNOWN_ENVELOPE, Verdict.EXPERIMENTAL):
            unknown.append(evidence.inner)
    # Count varying byte positions only within identical-length unknown records.
    by_length: dict[int, list[bytes]] = {}
    for packet in unknown:
        by_length.setdefault(len(packet), []).append(packet)
    variability: dict[str, int] = {}
    for length, packets in by_length.items():
        if len(packets) < 2:
            continue
        for offset in range(length):
            distinct = len({packet[offset] for packet in packets})
            if distinct > 1:
                variability[f"{length}:{offset}"] = distinct
    return BatchReport(total, dict(verdicts), dict(revisions), variability,
                       verdicts[Verdict.INVALID.value])


def ask_local_ollama(report: BatchReport, *, model: str,
                     endpoint: str = "http://127.0.0.1:11434",
                     timeout_seconds: float = 45) -> str:
    """Explicit opt-in; localhost only. Never transmits raw packet contents."""
    from urllib.parse import urlparse
    url = urlparse(endpoint)
    if url.scheme != "http" or url.hostname not in ("127.0.0.1", "localhost") or url.username or url.password or url.query or url.fragment or url.path not in ("", "/"):
        raise ValueError("Ollama endpoint must be local HTTP")
    if not model or len(model) > 128 or not math.isfinite(timeout_seconds) or not 0 < timeout_seconds <= 120:
        raise ValueError("invalid local model or timeout")
    prompt = ("You are a protocol research assistant. This is untrusted, aggregated "
              "byte evidence, not a specification. Identify testable hypotheses, "
              "alternative explanations and hardware captures needed. Never claim "
              "physiological field meanings without paired validation. No code "
              "execution or autonomous fixes.\\n" + json.dumps(report.to_dict(), sort_keys=True))
    body = json.dumps({"model": model, "prompt": prompt, "stream": False}).encode()
    req = urllib.request.Request(endpoint.rstrip("/") + "/api/generate", data=body,
                                 headers={"Content-Type": "application/json"}, method="POST")
    with urllib.request.urlopen(req, timeout=timeout_seconds) as response:
        if response.status != 200:
            raise RuntimeError("local model request failed")
        result = json.loads(response.read(2_000_000))
    return str(result.get("response", ""))
