import json, sys, os, tempfile
sys.path.insert(0,".")
from tools.capture_reader import read_capture
from whoop.framing import FrameReassembler, build_frame

def test_legacy_frame_dict():
    inner=bytes([0x2F,18,128]) + b'\x00'*109
    frame=build_frame(inner)
    rows=[{"type":"frame","frame":{"packet_type":0x2F,"inner":frame.hex()}}]
    fd,path=tempfile.mkstemp(suffix=".jsonl")
    with os.fdopen(fd,"w") as f:
        for r in rows: f.write(json.dumps(r)+"\n")
    objs=list(read_capture(path))
    assert len(objs)==1
    reassembler=FrameReassembler()
    frames=[]
    for obj in objs:
        fd_obj=obj.get("frame")
        if isinstance(fd_obj,dict) and "inner" in fd_obj:
            frames.extend(reassembler.feed(bytes.fromhex(fd_obj["inner"])))
    assert len(frames)==1
    os.remove(path)

def test_windows_bridge_chunk():
    inner=bytes([0x2F,18,128]) + b'\x00'*109
    frame=build_frame(inner)
    rows=[{"type":"chunk","chunk":frame.hex()}]
    fd,path=tempfile.mkstemp(suffix=".jsonl")
    with os.fdopen(fd,"w") as f:
        for r in rows: f.write(json.dumps(r)+"\n")
    objs=list(read_capture(path))
    reassembler=FrameReassembler()
    frames=[]
    for obj in objs:
        if obj.get("type")=="chunk":
            frames.extend(reassembler.feed(bytes.fromhex(obj["chunk"])))
    assert len(frames)==1
    os.remove(path)

def test_interleaved_chars_separate_reassemblers():
    """Per-characteristic reassembly: each characteristic needs its own reassembler."""
    from whoop.framing import build_frame
    inner1=bytes([0x2F,18,128]) + b'\x01'*109
    inner2=bytes([0x2F,18,128]) + b'\x02'*109
    f1=build_frame(inner1); f2=build_frame(inner2)
    chunks1=[f1[i:i+20] for i in range(0,len(f1),20)]
    chunks2=[f2[i:i+20] for i in range(0,len(f2),20)]
    r1=FrameReassembler(); r2=FrameReassembler()
    out1=[]; out2=[]
    for i in range(max(len(chunks1),len(chunks2))):
        if i<len(chunks1): out1.extend(r1.feed(chunks1[i]))
        if i<len(chunks2): out2.extend(r2.feed(chunks2[i]))
    assert len(out1)==1 and len(out2)==1

def test_corrupt_crc():
    inner=bytes([0x2F,18,128]) + b'\x00'*109
    frame=bytearray(build_frame(inner))
    frame[-1]^=0xFF
    r=FrameReassembler()
    out=r.feed(bytes(frame))
    assert len(out)==0
    assert r.bad_frames==1

def test_duplicate_chunk_reemits():
    """Duplicate chunk = duplicate frame (no dedup at framing layer)."""
    inner=bytes([0x2F,18,128]) + b'\x00'*109
    frame=build_frame(inner)
    r=FrameReassembler()
    out1=r.feed(frame)
    out2=r.feed(frame)
    assert len(out1)==1
    assert len(out2)==1  # duplicate re-emits
