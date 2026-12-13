import XCTest
@testable import Strap

/// Dense synthetic fixture mirrored in tests/test_sleep_bathroom_continuity.py.
final class SleepBathroomContinuityTests: XCTestCase {
    private let departure = 1_796_086_260 // 2026-12-01 06:21 in Asia/Kolkata
    private var onset: Int { departure - 7 * 3600 }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    private enum Interruption {
        case bathroom, missing, offWrist, workout
    }

    private func capture(gap: Int, resumption: Int, interruption: Interruption = .bathroom,
                         returnState: Int = 2) -> (rows: [V18Sample], wake: Int) {
        let resume = departure + gap * 60
        let wake = resume + resumption * 60
        func rows(_ start: Int, _ end: Int, _ hr: Int, _ motion: Double, _ state: Int,
                  worn: Bool = true) -> [V18Sample] {
            (start..<end).map { unix in
                V18Sample(
                    header: BandRecordHeader(version: 18, flags: worn ? 0x80 : 0,
                                             recordIndex: UInt32(unix), unix: UInt32(unix), subsecQ15: 0),
                    heartRate: hr, rrIntervalsMS: [], dynamicAccelG: motion,
                    gravityXG: 0, gravityYG: 0, gravityZG: 1,
                    stepCounter: nil, stepCadence: nil, activityClass: 0,
                    skinTempC: nil, tempAux1C: nil, tempAux2C: nil,
                    sleepStateByte: state << 4, sleepState: state,
                    cardiacFlags: nil, hrQualityFlags: nil,
                    spo2CandidateRaw: nil, spo2CandidatePct: nil,
                    spo2CandidateKind: .absent,
                    signalQualityLogVariance: nil, psnrB: nil, psnrA: nil
                )
            }
        }
        let gapRows: [V18Sample]
        switch interruption {
        case .bathroom: gapRows = rows(departure, resume, 78, 0.22, 3)
        case .missing: gapRows = []
        case .offWrist: gapRows = rows(departure, resume, 0, 0.22, 3, worn: false)
        case .workout: gapRows = rows(departure, resume, 108, 0.22, 3)
        }
        var samples = rows(onset - 600, onset, 85, 0.3, 0)
        samples += rows(onset, departure, 55, 0.008, 2)
        samples += gapRows
        samples += rows(resume, wake, 55, 0.008, returnState)
        samples += rows(wake, wake + 600, 83, 0.22, 3)
        return (samples, wake)
    }

    func testDenseBathroomResumptionAcrossUTCMidnight() {
        for minutes in [10, 17, 30, 45] {
            let fixture = capture(gap: 7, resumption: minutes)
            let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
            XCTAssertEqual(periods.map(\.startUnix), [onset], "\(minutes) minutes")
            XCTAssertEqual(periods.map { $0.endUnix + 1 }, [fixture.wake], "\(minutes) minutes")
        }
    }

    func testDetectedMorningReturnMergesButLongLieInStaysSeparate() {
        for minutes in [30, 45] {
            let fixture = capture(gap: 7, resumption: minutes)
            let periods = SleepDetect.detect(fixture.rows, minSleepS: 1800, calendar: calendar)
            XCTAssertEqual(periods.map(\.startUnix), [onset])
            XCTAssertEqual(periods.map { $0.endUnix + 1 }, [fixture.wake])
        }
        let fixture = capture(gap: 20, resumption: 162)
        let periods = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(periods.map(\.startUnix), [onset, departure + 1200])
        XCTAssertEqual(periods.map { $0.endUnix + 1 }, [departure, fixture.wake])
    }

    func testMissingOffWristWorkoutAndQuietWakeDoNotExtendNight() {
        let interruptions: [(Int, Interruption)] = [(12, .missing), (7, .offWrist), (7, .workout)]
        for (gap, kind) in interruptions {
            for minutes in [10, 45] {
                let fixture = capture(gap: gap, resumption: minutes, interruption: kind)
                XCTAssertEqual(SleepDetect.detect(fixture.rows, calendar: calendar).first?.endUnix,
                               departure - 1)
            }
        }
        for state in [0, 1] {
            let fixture = capture(gap: 7, resumption: 17, returnState: state)
            XCTAssertEqual(SleepDetect.detect(fixture.rows, calendar: calendar).first?.endUnix,
                           departure - 1)
        }
    }

    func testReplayingHistoryReplacesPrematureWakeOnlyOnce() throws {
        let fixture = capture(gap: 7, resumption: 10)
        let partial = fixture.rows.filter { $0.unix < departure + 420 }
        let old = try XCTUnwrap(SleepDetect.detect(partial, calendar: calendar).first)
        XCTAssertEqual(old.endUnix + 1, departure)
        let fresh = SleepDetect.detect(fixture.rows, calendar: calendar)
        XCTAssertEqual(fresh.map { $0.endUnix + 1 }, [fixture.wake])
        XCTAssertEqual(SleepDetect.detect(fixture.rows + partial + fixture.rows, calendar: calendar), fresh)
        let previous = SleepSession.make(samples: partial, period: old)
        let current = try XCTUnwrap(fresh.first)
        let replacement = SleepSession.make(samples: fixture.rows, period: current)
        func replay(_ previous: [SleepSession]) -> [SleepSession] {
            SleepSession.retainingUncovered(previous: previous, fresh: [replacement],
                coverageStart: fixture.rows.first?.unix, coverageEnd: fixture.rows.last?.unix,
                samples: fixture.rows)
        }
        let firstPass = replay([previous])
        XCTAssertEqual(firstPass.map(\.endUnix), [fixture.wake])
        XCTAssertEqual(replay(firstPass), firstPass)
    }
}
