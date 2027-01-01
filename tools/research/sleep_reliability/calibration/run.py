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
    assert len(names) >= 21, 'Expected complete final test fixture.'
    # Redirect only the private fixture gateway. Test methods/assertions and
    # real session constructors stay unchanged. Both source revisions traverse
    # their actual BandLink method body, including candidate delegation.
    gateway = block(tests, 'private func assessment(')
    invocation = re.compile(r'DailyAnalysis\.recoveryAssessment\(for: night, in: rows, immediateDay: immediate,\s*sleepNeedHours: 8, calendar: calendar\)')
    redirected, count = invocation.subn(
        'BandLinkAdapter(days: rows, immediateRecoveryDay: immediate, needHours: 8).invoke(night, calendar: calendar)', gateway)
    assert count == 1, 'Review changed fixture gateway instead of modifying assertions.'
    tests = tests.replace(gateway, redirected)
    nil_names = [name for name in names if name.startswith('testNilSession')]
    assert len(nil_names) == 4, 'Review any change to candidate-only readiness tests.'
    nil_invocation = re.compile(r'DailyAnalysis\.recoveryAssessment\(for: nil, in: ([^\n]+),\s*sleepNeedHours: 8, date: date, calendar: india\)')
    tests, nil_count = nil_invocation.subn(
        lambda match: 'BandLinkAdapter(days: ' + match.group(1) + ', immediateRecoveryDay: nil, needHours: 8).invoke(nil, date: date, calendar: india)', tests)
    assert nil_count == 4, 'All new nil-session invocations must traverse actual candidate BandLink.'
    (out / 'fixture_original.swift').write_bytes(original_tests)
    summary = {
        'compiler_version': subprocess.check_output([str(args.swiftc), '--version'], text=True).strip(),
        'runner_sha256': sha(Path(__file__).read_bytes()),
        'test_source': str(test_path), 'test_sha256': sha(original_tests), 'test_methods': names,
        'candidate_only_tests': nil_names,
        'before_comparison_scope': 'The before commit has no optional-session assessment API. Its original 17 applicable tests run; the four new API controls run only on candidate, without fabricating an old wrapper.',
        'scope': 'Native Linux XCTest of exact source slices and composed recovery selection/scoring; not an iOS app or hardware run.',
        'adapters': [
            'BandLinkAdapter supplies three fields and includes the exact private recoveryAssessment method from each revision.',
            'The private test gateway and four candidate nil-session call sites are redirected to BandLinkAdapter. All fixture values and assertions stay unchanged; explicit date is forwarded to the actual candidate method.',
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
            review_sources = {
                'ios/Strap/AppStore.swift': read('ios/Strap/AppStore.swift'),
                'ios/Strap/DashboardView.swift': read('ios/Strap/DashboardView.swift'),
                'ios/Strap/HealthView.swift': read('ios/Strap/HealthView.swift'),
            }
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
                assert 'session: SleepSession?' in band_method and 'date: date' in band_method
            run_tests = tests
            run_names = names
            if label == 'before':
                run_names = [name for name in names if name not in nil_names]
                for name in nil_names:
                    run_tests = run_tests.replace(block(run_tests, '    func ' + name + '('), '')
            runner = '\nXCTMain([testCase([\n' + ',\n'.join(
                f'("{name}", RecoveryNightBindingRegressionTests.{name})' for name in run_names) + '\n])])\n'
            invoke = ('func invoke(_ session: SleepSession?, date: Date = Date(), calendar: Calendar) -> DatedRecovery { recoveryAssessment(for: session, date: date, calendar: calendar) }'
                      if label == 'candidate' else
                      'func invoke(_ session: SleepSession, calendar: Calendar) -> DatedRecovery { recoveryAssessment(for: session, calendar: calendar) }')
            chunks.append('struct BandLinkAdapter {\nlet days: [DayMetrics]\nlet immediateRecoveryDay: DayMetrics?\nlet needHours: Double\n' +
                band_method + '\n' + invoke + '\n}')
            generated = '\n\n'.join(chunks) + '\n' + run_tests + runner
            (out / f'{label}_generated.swift').write_text(generated)
            script = build / 'main.swift'
            script.write_text(generated)
            binary = build / label
            compiled = subprocess.run([str(args.swiftc), str(script), '-o', str(binary)], text=True, capture_output=True)
            (out / f'{label}_compile.log').write_text(compiled.stdout + compiled.stderr)
            record = {'ref': ref, 'git_commit': commit, 'source_sha256': source_hashes,
                      'generated_sha256': sha(generated.encode()), 'compile_returncode': compiled.returncode,
                      'executed_test_methods': run_names, 'review_only_source_paths': list(review_sources)}
            if label == 'candidate':
                baseline_getter = block(link, 'var baseline: Baseline?')
                count_getter = block(link, 'var recoveryBaselineDayCount: Int')
                result_getter = block(link, 'var recovery: RecoveryResult')
                app = review_sources['ios/Strap/AppStore.swift']
                dashboard = review_sources['ios/Strap/DashboardView.swift']
                health = review_sources['ios/Strap/HealthView.swift']
                record['read_only_wiring_checks'] = {
                    'baseline_uses_canonical_assessment': 'recoveryAssessment(for: latestSleepSession).baseline' in baseline_getter,
                    'count_uses_eligible_rows_before_variance': 'recoveryAssessment(for: latestSleepSession).baselineDays.count' in count_getter,
                    'result_preserves_pending_publication_guard': result_getter.index('latestSleepPublicationPending == true') < result_getter.index('return recoveryAssessment(for: latestSleepSession).result'),
                    'app_count_uses_band_not_display_import_union': 'band.recoveryBaselineDayCount' in block(app, 'var recoveryBaselineDayCount: Int'),
                    'app_readiness_uses_same_count': 'recoveryBaselineDayCount >= Recovery.minBaselineDays' in block(app, 'var hasRecoveryBaseline: Bool'),
                    'dashboard_count_uses_qualified_history': 'min(store.recoveryBaselineDayCount, Recovery.minBaselineDays)' in block(dashboard, 'private var filledDays: Int'),
                    'dashboard_copy_names_measured_prior_days': 'prior days with measured HRV and resting heart rate' in dashboard,
                    'legacy_health_chip_uses_same_count': 'store.recoveryBaselineDayCount' in block(health, 'private var baselineChip: String'),
                }
                assert all(record['read_only_wiring_checks'].values()), 'Readiness wiring differs from reviewed contract.'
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
