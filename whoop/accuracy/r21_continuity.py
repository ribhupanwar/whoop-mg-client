"""Aggregate-only R21 motion input continuity census, not a classifier."""

import struct


def audit_live_r21_continuity(blocks):
    """Count strict reference-profile spans without inventing missing samples.

    Input is one capture's CRC-qualified live R21 inners in received order.
    The extra consecutive index / fixed metadata checks are diagnostic only;
    they do not redefine decoder acceptance or the existing feature model.
    No timestamp, feature vector, activity label or raw sample is returned.
    """
    out = dict(blocks=0, full_count_blocks=0, reference_profile_blocks=0,
               eligible_blocks=0, partial_blocks=0, rail_blocks=0,
               accel_rail_vectors=0, gyro_rail_vectors=0,
               nonreference_metadata_blocks=0, invalid_subsecond_blocks=0,
               adjacent_pairs=0, contiguous_timestamp_pairs=0,
               consecutive_index_pairs=0, stable_config_pairs=0,
               strict_runs=0, longest_strict_run_blocks=0,
               strict_overlapping_input_windows=0,
               strict_disjoint_input_windows=0, strict_tail_blocks=0)
    previous = None
    run = 0

    def close_run():
        nonlocal run
        if run:
            out["strict_runs"] += 1
            out["longest_strict_run_blocks"] = max(out["longest_strict_run_blocks"], run)
            out["strict_overlapping_input_windows"] += max(0, run - 9)
            out["strict_disjoint_input_windows"] += run // 10
            out["strict_tail_blocks"] += run % 10
            run = 0

    for b in blocks:
        if len(b) != 1232 or b[:2] != b"\x2b\x15":
            raise ValueError("expected live R21 inner")
        index, unix, sub = struct.unpack_from("<IIH", b, 3)
        ac, gc = struct.unpack_from("<H", b, 16)[0], struct.unpack_from("<H", b, 622)[0]
        if ac > 100 or gc > 100 or not (ac or gc):
            raise ValueError("invalid R21 counts")
        config = b[13:20] + b[620:632]
        reference = (b[13:16] == b"\x04\x64\x00" and b[18:20] == b"\x03\x00"
                     and b[620:622] == b"\x64\x00"
                     and b[624:632] == b"\x05\x02" + bytes(6))
        full = ac == gc == 100
        rails = []
        for count, offsets in ((ac, (20, 220, 420)), (gc, (632, 832, 1032))):
            axes = [struct.unpack_from(f"<{count}h", b, off) for off in offsets]
            rails.append(sum(any(v in (-32768, 32767) for v in triple)
                             for triple in zip(*axes)))
        out["blocks"] += 1
        out["full_count_blocks"] += full
        out["reference_profile_blocks"] += reference
        out["partial_blocks"] += not full
        out["rail_blocks"] += any(rails)
        out["accel_rail_vectors"] += rails[0]
        out["gyro_rail_vectors"] += rails[1]
        out["nonreference_metadata_blocks"] += not reference
        out["invalid_subsecond_blocks"] += sub >= 32768
        tick = unix * 32768 + sub
        eligible = full and reference and sub < 32768 and not any(rails)
        out["eligible_blocks"] += eligible
        contiguous = False
        if previous is not None:
            prev_tick, prev_index, prev_config = previous
            timing_ok = tick == prev_tick + 32768
            index_ok = index == (prev_index + 1) % (1 << 32)
            config_ok = config == prev_config
            out["adjacent_pairs"] += 1
            out["contiguous_timestamp_pairs"] += timing_ok
            out["consecutive_index_pairs"] += index_ok
            out["stable_config_pairs"] += config_ok
            contiguous = timing_ok and index_ok and config_ok
        if not eligible or not contiguous:
            close_run()
        if eligible:
            run += 1
        previous = tick, index, config
    close_run()
    return out
