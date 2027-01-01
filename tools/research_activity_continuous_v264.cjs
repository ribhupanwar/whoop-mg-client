"use strict";
// V259-V264. Research only. Fixed split and naming, standalone counter,
// trajectory recurrence, calibrated segmentation, independent-source negatives.
function research(v242,v243,v246,v252,v258,assembly,tug){
  const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
  const median=a=>{const b=[...a].sort((x,y)=>x-y);return b.length?mean([b[(b.length-1)>>1],b[b.length>>1]]):null;};
  const by=(keys,f)=>Object.fromEntries(keys.map(k=>[k,f(k)]));
  const people=a=>new Set(a.map(r=>r.person)).size;
  const valid=r=>Array.isArray(r)&&r.length===6&&r.every(Number.isFinite);
  const dist=(a,b)=>Math.hypot(...a.map((x,j)=>x-b[j]));
  const priorKeys=["narrowRound","wideRound","narrowFull","wideFull"];
  const keys=[...priorKeys,"returnRound","returnFull"];
  // V260: vector return-to-anchor, rather than fixed period or scalar crossing.
  // Both sensors must independently leave and return to a repeatable region.
  function anchorCycles(rows,offset){
    const b=[];
    for(let i=0;i+5<=rows.length;i+=5)b.push([0,1,2].map(j=>mean(rows.slice(i,i+5).map(r=>r[j+offset]))));
    const z=b.map((_,i)=>[0,1,2].map(j=>mean(b.slice(Math.max(0,i-1),i+2).map(r=>r[j]))));
    if(z.length<50)return null;
    const center=[0,1,2].map(j=>mean(z.map(r=>r[j])));
    const radial=z.map(v=>dist(v,center)), sorted=[...radial].sort((a,b)=>a-b);
    const amplitude=sorted[Math.floor(.9*(sorted.length-1))];
    if(amplitude<(offset===0?.015:1))return null;
    // Pick a repeatable extremal region from the first ten seconds, independent
    // of annotation and target count. Fixed tie ordering is deterministic.
    let best=null;
    for(let i=0;i<Math.min(z.length,100);i+=2){
      if(radial[i]<.8*amplitude)continue;
      const d=z.map(v=>dist(v,z[i])),q=[...d].sort((a,b)=>a-b);
      const spread=q[Math.floor(.8*(q.length-1))]-q[Math.floor(.1*(q.length-1))];
      if(spread<amplitude*.5)continue;
      const low=q[Math.floor(.1*(q.length-1))]+.20*spread,high=low+.45*spread;
      const times=[];let state=0,origin=null;
      for(let k=0;k<d.length;k++){
        if(state===0&&d[k]<=low){state=1;origin=k;}
        else if(state===1&&d[k]>=high)state=2;
        else if(state===2&&d[k]<=low){
          const delta=k-origin;
          if(delta<6||delta>80){state=1;origin=k;times.push(-1);continue;}
          times.push(k);state=1;origin=k;
        }
      }
      if(times.length<3||times.includes(-1))continue;
      const gaps=times.slice(1).map((t,j)=>t-times[j]);
      if(gaps.some(t=>t<6||t>80))continue;
      const period=median(gaps),variation=median(gaps.map(t=>Math.abs(t-period)))/period;
      // Selection based on recurrence regularity, not expected repetitions.
      const support=times.length,score=variation+.15/Math.sqrt(support);
      if(!best||score<best.score)best={score,full:support,round:support+Number(times[0]-period>period*.45||d.length-1-times.at(-1)>period*.65)};
    }
    return best;
  }
  function trajectory(rows){
    const empty={returnRound:null,returnFull:null};
    if(!Array.isArray(rows)||rows.length<250||rows.some(r=>!valid(r)))return empty;
    const a=anchorCycles(rows,0),g=anchorCycles(rows,3);
    if(!a||!g)return empty;
    return by(["returnRound","returnFull"],k=>{
      const field=k==="returnRound"?"round":"full";
      return Math.abs(a[field]-g[field])<=1?Math.round(mean([a[field],g[field]])):null;
    });
  }
  function trainingChoice(rows,variants){
    const subjects=[...new Set(rows.map(r=>r.person))];
    if(subjects.length<3)return null;
    return variants.map(key=>{
      const covered=rows.filter(r=>Number.isSafeInteger(r.candidates[key]));
      if(people(covered)<3)return null;
      return {key,coverage:covered.length,people:people(covered),loss:mean(subjects.map(p=>mean(rows.filter(r=>r.person===p).map(r=>
        r.candidates[key]===null?5:Math.abs(r.candidates[key]-r.reps)))))};
    }).filter(Boolean).sort((a,b)=>a.loss-b.loss||variants.indexOf(a.key)-variants.indexOf(b.key))[0]??null;
  }
  function calibrated(train,cal,variants){
    const choice=trainingChoice(train,variants);
    if(!choice)return {key:null,returned:0,people:0,misses:0,passed:false};
    const rs=cal.filter(r=>Number.isSafeInteger(r.candidates[choice.key]));
    const misses=rs.filter(r=>Math.abs(r.candidates[choice.key]-r.reps)>1).length;
    return {...choice,returned:rs.length,calPeople:people(rs),misses,passed:rs.length>=3&&people(rs)>=2&&!misses};
  }
  function describe(raw){
    if(raw.length<250||raw.some(r=>!valid(r)))return null;
    // Match the prior evidence extractor's preconditions, but abstain on
    // unqualified inferred windows rather than crashing the session.
    if(!v242.extract(raw)||!v243.describe(raw))return null;
    const adaptive=v258.candidates(raw);
    return {...v252.evidence(raw),raw,adaptive,candidates:{...adaptive,...trajectory(raw)}};
  }
  function fixedNames(groups){
    const rows=by(["train","cal","dev"],k=>groups[k].map(r=>({
      person:r.person,label:k==="dev"?undefined:r.label,feature:r.invariant})));
    const m=v242.fit(rows);
    return r=>r&&m.name({feature:r.invariant});
  }
  // V259 matched standalone comparison; only the candidate family changes.
  function fit(groups,labels){
    const old=v258.fit(groups,labels);
    const byLabel=(role,label)=>groups[role].filter(r=>r.label===label);
    const standalone=by(labels,l=>v258.gate(byLabel("train",l),byLabel("cal",l)));
    const trajectoryPolicy=by(labels,l=>calibrated(byLabel("train",l),byLabel("cal",l),keys));
    const fallback=by(labels,l=>calibrated(byLabel("train",l),
      byLabel("cal",l).filter(r=>old.predict(r,l)===null),keys));
    const name=fixedNames(groups);
    const base=(r,l)=>l===null||!labels.includes(l)?null:old.predict(r,l);
    const from=(r,l,p)=>p[l]?.passed?r.candidates[p[l].key]:null;
    function predict(r,l,arm){
      if(!r||l===null||!labels.includes(l))return null;
      if(arm==="baseline")return base(r,l);
      if(arm==="standalone")return from(r,l,standalone);
      if(arm==="trajectory")return from(r,l,trajectoryPolicy);
      if(arm==="combined")return base(r,l)??from(r,l,fallback);
      throw Error("unknown arm");
    }
    return {name,predict,policies:{standalone,trajectory:trajectoryPolicy,fallback}};
  }
  const arms=["baseline","standalone","trajectory","combined"];
  function evaluateCounts(rows,model){
    return by(arms,k=>v246.countMetrics(rows,model.name,(r,l)=>model.predict(r,l,k)));
  }
  function folds(groups,labels){
    const all=[];
    for(const person of new Set(groups.train.map(r=>r.person))){
      const g={train:groups.train.filter(r=>r.person!==person),cal:groups.cal,dev:groups.train.filter(r=>r.person===person)},model=fit(g,labels);
      for(const r of g.dev){
        const l=model.name(r),pred=by(arms,k=>model.predict(r,l,k));
        if(pred.baseline!==null&&pred.baseline!==pred.combined)throw Error("overwritten");
        all.push({...r,l,pred});
      }
    }
    return by(arms,k=>v246.countMetrics(all,r=>r.l,r=>r.pred[k]));
  }
  // V261-V262: signal-only windows; finite gaps may bridge, invalid data
  // cannot. Preserve first and last active window rather than trailing rest.
  function motionStats(rows){
    if(!rows.length||rows.some(r=>!valid(r)))return null;
    const center=[0,1,2].map(j=>mean(rows.map(r=>r[j])));
    const accel=Math.sqrt(mean(rows.map(r=>r.slice(0,3).reduce((s,x,j)=>s+(x-center[j])**2,0))));
    const gyro=Math.sqrt(mean(rows.map(r=>r.slice(3).reduce((s,x)=>s+x*x,0))));
    return {accel,gyro};
  }
  function motionSegments(rows,{width=25,maxIdle=100,minLength=250,occupancy=.35}={}){
    if(!Array.isArray(rows)||![25,50].includes(width)||!Number.isSafeInteger(maxIdle)||maxIdle<0||
      !Number.isSafeInteger(minLength)||minLength<width||!Number.isFinite(occupancy)||occupancy<0||occupancy>1)throw Error("segment policy");
    const out=[];let start=null,end=null,active=0;
    function finish(){
      if(start!==null&&end-start>=minLength&&active/(end-start)>=occupancy)out.push({start,end});
      start=null;end=null;active=0;
    }
    for(let i=0;i<rows.length;i+=width){
      const w=rows.slice(i,i+width),s=w.length===width?motionStats(w):null;
      if(!s){finish();continue;}
      const on=s.gyro>=25||(s.gyro>=10&&s.accel>=.025);
      if(!on){if(start!==null&&i+width-end>maxIdle)finish();continue;}
      if(start!==null&&i-end>maxIdle)finish();
      if(start===null)start=i;
      end=i+width;active+=width;
    }
    finish();return out;
  }
  const policies={
    fragments:{width:50,maxIdle:50,minLength:250,occupancy:.35},
    bridge:{width:50,maxIdle:150,minLength:250,occupancy:.35},
    fine:{width:25,maxIdle:125,minLength:250,occupancy:.35},
    dense:{width:25,maxIdle:100,minLength:350,occupancy:.55}
  };
  const intersect=(a,b)=>Math.max(0,Math.min(a.end,b.end)-Math.max(a.start,b.start));
  function match(guesses,truth){
    const edges=[];
    guesses.forEach((a,i)=>truth.forEach((b,j)=>{
      const n=intersect(a,b),iou=n/(a.end-a.start+b.end-b.start-n);
      if(iou>=.5)edges.push({i,j,iou});
    }));
    edges.sort((a,b)=>b.iou-a.iou||a.i-b.i||a.j-b.j);
    const a=new Set(),b=new Set();
    return edges.filter(e=>{if(a.has(e.i)||b.has(e.j))return false;a.add(e.i);b.add(e.j);return true;});
  }
  function streams(rows){
    return [...new Set(rows.map(r=>r.person))].map(person=>{
      const raw=[],truth=[],rests=[];
      for(const r of rows.filter(x=>x.person===person)){
        if(raw.length){
          const a=raw.at(-1).slice(0,3),start=raw.length;
          for(let i=0;i<300;i++)raw.push([...a,0,0,0]);
          rests.push({start,end:raw.length});
        }
        const start=raw.length;raw.push(...r.raw);
        truth.push({start,end:raw.length,label:r.label,reps:r.reps});
      }
      return {person,raw,truth,rests};
    });
  }
  function annotate(raw,segments,model){
    return segments.map(s=>{
      const r=describe(raw.slice(s.start,s.end)),label=model.name(r);
      const reps=label===null?null:model.predict(r,label,"combined");
      return {...s,label,reps};
    });
  }
  // V263: aggregate only actual accepted set counts. No synthetic rep
  // timestamps; an unknown or missing interval is a workout barrier.
  function workouts(raw,segments){
    const windows=[];let cursor=0;
    const gap=(start,end)=>{
      if(end<=start)return;
      const s=motionStats(raw.slice(start,end));
      const rest=s&&s.gyro<10&&s.accel<.025;
      windows.push({session:"stream",start,end,kind:rest?"rest":s?"unknown":"invalid"});
    };
    for(const s of segments){
      if(s.start<cursor||s.end<=s.start||s.end>raw.length)throw Error("set order");
      gap(cursor,s.start);
      windows.push({session:"stream",start:s.start,end:s.end,
        kind:s.label===null?"unknown":"exercise",label:s.label,reps:[]});
      cursor=s.end;
    }
    gap(cursor,raw.length);
    const indexed=new Map(segments.map(s=>[`${s.start}:${s.end}`,s.reps]));
    // Adjacent same-label set windows are merged by V210. Sum their counts
    // only if every component has a qualified count; never invent events.
    return assembly.assemble(windows,{confirm:1,restLimit:30*50}).map(w=>{
      const sets=w.sets.map(s=>{
        const parts=segments.filter(x=>x.start>=s.start&&x.end<=s.end);
        const counts=parts.map(x=>indexed.get(`${x.start}:${x.end}`));
        const reps=counts.length&&counts.every(Number.isSafeInteger)?counts.reduce((a,b)=>a+b,0):null;
        return {start:s.start,end:s.end,label:s.label,reps};
      });
      return {start:w.start,end:w.end,duration:w.duration,activeDuration:w.activeDuration,
        restDuration:w.rests.reduce((n,r)=>n+r.end-r.start,0),sets,
        reps:sets.every(s=>s.reps!==null)?sets.reduce((n,s)=>n+s.reps,0):null};
    });
  }
  function replaySegments(sessions,segment,model=null){
    const m={expected:0,detected:0,matched:0,correctNames:0,exact:0,withinOne:0,
      named:0,namedFalseSegments:0,workouts:0,countedWorkoutSets:0,unknownWorkoutSets:0,restSamples:0,restOverlap:0,startError:0,endError:0};
    for(const {raw,truth,rests} of sessions){
      const s=segment(raw),pairs=match(s,truth);
      m.expected+=truth.length;m.detected+=s.length;m.matched+=pairs.length;
      m.restSamples+=rests.reduce((n,r)=>n+r.end-r.start,0);
      m.restOverlap+=s.reduce((n,a)=>n+rests.reduce((x,b)=>x+intersect(a,b),0),0);
      for(const {i,j} of pairs){m.startError+=Math.abs(s[i].start-truth[j].start);m.endError+=Math.abs(s[i].end-truth[j].end);}
      if(!model)continue;
      const a=annotate(raw,s,model),matched=new Set(pairs.map(x=>x.i));
      m.named+=a.filter(x=>x.label!==null).length;
      m.namedFalseSegments+=a.filter((x,i)=>x.label!==null&&!matched.has(i)).length;
      for(const {i,j} of pairs){
        const r=a[i],t=truth[j];
        if(r.label!==t.label)continue;
        m.correctNames++;
        if(r.reps!==null){m.exact+=Number(r.reps===t.reps);m.withinOne+=Number(Math.abs(r.reps-t.reps)<=1);}
      }
      const w=workouts(raw,a);
      m.workouts+=w.length;
      for(const x of w){
        if(x.activeDuration+x.restDuration!==x.duration)throw Error("duration partition");
        m.countedWorkoutSets+=x.sets.filter(y=>y.reps!==null).length;
        m.unknownWorkoutSets+=x.sets.filter(y=>y.reps===null).length;
      }
    }
    const {restSamples,restOverlap,startError,endError,...rest}=m;
    return {...rest,falseSegments:m.detected-m.matched,missed:m.expected-m.matched,
      meanStartErrorSeconds:m.matched?startError/(50*m.matched):null,
      meanEndErrorSeconds:m.matched?endError/(50*m.matched):null,
      artificialRestSeconds:restSamples/50,restOverlapSeconds:restOverlap/50};
  }
  function selectSegmentation(groups){
    const variants={original:v258.segments,...by(Object.keys(policies),k=>rows=>motionSegments(rows,policies[k]))};
    // Only training/calibration truth enters policy selection. Prioritize
    // missed sets (2x) and unmatched fragments, then mean boundary error.
    const train=streams(groups.train),cal=streams(groups.cal);
    const diagnostics=by(Object.keys(variants),k=>({train:replaySegments(train,variants[k]),cal:replaySegments(cal,variants[k])}));
    const loss=r=>2*r.missed+r.falseSegments;
    const boundary=r=>(r.meanStartErrorSeconds??Infinity)+(r.meanEndErrorSeconds??Infinity);
    const ranked=Object.keys(variants).sort((a,b)=>loss(diagnostics[a].train)-loss(diagnostics[b].train)||
      boundary(diagnostics[a].train)-boundary(diagnostics[b].train));
    const candidate=ranked[0],old=diagnostics.original.cal,next=diagnostics[candidate].cal;
    const selected=next.missed<=old.missed&&next.falseSegments<=old.falseSegments&&
      loss(next)<=loss(old)&&boundary(next)<=boundary(old)?candidate:"original";
    return {variants,diagnostics,candidate,selected};
  }
  // V264: independent-source TUG sessions; original V192 uses two plausible
  // gyro unit interpretations and interpolation bounds. Retain all arms.
  // No use of these negative recordings to tune the policies.
  function downsample(grid){
    const out=[];
    for(let i=0;i+2<=grid.length;i+=2){
      const a=grid[i],b=grid[i+1];out.push(valid(a)&&valid(b)?a.map((x,j)=>(x+b[j])/2):null);
    }
    return out;
  }
  function negativeReplay(sessions,segment,model){
    return [1,180/Math.PI].flatMap(scale=>[30,60].map(gap=>{
      const m={scale,gap,people:sessions.length,rawRows:0,validSeconds:0,missingSeconds:0,
        motionSegments:0,motionSeconds:0,namedSegments:0,namedSeconds:0,countedSegments:0,workouts:0};
      for(const s of sessions){
        m.rawRows+=s.raw;
        const raw=downsample(tug.grid(s.rows,scale,gap)),validSamples=raw.filter(valid).length;
        m.validSeconds+=validSamples/50;m.missingSeconds+=(raw.length-validSamples)/50;
        const a=annotate(raw,segment(raw),model);
        m.motionSegments+=a.length;m.motionSeconds+=a.reduce((n,x)=>n+x.end-x.start,0)/50;
        const named=a.filter(x=>x.label!==null);
        m.namedSegments+=named.length;m.namedSeconds+=named.reduce((n,x)=>n+x.end-x.start,0)/50;
        m.countedSegments+=named.filter(x=>x.reps!==null).length;m.workouts+=workouts(raw,a).length;
      }
      return m;
    }));
  }
  function evaluate(groups,sessions){
    const labels=v246.validate(groups),model=fit(groups,labels),selection=selectSegmentation(groups);
    const dev=streams(groups.dev),segmentation=by(Object.keys(selection.variants),k=>replaySegments(dev,selection.variants[k],model));
    const selected=selection.variants[selection.selected];
    return {productionEligible:false,policies:model.policies,development:evaluateCounts(groups.dev,model),
      byExercise:by(labels,l=>evaluateCounts(groups.dev.filter(r=>r.label===l),model)),
      trainingFolds:folds(groups,labels),selection:{candidate:selection.candidate,selected:selection.selected,diagnostics:selection.diagnostics},
      segmentation,independentTug:{original:negativeReplay(sessions,v258.segments,model),selected:negativeReplay(sessions,selected,model)}};
  }
  return {trajectory,motionSegments,motionStats,match,streams,workouts,downsample,trainingChoice,calibrated,describe,fit,evaluate,policies};
}
const v242=require("./research_activity_recofit_joint_v242.cjs");
const v243=require("./research_activity_orientation_features_v243.cjs");
const v246=require("./research_activity_paired_ablation_v246.cjs");
const v252=require("./research_activity_rep_fallback_v252.cjs");
const v258=require("./research_activity_variable_cycle_v258.cjs");
const assembly=require("./research_activity_workout_assembly_v210.cjs");
const tug=require("./research_activity_wrist_tug_v192.cjs");
const api=research(v242,v243,v246,v252,v258,assembly,tug);
const tugPins=[["s01/s01_01_sw.csv","9a6708bb7fe5c7ebf7ac71ae98ab4468e223c3b7"],["s02/s02_01_sw.csv","2a3bfd9efe3c46c773b052c85f1b56a250e5dea7"],["s03/s03_01_sw.csv","5f17d3d1a40202686537de7a05514d86831e394b"],["s04/s04_01_sw.csv","fe4e01fac41cf5762ced86ffbf62d01a6252cae2"],["s05/s05_01_sw.csv","3f0fbe631a3b154ae5005107f806447a9d9935e1"],["s06/s06_01_sw.csv","6ec27b6e04519538fbad78a0fd0b41d630a7a2d7"],["s07/s07_01_sw.csv","c4aa1f2bc8df9679b3084b42e0671fc951e8282e"],["s08/s08_01_sw.csv","edb232f9409908e8483f26c84593436e2fcd712f"],["s09/s09_01_sw.csv","6faee5dc0e09663646def59fa6259197a6588378"],["s10/s10_01_sw.csv","460946590fb54d06090c5a98d93a161c1ac90448"]];
function replay(root,tugRoot,previous){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),assert=require("node:assert/strict");
  const read=(root,name,expected)=>{
    const b=fs.readFileSync(path.join(root,name));
    if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==expected)throw Error("blob mismatch "+name);
    return b.toString("utf8");
  };
  const p=v243.parse(read(root,"recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),
    read(root,"samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),api.describe);
  const {groups,samples,sets,excluded}=p;
  const cohorts=Object.fromEntries(Object.entries(groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}]));
  assert.equal(samples,232046);assert.equal(sets,99);assert.equal(excluded,5);
  assert.deepEqual(cohorts,{train:{sets:58,people:27},cal:{sets:20,people:8},dev:{sets:16,people:8}});
  assert.equal(previous.matchedV252,true);assert.equal(previous.productionEligible,false);assert.deepEqual(cohorts,previous.cohorts);
  const sessions=tugPins.map(([n,s])=>tug.parse(read(tugRoot,n,s)));
  const report=api.evaluate(groups,sessions);
  assert.deepEqual(report.development.baseline,previous.development.combined);
  assert.deepEqual(report.trainingFolds.baseline,previous.trainingFolds.combined);
  for(const k of ["expected","detected","matched","falseSegments","missed","meanStartErrorSeconds","meanEndErrorSeconds","artificialRestSeconds","restOverlapSeconds"]){
    assert.equal(report.segmentation.original[k],previous.stitchedDevelopment[k],k);
  }
  return {scope:"Reused annotated RecoFit sets and artificial-rest stitched streams; independent-source TUG continuous negatives; no naturally continuous strength sessions or native MG",matchedV258:true,verifiedBlobs:12,samples,sets,excluded,cohorts,...report};
}
module.exports={...api,replay};
if(require.main===module){
 const [root,tugRoot,previous]=process.argv.slice(2);
 if(!root||!tugRoot||!previous||process.argv.length!==5)throw Error("usage: node script.cjs RECOFIT_ROOT TUG_ROOT V258_JSON");
 console.log(JSON.stringify(replay(root,tugRoot,JSON.parse(require("node:fs").readFileSync(previous,"utf8"))),null,2));
}
