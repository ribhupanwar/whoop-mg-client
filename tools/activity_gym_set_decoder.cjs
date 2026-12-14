// Research-only causal set decoding, event matching and cohort calibration.
function validatePolicy(p) {
  if (!Number.isFinite(p.enter) || !Number.isFinite(p.exit) || p.exit < 0 || p.enter > 1 ||
      p.exit > p.enter || !Number.isInteger(p.on) || p.on < 1 ||
      !Number.isInteger(p.off) || p.off < 1) throw Error("invalid set policy");
}

function decodeSets(windows, policy) {
  validatePolicy(policy);
  let prev=null, candidate=null, active=null, negative=null, positives=0, negatives=0;
  const events=[], coverage=[], censored=[];
  for (const w of windows) {
    if (!Number.isInteger(w.block) || !Number.isSafeInteger(w.start) ||
        !Number.isSafeInteger(w.end) || w.start<0 || w.end<w.start ||
        !Number.isSafeInteger(w.startT) || !Number.isSafeInteger(w.endT) ||
        w.startT<0 || w.endT<w.startT || !Number.isFinite(w.work) || w.work<0 || w.work>1)
      throw Error("invalid scored window");
    if (prev && (w.start<=prev.end || w.block<prev.block ||
        (w.block===prev.block && w.startT<prev.endT))) throw Error("unordered scored windows");
    const gap=!prev || w.block!==prev.block || w.start!==prev.end+1;
    if(gap){
      if(active) censored.push({...active,lastObserved:prev.end,reason:"discontinuity"});
      active=candidate=negative=null; positives=negatives=0;
      coverage.push({block:w.block,start:w.start,end:w.end});
    } else coverage[coverage.length-1].end=w.end;
    prev=w;
    if(!active){
      if(w.work>=policy.enter){
        if(!candidate) candidate=w;
        if(++positives>=policy.on){
          active={block:w.block,start:candidate.start,startT:candidate.startT,confirmT:w.endT};
          candidate=null;positives=0;
        }
      }else{candidate=null;positives=0;}
    }else if(w.work<policy.exit){
      if(!negative)negative=w;
      if(++negatives>=policy.off){
        events.push({...active,end:negative.start-1,endT:negative.startT,endConfirmT:w.endT});
        active=negative=null; negatives=0;
      }
    }else{negative=null;negatives=0;}
  }
  if(active)censored.push({...active,lastObserved:prev.end,reason:"session_end"});
  return {events,censored,coverage};
}

function matchSets(events, truth, minIoU=.3) {
  if(!Number.isFinite(minIoU)||minIoU<=0||minIoU>1)throw Error("invalid IoU");
  // Chronological, non-overlapping intervals: maximize match count first, then total IoU.
  const sorted=a=>a.every((v,i)=>Number.isInteger(v.start)&&Number.isInteger(v.end)&&
    v.start<=v.end&&(!i||a[i-1].end<v.start));
  if(!sorted(events)||!sorted(truth))throw Error("overlapping or unordered intervals");
  const n=events.length,m=truth.length,cols=m+1;
  const count=new Int32Array((n+1)*cols),score=new Float64Array(count.length),choice=new Uint8Array(count.length);
  for(let i=n-1;i>=0;i--)for(let j=m-1;j>=0;j--){
    const k=i*cols+j, down=k+cols,right=k+1,diag=down+1;
    let best=down,action=1;
    if(count[right]>count[best]||(count[right]===count[best]&&score[right]>score[best])){best=right;action=2;}
    count[k]=count[best];score[k]=score[best];choice[k]=action;
    const a=events[i],b=truth[j];
    if(a.block!==b.block)continue;
    const overlap=Math.max(0,Math.min(a.end,b.end)-Math.max(a.start,b.start)+1);
    const iou=overlap/(Math.max(a.end,b.end)-Math.min(a.start,b.start)+1);
    if(iou>=minIoU&&(count[diag]+1>count[k]||(count[diag]+1===count[k]&&score[diag]+iou>=score[k]))){
      count[k]=count[diag]+1;score[k]=score[diag]+iou;choice[k]=3;
    }
  }
  const pairs=[];
  for(let i=0,j=0;i<n&&j<m;){
    const c=choice[i*cols+j];if(c===1)i++;else if(c===2)j++;else{
      const a=events[i],b=truth[j],overlap=Math.min(a.end,b.end)-Math.max(a.start,b.start)+1;
      pairs.push({i,j,iou:overlap/(Math.max(a.end,b.end)-Math.min(a.start,b.start)+1)});i++;j++;
    }
  }
  return pairs;
}

function scoreSession(s, p) {
  const {events,censored,coverage}=decodeSets(s.windows,p);
  const truth=s.truth.filter(t=>t.block===t.endBlock&&coverage.some(c=>c.block===t.block&&c.start<=t.start&&c.end>=t.end));
  const pairs=matchSets(events,truth);
  const out={truth:truth.length,excludedTruth:s.truth.length-truth.length,predicted:events.length,
    matched:pairs.length,censored:censored.length,early:0,earlyLeadMs:0,onTimeOrLate:0,lateDelayMs:0,
    startAbsMs:0,endAbsMs:0,endConfirmAbsMs:0,iouSum:0,restPairs:0,restAbsMs:0,restWindows:0,falseRestWindows:0};
  for(const w of s.windows)if(w.y===15){out.restWindows++;out.falseRestWindows+=Number(w.work>=p.enter);}
  let prev=null;
  for(const q of pairs){
    const a=events[q.i],b=truth[q.j],delay=a.confirmT-b.startT;
    if(delay<0){out.early++;out.earlyLeadMs-=delay;}else{out.onTimeOrLate++;out.lateDelayMs+=delay;}
    out.startAbsMs+=Math.abs(a.startT-b.startT);out.endAbsMs+=Math.abs(a.endT-b.endT);
    out.endConfirmAbsMs+=Math.abs(a.endConfirmT-b.endT);out.iouSum+=q.iou;
    if(prev&&q.i===prev.i+1&&q.j===prev.j+1&&a.block===events[prev.i].block&&b.block===truth[prev.j].block&&
        coverage.some(c=>c.block===a.block&&c.start<=events[prev.i].start&&c.end>=a.end)){
      out.restPairs++;out.restAbsMs+=Math.abs((a.startT-events[prev.i].endT)-(b.startT-truth[prev.j].endT));
    }
    prev=q;
  }
  return out;
}

function aggregate(sessions, p) {
  if(!sessions.length)throw Error("empty session cohort");
  const r=sessions.map(s=>scoreSession(s,p)).reduce((a,b)=>{for(const k in b)a[k]=(a[k]||0)+b[k];return a;},{});
  const den=r.predicted+r.truth;
  return {...r,falseSets:r.predicted-r.matched,missedSets:r.truth-r.matched,
    f1:den?2*r.matched/den:0,precision:r.predicted?r.matched/r.predicted:null,
    recall:r.truth?r.matched/r.truth:null,restFalseRate:r.restWindows?r.falseRestWindows/r.restWindows:null};
}

function calibrateSetDecoder(cal, heldOut, baselineThreshold) {
  // No held-out scores are used in candidate creation, selection, or tie breaking.
  const ids=a=>new Set(a.map(s=>s.id));
  const a=ids(cal),b=ids(heldOut);
  if(!a.size||!b.size||[...a].some(id=>b.has(id)))throw Error("empty or overlapping participant cohorts");
  const baseline={enter:baselineThreshold,exit:baselineThreshold,on:2,off:2};
  validatePolicy(baseline);
  const policies=[baseline];
  for(const enter of [.9,.94,.97,.99])for(const exit of [enter,enter-.05])
    for(const on of [2,3])for(const off of [1,2,3])policies.push({enter,exit,on,off});
  const unique=[...new Map(policies.map(p=>[JSON.stringify(p),p])).values()];
  const baseCal=aggregate(cal,baseline);
  if(!baseCal.truth||!baseCal.restWindows)throw Error("calibration lacks sets or rest");
  // Protect calibration recall: candidate may not lose any matched sets versus baseline.
  // Include baseline so non-improvement does not force a policy change.
  const ranked=unique.map(policy=>({policy,metrics:aggregate(cal,policy)}))
    .filter(v=>v.metrics.matched>=baseCal.matched)
    .sort((a,b)=>b.metrics.f1-a.metrics.f1||a.metrics.falseRestWindows-b.metrics.falseRestWindows||
      a.metrics.early-b.metrics.early||a.metrics.lateDelayMs-b.metrics.lateDelayMs||
      b.policy.enter-a.policy.enter||a.policy.on-b.policy.on||a.policy.off-b.policy.off);
  const chosen=ranked[0];
  return {candidateCount:unique.length,selection:"calibration_only_no_match_loss",
    baseline:{policy:baseline,calibration:baseCal,test:aggregate(heldOut,baseline)},
    selected:{policy:chosen.policy,calibration:chosen.metrics,test:aggregate(heldOut,chosen.policy)}};
}
module.exports={decodeSets,matchSets,scoreSession,aggregate,calibrateSetDecoder};
