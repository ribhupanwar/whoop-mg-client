"""Aggregate-only evidence census of CRC-qualified MG notification frames.

The numeric type and event counters are observations, not an activity
classifier. Unknown event IDs remain unknown; an absent event in a capture
is not proof that firmware never emits it. The CLI uses the existing strict
capture reassembler; no BLE, API or proprietary model calls are made.
"""
from collections import Counter
import struct


KNOWN_EVENT_NAMES = {9: 'WRIST_ON', 12: 'BLE_CONNECTION_DOWN',
                     14: 'DOUBLE_TAP', 123: 'GENERIC_FIRMWARE_EVENT'}


def census(frames, decoded_event_ids=None):
    """Count raw headers; optional cross-check against capture decoder events.

    Event ID layout agrees with the Gen5 decoder in whoop/packets.py:
    Type 0x30, event ID as little-endian u16 at inner offset 2.
    No raw bodies, timestamps, identities or guessed labels leave this audit.
    """
    types, events, routes = Counter(), Counter(), Counter()
    for channel, inner in frames:
        if not inner:
            raise ValueError('empty CRC-qualified inner')
        kind = inner[0]
        types[kind] += 1
        routes[(channel, kind)] += 1
        if kind == 0x30:
            if len(inner) < 4:
                raise ValueError('truncated event header')
            events[struct.unpack_from('<H', inner, 2)[0]] += 1
    if decoded_event_ids is not None and events != Counter(decoded_event_ids):
        raise ValueError('raw/decoded event census mismatch')
    return {'frames': sum(types.values()),
            'packet_types': {str(k): v for k, v in sorted(types.items())},
            'routes': [{'channel': c, 'type': t, 'count': n}
                       for (c,t),n in sorted(routes.items())],
            'events': [{'id': k, 'count': v, 'known_name': KNOWN_EVENT_NAMES.get(k)}
                       for k,v in sorted(events.items())],
            'type51': types[51], 'type52': types[52],
            'event_decoder_count_matched': decoded_event_ids is not None,
            'sport_producer_status': 'not_established_by_census'}


def report(rows, reassemble):
    """Reassemble and cross-check one capture, without trusting logged inners alone."""
    rows = list(rows)
    ids = [row['event_id'] for row in rows
           if row.get('type') == 'decoded' and row.get('kind') == 'event']
    return census(reassemble(rows), ids)


def main():
    import argparse
    import json
    from tools.benchmark_activity_mg_capture import reassemble
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('capture', nargs='+')
    args = parser.parse_args()
    results = []
    for path in args.capture:
        with open(path, encoding='utf-8') as f:
            results.append(report((json.loads(line) for line in f if line.strip()), reassemble))
    print(json.dumps(results, indent=2))


if __name__ == '__main__':
    main()
