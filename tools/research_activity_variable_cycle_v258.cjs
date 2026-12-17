"use strict";
// V253-V258 research-only. Frozen V252 fallback, independent variable-cycle,
// raw-axis removal and stitched-recording segmentation diagnostics.
function research(v242,v243,v246,v252) {
  const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
  const median=a=>{const b=[...a].sort((x,y)=>x-y);return b.length?mean([b[(b.length-1)>>1],b[b.length>>1]]):null;};
  const by=(keys,f)=>Object.fromEntries(keys.map(k=>[k,f(k)]));
  const people=a=>new Set(a.map(r=>r.person)).size;
  const methods=["narrowRound","wideRound","narrowFull","wideFull"];
  const states=["complete","missing"];
  const dot=(a,b)=>a.reduce((s,x,i)=>s+x*b[i],0);
  // V253: local alternating excursions, no global period or duration/period count.
  function excursion(rows,axes,radius) {
    const bins=[];
    for(let i=0;i+5<=rows.length;i+=5)
      bins.push(axes.map(j=>mean(rows.slice(i,i+5).map(r=>r[j]))));
    if(bins.length<50)return null;
    const mu=axes.map((_,j)=>mean(bins.map(v=>v[j])));
    const z=bins.map(v=>v.map((x,j)=>x-mu[j]));
    const smooth=z.map((_,i)=>axes.map((_,j)=>mean(z.slice(Math.max(0,i-radius),i+radius+1).map(v=>v[j]))));
    const power=smooth.reduce((s,v)=>s+dot(v,v),0);
    if(!(power>1e-8))return null;
    let axis=smooth.reduce((a,b)=>dot(a,a)>dot(b,b)?a:b);
    for(let k=0;k<12;k++){
      const next=axes.map((_,j)=>smooth.reduce((s,v)=>s+dot(v,axis)*v[j],0));
      const norm=Math.hypot(...next);
      if(!(norm>0&&Number.isFinite(norm)))return null;
      axis=next.map(x=>x/norm);
    }
    const x=smooth.map(v=>dot(v,axis));
    if(x.reduce((s,v)=>s+v*v,0)<.5*power)return null;
    const q=[...x].sort((a,b)=>a-b),lo=q[Math.floor(.2*(q.length-1))],hi=q[Math.floor(.8*(q.length-1))];
    if(!(hi-lo>1e-5))return null;
    const center=(lo+hi)/2,half=(hi-lo)*.30,events=[];
    let side=0;
    for(let i=0;i<x.length;i++){
      const next=x[i]<=center-half?-1:x[i]>=center+half?1:0;
      if(!next||next===side)continue;
      // Reject a burst, a long internal pause or a corrupted excursion.
      if(events.length){
        const delta=i-events[events.length-1];
        if(delta<2||delta>40)return null;
      }
      events.push(i);side=next;
    }
    const periods=events.slice(2).map((t,i)=>t-events[i]);
    if(periods.length<5||periods.some(p=>p<6||p>80))return null;
    const central=median(periods);
    const variation=median(periods.map(p=>Math.abs(p-central)))/central;
    return {round:Math.round((events.length-1)/2),full:Math.floor((events.length-1)/2),variation};
  }
  // V254: one raw axis may be unavailable per sensor. No zero filling, no
  // projection from a hidden axis, and no single-sensor fallback.
  function candidates(rows,missing=[]) {
    if(!Array.isArray(missing)||new Set(missing).size!==missing.length||
       missing.some(j=>!Number.isInteger(j)||j<0||j>5))throw Error("axis mask");
    const axes=[[0,1,2],[3,4,5]].map(a=>a.filter(j=>!missing.includes(j)));
    const empty={...by(methods,()=>null),variation:null};
    if(axes.some(a=>a.length<2)||!Array.isArray(rows)||rows.length<250||
       rows.some(r=>!Array.isArray(r)||r.length!==6||axes.flat().some(j=>!Number.isFinite(r[j]))))return empty;
    const out={...empty};
    for(const [prefix,radius] of [["narrow",1],["wide",2]]){
      const a=excursion(rows,axes[0],radius),g=excursion(rows,axes[1],radius);
      if(!a||!g)continue;
      if(Math.abs(a.round-g.round)>1||Math.abs(a.full-g.full)>1)continue;
      for(const [key,field] of [["Round","round"],["Full","full"]]){
        const value=Math.round((a[field]+g[field])/2);
        if(value>=3)out[prefix+key]=value;
      }
      if(prefix==="narrow"||out.variation===null)out.variation=Math.max(a.variation,g.variation);
    }
    return out;
  }
  function choice(rows) {
    if(people(rows)<3)return null;
    const subjects=[...new Set(rows.map(r=>r.person))];
    const ranked=methods.map(key=>{
      const emitted=rows.filter(r=>r.adaptive[key]!==null);
      if(people(emitted)<3)return null;
      const loss=mean(subjects.map(p=>mean(rows.filter(r=>r.person===p).map(r=>{
        const n=r.adaptive[key];return n===null?5:Math.abs(n-r.reps);
      }))));
      return {key,loss,trainingSets:emitted.length,trainingPeople:people(emitted)};
    }).filter(Boolean).sort((a,b)=>a.loss-b.loss||methods.indexOf(a.key)-methods.indexOf(b.key));
    return ranked[0]??null;
  }
  function gate(train,cal){
    const pick=choice(train);
    if(!pick)return {key:null,returned:0,people:0,misses:0,passed:false};
    const emitted=cal.filter(r=>r.adaptive[pick.key]!==null);
    const misses=emitted.filter(r=>Math.abs(r.adaptive[pick.key]-r.reps)>1).length;
    return {...pick,returned:emitted.length,people:people(emitted),misses,
      passed:emitted.length>=3&&people(emitted)>=2&&misses===0};
  }
  const available=(r,ordinary,label)=>ordinary[label].selected.some(k=>r.counts[k]===null)?"missing":"complete";
  // V255: exercise and availability-specific routing, trained only on train,
  // calibrated only on V252 abstentions; a previous count is immutable.
  function fit(groups,labels){
    const previous=v252.fitFallback(groups,labels);
    const policies=by(labels,label=>by(states,state=>gate(
      groups.train.filter(r=>r.label===label&&available(r,previous.ordinary,label)===state),
      groups.cal.filter(r=>r.label===label&&available(r,previous.ordinary,label)===state&&
        previous.predict(r,label,"maskChecked")===null))));
    function baseline(r,label){return label===null||!labels.includes(label)?null:previous.predict(r,label,"maskChecked");}
    function predict(r,label){
      if(label===null||!labels.includes(label))return null;
      const old=baseline(r,label);
      if(old!==null)return old;
      const policy=policies[label][available(r,previous.ordinary,label)];
      return policy.passed?r.adaptive[policy.key]:null;
    }
    return {policies,baseline,predict};
  }
  function names(groups){
    const projected=by(["train","cal","dev"],role=>groups[role].map(r=>({
      person:r.person,label:role==="dev"?undefined:r.label,feature:r.invariant})));
    const original=v242.fit(projected);
    const balanced=v243.fit({...groups,dev:groups.dev.map(({person,invariant})=>({person,invariant}))},"invariant","neighbors");
    return {original:r=>original.name({feature:r.invariant}),balanced:r=>balanced.accept({invariant:r.invariant})};
  }
  function paired(groups,model){
    const name=names(groups);
    return groups.dev.map(r=>{
      const label=name.original(r),old=model.baseline(r,label),next=model.predict(r,label);
      if(old!==null&&old!==next)throw Error("V252 count overwritten");
      return {...r,predicted:label,baseline:old,combined:next,
        agreement:old!==null||label===name.balanced(r)?next:null};
    });
  }
  function score(rows){
    return by(["baseline","combined","agreement"],key=>v246.countMetrics(rows,r=>r.predicted,r=>r[key]));
  }
  function folds(groups,labels){
    const results=[];
    for(const person of new Set(groups.train.map(r=>r.person))){
      const fold={train:groups.train.filter(r=>r.person!==person),cal:groups.cal,dev:groups.train.filter(r=>r.person===person)};
      results.push(...paired(fold,fit(fold,labels)));
    }
    return score(results);
  }
  // V256: raw-axis removal is not an estimate mask. Separate model per
  // prespecified missing pattern; naming fixed from original six-axis input
  // for diagnosis only. Full-signal V252 count is NOT available in this arm.
  function axisStress(groups,labels){
    const name=names(groups);
    return by([0,1,2,3,4,5],axis=>{
      const masked=by(["train","cal","dev"],k=>groups[k].map(r=>({...r,adaptive:candidates(r.raw,[axis])})));
      const policies=by(labels,l=>gate(masked.train.filter(r=>r.label===l),masked.cal.filter(r=>r.label===l)));
      const predict=(r,l)=>policies[l]?.passed?r.adaptive[policies[l].key]:null;
      return {policies,oracle:v246.countMetrics(masked.dev,r=>r.label,predict),
        fixedFullSignalName:v246.countMetrics(masked.dev,name.original,predict)};
    });
  }
  // V257: unlabelled motion windows. Null/invalid rows are hard barriers.
  // Fixed engineering thresholds (50 Hz, g and deg/s), not release tuning.
  function segments(rows){
    if(!Array.isArray(rows))throw Error("stream");
    const out=[];let pending=null,start=null,end=null,idle=0;
    function finish(){if(start!==null)out.push({start,end});pending=null;start=null;end=null;idle=0;}
    for(let i=0;i<rows.length;i+=50){
      const w=rows.slice(i,i+50);
      if(w.length<25||w.some(r=>!Array.isArray(r)||r.length!==6||!r.every(Number.isFinite))){finish();continue;}
      const mu=[0,1,2].map(j=>mean(w.map(r=>r[j])));
      const accel=Math.sqrt(mean(w.map(r=>r.slice(0,3).reduce((s,x,j)=>s+(x-mu[j])**2,0))));
      const gyro=Math.sqrt(mean(w.map(r=>r.slice(3).reduce((s,x)=>s+x*x,0))));
      const active=gyro>=25||(gyro>=10&&accel>=.025);
      if(active){
        if(start!==null){end=i+w.length;idle=0;}
        else if(pending!==null){start=pending;end=i+w.length;pending=null;}
        else pending=i;
      }else{
        pending=null;
        if(start!==null&&++idle>1)finish();
      }
    }
    finish();return out;
  }
  function intersection(a,b){return Math.max(0,Math.min(a.end,b.end)-Math.max(a.start,b.start));}
  // V258: same-person annotated recordings stitched with six seconds of
  // artificial rest. Boundaries/labels withheld from the segmenter and
  // naming model. Not natural continuous-session or background validation.
  function stitched(groups,model){
    const name=names(groups).original;
    let expected=0,detected=0,matched=0,correctNames=0,exact=0,withinOne=0,startError=0,endError=0,restOverlap=0,restSamples=0;
    for(const person of new Set(groups.dev.map(r=>r.person))){
      const rows=[],truth=[],rests=[];
      for(const r of groups.dev.filter(r=>r.person===person)){
        if(rows.length){
          const a=rows[rows.length-1].slice(0,3);
          const start=rows.length;
          for(let i=0;i<300;i++)rows.push([...a,0,0,0]);
          rests.push({start,end:rows.length});
        }
        const start=rows.length;rows.push(...r.raw);
        truth.push({start,end:rows.length,label:r.label,reps:r.reps});
      }
      const guesses=segments(rows);
      const edges=[];
      for(const [i,a] of guesses.entries())for(const [j,b] of truth.entries()){
        const overlap=intersection(a,b),iou=overlap/(a.end-a.start+b.end-b.start-overlap);
        if(iou>=.5)edges.push({i,j,iou});
      }
      edges.sort((a,b)=>b.iou-a.iou||a.i-b.i||a.j-b.j);
      const usedA=new Set(),usedB=new Set();
      for(const {i,j} of edges){
        if(usedA.has(i)||usedB.has(j))continue;
        usedA.add(i);usedB.add(j);matched++;
        const a=guesses[i],b=truth[j],raw=rows.slice(a.start,a.end);
        startError+=Math.abs(a.start-b.start);endError+=Math.abs(a.end-b.end);
        if(raw.length<250)continue;
        const r={...v252.evidence(raw),adaptive:candidates(raw)};
        const label=name(r);
        if(label!==b.label)continue;
        correctNames++;
        const n=model.predict(r,label);
        if(n!==null){exact+=Number(n===b.reps);withinOne+=Number(Math.abs(n-b.reps)<=1);}
      }
      expected+=truth.length;detected+=guesses.length;
      restSamples+=rests.reduce((s,r)=>s+r.end-r.start,0);
      restOverlap+=guesses.reduce((s,a)=>s+rests.reduce((t,b)=>t+intersection(a,b),0),0);
    }
    return {expected,detected,matched,falseSegments:detected-matched,missed:expected-matched,
      meanStartErrorSeconds:matched?startError/(50*matched):null,meanEndErrorSeconds:matched?endError/(50*matched):null,
      artificialRestSeconds:restSamples/50,restOverlapSeconds:restOverlap/50,correctNames,exact,withinOne};
  }
  function evaluate(groups){
    const labels=v246.validate(groups),model=fit(groups,labels),rows=paired(groups,model);
    return {productionEligible:false,policies:model.policies,development:score(rows),
      byExercise:by(labels,l=>score(rows.filter(r=>r.label===l))),
      cadence:by(["irregular","regular","unavailable"],k=>score(rows.filter(r=>
        k==="unavailable"?r.adaptive.variation===null:r.adaptive.variation!==null&&(k==="irregular"?r.adaptive.variation>=.20:r.adaptive.variation<.20)))),
      trainingFolds:folds(groups,labels),rawAxisStress:axisStress(groups,labels),
      stitchedDevelopment:stitched(groups,model)};
  }
  return {candidates,segments,choice,gate,fit,paired,score,evaluate};
}
const v242=require("./research_activity_recofit_joint_v242.cjs");
const v243=require("./research_activity_orientation_features_v243.cjs");
const v246=require("./research_activity_paired_ablation_v246.cjs");
const v252=require("./research_activity_rep_fallback_v252.cjs");
const api=research(v242,v243,v246,v252);
function recofit(root,previous){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),assert=require("node:assert/strict");
  function pinned(name,expected){
    const b=fs.readFileSync(path.join(root,name));
    if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==expected)throw Error("blob mismatch "+name);
    return b.toString("utf8");
  }
  const parsed=v243.parse(pinned("recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),
    pinned("samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),
    raw=>({...v252.evidence(raw),raw,adaptive:api.candidates(raw)}));
  const {groups,samples,sets,excluded}=parsed;
  const cohorts=Object.fromEntries(Object.entries(groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}]));
  assert.equal(samples,232046);assert.equal(sets,99);assert.equal(excluded,5);
  assert.deepEqual(cohorts,{train:{sets:58,people:27},cal:{sets:20,people:8},dev:{sets:16,people:8}});
  assert.equal(previous.productionEligible,false);assert.equal(previous.matchedV246,true);
  assert.deepEqual(cohorts,previous.cohorts);
  const result=api.evaluate(groups);
  assert.deepEqual(result.development.baseline,previous.development.original.maskChecked);
  assert.deepEqual(result.trainingFolds.baseline,previous.leaveOneTrainingPersonOut.original.maskChecked);
  return {scope:"Reused RecoFit development sets; fixed naming; stitched synthetic rest; no final cohort or native MG",verifiedBlobs:2,samples,sets,excluded,cohorts,matchedV252:true,...result};
}
module.exports={...api,recofit};
if(require.main===module){
  const [root,previous]=process.argv.slice(2);
  if(!root||!previous||process.argv.length!==4)throw Error("usage: node script.cjs RECOFIT_ROOT V252_JSON");
  console.log(JSON.stringify(recofit(root,JSON.parse(require("node:fs").readFileSync(previous,"utf8"))),null,2));
}
