"""Offline structural checks of Add Activity candidates and workout decoders in two pinned IPAs.

Run with python -m tools.ipa_activity_candidate_trace FILE.ipa [FILE.ipa ...].
Checks are build-specific. Only the main executable is read. No app execution,
endpoint requests, vendor bytes or model data in output.
"""
import argparse
from dataclasses import dataclass
import hashlib
import json
import struct
import zipfile

from .ipa_activity_index import (BINARY, Image, SHA256, SIZE, UUID, adr_target,
                                 code_section, direct_branch_target,
                                 direct_conformance_candidates, u32)


@dataclass(frozen=True)
class Build:
    version: str
    size: int
    sha256: str
    uuid: str
    factory: int
    dispatch: int
    ivars: int
    selection: int
    edit_type: int
    activity_object: int
    preferences: int


BUILDS = (
    Build("5.80.2", 209853712,
          "a82e252bdf11d1ab45c106f26702d1292e301b3fb6ae82d37e15e9f7ce7871b9",
          "8841e6b8752e39d9a1106d1fd35a1b5e", 0x1063B5EF8, 0x10639A270,
          0x10B42C840, 0x106315F14, 0x10A3001E8, 0x10A30075C, 0x10A35A1C0),
    Build("5.83.0", SIZE, SHA256, UUID, 0x10734AE34, 0x10732EE00,
          0x10BBF7B50, 0x1072AA5A0, 0x10AA39D5C, 0x10AA3A2D0, 0x10AA42144),
)


def require(ok, description):
    if not ok:
        raise ValueError(description)


def address_pair(pc, first, second, reg, *, load=False):
    """Adjacent ADRP + ADD or ADRP + 64-bit unsigned LDR to same register."""
    require(0 <= reg < 31 and (first & 0x9F00001F) == (0x90000000 | reg),
            "Expected ADRP with matching destination")
    opcode = 0xF9400000 if load else 0x91000000
    require((second & 0xFFC003FF) == (opcode | (reg << 5) | reg),
            "Mismatched page consumer")
    return adr_target(first, pc) + ((second >> 10) & 4095) * (8 if load else 1)


class Trace:
    def __init__(self, image):
        self.image = image

    def at(self, va, length):
        p = self.image.locate(va, length)
        require(p is not None, f"Unmapped address {va:#x}")
        return p

    def word(self, va):
        return u32(self.image.data, self.at(va, 4))

    def insn(self, va):
        require(va % 4 == 0 and code_section(self.image, va), f"Expected code at {va:#x}")
        return self.word(va)

    def expect(self, va, word):
        require(self.insn(va) == word, f"Unexpected instruction at {va:#x}")

    def pair(self, va, reg, *, load=False):
        return address_pair(va, self.insn(va), self.insn(va + 4), reg, load=load)

    def branch(self, va, kind="B"):
        branch = direct_branch_target(self.insn(va), va)
        require(branch and branch[0] == kind and code_section(self.image, branch[1]),
                f"Missing {kind} in text at {va:#x}")
        return branch[1]

    def rel(self, va):
        target = self.image.relative(va)
        require(target is not None, f"Missing relative reference at {va:#x}")
        self.at(target, 1)
        return target

    def rebase(self, va):
        # Only local, untagged 64-bit offset rebases in these pinned images.
        raw, = struct.unpack_from("<Q", self.image.data, self.at(va, 8))
        offset = raw & ((1 << 36) - 1)
        require(raw >> 63 == 0 and (raw >> 36) & 0x7FFF == 0 and offset != 0,
                f"Unsupported chained pointer at {va:#x}")
        target = self.image.text_base + offset
        self.at(target, 1)
        return target

    def name(self, descriptor):
        result = self.image.identifier(self.rel(descriptor + 8))
        require(result, f"Unresolved descriptor {descriptor:#x}")
        return result

    def literal(self, va, expected):
        raw = expected.encode("ascii") + b"\0"
        p = self.at(va, len(raw))
        require(self.image.data[p:p+len(raw)] == raw, f"Unexpected literal at {va:#x}")

    def fields(self, descriptor):
        base = self.rel(descriptor + 16)
        stride, count = struct.unpack_from("<HI", self.image.data, self.at(base, 16) + 10)
        require(12 <= stride <= 128 and count <= 128, "Invalid reflection record bounds")
        self.at(base, 16 + count * stride)
        records = [base + 16 + i * stride for i in range(count)]
        names = [self.image.identifier(self.rel(rec + 8)) for rec in records]
        require(all(names) and len(set(names)) == len(names), "Invalid reflected fields")
        return dict(zip(names, records))

    def conformance(self, pair_pc, type_name, protocol):
        meta = self.pair(pair_pc, 8)
        witness = self.pair(pair_pc + 8, 9)
        desc = self.rebase(meta + 8)
        conf = self.rebase(witness)
        # Swift RelativeIndirectablePointer stores an indirect slot with bit 0 set.
        proto = self.rel(conf)
        if proto & 1:
            proto = self.rebase(proto - 1)
        require(self.name(desc) == type_name and self.rel(conf + 4) == desc
                and self.name(proto) == protocol and self.rel(conf + 8) == witness,
                f"Unexpected {protocol} conformance")
        return desc, witness


def check_service(t, factory):
    service, table = t.conformance(factory + 0x20, "RuntimePredicatedActivitiesService",
                                   "PredicatedActivitiesService")
    require(list(t.fields(service)) == ["apiInteractor", "cycleId", "featureFlag"],
            "Unexpected service fields")
    flag, flags = t.conformance(factory + 0x4C, "EditActivityFeatureFlags", "FeatureFlag")
    require(list(t.fields(flag))[4:5] == ["addWacActivities"], "Unexpected flag case")
    # Store service and flag metadata/witness pairs, case 4 and optional cycle ID.
    for offset, word in [(0x30, 0xA901A6C8), (0x5C, 0xA904A408), (0x60, 0x52800088),
                         (0x74, 0x3900C008), (0x7C, 0xF9001017), (0x80, 0x3900A014)]:
        t.expect(factory + offset, word)
    key = t.rebase(flags + 8)
    t.literal(t.pair(key + 0x54, 15), "ios-add-wac-activities")
    # Selector compares with 3 and 4, selects x15 for case 4 and returns that group for >2.
    for offset, word in [(0x60, 0x71000D3F), (0x68, 0x9A8F018C), (0x6C, 0x7100113F),
                         (0x74, 0x9A8CC16B), (0xB0, 0x7100093F), (0xB8, 0x9A8AC168)]:
        t.expect(key + offset, word)
    # Swift async protocol witness -> entry thunk -> continuation.
    entry = t.rel(t.rebase(table + 8))
    thunk = t.branch(entry + 0x40)
    body = t.pair(thunk + 4, 0)
    # Check feature witness slot +16, BLR, TBZ to empty result, cycle optional tag,
    # B.NE to request, cycle payload load, request argument store, indirect dispatch.
    for offset, word in [(0x30, 0xF9400AA8), (0x40, 0xD63F0100), (0x44, 0x360000A0),
                         (0x4C, 0x394062E8), (0x50, 0x7100051F), (0x54, 0x54000181),
                         (0x84, 0xF9400AF8), (0xB8, 0xF900AAD8), (0x12C, 0xD61F00E0)]:
        t.expect(body + offset, word)
    request = t.rebase(t.pair(body + 0xF0, 2) + 8)
    pattern = t.pair(body + 0xF8, 3)
    require(t.name(request) == "PredicatedActivitiesByCycleRequest" and
            t.rel(t.rebase(pattern) + 4) == request, "Unrelated request metadata")
    return {"service": hex(service), "feature_key_accessor": hex(key),
            "guarded_request": hex(body), "request_witness": hex(pattern)}


def check_consumer(t, build):
    call = build.dispatch
    service_slot = t.pair(call + 0x1C, 9, load=True)
    t.expect(call + 0x38, 0xF94006A8)  # first async requirement
    t.expect(call + 0x80, 0xD61F0040)  # br x2
    resume = t.pair(call + 0x54, 8)
    result = t.pair(resume + 0x3C, 0)
    model_slot = t.pair(result + 0x28, 11, load=True)
    for offset, slot, name in [(0, service_slot, "predicatedActivitiesService"),
                                (32, model_slot, "predicatedActivities")]:
        record = build.ivars + offset
        require(t.rebase(record) == slot and t.image.identifier(t.rebase(record + 8)) == name,
                "Dispatch and result must use their respective ivars")
    t.expect(result + 0x60, 0xB40002F3)  # cbz x19, skip event
    t.expect(result + 0x78, 0xF9400A73)  # ldr x19, [x19, #16]
    t.expect(result + 0xA0, 0xAA1303E0)  # mov x0, x19
    event = t.pair(t.branch(result + 0xB8) + 4, 0)
    t.literal(t.pair(event + 0x38, 8), "WAC Candidate Surfaced")
    tile = t.rebase(t.pair(build.selection + 0xD0, 3) + 8)
    require(t.name(tile) == "ActivityTileViewState", "Unexpected selection input")
    require(t.branch(build.selection + 0x6C, "BL") == t.rel(build.edit_type + 12),
            "Selection references different EditActivity metadata")
    t.literal(t.pair(build.selection + 0x2BC, 8), "EditDetailsView - Predicted activity selected: ")
    return {"result_handler": hex(result), "candidate_event": hex(event),
            "selection_handler": hex(build.selection)}


def check_fields(t, build):
    require(t.name(build.preferences) == "ActivityDetectionPreferences", "Unexpected preference DTO")
    preferences = t.fields(build.preferences)
    for key in ("auto_detect_workout", "auto_classify_workout"):
        t.literal(t.rel(preferences[key] + 4), "SbSg")  # Swift Bool?
    update = build.preferences + 0x40
    require(t.name(update) == "ActivityDetectionPreferencesUpdate", "Unexpected update DTO")
    fields = t.fields(update)
    require(list(fields) == ["autoDetectWorkout"], "Update DTO changed")
    t.literal(t.rel(fields["autoDetectWorkout"] + 4), "Sb")
    for desc, name in [(build.edit_type, "EditActivity"), (build.activity_object, "ActivityObject")]:
        require(t.name(desc) == name, f"Unexpected {name} owner")
        t.literal(t.rel(t.fields(desc)["fromPrediction"] + 4), "Sb")
    return {"preference_fields": list(preferences), "update_fields": list(fields),
            "prediction_marker": "EditActivity.fromPrediction, ActivityObject.fromPrediction"}


def import_pool(data):
    """For the two pinned Mach-O files, only uncompressed 4-byte import records."""
    pos = 32
    pieces = []
    # The Image constructor has validated load command bounds.
    for _ in range(u32(data, 16)):
        cmd, length = struct.unpack_from("<II", data, pos)
        if cmd == 0x80000034:  # LC_DYLD_CHAINED_FIXUPS
            require(length == 16, "Malformed chained fixups command")
            start, size = struct.unpack_from("<II", data, pos + 8)
            require(size >= 28 and start + size <= len(data), "Malformed chained fixups span")
            pieces.append(memoryview(data)[start:start + size])
        pos += length
    require(len(pieces) == 1, "Expected one chained fixups command")
    pool = pieces[0]
    version, starts, imports, names, count, kind, fmt = struct.unpack_from("<7I", pool)
    require((version, kind, fmt) == (0, 1, 0) and 28 <= starts < imports
            and imports + 4 * count <= names < len(pool), "Unsupported chained imports")
    return pool, imports, names, count


def matches_bind(pool_info, raw, expected):
    """Match a known Swift import by name, rejecting rebases, addends and invalid ordinals."""
    pool, imports, names, count = pool_info
    index = raw & 0xFFFFFF
    require(raw >> 63 == 1 and (raw >> 24) & 0x7FFFFFF == 0 and index < count,
            "Expected a zero-addend 64-bit bind")
    start = names + (u32(pool, imports + 4 * index) >> 9)
    name = expected.encode("ascii") + b"\0"
    require(start < len(pool), "Invalid import string offset")
    return pool[start:start + len(name)] == name


def verify_import_call(t, pool, call, symbol, *, kind="BL"):
    """Follow a call or tail branch and bounded veneers to a named ARM64 import."""
    branch = direct_branch_target(t.insn(call), call)
    require(kind in ("BL", "B") and branch and branch[0] == kind, "Unexpected branch")
    pc = branch[1]
    for _ in range(4):
        if any(seg == "__TEXT" and sec == "__stubs" and va <= pc <= va + size - 12
               and (pc - va) % 12 == 0 for seg, sec, va, size, _ in t.image.sections):
            slot = address_pair(pc, t.word(pc), t.word(pc + 4), 16, load=True)
            require(t.word(pc + 8) == 0xD61F0200, "Expected br x16")
            raw, = struct.unpack_from("<Q", t.image.data, t.at(slot, 8))
            require(matches_bind(pool, raw, symbol), "Unexpected import")
            return
        if t.insn(pc) == 0xAA1603F5:  # mov x21, x22 before the string decoder
            pc += 4
        branch = direct_branch_target(t.insn(pc), pc)
        require(branch and branch[0] == "B", "Unexpected import veneer")
        pc = branch[1]
    raise ValueError("No import stub in range")


def verify_decode_call(t, pool, call, symbol):
    verify_import_call(t, pool, call, "_$ss22KeyedDecodingContainerV" + symbol)


def verify_key(t, body, index, offset, workout):
    """Check the coding-key immediate in w8 and the key pointer passed in x0."""
    pc = body + offset
    t.expect(pc, 0x52800008 | (index << 5))
    if workout:
        helper = t.branch(pc + 4, "BL")
        if index == 23:
            t.expect(helper, 0x381BF3A8)
            t.expect(helper + 4, 0xD10107A0)
            t.expect(helper + 8, 0xD65F03C0)
            t.expect(pc + 8, 0xF9400661)
            t.expect(pc + 12, 0xAA1903F4)
            return pc + 16
        t.expect(helper, 0x39056268)
        t.expect(helper + 4, 0x91056260)
        t.expect(helper + 8, 0xF9400661 if index == 19 else 0xAA1803E1)
        t.expect(helper + 12, 0xAA1903F4)
        t.expect(helper + 16, 0xAA1603F5)
        t.expect(helper + 20, 0xD65F03C0)
        return pc + 8
    t.expect(pc + 4, 0x3813F3A8 if index == 4 else 0x39020268)
    t.expect(pc + 8, 0xD10307A0 if index == 4 else 0x91020260)
    t.expect(pc + 12, 0xAA1903E1)
    t.expect(pc + 16, 0xAA1A03F4)
    t.expect(pc + 20, 0xAA1C03F5 if index == 2 else 0xAA1703F5)
    return pc + 24


def check_decoders(t, version):
    """Resolve both Decodable witnesses, coding keys, reflected types and call sites."""
    workout, post = {"5.80.2": (0x10A20B3AC, 0x10A2961EC),
                     "5.83.0": (0x10A92205C, 0x10AA13B20)}[version]
    owners = {workout: "NewWorkoutDTO", post: "PostActivityData"}
    cases = {
        workout: [(3, "sportId", "SiSg", 0x1C4, "SiSgSim"),
                  (7, "activityId", "SuSg", 0x230, "SuSgSum"),
                  (19, "autoDetected", "SbSg", 0x424, "SbSgSbm"),
                  (23, "source", "SSSg", 0x4B8, "SSSgSSm")],
        post: [(2, "sportId", "Si", 0x19C, "S2im"),
               (3, "source", "SS", 0x1C4, "S2Sm"),
               (4, "gpsEnabled", "Sb", 0x240, "S2bm")],
    }
    pool = import_pool(t.image.data)
    results = {}

    def imported(slot, expected):
        raw, = struct.unpack_from("<Q", t.image.data, t.at(int(slot, 16), 8))
        return matches_bind(pool, raw, expected)

    for row in direct_conformance_candidates(t.image, owners)["candidates"]:
        if not row["protocol_reference_indirect"] or not imported(row["protocol_reference_va"], "_$sSeMp"):
            continue
        desc = int(row["type_descriptor_va"], 16)
        name = t.name(desc)
        require(name == owners[desc] and name not in results and len(row["witnesses"]) == 1,
                "Unexpected Decodable owner or conformance")
        witness = row["witnesses"][0]
        require(witness["requirement_reference_indirect"] and imported(
            witness["requirement_reference_va"], "_$sSe4fromxs7Decoder_p_tKcfCTq"),
            "Unexpected Decodable requirement")
        entry = int(witness["executable_candidate_va"], 16)
        body = t.branch(entry + (28 if desc == workout else 24), "BL")
        keys = t.rebase(t.pair(body + (0x7C if desc == workout else 0x90), 0) + 8)
        context = t.rel(keys + 4)
        require(t.name(keys) == "CodingKeys" and t.word(context) & 31 == 2
                and t.rel(context + 4) == desc, "Coding keys from the wrong owner")
        labels, fields = list(t.fields(keys)), t.fields(desc)
        calls = {}
        for index, label, field_type, offset, suffix in cases[desc]:
            require(labels[index:index+1] == [label] and label in fields, "Coding key mismatch")
            t.literal(t.rel(fields[label] + 4), field_type)
            call = verify_key(t, body, index, offset, desc == workout)
            prefix = "15decodeIfPresent" if desc == workout else "6decode"
            verify_decode_call(t, pool, call, prefix + "_6forKey" + suffix + "_xtKF")
            calls[label] = hex(call)
        results[name] = {"witness": hex(entry), "decoder": hex(body), "calls": calls}
    require(set(results) == set(owners.values()), "Missing workout decoder")
    return results


def pinned_trace(path):
    with zipfile.ZipFile(path) as z:
        entries = [i for i in z.infolist() if i.filename == BINARY]
        require(len(entries) == 1, "Expected exactly one main executable")
        builds = [b for b in BUILDS if b.size == entries[0].file_size]
        require(len(builds) == 1, "Unexpected executable size")
        build = builds[0]
        data = z.read(entries[0])
    require(hashlib.sha256(data).hexdigest() == build.sha256, "Executable hash mismatch")
    image = Image(data)
    require(image.uuid == build.uuid and image.cryptid == 0, "Unexpected image identity")
    return Trace(image), build


def audit(path):
    t, build = pinned_trace(path)
    return {"version": build.version, "program_sha256": build.sha256,
            **check_service(t, build.factory), **check_consumer(t, build),
            **check_fields(t, build), "decoders": check_decoders(t, build.version),
            "runtime_observed": False,
            "automatic_sport_assignment_verified": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipas", nargs="+")
    print(json.dumps([audit(path) for path in parser.parse_args().ipas], indent=2))
