#!/usr/bin/env python3
"""Read-only audit of STRAP sleep CSVs; no WHOOP scoring or stage re-estimation.

Windows are half-open Unix intervals. ISO arguments must include a UTC offset.
--allow-context accepts unstaged prefix/tail observations without extending the
declared sleep window or treating gaps between observations as coverage.
Raw CSVs and generated personal reports should remain outside source control.
"""
import argparse
import collections
import csv
import datetime as dt
import hashlib
import json
import math
from pathlib import Path
import statistics
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


def instant(value):
    parsed = dt.datetime.fromisoformat(value.replace('Z', '+00:00'))
    if parsed.utcoffset() is None:
        raise ValueError('ISO timestamps must include an explicit timezone offset')
    return int(parsed.timestamp())


def contiguous(rows):
    result = []
    for row in rows:
        if not result or row['unix'] != result[-1][-1]['unix'] + 1:
            result.append([])
        result[-1].append(row)
    return result


def rmssd(rows):
    """Mirror Hrv.evaluateRuns: missing RR/seconds and rejected beats break pairs."""
    clean = raw = pairs = 0
    squares = 0.0
    for run in contiguous(rows):
        previous = seed = None
        recent = []
        for row in run:
            values = row['rr']
            raw += len(values)
            if not values:
                previous = seed = None
                recent = []
                continue
            for value in values:
                if not 200 <= value <= 3000:
                    previous = seed = None
                    recent = []
                    continue
                if not recent:
                    if seed is None:
                        seed = value
                        continue
                    if abs(value - seed) > 0.2 * statistics.median([seed, value]):
                        seed = value
                        continue
                    clean += 1
                    recent.append(seed)
                    previous = seed
                    seed = None
                elif abs(value - statistics.median(recent)) > 0.2 * statistics.median(recent):
                    previous = seed = None
                    recent = []
                    continue
                if previous is not None:
                    squares += (value - previous) ** 2
                    pairs += 1
                clean += 1
                recent.append(value)
                recent = recent[-5:]
                previous = value
    return {'raw_beats': raw, 'clean_beats': clean, 'successive_pairs': pairs,
            'rmssd_ms': math.sqrt(squares / pairs) if clean >= 20 and pairs else None}


def load(path, allow_context=False):
    data = Path(path).read_bytes()
    rows = []
    bounds = set()
    versions = set()
    for record in csv.DictReader(data.decode('utf-8-sig').splitlines()):
        bounds.add((int(record['window_start_unix']), int(record['window_end_unix'])))
        versions.add(int(record['algorithm_version']))
        rows.append({'unix': int(record['unix']), 'hr': int(record['heart_rate_bpm']),
                     'rr': [int(value) for value in record['rr_ms'].split('|') if value],
                     'motion': float(record['dynamic_accel_g']) if record['dynamic_accel_g'] else None,
                     'stage': record['estimated_stage'], 'band_state': record['band_state'],
                     'hr_quality_flags': record['hr_quality_flags']})
    if len(bounds) != 1 or len(versions) != 1 or not rows:
        raise ValueError('Require one non-empty exported window and algorithm version')
    start, end = next(iter(bounds))
    rows.sort(key=lambda row: row['unix'])
    if len({row['unix'] for row in rows}) != len(rows):
        raise ValueError('Duplicate seconds: packet selection must be resolved before auditing')
    outside = [row for row in rows if row['unix'] < start or row['unix'] >= end]
    if start >= end or (outside and not allow_context):
        raise ValueError('CSV rows fall outside the declared half-open window')
    if any(row['stage'] for row in outside):
        raise ValueError('Context rows must have blank estimated_stage')
    return rows, start, end, next(iter(versions)), hashlib.sha256(data).hexdigest()


def display_zone(name, start):
    try:
        return ZoneInfo(name)
    except ZoneInfoNotFoundError:
        # Windows need not ship an IANA database. India has used UTC+05:30
        # throughout the post-1970 unsigned Unix range of band exports.
        # Do not generalize this fallback to historical/DST-bearing zones.
        if name in ('UTC', 'Etc/UTC'):
            return dt.timezone.utc
        if name == 'Asia/Kolkata' and start >= 0:
            return dt.timezone(dt.timedelta(hours=5, minutes=30), 'Asia/Kolkata')
        raise


def audit(rows, start, end, timezone='Asia/Kolkata'):
    if end <= start:
        raise ValueError('Window end must be after its start')
    zone = display_zone(timezone, start)
    def local(second):
        return dt.datetime.fromtimestamp(second, zone).isoformat()
    selected = [row for row in rows if start <= row['unix'] < end]
    valid = [row for row in selected if 35 <= row['hr'] <= 220]
    quiet = [row for row in valid if row['motion'] is not None
             and math.isfinite(row['motion']) and row['motion'] <= 0.10]
    runs = [run for run in contiguous(quiet) if len(run) >= 300]
    lowest = None
    for run in runs:
        total = sum(row['hr'] for row in run[:300])
        for index in range(len(run) - 299):
            if index:
                total += run[index + 299]['hr'] - run[index - 1]['hr']
            if lowest is None or total / 300 < lowest['bpm']:
                lowest = {'bpm': total / 300, 'start': local(run[index]['unix']),
                          'end_exclusive': local(run[index + 299]['unix'] + 1)}
    hrv = None
    for run in sorted(runs, key=len, reverse=True):
        candidate = rmssd(run)
        if candidate['rmssd_ms'] is not None:
            hrv = {**candidate, 'window_seconds': len(run), 'start': local(run[0]['unix']),
                   'end_exclusive': local(run[-1]['unix'] + 1)}
            break
    missing = []
    cursor = start
    for row in selected:
        if row['unix'] > cursor:
            missing.append({'start': local(cursor), 'end_exclusive': local(row['unix']),
                            'seconds': row['unix'] - cursor})
        cursor = row['unix'] + 1
    if cursor < end:
        missing.append({'start': local(cursor), 'end_exclusive': local(end), 'seconds': end - cursor})
    rr_gaps = sorted(contiguous([row for row in selected if not row['rr']]), key=len, reverse=True)
    return {'start': local(start), 'end_exclusive': local(end), 'expected_seconds': end - start,
            'observed_seconds': len(selected), 'valid_hr_seconds': len(valid),
            'missing_seconds': end - start - len(selected), 'missing_intervals': missing,
            'hr_mean_bpm': statistics.mean(row['hr'] for row in valid) if valid else None,
            'hr_median_bpm': statistics.median(row['hr'] for row in valid) if valid else None,
            'minimum_quiet_300_second_hr': lowest, 'longest_usable_quiet_hrv': hrv,
            'stored_stage_observed_seconds': dict(collections.Counter(row['stage'] or 'unclassified' for row in selected)),
            'stages_reestimated': False,
            'missing_rr_seconds': sum(not row['rr'] for row in selected),
            'longest_missing_rr_run_seconds': len(rr_gaps[0]) if rr_gaps else 0,
            'band_states_opaque': dict(collections.Counter(row['band_state'] for row in selected)),
            'hr_quality_flags_opaque': dict(collections.Counter(row['hr_quality_flags'] for row in selected))}


def aggregate_stage_bounds(totals, start, end, overlap_start, overlap_end, tolerance=0):
    """Feasible marginal stage durations from aggregates, not inferred epochs.

    Bounds for each stage are conditional on the other stages filling the
    reference window. Bounds for different stages need not be attainable
    simultaneously. 'restorative' is bounded as a group, not by summing bounds.
    """
    stages = ("wake", "light", "deep", "rem")
    if type(totals) is not dict or set(totals) != set(stages):
        raise ValueError("reference stage totals must contain wake, light, deep and rem")
    if type(tolerance) is not int or not 0 <= tolerance <= 60:
        raise ValueError("reference stage tolerance must be an integer from 0 to 60 seconds")
    duration = end - start
    if duration <= 0 or not start <= overlap_start <= overlap_end <= end:
        raise ValueError("invalid reference and common window")
    if any(type(totals[k]) is not int or not 0 <= totals[k] <= duration + tolerance for k in stages):
        raise ValueError("reference stage totals must be nonnegative integer seconds")
    lower = {k: max(0, totals[k] - tolerance) for k in stages}
    upper = {k: min(duration, totals[k] + tolerance) for k in stages}
    if not sum(lower.values()) <= duration <= sum(upper.values()):
        raise ValueError("reference stage totals cannot fill the reference window")
    shared = overlap_end - overlap_start
    outside = duration - shared

    def bound(group):
        other = set(stages) - set(group)
        full_min = max(sum(lower[k] for k in group), duration - sum(upper[k] for k in other))
        full_max = min(sum(upper[k] for k in group), duration - sum(lower[k] for k in other))
        return {
            'common_min_seconds': max(0, full_min - outside),
            'common_max_seconds': min(shared, full_max),
            'outside_min_seconds': max(0, full_min - shared),
            'outside_max_seconds': min(outside, full_max),
        }

    return {
        "method": "aggregate marginal bounds only; positions and epoch agreement unknown",
        "reference_seconds": duration,
        "common_seconds": shared,
        "outside_common_seconds": outside,
        "per_stage_absolute_tolerance_seconds": tolerance,
        "stage_bounds": {k: bound((k,)) for k in stages} | {"restorative": bound(("deep", "rem"))},
    }




def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('csv')
    parser.add_argument('--timezone', default='Asia/Kolkata')
    parser.add_argument('--reference-start', type=instant)
    parser.add_argument('--reference-end', type=instant)
    parser.add_argument('--allow-context', action='store_true',
                        help='Accept unstaged observations outside the saved window; canonical metrics remain clipped')
    parser.add_argument('--reference-stage-totals', type=Path,
                        help='Optional JSON object of wake/light/deep/rem totals in integer seconds')
    parser.add_argument('--reference-stage-tolerance-seconds', type=int, default=0,
                        help='Absolute rounding tolerance per reported reference stage')
    args = parser.parse_args()
    if (args.reference_start is None) != (args.reference_end is None):
        parser.error('Supply both reference bounds with explicit timezone offsets')
    if args.reference_stage_totals is not None and args.reference_start is None:
        parser.error('Reference stage totals require both reference bounds')
    if args.reference_stage_tolerance_seconds and args.reference_stage_totals is None:
        parser.error('Reference stage tolerance requires a totals file')
    rows, start, end, version, digest = load(args.csv, allow_context=args.allow_context)
    report = {'source_sha256': digest, 'algorithm_version': version,
              'exported_window': audit(rows, start, end, args.timezone)}
    if args.allow_context:
        # load rejects duplicate seconds. These are observation counts, not
        # the elapsed span between the first and last context record.
        report['context_observations'] = {
            'observed_prefix_seconds': sum(row['unix'] < start for row in rows),
            'observed_tail_seconds': sum(row['unix'] >= end for row in rows),
        }
    if args.reference_start is not None:
        report['reference_window_available_data_only'] = audit(rows, args.reference_start, args.reference_end, args.timezone)
        lo, hi = max(start, args.reference_start), min(end, args.reference_end)
        report['intersection'] = audit(rows, lo, hi, args.timezone) if lo < hi else None
        if args.reference_stage_totals is not None:
            try:
                with args.reference_stage_totals.open('rb') as handle:
                    raw = handle.read(4097)
                if len(raw) > 4096:
                    raise ValueError('reference stage totals file is too large')
                def unique_fields(pairs):
                    fields = {}
                    for name, value in pairs:
                        if name in fields:
                            raise ValueError('duplicate reference stage total')
                        fields[name] = value
                    return fields
                totals = json.loads(raw, object_pairs_hook=unique_fields)
                # Empty intersections still have well-defined aggregate bounds.
                common_start = min(lo, args.reference_end)
                common_end = max(common_start, hi)
                report['reference_stage_aggregate_bounds'] = aggregate_stage_bounds(
                    totals, args.reference_start, args.reference_end, common_start, common_end,
                    args.reference_stage_tolerance_seconds)
            except (OSError, ValueError, RecursionError) as exc:
                parser.error(str(exc))
    print(json.dumps(report, indent=2, allow_nan=False))


if __name__ == '__main__':
    main()
