"""Unified reader for session.py and Windows Bridge JSONL captures."""
import json
from typing import Iterator, Dict, Any

def read_capture(path: str) -> Iterator[Dict[str, Any]]:
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            yield obj
