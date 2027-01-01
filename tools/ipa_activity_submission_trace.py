"""Trace two distinct workout submissions and the typed result in pinned iOS images.

Run python -m tools.ipa_activity_submission_trace FILE.ipa [FILE.ipa ...].
Local static checks only. No account data, requests, app execution or model exports.
"""
import argparse
from dataclasses import dataclass
import json

from .ipa_activity_candidate_trace import (
    address_pair, import_pool, pinned_trace, require, verify_import_call,
)
from .ipa_activity_cycle_trace import (
    ENTRIES, array_element, check_bind, check_layout, checks, decodable, field_type, symbolic,
)
from .ipa_activity_index import direct_branch_target


@dataclass(frozen=True)
class Anchors:
    detected_send: int
    named_resume: int
    selector_record: int
    activity_loop: int
    cycle_class: int


ANCHORS = {
    "5.80.2": Anchors(0x10728C23C, 0x1001756D0, 0x1090E4FE0, 0x100157F4C, 0x10B4E7D18),
    "5.83.0": Anchors(0x107EE9A8C, 0x1000F32B8, 0x109756CE8, 0x1001DA7C4, 0x10BC9DFB8),
}
DETECTED = "/activities-service/v1/user-state/workout"
EXPLICIT = "/activities-service/v2/activities"
BODY = ["during", "type", "source", "gpsEnabled"]
PARAMS = ["during", "timezone", "source", "type", "sourceId", "scoreState"]
ACTIVITY = ["id", "cycleId", "userId", "version", "during", "timezone", "timezoneOffset",
            "source", "scoreState", "type", "sourceId"]
ENCODE = "_$s10Foundation11JSONEncoderC6encodeyAA4DataVxKSERzlFTj"
SET_BODY = "_$s10Foundation10URLRequestV8httpBodyAA4DataVSgvs"
SET_METHOD = "_$s10Foundation10URLRequestV10httpMethodSSSgvs"
STRING_BRIDGE = "_$sSS10FoundationE36_unconditionallyBridgeFromObjectiveCySSSo8NSStringCSgFZ"
OPTIONAL_STRING = "_$ss22KeyedDecodingContainerV15decodeIfPresent_6forKeySSSgSSm_xtKF"


def inline_eight(words):
    """Decode a narrowly defined Swift small string built in x8 and x9."""
    require(len(words) == 5, "Missing string instructions")
    value = bytearray()
    for lane, op in enumerate(words[:4]):
        expected = (0xD2800008 if lane == 0 else 0xF2800008) | (lane << 21)
        require(op & 0xFFE0001F == expected, "Wrong destination, lane or move")
        value.extend(((op >> 5) & 0xFFFF).to_bytes(2, "little"))
    require(words[4] == 0xD2FD0009 and value.isascii(), "Expected eight ASCII bytes")
    return value.decode("ascii")


def fields(t, desc, expected):
    require(list(t.fields(desc)) == expected and t.word(desc + 20) == len(expected)
            and t.word(desc + 24) == 2, "Unexpected field order or offset vector")


def keys(t, meta, owner, names):
    desc = t.rebase(meta + 8)
    parent = t.rel(desc + 4)
    if t.word(parent) == 0x42:  # anonymous context around the synthesized enum
        parent = t.rel(parent + 4)
    require(t.name(desc) == "CodingKeys" and parent == owner
            and list(t.fields(desc)) == names, "Unexpected coding keys")


def request(t, table, owner):
    conf = t.rebase(table)
    proto = t.rel(conf)
    require(proto & 1 and t.rel(conf + 8) == table, "Wrong API witness")
    proto = t.rebase(proto - 1)
    desc = t.rel(conf + 4)
    require(t.name(desc) == owner and t.name(proto) == "APIRequest", "Wrong request")
    success, error = (t.rebase(table + n) for n in (8, 16))
    require(success & 1 and error & 1, "Expected associated types")
    symbolic(t, error - 1, "EmptyServerFailure")
    url, build = (t.branch(t.rebase(table + n) + 8, "BL") for n in (24, 56))
    return desc, proto, success - 1, url, build


def encoder(t, pool, build, offset, name):
    factory = t.branch(build + offset, "BL")
    conf = t.pair(factory + 0x18, 0)
    meta = t.pair(factory + 0x20, 1)
    owner = t.rebase(meta + 8)
    require(t.name(owner) == name and t.rel(conf + 4) == owner
            and t.word(conf + 12) == 0x30000 and t.word(conf + 16) == 1,
            "Unexpected encoder conformance")
    for pos, symbol in [(0, "_$sSEMp"), (20, "_$sSE6encode2toys7Encoder_p_tKFTq")]:
        tag = t.rel(conf + pos)
        require(tag & 1, "Expected imported requirement")
        check_bind(t, pool, tag - 1, symbol)
    t.expect(build + offset + 4, 0xAA0003E2)
    require(t.pair(build + offset + 8, 1) == meta, "Different encoding type")
    verify_import_call(t, pool, build + offset + 0x18, ENCODE)
    return owner, t.branch(t.rel(conf + 24) + 8, "BL")


def detected(t, pool, send):
    table = t.pair(send + 0x98, 2)
    req, _, success, url, build = request(t, table, "PostActivityDetectedRequest")
    require(t.rebase(t.pair(send + 0x90, 1) + 8) == req, "Wrong dispatch metadata")
    checks(t, send, {0x44: 0x3C8A82C4, 0x54: 0x3C8682C0, 0xA0: 0x9101A2C0, 0xBC: 0xD61F00A0})
    t.literal(t.pair(url + 0x64, 8), DETECTED)
    t.literal(success, "yt")  # Swift () at the API boundary
    t.expect(t.rebase(table + 64), 0xD65F03C0)
    check_layout(t, req, 88, {"activityDetected": 0, "validServerCodes": 80})
    model = symbolic(t, field_type(t, req, "activityDetected"), "ActivityDetectedModel")
    check_layout(t, model, 80, {"during": 0, "timezoneOffset": 32, "sportId": 48,
                               "gpsEnabled": 56, "source": 64})
    for key, kind in [("sportId", "Si"), ("source", "SS"), ("gpsEnabled", "Sb")]:
        t.literal(field_type(t, model, key), kind)

    # Copy the 80-byte input to FP-144. The converter returns the body at FP-224.
    checks(t, build, {0x20: 0xAA1403F7, 0xD4: 0xAD4106E0, 0xD8: 0xAD3C87A0,
                      0xDC: 0x3DC012E0, 0xE0: 0x3C9B03A0, 0xE4: 0xAD4002E1,
                      0xE8: 0xAD3B83A1, 0xF8: 0xD10383A8, 0xFC: 0xD10243A0,
                      0x12C: 0xAD7907A0, 0x134: 0x3C900100, 0x13C: 0x3C900101,
                      0x140: 0x3CD403A0, 0x144: 0x3C9003A0, 0x148: 0x385503A8,
                      0x14C: 0x381103A8, 0x160: 0xD10483A0})
    convert = t.branch(build + 0x100, "BL")
    checks(t, convert, {0x1C: 0xAA0003F5, 0x20: 0xAA0803F3, 0x30: 0xA9405C16,
                        0x34: 0xA9416418, 0x9C: 0x3DC012A0, 0xA0: 0x3D8007E0,
                        0xA4: 0xA94163F7, 0xA8: 0x3940E2B5, 0xB8: 0xA9005A74,
                        0xD0: 0xA9012668, 0xD4: 0xA9026277, 0xD8: 0x120002A8, 0xDC: 0x3900C268})
    typ = inline_eight([t.insn(convert + 0xBC + 4 * i) for i in range(5)])
    require(typ == "activity", "Different detected type")
    body, encode = encoder(t, pool, build, 0x150, "ActivityDetectedV2Body")
    fields(t, body, BODY)
    check_layout(t, body, 56, dict(zip(BODY, (0, 16, 32, 48))))
    keys(t, t.pair(encode + 0x84, 0), body, BODY)
    checks(t, encode, {0xA0: 0xA94006E0, 0xA4: 0x381BF3BF, 0xC0: 0xA94106E0,
                       0xC4: 0x52800028, 0xC8: 0x381BE3A8, 0xE0: 0xA94206E0,
                       0xE4: 0x52800048, 0xE8: 0x381BD3A8, 0x134: 0x3940C2E0,
                       0x138: 0x52800068, 0x13C: 0x381BC3A8})
    for key, off in zip(BODY, (0xB8, 0xD8, 0xF8, 0x14C)):
        kind = "Sb" if key == "gpsEnabled" else "SS"
        t.literal(field_type(t, body, key), kind)
        verify_import_call(t, pool, encode + off,
                           f"_$ss22KeyedEncodingContainerV6encode_6forKeyy{kind}_xtKF")
    verify_import_call(t, pool, build + 0x1C0, SET_BODY)
    method = t.pair(t.branch(build + 0x1C4, "BL"), 0)
    pos = t.at(method, 16)
    require(t.image.data[pos:pos+16] == b"POST" + bytes(11) + b"\xe4", "Wrong method")
    checks(t, build, {0x1C8: 0xA9405015, 0x1D4: 0xAA1503E0, 0x1D8: 0xAA1403E1})
    verify_import_call(t, pool, build + 0x1E0, SET_METHOD)
    return {"route": "POST " + DETECTED, "builder": hex(build), "conversion": hex(convert),
            "encoder": hex(encode), "model_fields": list(t.fields(model)),
            "body_fields": list(t.fields(body)), "type": typ, "swift_success": "()"}


def selector(t, pc, name):
    """Check the selector stub used by a call. This does not pin runtime dispatch."""
    veneer = t.branch(pc, "BL")
    jump = direct_branch_target(t.insn(veneer), veneer)
    require(jump and jump[0] == "B", "Missing selector veneer")
    stub = jump[1]
    require(any(sec == "__objc_stubs" and va <= stub <= va + size - 20
                for _, sec, va, size, _ in t.image.sections), "Unexpected stub")
    slot = address_pair(stub, t.word(stub), t.word(stub + 4), 1, load=True)
    require(t.word(stub + 16) == 0xD61F0200, "Unexpected selector dispatch")
    t.literal(t.rebase(slot), name)
    return slot


def identifier(t, pool, anchors):
    resume = anchors.named_resume
    entry = resume - 0x90
    checks(t, entry, {0x18: 0xA90106C0, 0x5C: 0xF90022C0, 0x74: 0xF90026C0})
    require(t.pair(entry + 0x78, 0) == resume, "Unexpected continuation")
    checks(t, resume, {0x30: 0xF9400EC2, 0x34: 0xF9403B80, 0x44: 0xB4000220,
                       0x54: 0xA90003E1, 0x138: 0xA94456D7})
    slot = selector(t, resume + 0x38, "sportIdentifierWithID:")
    require(t.rel(anchors.selector_record) == slot, "Wrong method record")
    impl = t.rel(anchors.selector_record + 8)
    checks(t, impl, {0x10: 0xAA0203F3, 0x1C: 0xAA1303E0})
    lookup = t.branch(impl + 0x24, "BL")
    t.branch(lookup + 0x10, "BL")
    t.literal(t.pair(lookup + 0x18, 8), "activity_type_internal_name")
    checks(t, lookup, {0x14: 0xB4000380, 0x30: 0xD2800360, 0x44: 0xAA1403E2})
    selector(t, lookup + 0x48, "stringAtPath:")
    verify_import_call(t, pool, lookup + 0x68, STRING_BRIDGE)
    verify_import_call(t, pool, resume + 0x50, STRING_BRIDGE)
    # Field offsets +24, +28, +32 select source, type and sourceId respectively.
    checks(t, resume, {0x1B0: 0xB9801AE8, 0x1B4: 0x52800029, 0x1B8: 0x38286AA9,
                       0x1BC: 0xB9801EE8, 0x1C0: 0x8B0802A8, 0x1C4: 0xA9402BE9,
                       0x1C8: 0xA900250A, 0x1CC: 0xB98022E8, 0x1D0: 0x8B0802A8,
                       0x1D4: 0xA9007D1F, 0x214: 0xF94026C1})
    return lookup, t.branch(entry + 0x58, "BL"), t.branch(resume + 0x23C)


def parameters(t, pool, params, build):
    fields(t, params, PARAMS)
    for key, kind in [("type", "SS"), ("sourceId", "SSSg")]:
        t.literal(field_type(t, params, key), kind)
    source = symbolic(t, field_type(t, params, "source"), "ActivitySource")
    require(list(t.fields(source))[1:2] == ["user"], "Wrong source case")
    convert = t.branch(build + 0xCC, "BL")
    require(t.branch(convert + 0x4C, "BL") == t.rel(params + 12), "Wrong parameter metadata")
    checks(t, convert, {0x20: 0xAA0003F5, 0x24: 0xAA0803F3, 0x50: 0xAA0003F8,
                        0x90: 0xB9801B08, 0x94: 0x38686AA0, 0x9C: 0xAA0003FA,
                        0xA0: 0xAA0103FB, 0xA4: 0x6943A708, 0xA8: 0x8B0802A8,
                        0xAC: 0xA9407117, 0xB0: 0x8B0902A8, 0xB4: 0xA9405914,
                        0x100: 0xA9026E7A, 0x104: 0xA9037277, 0x108: 0xA9045A74})
    raw = t.branch(convert + 0x98, "BL")
    require(t.word(t.pair(raw + 0x14, 9)) >> 8 & 255 == 0, "Case 1 has changed")
    checks(t, raw, {0: 0xAA0003E8, 4: 0xD2FC8001, 0x10: 0x92401D08, 0x1C: 0x1000008A,
                    0x20: 0x3868692B, 0x24: 0x8B0B094A, 0x28: 0xD61F0140,
                    0x2C: 0x528E6EA0, 0x30: 0x72AE4CA0, 0x34: 0xD65F03C0})  # user
    dto, encode = encoder(t, pool, build, 0x100, "ActivityParametersDTO")
    fields(t, dto, PARAMS)
    check_layout(t, dto, 96, {"source": 32, "type": 48, "sourceId": 64})
    keys(t, t.pair(encode + 0x78, 0), dto, PARAMS)
    checks(t, build, {0xC4: 0xD10243A8, 0xC8: 0xAA1803E0, 0xF0: 0xD103C3A0,
                      0xF4: 0xD10243A1, 0xF8: 0x52800C02, 0x110: 0xD103C3A0})
    verify_import_call(t, pool, build + 0xFC, "_memcpy")
    for idx, key in enumerate(PARAMS):
        t.literal(field_type(t, dto, key), "SSSg")
        start = encode + 0x94 + idx * 0x1C - (4 if idx else 0)
        t.expect(start, 0xA9400700 | (idx << 16))
        if idx:
            t.expect(start + 4, 0x52800008 | (idx << 5))
        fn = t.branch(start + (16 if idx else 12), "BL")
        checks(t, fn, {0: 0xAA1303E3, 4: 0xAA1603F4, 8: 0xAA1703F5})
        verify_import_call(t, pool, fn + 12,
                           "_$ss22KeyedEncodingContainerV15encodeIfPresent_6forKeyySSSg_xtKF",
                           kind="B")
    verify_import_call(t, pool, build + 0x170, SET_BODY)
    method = t.rebase(t.pair(build + 0x1C0, 8))
    require(t.word(method + 24) == 4, "Wrong method length")
    t.literal(t.rebase(method + 16), "POST")
    t.expect(build + 0x1C8, 0xF9400100)
    verify_import_call(t, pool, build + 0x1CC, STRING_BRIDGE)
    verify_import_call(t, pool, build + 0x1D0, SET_METHOD)
    return convert, encode


def response(t, pool, table, proto, dto):
    witness = t.rebase(table + 64)
    factory = t.branch(witness + 0x34, "BL")
    meta = t.pair(factory + 0x20, 1)
    require(check_layout(t, dto, 176, {"type": 144, "sourceId": 160}) == meta,
            "Different response metadata")
    init = decodable(t, pool, t.pair(factory + 0x18, 0), dto)
    t.expect(witness + 0x38, 0xAA0003E5)
    generic = t.branch(witness + 0x58, "BL")
    require(t.pair(generic + 0x34, 3) == proto + 16, "Wrong response context")
    verify_import_call(t, pool, generic + 0x4C, "_swift_getAssociatedTypeWitness")
    verify_import_call(t, pool, generic + 0xCC,
                       "_$s10Foundation11JSONDecoderC6decode_4fromxxm_AA4DataVtKSeRzlFTj")
    decode = t.branch(init + 0x18, "BL")
    fields(t, dto, ACTIVITY)
    keys(t, t.pair(decode + 0x8C, 0), dto, ACTIVITY)
    for key in ("type", "sourceId"):
        t.literal(field_type(t, dto, key), "SSSg")
    # Keys 9 and 10. Result starts at x19+424, so 568 and 584 are +144 and +160.
    checks(t, decode, {0x318: 0x52800128, 0x324: 0xF9000A61, 0x340: 0xF9011E60,
                       0x344: 0xF9400A68, 0x348: 0xF9012268, 0x34C: 0x52800148,
                       0x350: 0x381BF3A8, 0x354: 0xD10107A0, 0x378: 0xAA0003F4,
                       0x37C: 0xAA0103FA, 0x384: 0xF9012674, 0x388: 0xF9012A7A,
                       0x390: 0x9106A261, 0x394: 0x52801602})
    checks(t, t.branch(decode + 0x31C, "BL"), {0: 0x3903E268, 4: 0x9103E260})
    verify_import_call(t, pool, decode + 0x320, OPTIONAL_STRING)
    helper = t.branch(decode + 0x35C, "BL")
    checks(t, helper, {0: 0xAA1903F4, 4: 0xAA1603F5})
    verify_import_call(t, pool, helper + 8, OPTIONAL_STRING, kind="B")
    verify_import_call(t, pool, decode + 0x398, "_memcpy")
    return decode


def cycle_storage(t, loop, cls, cycle, model):
    """Tie the loop to two named Cycle properties via Swift and ObjC metadata."""
    desc = t.rebase(cls + 64)
    ro = t.rebase(cls + 32) & ~7
    t.literal(t.rebase(ro + 24), "_TtC5Whoop5Cycle")
    ivars = t.rebase(ro + 48)
    require(t.name(desc) == "Cycle" and t.word(ivars) == 32 and t.word(ivars + 4) == 10
            and list(t.fields(desc))[8:] == ["activities", "cycleResult"], "Wrong Cycle class")
    src, dest = ivars + 8 + 9 * 32, ivars + 8 + 8 * 32
    t.literal(t.rebase(src + 8), "cycleResult")
    t.literal(t.rebase(dest + 8), "activities")
    typ = field_type(t, desc, "cycleResult")
    require(symbolic(t, typ, "CycleResult") == cycle, "Wrong source property")
    t.literal(typ + 5, "Sg")
    require(array_element(t, field_type(t, desc, "activities"), "ActivityV2",
                          optional=False) == model, "Wrong destination property")
    # ADRP x8 / LDR x20, [x8, ...]. Validate x20 before normalizing only the
    # destination register for the shared address decoder.
    pc = loop + 0x134
    load = t.insn(pc + 4)
    require(load & 31 == 20 and
            address_pair(pc, t.insn(pc), (load & ~31) | 8, 8, load=True) == t.rebase(src),
            "Wrong cycleResult offset slot")
    checks(t, loop, {0x1C: 0xAA1403F6, 0x554: 0xAA1603FC, 0x59C: 0x540007A0,
                     0x660: 0xF9000ABA, 0x67C: 0x9B1B2121, 0x69C: 0xF8286B95})
    getter = t.branch(loop + 0x694, "BL")
    t.expect(getter + 8, 0xD65F03C0)
    # The destination offset lives in zero-fill memory. Compare the address
    # only, without interpreting unbacked bytes as a runtime object offset.
    require(t.word(dest + 4) == 0x100000 and
            t.pair(getter, 8, load=True) == t.image.text_base + t.word(dest),
            "Wrong activities offset slot")


def mapping(t, pool, transform, anchors, entry, dto):
    loop = anchors.activity_loop
    # The typed POST transform and a second loop both copy one 176-byte item.
    checks(t, transform, {0x10: 0xAA0003E1, 0x18: 0x9102C3E0, 0x1C: 0x52801602,
                          0x30: 0x9102C3E0, 0x34: 0xAA1303E8})
    verify_import_call(t, pool, transform + 0x20, "_memcpy")
    convert = t.branch(transform + 0x38, "BL")
    accessor = t.branch(convert + 0x2C, "BL")
    model = t.pair(accessor + 0x1C, 1)
    require(t.name(model) == "ActivityV2" and t.rel(model + 12) == accessor,
            "Unexpected domain model")
    fields(t, model, ACTIVITY)
    t.literal(field_type(t, model, "type"), "SS")
    t.literal(field_type(t, model, "sourceId"), "SSSg")
    # A non-nil String is necessary for the type assignment. sourceId travels as a pair.
    checks(t, convert, {0x20: 0xAA0003F6, 0x30: 0xAA0003F5,
                        0x160: 0x3DC026C0, 0x164: 0x3C9703A0, 0x168: 0xF85783BA,
                        0x16C: 0xB400057A, 0x170: 0xF85703A8, 0x174: 0xF81083A8,
                        0x330: 0xB98036A8, 0x334: 0x8B0802E8, 0x338: 0xF85083A9,
                        0x33C: 0xA9006909, 0x340: 0x3DC02AC0, 0x344: 0x3C9303A0,
                        0x35C: 0xB9803AA8, 0x360: 0x3CD303A0, 0x364: 0x3CA86AE0})
    # Recover CycleResult independently via the cycle-range callback. The loop's
    # layout matches this type. No particular POST is linked to a returned row.
    handler = t.branch(t.pair(entry + 0x54, 3) + 8)
    cycle = t.rebase(t.pair(handler + 0x60, 27) + 8)
    require(t.name(cycle) == "CycleResult", "Unexpected cycle result")
    check_layout(t, cycle, 512, {"activities": 504})
    require(array_element(t, field_type(t, cycle, "activities"), "ActivityV2DTO",
                          optional=True) == dto, "Different activity type")
    cycle_storage(t, loop, anchors.cycle_class, cycle, model)
    # Local copy starts at +1736. Its +504 array is at +2240.
    checks(t, loop, {0x148: 0x911B2260, 0x14C: 0x8B1402C1, 0x54C: 0xF9446274,
                     0x550: 0xB4000AD4, 0x570: 0xF9400A97, 0x58C: 0x52801608,
                     0x590: 0xD2800409, 0x594: 0x9B0826DA, 0x5AC: 0x9108C260,
                     0x5B0: 0x8B1A0281, 0x5B4: 0x52801602, 0x5C8: 0x9108C260,
                     0x5FC: 0x9102C35A})
    copy = t.branch(loop + 0x150, "BL")
    t.expect(copy, 0x52804002)
    verify_import_call(t, pool, copy + 4, "_memcpy", kind="B")
    verify_import_call(t, pool, loop + 0x5B8, "_memcpy")
    require(t.branch(loop + 0x5D0, "BL") == convert, "Different mapper")
    return convert


def explicit(t, pool, anchors, entry):
    lookup, accessor, start = identifier(t, pool, anchors)
    send = t.pair(start + 0x50, 0)
    table = t.pair(send + 0x70, 6)
    req, proto, success, url, build = request(t, table, "Post")
    require(t.name(t.rel(req + 4)) == "ActivityRequest"
            and t.branch(start + 0x20, "BL") == t.rel(req + 12)
            and list(t.fields(req)) == ["activityParameters"], "Unexpected POST type")
    checks(t, start, {0x14: 0xA901D2C1, 0x24: 0xF90016C0, 0x2C: 0xF9001AC0})
    checks(t, send, {0x18: 0xF9401AC1, 0x1C: 0xA941A2C0, 0x60: 0xA94286C4, 0x94: 0xD61F0100})
    params = symbolic(t, field_type(t, req, "activityParameters"), "ActivityParameters")
    require(t.rel(params + 12) == accessor, "Different parameter factory")
    t.literal(t.pair(t.pair(url + 0x28, 1) + 0x50, 8), EXPLICIT)
    convert, encode = parameters(t, pool, params, build)
    dto = symbolic(t, success, "ActivityV2DTO")
    t.literal(success + 5, "")
    decode = response(t, pool, table, proto, dto)
    mapper = mapping(t, pool, t.pair(send + 0x68, 2), anchors, entry, dto)
    return {"route": "POST " + EXPLICIT, "identifier_lookup": hex(lookup),
            "lookup_key": "activity_type_internal_name", "source": "user",
            "sourceId_argument": None, "conversion": hex(convert), "encoder": hex(encode),
            "swift_success": t.name(dto), "decoder": hex(decode), "activity_mapper": hex(mapper),
            "cycle_activity_loop": hex(anchors.activity_loop),
            "cycle_fields": ["Cycle.cycleResult.activities", "Cycle.activities"]}


# Home interactor witness, service witness, feature enum, feature description
WAD = {
    "5.80.2": (0x10B19A668, 0x10B196D38, 0x10A22C6A0, 0x100AA68D4),
    "5.83.0": (0x10B955558, 0x10B9515C0, 0x10A985814, 0x101C5DF50),
}


def source_literal(words):
    """Decode the nine-byte Swift source string from moves into x9 and x10."""
    require(len(words) == 6, "Expected source literal")
    value = bytearray()
    for word, fixed in zip(words, (0xD2800009, 0xF2A00009, 0xF2C00009, 0xF2E00009,
                                  0xD280000A, 0xF2E0000A)):
        require(word & 0xFFE0001F == fixed, "Unexpected source register or lane")
        value.extend(((word >> 5) & 65535).to_bytes(2, "little"))
    require(value[9:] == b"\0\0\xe9" and value[:9].isascii(), "Invalid source string")
    return value[:9].decode("ascii")


def implementation(t, table, owner, protocol):
    conf = t.rebase(table)
    desc, proto = t.rel(conf + 4), t.rel(conf)
    if proto & 1:
        proto = t.rebase(proto - 1)
    require(t.rel(conf + 8) == table and t.name(desc) == owner and t.name(proto) == protocol,
            "Wrong service witness")
    return desc, proto


def followup(t, source, feature, description):
    # The success continuation obtains the trigger from the same interactor.
    callback = t.pair(source + 0x74, 9)
    checks(t, callback, {0x1C: 0xF940A260, 0x24: 0xF900A674, 0x34: 0xB4000094,
                         0x40: 0x14000003})
    ok = t.pair(callback + 0x44, 0)
    require(ok != t.pair(callback + 0x38, 0), "Error and success branches coincide")
    checks(t, ok, {0x28: 0xF94066C8, 0x2C: 0xA9496114, 0x30: 0x9101E100,
                   0x40: 0x52800120, 0x44: 0xAA1403E1, 0x48: 0xAA1803E2})
    trigger = t.branch(ok + 0x50, "BL")
    checks(t, trigger, {0x24: 0xAA0203F5, 0x2C: 0xB815C3A0, 0x100: 0xF9400AA8,
                        0x10C: 0xB855C3A2, 0x118: 0xAA1503E4, 0x11C: 0xD63F0100})
    # Independent checks of the reflected discriminator and its string jump table.
    require(t.name(feature) == "ProcessNowFeature" and
            list(t.fields(feature))[9:10] == ["saveWADActivity"], "Wrong feature enum")
    checks(t, description, {0: 0xAA0003E8, 0x20: 0x92401D08, 0x2C: 0x1000008A,
                            0x30: 0x3868692B, 0x34: 0x8B0B094A, 0x38: 0xD61F0140})
    jump = t.pair(description + 0x24, 9)
    case = description + 0x3C + 4 * t.image.data[t.at(jump + 9, 1)]
    checks(t, case, {0: 0xD2800220, 4: 0xF2FA0000})
    t.literal(t.pair(case + 8, 8), "WAD Activity Save")
    return ok


def home_save(t, version):
    home, service, feature, description = WAD[version]
    owner, _ = implementation(t, home, "HomeProcessorInteractor", "HomeProcessorInteractorProtocol")
    _, proto = implementation(t, service, "ActivitiesService", "ActivitiesServiceProtocol")
    props = list(t.fields(owner))
    meta = t.pair(t.rel(owner + 12) + 8, 0)
    require(t.rebase(meta + 64) == owner and t.word(owner + 40) == 10
            and props[0] == "activitiesService" and props[4] == "processNowService"
            and t.word(meta + 80) == 16 and t.word(meta + 112) == 120, "Wrong interactor layout")
    typ = field_type(t, owner, "activitiesService")
    require(symbolic(t, typ, "ActivitiesServiceProtocol") == proto, "Wrong service type")
    t.literal(typ + 5, "_p")
    symbolic(t, field_type(t, owner, "processNowService"), "ProcessNowTriggering")
    wrapper = t.rel(t.rebase(home + 8))
    checks(t, wrapper, {0x1C: 0xAA0303F3, 0x2C: 0xF9400294, 0x5C: 0xAA1303E3})
    entry = t.branch(wrapper + 0x74)
    checks(t, entry, {0x14: 0x39054EC3, 0x18: 0xA90C52C2})
    resume = t.pair(entry + 0xC8, 0)
    # The w3 == 1 branch takes the date parsing route. The other branch
    # includes SleepProcessCard. No assertion about which UI event supplies w3.
    checks(t, resume, {0x24: 0x39454EC8, 0x28: 0x7100051F, 0x2C: 0x54000341,
                       0x38: 0xB40020B4, 0x78: 0xB4001F93})
    t.literal(t.pair(resume + 0x108, 8), "SleepProcessCard")
    expect_start = t.branch(resume + 0x90)
    require(expect_start == resume + 0x46C, "Unexpected post-parse block")
    checks(t, resume, {0x4B0: 0x7100041F, 0x4B4: 0x540005C1, 0x5D4: 0x54000701})
    source = resume + 0x600
    # The 80-byte model starts at frame +96. +144 is the signed ID, +152
    # the GPS byte, +160 the source. Copy the value to +16 for dispatch.
    checks(t, source, {-0x28: 0xF94066C8, -0x18: 0xA9064ED4, -0x14: 0xA90706C0,
                       -0x10: 0xA90856CA, -12: 0x92800009, -8: 0xF9004AC9, -4: 0x390262DF,
                       0x18: 0xA90A2AC9, 0x1C: 0xAD4306C0, 0x20: 0xAD448AC3,
                       0x24: 0xAD020AC3, 0x28: 0x3CC802C2, 0x2C: 0xAD010AC1,
                       0x30: 0x3C8102C0, 0x34: 0xA942DD13, 0x38: 0x91004100,
                       0x48: 0xF9400AE8, 0x4C: 0x29406109, 0x50: 0x93407D29,
                       0x54: 0x8B080120, 0x58: 0xF9001FE0, 0x70: 0xF900A2C0,
                       0x7C: 0xA9002416, 0x80: 0x910042C0, 0x90: 0xF9401FE3, 0xB0: 0xD61F0060})
    value = source_literal([t.insn(source + i * 4) for i in range(6)])
    require(value == "auto+user", "Wrong save source")
    # Resolve the +16 protocol slot for this concrete implementation only.
    method = t.rel(t.rebase(service + 16))
    checks(t, method, {0x18: 0xAA0003F3, 0x1C: 0xA9405295, 0x40: 0xAA1303E0})
    forward = t.branch(method + 0x5C)
    checks(t, forward, {0: 0xA9118AC1, 4: 0xF9008AC0})
    send = t.pair(forward + 8, 0)
    require(send == ANCHORS[version].detected_send, "Different request dispatch")
    checks(t, send, {0x18: 0xF9408AC0, 0x1C: 0x3DC00000, 0x24: 0xAD408801, 0x28: 0xAD419003,
                     0x48: 0x3C8982C3, 0x4C: 0x3C8882C2, 0x50: 0x3C8782C1})
    ok = followup(t, source, feature, description)
    return {"model_start": hex(source - 0x18), "sportId": -1, "gpsEnabled": False,
            "source": value, "service_implementation": hex(method), "request_dispatch": hex(send),
            "success_continuation": hex(ok), "process_now_case": 9, "label": "WAD Activity Save"}


def audit(path):
    t, build = pinned_trace(path)
    pool = import_pool(t.image.data)
    anchors = ANCHORS[build.version]
    return {"version": build.version, "program_sha256": build.sha256,
            "home_save": home_save(t, build.version),
            "detected": detected(t, pool, anchors.detected_send),
            "user_path": explicit(t, pool, anchors, ENTRIES[build.version]),
            "runtime_observed": False, "same_workout_join_verified": False,
            "automatic_sport_assignment_verified": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipas", nargs="+")
    print(json.dumps([audit(path) for path in parser.parse_args().ipas], indent=2))
