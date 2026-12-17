#!/usr/bin/env python3
"""Native exact-source Home strain day-ownership regression, no production edit."""
import argparse, hashlib, json, re, subprocess, tempfile
from pathlib import Path

REF = "c1cb5705ef41f977037aa6eb47303398c9928a93"
FILES = ["ios/Strap/HomeView.swift", "ios/Strap/Band/BandLink.swift",
         "ios/Strap/Analysis/WhoopDerivedStrain.swift", "ios/Strap/Karvonen.swift",
         "ios/Strap/strain_raw_scale_lookup.json", "ios/Strap/Analysis/Calories.swift",
         "ios/Strap/StrapAICoachView.swift"]

def extract(text, marker):
    start = text.index(marker)
    left = text.index("{", start)
    depth = 0
    for i in range(left, len(text)):
        if text[i] == "{": depth += 1
        elif text[i] == "}":
            depth -= 1
            if not depth:
                return text[start:i+1]
    raise ValueError(marker)

def sha(data):
    return hashlib.sha256(data).hexdigest()

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repo", type=Path, required=True)
    p.add_argument("--ref", default=REF)
    p.add_argument("--candidate-ref", help="Actual candidate commit SHA or WORKTREE; verifies the source against the narrow proposed change")
    p.add_argument("--swiftc", required=True)
    p.add_argument("--output", type=Path, required=True)
    a=p.parse_args()
    if not re.fullmatch("[0-9a-f]{40}", a.ref):
        p.error("--ref must be a full commit SHA")
    sources={f: subprocess.check_output(["git","-C",str(a.repo),"show",a.ref+":"+f]) for f in FILES}
    home=extract(sources[FILES[0]].decode(), "    private var strain: Double? {")
    changed=home.replace("if let live = store.band.liveDayStrain {",
                        "if store.band.liveDayStrainDateKey == today, let live = store.band.liveDayStrain {")
    assert changed != home
    coach_source=sources[FILES[-1]].decode()
    coach=coach_source.split("    private var measuredContext: String {",1)[1].split("        let recovery =",1)[0]
    changed_coach=coach.replace("        let dayStrain = store.band.liveDayStrain.map", "        let liveStrain = store.band.liveDayStrainDateKey == today ? store.band.liveDayStrain : nil\n        let dayStrain = liveStrain.map")
    assert changed_coach != coach
    candidate_sources = None
    if a.candidate_ref:
        if a.candidate_ref == "WORKTREE":
            candidate_sources = {f: (a.repo/f).read_bytes() for f in FILES}
        else:
            if not re.fullmatch("[0-9a-f]{40}", a.candidate_ref):
                p.error("--candidate-ref must be WORKTREE or a full commit SHA")
            candidate_sources = {f: subprocess.check_output(["git", "-C", str(a.repo), "show", a.candidate_ref+":"+f]) for f in FILES}
        actual_home = extract(candidate_sources[FILES[0]].decode(), "    private var strain: Double? {")
        actual_coach = candidate_sources[FILES[-1]].decode().split("    private var measuredContext: String {",1)[1].split("        let recovery =",1)[0]
        assert actual_home == changed, "Candidate Home includes a different change"
        assert actual_coach == changed_coach, "Candidate Coach includes a different change"
        for f in FILES[1:-1]:
            assert candidate_sources[f] == sources[f], "Shared arithmetic/input source changed: " + f
        changed, changed_coach = actual_home, actual_coach
    band=sources[FILES[1]].decode()
    methods=extract(band,"    private func effectiveRestingHR(for dayKey: String)")+"\n"+extract(band,"    private func accumulateLiveStrain(bpm: Int, unix: Int)")
    # Field-only input adapters; no decoding, UI, BLE or persistence is mocked as working.
    adapter = r"""
import Foundation
struct InputHeader { var subsecQ15 = 0 }
struct V18Sample { var unix: Int; var heartRate: Int; var wearing = true; var header = InputHeader() }
enum Sex { case male, female, unspecified }
struct DayRow { var dateKey: String; var strain: Double?; var restingHR: Double? = 60; var awakeRestingHR: Double? = 60; var state = "awake" }
struct SummaryRow { var restingHeartRate: Double? = 60 }
enum JournalStore {
    // Controlled calendar adapter: every simulated timestamp belongs to "today".
    // Exact Calendar/time-zone formatting and SwiftUI rendering are not executed.
    static func dayKey(for: Date) -> String { "today" }
}
final class BandHarness {
    var days: [DayRow] = []
    var liveDayStrain: Double?
    var liveDayRawStrain = 0.0
    var liveDayStrainKey = ""
    var liveDayStrainDateKey: String { liveDayStrainKey }
    var lastLiveStrainSampleUnix: Int?
    var maxHR: Double? = 180
    var configuredRestingHR: Double? = 60
    var summary: SummaryRow? = SummaryRow()
"""
    adapter += methods + "\nfunc ingest(_ bpm: Int, _ unix: Int) { accumulateLiveStrain(bpm: bpm, unix: unix) }\n}\n"
    adapter += "struct StoreHarness { let band: BandHarness }\n"
    adapter += "struct BeforeHome {let store: StoreHarness\n"+home+"\nfunc read() -> Double? {strain}\n}\n"
    adapter += "struct AfterHome {let store: StoreHarness\n"+changed+"\nfunc read() -> Double? {strain}\n}\n"
    adapter += "struct BeforeCoach {let store: StoreHarness\nfunc read() -> Double? {\n"+coach+"\nreturn dayStrain\n}\n}\n"
    adapter += "struct AfterCoach {let store: StoreHarness\nfunc read() -> Double? {\n"+changed_coach+"\nreturn dayStrain\n}\n}\n"
    main_swift = r"""
var cases: [[String:Any]] = []
func value(_ v: Double?) -> Any { v.map { $0 as Any } ?? NSNull() }
func equal(_ a: Double?, _ b: Double?) -> Bool {
    if a == nil && b == nil { return true }
    guard let a, let b else { return false }
    return abs(a-b) < 0.000001
}
func homeCase(_ name: String, key: String, live: Double?, batch: Double?, expected: Double?) {
    let band=BandHarness()
    band.liveDayStrainKey=key
    band.liveDayStrain=live
    if let batch { band.days=[DayRow(dateKey:"today", strain:batch)] }
    let store=StoreHarness(band:band)
    let before=BeforeHome(store:store).read()
    let after=AfterHome(store:store).read()
    cases.append(["name":"home_"+name,"before":value(before),"after":value(after),
                  "expected":value(expected),"beforePass":equal(before,expected),"afterPass":equal(after,expected)])
    let coachBefore=BeforeCoach(store:store).read()
    let coachAfter=AfterCoach(store:store).read()
    cases.append(["name":"coach_"+name,"before":value(coachBefore),"after":value(coachAfter),
                  "expected":value(expected),"beforePass":equal(coachBefore,expected),"afterPass":equal(coachAfter,expected)])
}
homeCase("midnight_no_fresh_packet_no_today_batch",key:"yesterday",live:8,batch:nil,expected:nil)
homeCase("midnight_no_fresh_packet_today_batch_available",key:"yesterday",live:8,batch:2,expected:2)
homeCase("same_day_live_exceeds_batch",key:"today",live:8,batch:2,expected:8)
homeCase("same_day_batch_exceeds_live",key:"today",live:8,batch:10,expected:10)
homeCase("same_day_missing_live_uses_batch",key:"today",live:nil,batch:2,expected:2)
homeCase("all_inputs_missing",key:"",live:nil,batch:nil,expected:nil)
let band=BandHarness()
band.liveDayStrainKey="yesterday";band.liveDayStrain=8;band.liveDayRawStrain=0.01
band.lastLiveStrainSampleUnix=99;band.days=[DayRow(dateKey:"today",strain:2)]
band.ingest(65,100)
let store=StoreHarness(band:band)
let resetOK=band.liveDayStrainDateKey=="today" && equal(band.liveDayStrain,2)
cases.append(["name":"home_fresh_packet_resets_day_uses_today_batch","before":value(BeforeHome(store:store).read()),
              "after":value(AfterHome(store:store).read()),"expected":2,"beforePass":resetOK,"afterPass":resetOK])
cases.append(["name":"coach_fresh_packet_resets_day_uses_today_batch","before":value(BeforeCoach(store:store).read()),
              "after":value(AfterCoach(store:store).read()),"expected":2,"beforePass":resetOK,"afterPass":resetOK])
let n = WhoopDerivedStrain.lookup.count
let dense = WhoopDerivedStrain.raw([V18Sample(unix:0,heartRate:150),V18Sample(unix:3,heartRate:150)],restingHR:60,maxHR:180)!
let sparse = WhoopDerivedStrain.raw([V18Sample(unix:0,heartRate:150),V18Sample(unix:60,heartRate:150)],restingHR:60,maxHR:180)!
let invalid = WhoopDerivedStrain.raw([V18Sample(unix:0,heartRate:150),V18Sample(unix:1,heartRate:250),V18Sample(unix:2,heartRate:150)],restingHR:60,maxHR:180)!
let minute=Calories.activeKcal(hrPerMinute:[150],restingHR:55,maxHR:187,weightKg:70,heightCm:175,age:30,sex:.male)!
let oneSecond=Calories.activeKcalTimestamped(heartRates:[(0,150),(1,150)],restingHR:55,maxHR:187,weightKg:70,heightCm:175,age:30,sex:.male)!
let result:[String:Any]=["cases":cases,"beforePasses":cases.filter{$0["beforePass"] as? Bool == true}.count,
                         "afterPasses":cases.filter{$0["afterPass"] as? Bool == true}.count,
                         "caseCount":cases.count,"lookupCount":n,
                         "arithmeticControls":["threeSecondCapMatches":abs(dense-sparse)<1e-14,
                                               "invalidSampleBreaksContinuity":invalid==0],
                         "calorieCoverageProbe":["onePopulatedMinuteBinKcal":minute,
                                                 "oneObservedIntervalSecondKcal":oneSecond,
                                                 "ratio":minute/oneSecond,
                                                 "interpretation":"Synthetic evidence of different duration semantics, not a physiological comparison"]]
let data=try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys])
print(String(data:data,encoding:.utf8)!)
if cases.contains(where:{$0["afterPass"] as? Bool != true}) || n != 211 { exit(1) }
"""
    with tempfile.TemporaryDirectory(prefix="strain_readiness_") as temporary:
        root=Path(temporary)
        for path in FILES[2:]:
            (root/Path(path).name).write_bytes(sources[path])
        (root/"main.swift").write_text(adapter+main_swift)
        binary=root/"probe"
        compile_=subprocess.run([a.swiftc,"-swift-version","5",str(root/"WhoopDerivedStrain.swift"),
                                str(root/"Karvonen.swift"),str(root/"Calories.swift"),str(root/"main.swift"),
                                "-o",str(binary)],capture_output=True,text=True)
        if compile_.returncode:
            raise SystemExit(compile_.stdout+compile_.stderr)
        execution=subprocess.run([str(binary)],capture_output=True,text=True)
        if execution.returncode:
            raise SystemExit(execution.stdout+execution.stderr)
        result=json.loads(execution.stdout)
    result["sourceRef"]=a.ref
    result["sourceManifest"]=[{"path":k,"sha256":sha(v),"bytes":len(v)} for k,v in sources.items()]
    if candidate_sources is not None:
        result["candidateRef"] = a.candidate_ref
        result["candidateSourceManifest"] = [{"path":k,"sha256":sha(v),"bytes":len(v)} for k,v in candidate_sources.items()]
    assert all(result["arithmeticControls"].values()), "An arithmetic preservation control failed"
    result["compiler"]=subprocess.check_output([a.swiftc,"--version"],text=True).strip()
    result["instrumentation"]={
      "exactSource":"Full WhoopDerivedStrain, Calories, Karvonen; exact Home computed property, Coach measuredContext prefix through dayStrain, BandLink resting/accumulation methods.",
      "candidateChange":("Actual candidate consumers verified against the two date guards." if candidate_sources is not None else "Only add current-day key conditions to copied Home and Coach consumers."),
      "adapters":"Input-only lightweight store, day, sample and summary types; controlled dayKey returns today.",
      "notExecuted":["SwiftUI rendering","real midnight/timezone timer","Combine","BLE","persistence","full Xcode XCTest target"],
      "productionEdited":False
    }
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_text(json.dumps(result,indent=2,sort_keys=True)+"\n")
    print(json.dumps({"beforePasses":result["beforePasses"],"afterPasses":result["afterPasses"],
                      "caseCount":result["caseCount"],"lookupCount":result["lookupCount"],
                      "calorieCoverageProbe":result["calorieCoverageProbe"]},sort_keys=True))
if __name__=="__main__":
    main()
