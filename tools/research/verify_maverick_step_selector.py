"""Verify selected static links from the Rocky2 configuration to the R18 step fields.

Offline, only for the pinned Maverick 50.41.1.0 reference. No model parameters,
sample rows, addresses of model parameters or device settings are exported.
"""
import argparse
import json
from pathlib import Path
import struct

from .verify_maverick_gait import checks, literal, reference, require, target


def movs(data, pc, reg):
    insn, = struct.unpack_from("<H", data, pc)
    require(insn >> 8 == 0x20 + reg, f"Expected MOVS at {pc:#x}")
    return insn & 255


def pool_word(data, pc, reg):
    """Raw literal words, including RAM addresses and packed dimensions."""
    a, b = struct.unpack_from("<HH", data, pc)
    if a == 0xF8DF:
        require(b >> 12 == reg, f"Wrong wide literal at {pc:#x}")
        offset = b & 4095
    else:
        require(a >> 8 == 0x48 + reg, f"Wrong literal at {pc:#x}")
        offset = 4 * (a & 255)
    address = ((pc + 4) & ~3) + offset
    require(address + 4 <= len(data), "Literal is outside image")
    return struct.unpack_from("<I", data, address)[0]


def memory(data, pc, op, base, reg):
    """Decode the imm12 of a particular wide Thumb load or store."""
    first, second = struct.unpack_from("<HH", data, pc)
    codes = {"strb": 0xF880, "ldrb": 0xF890, "strh": 0xF8A0, "ldrh": 0xF8B0,
             "str": 0xF8C0, "ldr": 0xF8D0}
    require(first == codes[op] + base and second >> 12 == reg,
            f"Wrong memory operation at {pc:#x}")
    return second & 4095


def configuration(data):
    key = movs(data, 0x6879E, 0)
    stride = movs(data, 0x7AAB6, 2)
    require(key == 22 and stride == 40, "Changed flag geometry")
    row = literal(data, 0x7AAB4, 3) + key * stride
    require(data.startswith(b"enable_rocky2\0", row), "Different configuration key")
    # The zero configuration case uses TBB with (key - 1) as its index.
    default = 0x68618 + 2 * data[0x68618 + key - 1]
    require(default == 0x68674 and movs(data, default, 5) == 0, "Changed default")
    slot = pool_word(data, 0x584FC, 0) + 15
    require(slot == pool_word(data, 0x5B2D2, 0) + 15 ==
            pool_word(data, 0x58A8C, 7) + memory(data, 0x58A9A, "ldrb", 7, 6),
            "Feature slot mismatch")
    return {"key": "enable_rocky2", "index": key, "default_case": False,
            "device_value": None}


def dimensions(data):
    # Middle width pair uses MOV.W with the same byte in both halfwords.
    a, b = struct.unpack_from("<HH", data, 0x73968)
    require(a == 0xF04F and b >> 8 == 0x12 and b & 255, "Wrong replicated immediate")
    packed = (pool_word(data, 0x7395C, 2), (b & 255) * 0x10001,
              pool_word(data, 0x73978, 12))
    layers = [(v & 65535, v >> 16) for v in packed]
    require(layers == [(51, 32), (32, 32), (32, 1)], "Unexpected layer dimensions")
    return [layers[0][0]] + [out for _, out in layers]


def direct_sites(data, destinations):
    """Halfword-aligned BL and B.W candidates. No indirect-call inference."""
    result = {n: [] for n in destinations}
    for pc in range(0, len(data) - 3, 2):
        if data[pc + 1] & 0xF8 != 0xF0:
            continue
        high = data[pc + 3] & 0xD0
        if high in (0x90, 0xD0):
            dest = target(data, pc, high == 0xD0)
            if dest in result:
                result[dest].append(pc)
    return result


def selector(data):
    require(pool_word(data, 0x73024, 0) == pool_word(data, 0x73058, 0),
            "Initialization and update use different state")
    require(pool_word(data, 0x58AB2, 0) + 3608 == pool_word(data, 0x591F2, 8),
            "Motion input base mismatch")
    require(pool_word(data, 0x7352C, 0) == pool_word(data, 0x7361C, 1) ==
            pool_word(data, 0x737DE, 1), "Feature vector mismatch")
    require(pool_word(data, 0x7354E, 3) == pool_word(data, 0x736E2, 6),
            "Cached score mismatch")
    require(memory(data, 0x73526, "strh", 0, 5) ==
            memory(data, 0x736EE, "ldrh", 4, 0) ==
            memory(data, 0x7370A, "strh", 4, 0) == 1268, "Accumulator mismatch")
    n = movs(data, 0x7304A, 3)
    params = [movs(data, 0x735E4, 1), movs(data, 0x735E2, 2)]
    require(n == movs(data, 0x735E0, 3) == 100 and params == [2, 12], "Detector setup")
    smoothing, threshold = struct.unpack_from("<ff", data, 0x73600)
    require(struct.pack("<ff", smoothing, threshold) == struct.pack("<ff", 0.70, 0.24),
            "Changed smoothing or comparison")
    return {"layer_widths": dimensions(data), "slots_per_axis": n,
            "detector_parameters": params, "previous_score_weight": round(smoothing, 2),
            "threshold": round(threshold, 2), "counter_bits": 16,
            "new_score_required_each_record": False}


def packet(data):
    require(pool_word(data, 0x476F8, 1) == pool_word(data, 0x476FE, 5),
            "Processed object mismatch")
    require(movs(data, 0x4790C, 2) == 7 and movs(data, 0x4F2BE, 3) == 18,
            "Message or record type mismatch")
    require(memory(data, 0x4C41A, "str", 0, 2) ==
            memory(data, 0x4C578, "ldr", 4, 3) == 260, "Message handoff mismatch")
    require(memory(data, 0x58A9E, "strb", 4, 6) ==
            memory(data, 0x4F33E, "ldrb", 5, 3) == 1108, "Source flag mismatch")
    require(memory(data, 0x58ABE, "strh", 4, 3) ==
            memory(data, 0x4F34C, "ldrh", 5, 1) == 1110, "Software count mismatch")
    hw = memory(data, 0x4F354, "ldrh", 2, 1)
    require(hw == memory(data, 0x4F48A, "ldrh", 2, 1) == 2578 and
            memory(data, 0x4F35C, "ldrb", 2, 1) == hw + 2 and
            memory(data, 0x4F36E, "ldrb", 2, 6) == hw + 3, "Sensor fields mismatch")
    stores = [(0x4F350, "strh", 1), (0x4F360, "strh", 1), (0x4F358, "strh", 1),
              (0x4F378, "strb", 6), (0x4F36A, "strb", 3)]
    offsets = [memory(data, pc, op, 4, reg) - 8 for pc, op, reg in stores]
    marker = movs(data, 0x4F49C, 3)
    require(offsets == [49, 51, 53, 55, 56] and marker == 16, "R18 layout mismatch")
    require(memory(data, 0x4F48E, "strh", 4, 1) == offsets[0] + 8 and
            [memory(data, pc, "strb", 4, 3) for pc in (0x4F492, 0x4F496)] == [61, 62],
            "Unexpected hardware-only layout")
    return {"inner_offsets": dict(zip(("primary", "period", "alternate", "gait", "marker"),
                                      offsets)), "software_primary_marker": marker}


def audit(raw):
    data = reference(raw)
    links = {
        0x58502: 0x6870E, 0x5B2DC: 0x6870E, 0x687A0: 0x68580, 0x68596: 0x7AAB0,
        0x685A2: 0x7AAFC, 0x476FA: 0x58DD8, 0x59FE0: 0x58690, 0x58AAA: 0x73024,
        0x58AB6: 0x73030, 0x7303A: 0x67914, 0x73046: 0x6791C, 0x73062: 0x73608,
        0x73562: 0x734E4, 0x734F0: 0x73950, 0x7358A: 0x7345C, 0x736C8: 0x7347C,
        0x736DC: 0x7347C, 0x734D6: 0x73204, 0x737E2: 0x738D0, 0x73938: 0x738B2,
        0x738BE: 0x73862, 0x73914: 0x73862, 0x73888: 0x67EA8, 0x47914: 0xA3C7C,
        0x4791A: 0x9830C, 0x4C588: 0x4FC48, 0x4FC80: 0x4F294,
    }
    tails = {0x73026: 0x735C4, 0x735EA: 0x73508, 0x735B4: 0x7345C,
             0x73478: 0x73098, 0x738CA: 0x73828, 0x73930: 0x7384A}
    for pc, destination in {**links, **tails}.items():
        require(target(data, pc, pc in links) == destination, f"Changed edge at {pc:#x}")
    sites = direct_sites(data, (0x73030, 0x73608, 0x7347C, 0x738D0, 0x73950))
    for dest, pcs in sites.items():
        require(pcs == sorted(k for k, v in links.items() if v == dest), "Changed direct sites")
    checks(data, ANCHORS)
    return {"reference": "Maverick 50.41.1.0", "direct_edges_checked": len(links) + len(tails),
            "configuration": configuration(data), "selector": selector(data),
            "r18": packet(data), "general_sport_id_proven": False}


# Selected instruction checks complement the reference hash and resolved edges.
ANCHORS = {
    # Configuration table, flag slot, decoded state and zero-case dispatch
    0x7AAB0: 0x2916, 0x7AAB8: 0x3101FB02, 0x68716: 0x4604, 0x687A4: 0x73E0, 0x68588: 0x4601,
    0x685FE: 0x3010F89D, 0x68602: 0x2B01, 0x68604: 0xD0D1, 0x68606: 0x2B02, 0x68608: 0xD034,
    0x6860A: 0x2B00, 0x6860E: 0x1E63, 0x68610: 0x2B15, 0x68614: 0xF003E8DF,
    # Signed triples, scale, 400-byte separation, capped index and 100-slot loop
    0x591EA: 0x59AAF506, 0x591F6: 0x9A89EDDF, 0x591FA: 0x5AB1F506, 0x591FE: 0x5BB7F506,
    0x59204: 0x91AF109, 0x59208: 0xA02F10A, 0x5920C: 0xB0AF10B, 0x5921E: 0x3017F939,
    0x59226: 0x3017F93A, 0x59236: 0x6AA9EE66, 0x5923A: 0x3017F93B, 0x5923E: 0x6A01ECE8,
    0x59242: 0x7AA9EE67, 0x5924A: 0x7A63EDC8, 0x5925A: 0x7A29EE27, 0x59266: 0x7AC7ED88,
    0x59294: 0x42BB, 0x5929C: 0x3701, 0x5929E: 0x2C64, 0x592A0: 0xD1BC,
    # Processed result, conditional init, scratch load and early exits
    0x58DE6: 0x460D, 0x59FDE: 0x462B, 0x5869C: 0x461C, 0x58AA2: 0xB176, 0x58AA8: 0xB90B,
    0x58AB4: 0x4649, 0x58ABA: 0x3000F8B9, 0x58AC4: 0x6000F888, 0x73032: 0x460E, 0x73036: 0xB1B8,
    0x73038: 0xB1B1, 0x73040: 0xB190, 0x73042: 0x6883, 0x73044: 0xB183, 0x73050: 0x5389F504,
    0x73056: 0x3318, 0x7305A: 0x72A8F604, 0x7305E: 0x6118F604, 0x73066: 0x8030,
    # State initialization, shared latch and one-time count adjustment
    0x73514: 0x639EF500, 0x7351C: 0xA00ED83, 0x73520: 0x4688, 0x73522: 0x4617,
    0x73532: 0x9A60EEB0, 0x73556: 0xA49EEB0, 0x734F4: 0x8A03ED84, 0x7357A: 0x4642,
    0x7357E: 0x18F104, 0x73596: 0x463A, 0x735A6: 0x7021F504, 0x73470: 0x2264F8A0, 0x730E4: 0x4616,
    0x73194: 0x6244F8A4, 0x73410: 0x2244F8B4, 0x73418: 0x429A, 0x7341E: 0xAF66F4BF,
    0x73428: 0x324CF884, 0x73484: 0xB24CF890, 0x7349C: 0x324CF895, 0x734A6: 0xD10C,
    0x734B6: 0x3244F8B5, 0x734BC: 0x3B01, 0x734BE: 0x441C, 0x734DE: 0x3401,
    # Feature width, score reuse, detector calls, comparison and accumulation
    0x7352A: 0x22CC, 0x73632: 0xA3CF10C, 0x7364C: 0x3005, 0x7364E: 0x280F, 0x73652: 0x301F01E,
    0x73656: 0x9303, 0x736AA: 0x30C0F8C1, 0x736B0: 0x30C4F8C1, 0x736B6: 0x30C8F8C1,
    0x736C4: 0x18F104, 0x736D2: 0x4681, 0x736D8: 0x7021F504, 0x736E4: 0x4605, 0x736E8: 0xD05D,
    0x736EA: 0xA00ED96, 0x736F2: 0x639EF504, 0x736F6: 0x7A00EDD3, 0x736FA: 0x7AC0EEF4,
    0x736FE: 0xFA10EEF1, 0x73702: 0xBF4C, 0x73704: 0x4448, 0x73706: 0x1940, 0x73708: 0xB280,
    0x73720: 0x7A2DEDC3, 0x73730: 0x7A2EEDC3, 0x73740: 0x7A2FEDC3,
    # Gate, smoothing, layer links, dot product, bias, hidden clamp and scalar return
    0x737DC: 0xD416, 0x737E6: 0x7A03ED94, 0x737EA: 0xA04ED84, 0x737F2: 0x7AC7EE77,
    0x737F6: 0xA80EE27, 0x737FA: 0x7A05EDD4, 0x737FE: 0xA27EEA7, 0x73802: 0xA05ED84,
    0x73806: 0xA00ED86, 0x7380A: 0xE770, 0x7380C: 0xA05ED9F, 0x73810: 0xE7E9, 0x7395E: 0x609A,
    0x7396C: 0x608A, 0x73970: 0x60D9, 0x73972: 0x60CA, 0x73980: 0x2100, 0x73982: 0xC102E9C2,
    0x73986: 0x6003, 0x67EC2: 0xA27EEA7, 0x73876: 0x8921, 0x73896: 0xA80EE37, 0x7389E: 0xA00ED82,
    0x738A4: 0x8962, 0x7383A: 0x7AC0EEF5, 0x73844: 0x6003, 0x7390A: 0x68E3, 0x73912: 0xB98B,
    0x73928: 0xA00ED97,
    # Message 7, processed pointer, record type, stack handoff, marker and gait
    0x47918: 0x6045, 0x4BBA4: 0x880D, 0x4BBB2: 0x4604, 0x4BBC0: 0x2D07, 0x4BBC2: 0x8429F000,
    0x4C418: 0x684A, 0x4C576: 0x9301, 0x4C57C: 0x9300, 0x4FC48: 0x41F0E92D, 0x4FC4C: 0xB0A6,
    0x4FC70: 0x9B2D, 0x4FC72: 0x9301, 0x4FC74: 0x9B2C, 0x4FC76: 0x9300, 0x4FC7E: 0xA907,
    0x4FC88: 0x2170, 0x4FC8E: 0xA809, 0x4F298: 0x460C, 0x4F2C0: 0xB095, 0x4F2C8: 0x7263,
    0x4F2CA: 0x5720E9DD, 0x4F342: 0x5280F507, 0x4F346: 0x2B00, 0x4F348: 0x809FF000,
    0x4F364: 0x2B00, 0x4F366: 0x8099F040, 0x4F372: 0x2E02, 0x4F374: 0x8094F200, 0x4F49A: 0xE75F,
    0x4F49E: 0xE764, 0x4F4FA: 0x23FF, 0x4F4FC: 0x303FF884,
}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference_file", type=Path)
    print(json.dumps(audit(parser.parse_args().reference_file.read_bytes()), indent=2, sort_keys=True))
