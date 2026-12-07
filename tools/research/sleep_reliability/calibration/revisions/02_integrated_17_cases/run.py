#!/usr/bin/env python3
"""Compare immutable before-ref with actual candidate source; no checkout writes."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

BEFORE = '5da692107f6b3ddb1dff8a67560916fab212b9cc'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def block(source, marker):
    start = source.index(marker)
    first = source.index('{', start)
    level = 0
    for i in range(first, len(source)):
        if source[i] == '{':
            level += 1
        elif source[i] == '}':
            level -= 1
            if level == 0:
                return source[start:i + 1]
    raise ValueError(marker)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', required=True, type=Path)
    parser.add_argument('--swiftc', required=True, type=Path)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--before-ref', default=BEFORE)
    parser.add_argument('--candidate-ref', default='WORKTREE')
    parser.add_argument('--xctest-file', type=Path,
                        default=Path('ios/StrapTests/RecoveryNightBindingRegressionTests.swift'))
    args = parser.parse_args()
    root, out = args.root.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    test_path = args.xctest_file if args.xctest_file.is_absolute() else root / args.xctest_file
    original_tests = test_path.read_bytes()
    tests = original_tests.decode()
    assert tests.count('@testable import Strap') == 1
    tests = tests.replace('@testable import Strap\n', '')
    names = re.findall(r'^    func (test\w+)\(', tests, re.MULTILINE)
    assert len(names) >= 12, 'Expected complete test fixture.'
    # Redirect only the private fixture gateway. Test methods/assertions and
    # real session constructors stay unchanged. Both source revisions traverse
    # their actual BandLink method body, including candidate delegation.
    gateway = block(tests, 'private func assessment(')
    invocation = re.compile(r'DailyAnalysis\.recoveryAssessment\(for: night, in: rows, immediateDay: immediate,\s*sleepNeedHours: 8, calendar: calendar\)')
    redirected, count = invocation.subn(
        'BandLinkAdapter(days: rows, immediateRecoveryDay: immediate, needHours: 8).invoke(night, calendar: calendar)', gateway)
    assert count == 1, 'Review changed fixture gateway instead of modifying assertions.'
    tests = tests.replace(gateway, redirected)
    (out / 'fixture_original.swift').write_bytes(original_tests)
    runner = '\nXCTMain([testCase([\n' + ',\n'.join(
        f'("{n}", RecoveryNightBindingRegressionTests.{n})' for n in names) + '\n])])\n'
    summary = {
        'compiler_version': subprocess.check_output([str(args.swiftc), '--version'], text=True).strip(),
        'runner_sha256': sha(Path(__file__).read_bytes()),
        'test_source': str(test_path), 'test_sha256': sha(original_tests), 'test_methods': names,
        'scope': 'Native Linux XCTest of exact source slices and composed recovery selection/scoring; not an iOS app or hardware run.',
        'adapters': [
            'BandLinkAdapter supplies three fields and includes the exact private recoveryAssessment method from each revision.',
            'The private test assessment gateway is redirected to BandLinkAdapter; test methods/assertions and full SleepSession constructors stay unchanged.',
            'SleepSession is its exact prefix through lifecycleID, with closing brace appended; CoachFormat and required AnalysisTypes are exact source slices.',
            'Remove @testable import Strap because test and source slices share the executable module.',
            'Actual UserDefaults files, UI/Combine, BLE, detector/stager physiology and PSG are not exercised.'
        ], 'runs': {},
    }
    with tempfile.TemporaryDirectory(prefix='strap-recovery-binding-') as temporary:
        build = Path(temporary)
        for label, ref in [('before', args.before_ref), ('candidate', args.candidate_ref)]:
            commit = subprocess.check_output(['git', '-C', str(root), 'rev-parse',
                'HEAD' if ref == 'WORKTREE' else ref + '^{commit}'], text=True).strip()
            source_hashes = {}

            def read(path):
                raw = (root / path).read_bytes() if ref == 'WORKTREE' else subprocess.check_output(
                    ['git', '-C', str(root), 'show', f'{commit}:{path}'])
                source_hashes[path] = sha(raw)
                return raw.decode()

            types = read('ios/Strap/Analysis/AnalysisTypes.swift')
            daily = read('ios/Strap/Analysis/CaptureAnalysis.swift')
            recovery = read('ios/Strap/Analysis/Recovery.swift')
            dated = read('ios/Strap/Analysis/RecoveryDiagnostics.swift')
            link = read('ios/Strap/Band/BandLink.swift')
            reliability = read('ios/Strap/Analysis/SleepReliabilityV5.swift')
            journal = read('ios/Strap/JournalStore.swift')
            session = read('ios/Strap/Analysis/SleepSession.swift')
            coach = read('ios/Strap/SleepCoach.swift')
            chunks = ['import Foundation', 'import XCTest']
            for marker in ('enum Stats {', 'struct Baseline:', 'public enum RecoveryLevel:',
                           'struct RecoveryResult:', 'struct DayMetrics:', 'struct NightSpan:', 'struct SleepPeriod:',
                           'enum SleepStage:', 'struct SleepStageSegment:', 'struct SleepStaging:'):
                chunks.append(block(types, marker))
            chunks.append(session[:session.index('    /// Match only overlapping refinements')] + '}\n')
            chunks.append(block(coach, 'enum CoachFormat {'))
            chunks.append('enum JournalStore {\n' + block(journal, 'static func dayKey(') + '\n}')
            chunks.append('enum SleepReliabilityV5 {\n' + block(reliability, 'static func wakeDayCalendar(') + '\n}')
            constants_start = recovery.index('static let minBaselineDays')
            constants = recovery[constants_start:recovery.index('/// Baseline-relative', constants_start)]
            chunks.append('enum Recovery {\n' + constants + block(recovery, 'static func score(') + '\n' +
                          block(recovery, 'static func logistic(') + '\n}')
            daily_methods = [block(daily, 'static func recoveryDay('), block(daily, 'static func baseline(')]
            if 'static func recoveryAssessment(' in daily:
                daily_methods.append(block(daily, 'static func recoveryAssessment('))
            elif label == 'candidate':
                raise ValueError('Candidate must contain the actual integrated helper.')
            rolling = re.search(r'    static let rollingBaselineDays = \d+', daily).group().strip()
            chunks.append('enum DailyAnalysis {\n' + rolling + '\n' + '\n'.join(daily_methods) + '\n}')
            chunks.append(block(dated, 'struct DatedRecovery:'))
            band_method = block(link, 'private func recoveryAssessment(')
            if label == 'candidate':
                assert 'DailyAnalysis.recoveryAssessment(' in band_method, 'Actual candidate BandLink must delegate.'
            chunks.append('struct BandLinkAdapter {\nlet days: [DayMetrics]\nlet immediateRecoveryDay: DayMetrics?\nlet needHours: Double\n' +
                band_method + '\nfunc invoke(_ session: SleepSession, calendar: Calendar) -> DatedRecovery { recoveryAssessment(for: session, calendar: calendar) }\n}')
            generated = '\n\n'.join(chunks) + '\n' + tests + runner
            (out / f'{label}_generated.swift').write_text(generated)
            script = build / 'main.swift'
            script.write_text(generated)
            binary = build / label
            compiled = subprocess.run([str(args.swiftc), str(script), '-o', str(binary)], text=True, capture_output=True)
            (out / f'{label}_compile.log').write_text(compiled.stdout + compiled.stderr)
            record = {'ref': ref, 'git_commit': commit, 'source_sha256': source_hashes,
                      'generated_sha256': sha(generated.encode()), 'compile_returncode': compiled.returncode}
            summary['runs'][label] = record
            if compiled.returncode:
                (out / 'manifest.json').write_text(json.dumps(summary, indent=2) + '\n')
                raise RuntimeError(compiled.stderr)
            ran = subprocess.run([str(binary)], text=True, capture_output=True)
            log = ran.stdout + ran.stderr
            (out / f'{label}.log').write_text(log)
            counts = re.findall(r'Executed (\d+) tests?, with (\d+) failures?', log)
            record.update({'run_returncode': ran.returncode,
                'executed': int(counts[-1][0]) if counts else None,
                'assertion_failures': int(counts[-1][1]) if counts else None,
                'failed_methods': re.findall(r"Test Case 'RecoveryNightBindingRegressionTests\.(test\w+)' failed", log)})
            if ref == 'WORKTREE':
                changed = [p for p, digest in source_hashes.items() if sha((root / p).read_bytes()) != digest]
                record['worktree_sources_changed_during_run'] = changed
                assert not changed, 'Source changed during run; preserve output and repeat frozen snapshot.'
            print(json.dumps({label: {k: record[k] for k in ('executed', 'assertion_failures', 'failed_methods', 'run_returncode')}}))
    summary['unchanged_protected_inputs'] = {
        p: summary['runs']['before']['source_sha256'][p] == summary['runs']['candidate']['source_sha256'][p]
        for p in ('ios/Strap/Analysis/Recovery.swift', 'ios/Strap/Analysis/AnalysisTypes.swift')
    }
    (out / 'manifest.json').write_text(json.dumps(summary, indent=2) + '\n')
    assert all(summary['unchanged_protected_inputs'].values()), 'Scoring inputs changed outside narrow scope.'
    assert summary['runs']['before']['run_returncode'] != 0, 'Expected immutable-before defects no longer reproduced.'
    assert summary['runs']['candidate']['run_returncode'] == 0, 'Integrated candidate violates a preservation case.'


if __name__ == '__main__':
    main()
