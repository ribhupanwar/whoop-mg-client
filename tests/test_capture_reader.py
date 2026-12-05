import json, tempfile, os
from tools.capture_reader import read_capture

def test_both_formats():
    data = [
        {"type": "marker", "marker": "session_start"},
        {"type": "chunk", "chunk": "aa0104000100000000000000"},
    ]
    fd, path = tempfile.mkstemp(suffix=".jsonl")
    with os.fdopen(fd, "w") as f:
        for d in data:
            f.write(json.dumps(d) + "\n")
    rows = list(read_capture(path))
    assert len(rows) == 2
    os.remove(path)
