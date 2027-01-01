#!/usr/bin/env python3
"""Native isolated source reproduction; never edits the supplied checkout."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile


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
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', required=True, type=Path)
    parser.add_argument('--swiftc', required=True, type=Path)
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    args.out.mkdir(parents=True, exist_ok=True)
    sources = {}

    def read(name):
        text = (args.root / name).read_text()
        sources[name] = hashlib.sha256(text.encode()).hexdigest()
        return text

    types = read('ios/Strap/Analysis/AnalysisTypes.swift')
    daily = read('ios/Strap/Analysis/CaptureAnalysis.swift')
    recovery = read('ios/Strap/Analysis/Recovery.swift')
    dated = read('ios/Strap/Analysis/RecoveryDiagnostics.swift')
    link = read('ios/Strap/Band/BandLink.swift')
    reliability = read('ios/Strap/Analysis/SleepReliabilityV5.swift')
    journal = read('ios/Strap/JournalStore.swift')
    chunks = ['import Foundation', 'import XCTest']
    for marker in ('enum Stats {', 'struct Baseline:', 'public enum RecoveryLevel:',
                   'struct RecoveryResult:', 'struct DayMetrics:', 'struct NightSpan:'):
        chunks.append(block(types, marker))
    chunks.append('struct SleepSession { let startUnix: Int; let endUnix: Int; let timezoneIdentifier: String? }')
    chunks.append('enum JournalStore {' + block(journal, 'static func dayKey(') + '}')
    chunks.append('enum SleepReliabilityV5 {' + block(reliability, 'static func wakeDayCalendar(') + '}')
    constants_start = recovery.index('static let minBaselineDays')
    constants = recovery[constants_start:recovery.index('/// Baseline-relative', constants_start)]
    chunks.append('enum Recovery {\n' + constants + block(recovery, 'static func score(') + '\n' + block(recovery, 'static func logistic(') + '\n}')
    chunks.append('enum DailyAnalysis { static let rollingBaselineDays = 28\n' +
                  block(daily, 'static func recoveryDay(') + '\n' + block(daily, 'static func baseline(') + '\n}')
    chunks.append(block(dated, 'struct DatedRecovery:'))
    baseline = ('struct BandLinkAdapter { let days: [DayMetrics]; let immediateRecoveryDay: DayMetrics?; let needHours: Double\n' +
                block(link, 'private func recoveryAssessment(') +
                '\nfunc invoke(_ session: SleepSession, calendar: Calendar) -> DatedRecovery { recoveryAssessment(for: session, calendar: calendar) }\n}\n' +
                'extension DailyAnalysis { static func recoveryAssessment(for session: SleepSession, in days: [DayMetrics], immediateDay: DayMetrics? = nil, sleepNeedHours: Double, calendar: Calendar = .current) -> DatedRecovery { BandLinkAdapter(days: days, immediateRecoveryDay: immediateDay, needHours: sleepNeedHours).invoke(session, calendar: calendar) } }')
    tests = (here / 'RecoveryNightBindingRegressionTests.swift').read_text()
    names = re.findall(r'    func (test\w+)\(', tests)
    runner = '\nXCTMain([testCase([\n' + ',\n'.join(f'("{n}", RecoveryNightBindingRegressionTests.{n})' for n in names) + '\n])])\n'
    summary = {
        'head': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=args.root, text=True).strip(),
        'source_sha256': sources,
        'swift_version': subprocess.check_output([str(args.swiftc), '--version'], text=True).strip(),
        'test_count': len(names),
        'adapters': ['SleepSession stores only the three fields used by these source functions.',
                     'BandLinkAdapter copies the current private method body verbatim without CoreBluetooth/Combine.',
                     'DayMetrics, Baseline, DatedRecovery, scoring, date key and selected-row functions are extracted unchanged.',
                     'No UIKit, actual UserDefaults file, BLE transport, capture physiology or PSG was executed.'],
        'runs': {},
    }
    with tempfile.TemporaryDirectory(prefix='strap-calibration-history-') as tmp:
        temp = Path(tmp)
        for name, implementation in [('baseline', baseline), ('proposal', (here / 'ProposedRecoveryAssessment.swift').read_text())]:
            generated = '\n\n'.join(chunks) + '\n' + implementation + '\n' + tests + runner
            (args.out / f'{name}_generated.swift').write_text(generated)
            script = temp / 'main.swift'
            script.write_text(generated)
            binary = temp / name
            command = [str(args.swiftc), str(script), '-o', str(binary)]
            compile_run = subprocess.run(command, text=True, capture_output=True)
            (args.out / f'{name}_compile.log').write_text(compile_run.stdout + compile_run.stderr)
            if compile_run.returncode:
                raise RuntimeError(compile_run.stderr)
            run = subprocess.run([str(binary)], text=True, capture_output=True)
            (args.out / f'{name}.log').write_text(run.stdout + run.stderr)
            summary['runs'][name] = {'returncode': run.returncode,
                'generated_sha256': hashlib.sha256(generated.encode()).hexdigest()}
            print(name, 'exit=', run.returncode)
            print('\n'.join(line for line in run.stdout.splitlines() if 'Executed ' in line or 'error:' in line))
    (args.out / 'manifest.json').write_text(json.dumps(summary, indent=2) + '\n')
    assert summary['runs']['baseline']['returncode'] != 0, 'Expected source defect no longer reproduces; review source.'
    assert summary['runs']['proposal']['returncode'] == 0, 'Proposal violates a preservation case.'


if __name__ == '__main__':
    main()
