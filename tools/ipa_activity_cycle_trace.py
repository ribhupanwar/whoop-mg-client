"""Check the cycle response and workout ID copies in the two pinned iOS binaries.

Run with python -m tools.ipa_activity_cycle_trace FILE.ipa [FILE.ipa ...].
Static evidence only. No requests, credentials, account data or app execution.
"""
import argparse
import json
import struct

from .ipa_activity_candidate_trace import (
    check_decoders, import_pool, matches_bind, pinned_trace, require, verify_import_call,
)
from .ipa_activity_index import direct_conformance_candidates

# Each anchor is the entry that installs the callback for a cycle-range request.
ENTRIES = {"5.80.2": 0x10026FF0C, "5.83.0": 0x10038F920}
ROUTE = "/activities-service/v1/cycles/aggregate/range"
OPTIONAL_ARRAY = "_$ss22KeyedDecodingContainerV15decodeIfPresent_6forKeyqd__Sgqd__m_xtKSeRd__lF"


def checks(t, base, sites):
    for offset, expected in sites.items():
        t.expect(base + offset, expected)


def check_bind(t, pool, slot, symbol):
    raw, = struct.unpack_from("<Q", t.image.data, t.at(slot, 8))
    require(matches_bind(pool, raw, symbol), "Unexpected imported symbol")


def symbolic(t, address, expected):
    """A symbolic Swift type reference, either direct or via a rebased slot."""
    kind = t.image.data[t.at(address, 5)]
    require(kind in (1, 2), "Unsupported type reference")
    desc = t.rel(address + 1)
    if kind == 2:
        desc = t.rebase(desc)
    require(t.name(desc) == expected, f"Expected {expected}")
    return desc


def array_element(t, address, name, *, optional):
    """Only match Swift [T] or [T]? with an exact terminator."""
    start = t.at(address, 8)
    require(t.image.data[start:start+3] == b"Say", "Expected Array")
    t.literal(address + 8, "GSg" if optional else "G")
    return symbolic(t, address + 3, name)


def field_type(t, desc, key):
    fields = t.fields(desc)
    require(key in fields, f"Missing {key}")
    return t.rel(fields[key] + 4)


def decodable(t, pool, conf, owner):
    """Narrow resilient Decodable conformance with a single init(from:) witness."""
    require(t.rel(conf + 4) == owner and t.word(conf + 12) == 0x30000
            and t.word(conf + 16) == 1, "Unexpected conformance")
    for offset, symbol in [(0, "_$sSeMp"), (20, "_$sSe4fromxs7Decoder_p_tKcfCTq")]:
        tagged = t.rel(conf + offset)
        require(tagged & 1, "Expected an imported protocol or requirement")
        check_bind(t, pool, tagged - 1, symbol)
    return t.rel(conf + 24)


def check_layout(t, desc, stride, offsets):
    """Pin both array stride and member offsets using the static metadata accessor."""
    meta = t.pair(t.rel(desc + 12), 0)
    require(t.rebase(meta + 8) == desc, "Unexpected metadata owner")
    witness = t.rebase(meta - 8)
    actual, = struct.unpack_from("<Q", t.image.data, t.at(witness + 72, 8))
    require(actual == stride, "Unexpected element stride")
    fields = list(t.fields(desc))
    require(t.word(desc + 20) == len(fields) and t.word(desc + 24) == 2,
            "Unexpected field offset vector")
    vector = {key: t.word(meta + 16 + 4 * i) for i, key in enumerate(fields)}
    for key, offset in offsets.items():
        require(vector.get(key) == offset, f"Incorrect offset for {key}")
    return meta


def request(t, pool, send):
    """Resolve the concrete metadata and APIRequest witness passed in x5 and x7."""
    checks(t, send, {0x1C: 0xA90087E0, 0x20: 0xF9000FE2, 0x74: 0xAA0003E6,
                     0x98: 0x910023E0, 0xA0: 0xAA1403E4})
    t.branch(send + 0xA4, "BL")
    desc = t.rebase(t.pair(send + 0x88, 5) + 8)
    table = t.pair(send + 0x90, 7)
    conf = t.rebase(table)
    protocol = t.rel(conf)
    require(protocol & 1, "Expected indirect protocol")
    protocol = t.rebase(protocol - 1)
    require(t.name(desc) == "GetNewCyclesAPIRequest" and t.name(protocol) == "APIRequest"
            and t.rel(conf + 4) == desc and t.rel(conf + 8) == table
            and list(t.fields(desc)) == ["userId", "startTime", "endTime"],
            "Unexpected request or witness table")

    url = t.branch(t.rebase(table + 24) + 8)
    t.literal(t.pair(url + 0x104, 8), ROUTE + "?userId=")
    t.literal(t.pair(url + 0x1C0, 8), "&limit=50&offset=0")
    verify_import_call(t, pool, url + 0x1EC, "_$s10Foundation3URLV6stringACSgSSh_tcfC")
    method = t.branch(t.rebase(table + 56) + 8, "BL")
    # Swift inline three-byte string GET immediately before the HTTP method setter.
    checks(t, method, {0x78: 0x5288A8E0, 0x7C: 0x72A00A80, 0x80: 0xD2FC6001})
    verify_import_call(t, pool, method + 0x88, "_$s10Foundation10URLRequestV10httpMethodSSSgvs")

    tagged = t.rebase(table + 8)
    require(tagged & 1, "Expected associated type reference")
    signature = tagged - 1
    page = symbolic(t, signature, "PaginatedDTO")
    require(t.image.data[t.at(signature + 5, 1)] == ord("y"), "Expected generic argument")
    record = symbolic(t, signature + 6, "NewCycleRecordDTO")
    t.literal(signature + 11, "G")
    require(array_element(t, t.rel(t.pair(send + 0x68, 1)), "NewCycleRecordDTO",
                          optional=False) == record, "Wrong transform result")
    response = t.rebase(table + 64)
    factory = t.branch(response + 0x34, "BL")
    require(t.rel(t.pair(factory + 0x20, 1)) == signature, "Different decoder specialization")
    page_init = decodable(t, pool, t.pair(factory + 0x30, 0), page)
    t.expect(response + 0x38, 0xAA0003E5)  # conformance in x5
    generic = t.branch(response + 0x58, "BL")
    require(t.pair(generic + 0x34, 3) == protocol + 16, "Wrong associated type context")
    checks(t, generic, {0x1C: 0xAA0503F7, 0xC4: 0xAA1703E4})
    verify_import_call(t, pool, generic + 0x4C, "_swift_getAssociatedTypeWitness")
    verify_import_call(t, pool, generic + 0xCC,
                       "_$s10Foundation11JSONDecoderC6decode_4fromxxm_AA4DataVtKSeRzlFTj")
    return table, page, page_init, record


def check_page(t, pool, page, init, send):
    body = t.branch(init + 0x24, "BL")
    keys = t.pair(t.branch(body + 0x38, "BL"), 4)
    require(t.name(keys) == "CodingKeys" and t.rel(keys + 4) == page
            and list(t.fields(keys))[2:3] == ["records"], "Wrong page key")
    t.literal(field_type(t, page, "records"), "SayxGSg")
    checks(t, body, {0x17C: 0x52800048, 0x180: 0x381AF3A8, 0x1C4: 0xF85B83B3,
                     0x23C: 0xF9001373})  # case 2, result stored at +32
    check_bind(t, pool, t.pair(body + 0x188, 0, load=True), "_$sSayxGSesSeRzlMc")
    verify_import_call(t, pool, body + 0x1BC, OPTIONAL_ARRAY)
    transform = t.pair(send + 0x78, 1)
    checks(t, transform, {0: 0xF9401000, 12: 0xF100001F, 16: 0x9A800129, 20: 0xF9000109})
    check_bind(t, pool, t.pair(transform + 4, 9, load=True), "__swiftEmptyArrayStorage")
    return body


def check_record(t, pool, record, workout_entry):
    candidates = direct_conformance_candidates(t.image, {record: "NewCycleRecordDTO"})
    confs = []
    for row in candidates["candidates"]:
        if not row["protocol_reference_indirect"]:
            continue
        slot = int(row["protocol_reference_va"], 16)
        raw, = struct.unpack_from("<Q", t.image.data, t.at(slot, 8))
        if matches_bind(pool, raw, "_$sSeMp"):
            confs.append(int(row["conformance_va"], 16))
    require(len(confs) == 1, "Expected a unique cycle record decoder")
    body = t.branch(decodable(t, pool, confs[0], record) + 0x1C, "BL")
    keys = t.rebase(t.pair(body + 0x80, 0) + 8)
    require(t.name(keys) == "CodingKeys" and t.rel(t.rel(keys + 4) + 4) == record
            and list(t.fields(keys))[3:5] == ["workouts", "activities"], "Wrong cycle keys")
    check_layout(t, record, 496, {"workouts": 480, "activities": 488})
    checks(t, body, {0x1A8: 0x52800068, 0x1AC: 0x39006268, 0x1B4: 0xAA0003E4,
                     0x1BC: 0x91006261, 0x1DC: 0xF9410668, 0x1E0: 0xF903DE68,
                     0x1EC: 0x52800088, 0x1F8: 0xAA0003E4,
                     0x268: 0xF941FE68, 0x26C: 0xF903E268})
    helper = t.branch(body + 0x1C0, "BL")
    require(t.branch(body + 0x204, "BL") == helper, "Different array decoding helper")
    verify_import_call(t, pool, helper + 0x14, OPTIONAL_ARRAY, kind="B")
    items = {}
    for key, owner, delta in [("workouts", "NewWorkoutDTO", 0x1B0),
                              ("activities", "ActivityV2DTO", 0x1F4)]:
        item = array_element(t, field_type(t, record, key), owner, optional=True)
        items[key] = item
        factory = t.branch(body + delta, "BL")
        array = t.pair(factory + 0x28, 1)
        require(array_element(t, t.rel(array), owner, optional=False) == item,
                "Array element mismatch")
        element = t.branch(factory + 0x38, "BL")
        init = decodable(t, pool, t.pair(element + 0x18, 0), item)
        if key == "workouts":
            require(init == workout_entry and t.pair(t.branch(body + 0x1A0, "BL") + 8, 1) == array,
                    "Wrong workout decoder")
        else:
            require("type" in t.fields(item) and "sportId" not in t.fields(item),
                    "Unexpected activity schema")
            for label in ("id", "source", "type", "sourceId"):
                t.literal(field_type(t, item, label), "SSSg")
    return body, items


def check_transfer(t, mapper, read, write, source, target, value_spill, tag_spill):
    """Check payload and nil-tag moves for one optional 64-bit integer.

    x28 starts at the input buffer +176, i.e. element +144. x8 denotes the
    destination buffer before its 32-byte header. Stack spills are distinct.
    """
    require(0 <= source <= 328 - 9 and source % 8 == 0 and target % 8 == 0
            and 0 <= target <= 256 - 9 and 0 <= value_spill <= 624 - 8
            and 0 <= tag_spill <= 624 - 4 and value_spill % 8 == 0 and tag_spill % 4 == 0
            and not (value_spill <= tag_spill < value_spill + 8), "Invalid field layout")
    # LDUR x8 / LDURB w8 from x28. STR x8 / STR w8 to sp.
    checks(t, mapper + read, {
        0: 0xF8400388 | (((source - 144) & 511) << 12),
        4: 0xF90003E8 | ((value_spill // 8) << 10),
        8: 0x38400388 | (((source + 8 - 144) & 511) << 12),
        12: 0xB90003E8 | ((tag_spill // 4) << 10),
    })
    # LDR x9 / LDR w9 from sp. STR x9 / STRB w9 to x8.
    checks(t, mapper + write, {
        0: 0xF94003E9 | ((value_spill // 8) << 10),
        4: 0xF9000109 | (((target + 32) // 8) << 10),
        8: 0xB94003E9 | ((tag_spill // 4) << 10),
        12: 0x39000109 | ((target + 40) << 10),
    })


def check_mapper(t, mapper, workout, result):
    check_layout(t, workout, 328, {"sportId": 48, "activityId": 104,
                                   "autoDetected": 265, "source": 312})
    check_layout(t, result, 256, {"id": 88, "source": 168, "sportId": 184})
    for src, dest, code in [("sportId", "sportId", "SiSg"), ("activityId", "id", "SuSg"),
                            ("source", "source", "SSSg")]:
        t.literal(field_type(t, workout, src), code)
        t.literal(field_type(t, result, dest), code)
    require("autoDetected" not in t.fields(result), "Unexpected detection marker")
    # Input workouts at +480. Element cursor +176, destination stride 1<<8.
    # Advance by 328, branch back to the sport load, store output array at +96.
    checks(t, mapper, {0x20: 0xAA1403F5, 0xC8: 0xF940F2A8, 0xD4: 0xF9400914,
                       0xDC: 0x9102C11C, 0x21C: 0x8B1B22A8, 0x23C: 0x9105239C,
                       0x300: 0x54FFEF41, 0x370: 0xF9003115})
    check_transfer(t, mapper, 0xE8, 0x2C8, 48, 184, 304, 300)
    check_transfer(t, mapper, 0x114, 0x26C, 104, 88, 224, 220)
    # Source string pair at x28+168, first word spilled at sp+176, second in x25.
    checks(t, mapper, {0x184: 0xA94AE788, 0x188: 0xF9005BE8,
                       0x2C0: 0xF9405BE9, 0x2C4: 0xA90CE509})


def check_callback(t, pool, entry, send, items):
    # The caller installs a closure before passing the request to a generic API.
    # Follow the closure statically. No runtime scheduling is inferred.
    callback = t.pair(entry + 0x54, 3)
    checks(t, callback, {0: 0xA9410E82, 4: 0xF9401284})
    checks(t, send, {0x14: 0xAA0403F3, 0x18: 0xAA0303F4, 0x38: 0xA9014C14, 0x58: 0xA9015408})
    forward = t.pair(send + 0x80, 3)
    checks(t, forward, {12: 0xA9415289, 16: 0xF9400000, 32: 0xD63F0120})
    thunk = t.pair(send + 0x50, 8)
    t.expect(thunk, 0xA9411283)
    checks(t, t.branch(thunk + 4), {0x18: 0xAA0303F3, 0x24: 0xAA0003F5,
                                   0x84: 0xAA1503E0, 0x8C: 0xD63F0260})
    handler = t.branch(callback + 8)
    checks(t, handler, {0x58: 0xF940081A, 0x5C: 0x91008008, 0x6C: 0x52803E09,
                        0x70: 0x9B0922DC, 0x8C: 0x52803E02, 0xB4: 0x910983E8,
                        0xB8: 0x911183E0, 0xF0: 0x52804002, 0x104: 0xAA1B03E1})
    for offset in (0x90, 0xF4):
        verify_import_call(t, pool, handler + offset, "_memcpy")
    verify_import_call(t, pool, handler + 0x10C,
                       "_$s10Foundation11JSONEncoderC6encodeyAA4DataVxKSERzlFTj")
    meta = t.pair(handler + 0x60, 27)
    cycle = t.rebase(meta + 8)
    require(t.name(cycle) == "CycleResult" and
            check_layout(t, cycle, 512, {"strain": 400, "activities": 504}) == meta,
            "Wrong cycle output")
    require(array_element(t, field_type(t, cycle, "activities"), "ActivityV2DTO",
                          optional=True) == items["activities"], "Different activities type")
    strain_type = field_type(t, cycle, "strain")
    strain = symbolic(t, strain_type, "CycleStrainResult")
    t.literal(strain_type + 5, "Sg")
    check_layout(t, strain, 104, {"workouts": 96})
    result = array_element(t, field_type(t, strain, "workouts"), "WorkoutResult", optional=True)
    convert = t.branch(handler + 0xC4, "BL")
    checks(t, convert, {0x28: 0xAA0003F4, 0x280: 0x911823F3, 0x294: 0x9122A3E8,
                        0x2A4: 0x91064260, 0x2A8: 0x9122A3E1, 0x2AC: 0x52800D02,
                        0x2B4: 0xF940F688, 0x2D0: 0xF9448BE8, 0x2D4: 0xF90403E8})
    verify_import_call(t, pool, convert + 0x2B0, "_memcpy")
    mapper = t.branch(convert + 0x298, "BL")
    check_mapper(t, mapper, items["workouts"], result)
    return handler, convert, mapper


def audit(path):
    t, build = pinned_trace(path)
    pool = import_pool(t.image.data)
    entry = ENTRIES[build.version]
    send = t.branch(entry + 0x6C, "BL")
    table, page, init, record = request(t, pool, send)
    page_decoder = check_page(t, pool, page, init, send)
    workout = check_decoders(t, build.version)["NewWorkoutDTO"]
    record_decoder, items = check_record(t, pool, record, int(workout["witness"], 16))
    handler, convert, mapper = check_callback(t, pool, entry, send, items)
    return {
        "version": build.version, "program_sha256": build.sha256, "route": "GET " + ROUTE,
        "request_witness_table": hex(table), "page_decoder": hex(page_decoder),
        "cycle_record_decoder": hex(record_decoder), "workout_decoder": workout["decoder"],
        "record_handler": hex(handler), "cycle_conversion": hex(convert), "workout_loop": hex(mapper),
        "optional_copies": {"sportId": "sportId", "activityId": "id", "source": "source"},
        "runtime_observed": False, "automatic_sport_assignment_verified": False,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipas", nargs="+")
    print(json.dumps([audit(path) for path in parser.parse_args().ipas], indent=2))
