'use strict';
// Research-only, offline evaluation of caller-annotated paired UI snapshots.
// No acquisition, proprietary model output, device/network access or production dependencies.
const FORMAT = 'STRAP_WAD_PAIRED_DEADLINES_CP58';
const HORIZONS = Object.freeze([300, 1800, 7200, 86400]);
const WINDOW_S = 30;
const MAX_PAIR_SKEW_S = 10;
const DEVICES = ['whoop','strap'];
const STATUS = new Set(['named','generic','not_visible','unobserved']);
const SOURCE = new Set(['automatic','manual','external','unknown','none']);
const RESERVED = new Set(['activity','workout','unknown','generic','unclassified','none']);
const check = (ok,msg) => { if (!ok) throw new Error(msg); };
const labelValid = l => typeof l==='string' && /^[a-z][a-z0-9_]{0,63}$/.test(l) && !RESERVED.has(l);
const flags = ['fresh_session','independent_interval_verified','external_imports_excluded',
  'manual_creation_or_edit_excluded','both_devices_worn'];
const isBool = x => typeof x === 'boolean';
const ratio = (n,d) => d===0 ? null : n/d;
const emptyDevice = () => ({named:0,correct:0,wrong:0,generic:0,not_visible:0});

function validateObs(o,h) {
  check(o && STATUS.has(o.status) && SOURCE.has(o.source), 'invalid observation status/source');
  check(isBool(o.linked) && isBool(o.snapshot_verified), 'explicit linkage and snapshot verification required');
  const visible = o.status==='named' || o.status==='generic';
  check(o.status==='named' ? labelValid(o.label) : o.label===null, 'invalid observation label');
  check(visible ? o.source!=='none' : o.source==='none' && !o.linked,
    'invalid visibility/source/linkage combination');
  if (o.status==='unobserved') {
    check(o.elapsed_s===null && !o.snapshot_verified, 'unobserved must have null time and no verification');
  } else {
    check(Number.isFinite(o.elapsed_s) && o.elapsed_s >= h-WINDOW_S && o.elapsed_s <= h,
      'snapshot outside declared deadline window');
  }
  return o;
}
function eligible(o) {
  if(o.status==='unobserved' || !o.snapshot_verified) return false;
  if(o.status==='not_visible') return true;
  return o.source==='automatic' && o.linked;
}
function addOutcome(c,o,label) {
  if(o.status==='named') {
    c.named++;
    if(o.label===label) c.correct++;
    else c.wrong++;
  } else c[o.status]++;
}
function summarizeDevice(d,n) {
  return {...d,named_coverage:ratio(d.named,n),conditional_named_accuracy:ratio(d.correct,d.named),
    exact_correct_fraction:ratio(d.correct,n)};
}

function evaluate(input) {
  check(input && input.format===FORMAT && input.reference_kind==='independent_annotation',
    'independent ground truth and explicit schema required');
  check(Array.isArray(input.sessions) && input.sessions.length<=512,'invalid session count');
  const seen=new Set();
  const rows=HORIZONS.map(h=>({deadline_s:h,sessions:0,context_excluded:0,whoop_only_eligible:0,
    strap_only_eligible:0,neither_eligible:0,pair_skew_excluded:0,paired_eligible:0,
    whoop:emptyDevice(),strap:emptyDevice(),both_correct:0,whoop_correct_only:0,
    strap_correct_only:0,neither_correct:0}));
  for(const s of input.sessions) {
    check(s && typeof s.key==='string' && /^[a-zA-Z0-9_-]{1,64}$/.test(s.key) && !seen.has(s.key),
      'invalid or duplicate local session key');
    seen.add(s.key);
    check(labelValid(s.actual_label),'invalid independent sport label');
    check(flags.every(k=>isBool(s[k])),'explicit qualification flags required');
    check(Array.isArray(s.snapshots) && s.snapshots.length===HORIZONS.length,
      'one explicit observation pair per fixed deadline required');
    const context=flags.every(k=>s[k]);
    for(let i=0;i<HORIZONS.length;i++){
      const h=HORIZONS[i], snap=s.snapshots[i], r=rows[i];
      check(snap && snap.deadline_s===h,'missing, duplicated or out-of-order deadline');
      for(const dev of DEVICES) validateObs(snap[dev],h);
      r.sessions++;
      if(!context){r.context_excluded++;continue;}
      const w=snap.whoop,t=snap.strap, we=eligible(w),te=eligible(t);
      if(!we||!te){
        r[we?'whoop_only_eligible':te?'strap_only_eligible':'neither_eligible']++;
        continue;
      }
      if(Math.abs(w.elapsed_s-t.elapsed_s)>MAX_PAIR_SKEW_S){r.pair_skew_excluded++;continue;}
      r.paired_eligible++;
      addOutcome(r.whoop,w,s.actual_label);
      addOutcome(r.strap,t,s.actual_label);
      const wc=w.status==='named'&&w.label===s.actual_label;
      const tc=t.status==='named'&&t.label===s.actual_label;
      r[wc?(tc?'both_correct':'whoop_correct_only'):(tc?'strap_correct_only':'neither_correct')]++;
    }
  }
  return {format:'STRAP_WAD_PAIRED_DEADLINES_AGGREGATE_CP58',
    sessions:input.sessions.length,early_snapshot_window_s:WINDOW_S,max_pair_skew_s:MAX_PAIR_SKEW_S,
    rows:rows.map(r=>{
      const n=r.paired_eligible;
      check(r.sessions===r.context_excluded+r.whoop_only_eligible+r.strap_only_eligible+
        r.neither_eligible+r.pair_skew_excluded+n,'internal qualification census mismatch');
      check(n===r.both_correct+r.whoop_correct_only+r.strap_correct_only+r.neither_correct,
        'internal paired correctness census mismatch');
      for(const d of DEVICES) {
        const v=r[d];
        check(n===v.named+v.generic+v.not_visible && v.named===v.correct+v.wrong,
          'internal outcome census mismatch');
      }
      return {...r,whoop:summarizeDevice(r.whoop,n),strap:summarizeDevice(r.strap,n),
        strap_minus_whoop_exact_correct_fraction:ratio(r.strap.correct-r.whoop.correct,n)};
    }),
    scope:'Caller-declared independent labels and visible snapshots; no authenticated source or hidden model output. Snapshots sampled within the 30 s ending at each deadline, paired within 10 s. Not-visible means no linked visible label at sampled time, not continuous absence before deadline. Missing or unqualified observations excluded jointly; pair-complete subsets can differ by deadline. No inference location, causal transition, event detection precision, false-positive rate, latency distribution or generalization claim. No session keys, labels, individual times or raw data emitted.'};
}

function tests(){
  const a=require('node:assert/strict');
  let n=0;
  const obs=(h,status='named',label='cycling',source='automatic',overrides={})=>
    ({elapsed_s:h,status,label,source,linked:status==='named'||status==='generic',
      snapshot_verified:true,...overrides});
  const missing=h=>obs(h,'not_visible',null,'none');
  const unobserved=()=>({elapsed_s:null,status:'unobserved',label:null,source:'none',linked:false,snapshot_verified:false});
  const session=(key='a',make=h=>({whoop:obs(h),strap:obs(h)}),overrides={})=>
    ({key,actual_label:'cycling',...Object.fromEntries(flags.map(k=>[k,true])),
      snapshots:HORIZONS.map(h=>({deadline_s:h,...make(h)})),...overrides});
  const run=(...sessions)=>evaluate({format:FORMAT,reference_kind:'independent_annotation',sessions});
  const row=(...sessions)=>run(...sessions).rows[0];
  let r=row(session());a.equal(r.paired_eligible,1);a.equal(r.both_correct,1);n++;
  r=row(session('a',h=>({whoop:obs(h,'named','rowing'),strap:obs(h)})));
  a.equal(r.strap_correct_only,1);a.equal(r.whoop.wrong,1);a.equal(r.strap_minus_whoop_exact_correct_fraction,1);n++;
  r=row(session('a',h=>({whoop:obs(h),strap:obs(h,'generic',null)})));
  a.equal(r.whoop_correct_only,1);a.equal(r.strap.generic,1);a.equal(r.strap.conditional_named_accuracy,null);n++;
  r=row(session('a',h=>({whoop:missing(h),strap:missing(h)})));
  a.equal(r.paired_eligible,1);a.equal(r.neither_correct,1);a.equal(r.whoop.not_visible,1);n++;
  r=row(session('a',h=>({whoop:unobserved(),strap:obs(h)})));
  a.equal(r.strap_only_eligible,1);a.equal(r.paired_eligible,0);a.equal(r.strap.correct,0);n++;
  r=row(session('a',h=>({whoop:obs(h,'named','cycling','external'),strap:obs(h)})));
  a.equal(r.strap_only_eligible,1);a.equal(r.whoop.correct,0);n++;
  r=row(session('a',h=>({whoop:obs(h,'named','cycling','manual'),strap:obs(h)})));
  a.equal(r.strap_only_eligible,1);n++;
  r=row(session('a',h=>({whoop:obs(h,'named','cycling','unknown'),strap:obs(h)})));
  a.equal(r.strap_only_eligible,1);n++;
  r=row(session('a',h=>({whoop:obs(h,'named','cycling','automatic',{linked:false}),strap:obs(h)})));
  a.equal(r.strap_only_eligible,1);n++;
  r=row(session('a',h=>({whoop:obs(h),strap:obs(h,'named','cycling','automatic',{snapshot_verified:false})})));
  a.equal(r.whoop_only_eligible,1);n++;
  r=row(session('a',h=>({whoop:unobserved(),strap:unobserved()})));
  a.equal(r.neither_eligible,1);n++;
  r=row(session('a',undefined,{external_imports_excluded:false}));
  a.equal(r.context_excluded,1);a.equal(r.paired_eligible,0);n++;
  r=row(session('a',h=>({whoop:obs(h),strap:obs(h,'named','cycling','automatic',{elapsed_s:h-11})})));
  a.equal(r.pair_skew_excluded,1);n++;
  r=row(session('a',h=>({whoop:obs(h),strap:obs(h,'named','cycling','automatic',{elapsed_s:h-10})})));
  a.equal(r.paired_eligible,1);n++;
  a.throws(()=>row(session('a',h=>({whoop:obs(h+1),strap:obs(h)}))));n++;
  a.throws(()=>row(session('a',h=>({whoop:obs(h-31),strap:obs(h)}))));n++;
  a.throws(()=>run(session('a'),session('a')));n++;
  a.throws(()=>row(session('a',h=>({whoop:obs(h,'named','activity'),strap:obs(h)}))));n++;
  a.throws(()=>row(session('a',h=>({whoop:obs(h,'not_visible',null,'automatic'),strap:obs(h)}))));n++;
  a.throws(()=>run(session('a',undefined,{snapshots:[]})));n++;
  const malformed=session();malformed.snapshots[0].deadline_s=1800;
  a.throws(()=>run(malformed));n++;
  const privacy=JSON.stringify(run(session('private-session-key')));
  a.ok(!privacy.includes('private-session-key'));a.ok(!privacy.includes('cycling'));n++;
  const mixed=run(session('a',h=>({whoop:h===300?unobserved():obs(h),strap:obs(h)})));
  a.equal(mixed.rows[0].paired_eligible,0);a.equal(mixed.rows[1].paired_eligible,1);n++;
  r=row(session('a'),session('b',h=>({whoop:missing(h),strap:obs(h)})));
  a.equal(r.whoop.conditional_named_accuracy,1);a.equal(r.whoop.exact_correct_fraction,0.5);
  a.equal(r.strap_minus_whoop_exact_correct_fraction,0.5);n++;
  r=row();a.equal(r.whoop.exact_correct_fraction,null);a.equal(r.strap_minus_whoop_exact_correct_fraction,null);n++;
  // Exhaustively exercise all paired outcome categories at all four deadlines.
  const cases=h=>[obs(h),obs(h,'named','rowing'),obs(h,'generic',null),missing(h),
    unobserved(),obs(h,'named','cycling','external')];
  const grid=[];
  for(let i=0;i<6;i++)for(let j=0;j<6;j++)grid.push(session('grid-'+i+'-'+j,h=>
    ({whoop:cases(h)[i],strap:cases(h)[j]})));
  for(const x of run(...grid).rows){
    a.equal(x.sessions,36);a.equal(x.paired_eligible,16);
    a.equal(x.whoop_only_eligible,8);a.equal(x.strap_only_eligible,8);a.equal(x.neither_eligible,4);
    a.equal(x.both_correct,1);a.equal(x.whoop_correct_only,3);a.equal(x.strap_correct_only,3);
    a.equal(x.neither_correct,9);a.equal(x.whoop.named,8);a.equal(x.strap.named,8);
    a.equal(x.whoop.exact_correct_fraction,0.25);a.equal(x.strap_minus_whoop_exact_correct_fraction,0);
  }
  a.deepEqual(run(...grid),run(...grid.slice().reverse()));n++;
  const max=Array.from({length:512},(_,i)=>session('bound-'+i));
  for(const x of run(...max).rows)a.equal(x.both_correct,512);
  a.throws(()=>run(...max,session('overflow')));n++;
  return n;
}
if(require.main===module){
  if(process.argv[2]==='--self-test' && process.argv.length===3)console.log(JSON.stringify({passed:tests()}));
  else {
    const fs=require('node:fs'),path=process.argv[2];
    check(path&&process.argv.length===3,'usage: node wad_paired_deadlines_cp58.cjs FILE.json | --self-test');
    check(fs.statSync(path).size<=2*1024*1024,'input exceeds 2 MiB');
    console.log(JSON.stringify(evaluate(JSON.parse(fs.readFileSync(path,'utf8'))),null,2));
  }
}
module.exports={evaluate,tests,HORIZONS};
