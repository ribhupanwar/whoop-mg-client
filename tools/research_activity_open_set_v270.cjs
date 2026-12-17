"use strict";
// V265-V270 research only. New TUG participants 11-23 are evaluation-only.
function research(v243,v246,v264,v258,tug){
  const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
  const median=a=>{const b=[...a].sort((x,y)=>x-y);return b.length?mean([b[(b.length-1)>>1],b[b.length>>1]]):null;};
  const by=(keys,f)=>Object.fromEntries(keys.map(k=>[k,f(k)]));
  const people=a=>new Set(a.map(r=>r.person)).size;
  const valid=r=>Array.isArray(r)&&r.length===6&&r.every(Number.isFinite);
  const dot=(a,b)=>a.reduce((s,x,j)=>s+x*b[j],0);
  const keys=["returnRound","returnFull","narrowRound","wideRound","narrowFull","wideFull","lagRound","lagFloor","phaseRound","phaseFloor"];
  // V267-V268. Two physically separate vector autocorrelations, matched
  // periods, then phase-template recurrence. No target count in extraction.
  function periodic(rows){
    const none={lagRound:null,lagFloor:null,phaseRound:null,phaseFloor:null,corroboration:null};
    if(!Array.isArray(rows)||rows.length<250||rows.some(r=>!valid(r)))return none;
    const b=[];
    for(let i=0;i+5<=rows.length;i+=5)b.push(Array.from({length:6},(_,j)=>mean(rows.slice(i,i+5).map(r=>r[j]))));
    const z=[0,3].map(off=>{
      const a=b.map(r=>r.slice(off,off+3)),mu=a[0].map((_,j)=>mean(a.map(r=>r[j])));
      const x=a.map(r=>r.map((v,j)=>v-mu[j])),e=mean(x.map(r=>dot(r,r)));
      return {x,e};
    });
    if(z[0].e<.000225||z[1].e<1)return none;
    const limit=Math.min(80,Math.floor(b.length/3));
    const scores=z.map(({x})=>{
      const ac=[];
      for(let k=5;k<=limit;k++){
        let xy=0,xx=0,yy=0;
        for(let i=k;i<x.length;i++){
          xy+=dot(x[i],x[i-k]);xx+=dot(x[i],x[i]);yy+=dot(x[i-k],x[i-k]);
        }
        ac.push({k,c:xy/Math.sqrt(xx*yy||1)});
      }
      return ac;
    });
    const peaks=scores.map(a=>a.filter((p,i)=>i&&i+1<a.length&&p.c>=.35&&p.c>=a[i-1].c&&p.c>a[i+1].c));
    const pairs=[];
    for(const a of peaks[0])for(const g of peaks[1]){
      if(Math.abs(a.k-g.k)>Math.max(1,.12*mean([a.k,g.k])))continue;
      if(mean([a.k,g.k])<8)continue;
      pairs.push({lag:Math.round(mean([a.k,g.k])),score:Math.min(a.c,g.c)});
    }
    if(!pairs.length)return none;
    const best=Math.max(...pairs.map(p=>p.score));
    const p=pairs.filter(p=>p.score>=.90*best).sort((a,b)=>a.lag-b.lag||b.score-a.score)[0];
    const lag=p.lag, length=b.length;
    const lagRound=Math.round(length/lag),lagFloor=Math.floor(length/lag);
    // Select an early anchor using combined standardized vector excursion;
    // match returns using local search around previous phase. Require both
    // physical sensors close to their anchor. No gap imputation.
    const energyAt=i=>z.reduce((s,r)=>s+dot(r.x[i],r.x[i])/r.e,0);
    let anchor=0;
    for(let i=1;i<Math.min(lag,length);i++)if(energyAt(i)>energyAt(anchor))anchor=i;
    function cost(i){
      return Math.max(...z.map(r=>{
        const d=r.x[i].map((x,j)=>x-r.x[anchor][j]);
        return dot(d,d)/r.e;
      }));
    }
    const times=[anchor];
    while(true){
      const last=times.at(-1),lo=last+Math.max(6,Math.round(lag*.65)),hi=Math.min(length-1,last+Math.round(lag*1.35));
      if(lo>hi)break;
      let chosen=-1,c=Infinity;
      for(let i=lo;i<=hi;i++){
        const e=cost(i);
        if(e<c){c=e;chosen=i;}
      }
      if(c>.65)break;
      times.push(chosen);
    }
    const full=times.length-1;
    let phaseRound=null,phaseFloor=null;
    if(full>=3&&times.at(-1)>=length-1-1.35*lag){
      phaseFloor=full;
      phaseRound=full+Number((anchor+length-1-times.at(-1))/lag>=.5);
    }
    return {lagRound:lagRound>=3?lagRound:null,lagFloor:lagFloor>=3?lagFloor:null,
      phaseRound,phaseFloor,corroboration:{lagSamples:lag*5,score:p.score,completeCycles:full}};
  }
  // V265: independent local walking-like cadence evidence. Accel magnitude
  // autocorrelation in three consecutive 3-second windows. Engineering
  // threshold variants are fixed before the fresh negative cohort replay.
  function gaitEvidence(raw){
    if(!Array.isArray(raw)||raw.length<250||raw.some(r=>!valid(r)))return null;
    const windows=[];
    for(let i=0;i+150<=raw.length;i+=100){
      const w=raw.slice(i,i+150),a=w.map(r=>Math.hypot(...r.slice(0,3))),mu=mean(a),x=a.map(v=>v-mu);
      const rms=Math.sqrt(mean(x.map(v=>v*v)));
      let best=0,lag=null;
      for(let k=18;k<=42;k++){
        let xy=0,xx=0,yy=0;
        for(let j=k;j<x.length;j++){xy+=x[j]*x[j-k];xx+=x[j]*x[j];yy+=x[j-k]*x[j-k];}
        const c=xy/Math.sqrt(xx*yy||1);
        if(c>best){best=c;lag=k;}
      }
      windows.push({rms,correlation:best,lag});
    }
    return {windows,ratio:windows.length?windows.filter(w=>w.rms>=.04&&w.correlation>=.65).length/windows.length:0};
  }
  function describe(raw){
    const old=v264.describe(raw);
    if(!old)return null;
    const p=periodic(raw);
    return {...old,candidates:{...old.candidates,lagRound:p.lagRound,lagFloor:p.lagFloor,phaseRound:p.phaseRound,phaseFloor:p.phaseFloor},
      periodic:p,gait:gaitEvidence(raw)};
  }
  function fit(groups,labels){
    const old=v264.fit(groups,labels);
    const byLabel=(role,l)=>groups[role].filter(r=>r.label===l);
    const standalone=by(labels,l=>v264.calibrated(byLabel("train",l),byLabel("cal",l),keys));
    const fallback=by(labels,l=>v264.calibrated(byLabel("train",l),
      byLabel("cal",l).filter(r=>old.predict(r,l,"combined")===null),keys));
    function predict(r,l,arm){
      if(!r||l===null||!labels.includes(l))return null;
      const base=old.predict(r,l,"combined");
      if(arm==="baseline")return base;
      const policy=(arm==="standalone"?standalone:fallback)[l];
      const n=policy.passed?r.candidates[policy.key]:null;
      return arm==="standalone"?n:base??n;
    }
    return {name:old.name,predict,old,policies:{standalone,fallback}};
  }
  const countArms=["baseline","standalone","combined"];
  function metrics(rows,model,labelOf=model.name){
    return by(countArms,k=>v246.countMetrics(rows,labelOf,(r,l)=>model.predict(r,l,k)));
  }
  function folds(groups,labels){
    const all=[];
    for(const p of new Set(groups.train.map(r=>r.person))){
      const fold={train:groups.train.filter(r=>r.person!==p),cal:groups.cal,dev:groups.train.filter(r=>r.person===p)},m=fit(fold,labels);
      for(const r of fold.dev){
        const name=m.name(r),counts=by(countArms,k=>m.predict(r,name,k));
        if(counts.baseline!==null&&counts.baseline!==counts.combined)throw Error("baseline overwritten");
        all.push({...r,name,counts});
      }
    }
    return by(countArms,k=>v246.countMetrics(all,r=>r.name,r=>r.counts[k]));
  }
  // V266: predeclared fine-window bridge range. Original fine and bridge
  // remain in the comparison. No development labels in selection.
  const segmentPolicies={
    fine:v264?.policies?.fine??{width:25,maxIdle:125,minLength:250,occupancy:.35},
    bridge:v264?.policies?.bridge??{width:50,maxIdle:150,minLength:250,occupancy:.35},
    fine150:{width:25,maxIdle:150,minLength:250,occupancy:.35},
    fine175:{width:25,maxIdle:175,minLength:250,occupancy:.35},
    fine200:{width:25,maxIdle:200,minLength:250,occupancy:.35}
  };
  function geometry(sessions,policy){
    let expected=0,detected=0,matched=0,startError=0,endError=0,rest=0,intrusion=0;
    for(const {raw,truth,rests} of sessions){
      const s=v264.motionSegments(raw,policy),pairs=v264.match(s,truth);
      expected+=truth.length;detected+=s.length;matched+=pairs.length;
      for(const {i,j} of pairs){startError+=Math.abs(s[i].start-truth[j].start);endError+=Math.abs(s[i].end-truth[j].end);}
      for(const r of rests){rest+=r.end-r.start;for(const a of s)intrusion+=Math.max(0,Math.min(a.end,r.end)-Math.max(a.start,r.start));}
    }
    return {expected,detected,matched,missed:expected-matched,falseSegments:detected-matched,
      meanStartErrorSeconds:matched?startError/(50*matched):null,meanEndErrorSeconds:matched?endError/(50*matched):null,
      artificialRestSeconds:rest/50,restOverlapSeconds:intrusion/50};
  }
  function chooseSegment(groups){
    const train=v264.streams(groups.train),cal=v264.streams(groups.cal);
    const diagnostics=by(Object.keys(segmentPolicies),k=>({train:geometry(train,segmentPolicies[k]),cal:geometry(cal,segmentPolicies[k])}));
    const boundary=r=>(r.meanStartErrorSeconds??Infinity)+(r.meanEndErrorSeconds??Infinity);
    const rank=Object.keys(segmentPolicies).sort((a,b)=>{
      const x=diagnostics[a].train,y=diagnostics[b].train;
      return (2*x.missed+x.falseSegments)-(2*y.missed+y.falseSegments)||boundary(x)-boundary(y)||x.restOverlapSeconds-y.restOverlapSeconds;
    });
    const candidate=rank[0],old=diagnostics.fine.cal,next=diagnostics[candidate].cal;
    const selected=next.missed<=old.missed&&next.falseSegments<=old.falseSegments&&boundary(next)<=boundary(old)&&
      next.restOverlapSeconds<=old.restOverlapSeconds?candidate:"fine";
    return {candidate,selected,diagnostics};
  }
  // V269: three distinct automatic-name gates plus original. Names and
  // counts are separate: a raw recurrence may corroborate a name but
  // never becomes a displayed count without exercise calibration.
  const nameArms=["original","gait","recurrence","recurrenceGait","countConfirmed"];
  function accepts(r,name,model,arm){
    if(!r||name===null)return false;
    if(arm==="original")return true;
    const gait=r.gait&&r.gait.windows.length>=2&&r.gait.ratio>=.67;
    const p=r.periodic.corroboration;
    // Allow either calibrated prior count, or strong raw recurrence with
    // a corroborating prior adaptive estimate. No fabricated counts.
    const old=model.predict(r,name,"baseline");
    const candidate=r.periodic.lagRound;
    const corroborated=old!==null||(p&&p.score>=.50&&candidate!==null&&
      [r.adaptive.narrowRound,r.adaptive.wideRound,r.candidates.returnRound].some(n=>n!==null&&Math.abs(n-candidate)<=1));
    if(arm==="gait")return !gait;
    if(arm==="recurrence")return !!corroborated;
    if(arm==="recurrenceGait")return !!corroborated&&!gait;
    if(arm==="countConfirmed")return model.predict(r,name,"combined")!==null;
    throw Error("unknown name arm");
  }
  function evidence(raw,policy,model){
    return v264.motionSegments(raw,policy).map(s=>{
      const r=describe(raw.slice(s.start,s.end)),label=model.name(r);
      return {...s,r,label};
    });
  }
  function emit(e,model,arm){
    return e.map(({r,label,...s})=>{
      const name=accepts(r,label,model,arm)?label:null;
      return {...s,label:name,reps:name===null?null:model.predict(r,name,"combined")};
    });
  }
  function positive(sessions,policy,model){
    const result=by(nameArms,()=>({expected:0,matched:0,correctNames:0,wrongNames:0,namedFalseSegments:0,
      exact:0,withinOne:0,workouts:0,knownCounts:0}));
    for(const {raw,truth} of sessions){
      const e=evidence(raw,policy,model),pairs=v264.match(e,truth),used=new Set(pairs.map(p=>p.i));
      for(const arm of nameArms){
        const a=emit(e,model,arm),m=result[arm];m.expected+=truth.length;m.matched+=pairs.length;
        m.namedFalseSegments+=a.filter((r,i)=>r.label!==null&&!used.has(i)).length;
        for(const {i,j} of pairs){
          const x=a[i],t=truth[j];if(x.label===null)continue;
          if(x.label!==t.label){m.wrongNames++;continue;}
          m.correctNames++;
          if(x.reps!==null){m.exact+=Number(x.reps===t.reps);m.withinOne+=Number(Math.abs(x.reps-t.reps)<=1);}
        }
        const w=v264.workouts(raw,a);m.workouts+=w.length;m.knownCounts+=w.flatMap(x=>x.sets).filter(s=>s.reps!==null).length;
      }
    }
    return result;
  }
  function negatives(sessions,policy,model){
    return [1,180/Math.PI].flatMap(scale=>[30,60].map(gap=>{
      const result=by(nameArms,()=>({named:0,counted:0,workouts:0,seconds:0,peopleWithFalseWorkouts:0}));
      let validSeconds=0,missingSeconds=0,motionSegments=0,rawRows=0;
      for(const s of sessions){
        const raw=v264.downsample(tug.grid(s.rows,scale,gap)),n=raw.filter(valid).length;
        validSeconds+=n/50;missingSeconds+=(raw.length-n)/50;rawRows+=s.raw;
        const e=evidence(raw,policy,model);motionSegments+=e.length;
        for(const arm of nameArms){
          const a=emit(e,model,arm),named=a.filter(r=>r.label!==null),w=v264.workouts(raw,a),m=result[arm];
          m.named+=named.length;m.counted+=named.filter(r=>r.reps!==null).length;m.workouts+=w.length;
          m.seconds+=named.reduce((s,x)=>s+x.end-x.start,0)/50;m.peopleWithFalseWorkouts+=Number(w.length>0);
        }
      }
      return {scale,gap,people:sessions.length,rawRows,validSeconds,missingSeconds,motionSegments,result};
    }));
  }
  function selectName(cal,knownNegatives){
    const original=cal.original;
    // Keep >=80% of original correct names and all original joint hits on
    // separate calibration; require no added wrong names. Rank using only
    // old (already seen) TUG cohort, never the fresh 13-person negatives.
    const min=Math.ceil(.8*original.correctNames);
    const eligible=nameArms.filter(k=>cal[k].correctNames>=min&&cal[k].wrongNames<=original.wrongNames&&
      cal[k].withinOne>=original.withinOne);
    const falseWorkouts=k=>knownNegatives.reduce((s,r)=>s+r.result[k].workouts,0);
    const selected=[...eligible].sort((a,b)=>falseWorkouts(a)-falseWorkouts(b)||cal[b].correctNames-cal[a].correctNames||nameArms.indexOf(a)-nameArms.indexOf(b))[0]??"original";
    return {selected,eligible,minCorrectNames:min,oldNegativeWorkouts:by(nameArms,falseWorkouts)};
  }
  function evaluate(groups,known,fresh){
    const labels=v246.validate(groups),model=fit(groups,labels),sel=chooseSegment(groups),policy=segmentPolicies[sel.selected];
    const cal=positive(v264.streams(groups.cal),policy,model),oldNeg=negatives(known,policy,model),namePolicy=selectName(cal,oldNeg);
    // Freeze choices before examining fresh negatives or development labels.
    const dev=positive(v264.streams(groups.dev),policy,model),newNeg=negatives(fresh,policy,model);
    return {productionEligible:false,policies:model.policies,development:metrics(groups.dev,model),
      oracleDevelopment:metrics(groups.dev,model,r=>r.label),
      byExercise:by(labels,l=>metrics(groups.dev.filter(r=>r.label===l),model)),
      trainingFolds:folds(groups,labels),segmentation:{...sel,development:by(Object.keys(segmentPolicies),k=>geometry(v264.streams(groups.dev),segmentPolicies[k]))},
      namePolicy,calibrationNames:cal,developmentNames:dev,oldTug:oldNeg,freshTug:newNeg};
  }
  return {periodic,gaitEvidence,describe,fit,accepts,selectName,chooseSegment,evaluate};
}
const v243=require("./research_activity_orientation_features_v243.cjs");
const v246=require("./research_activity_paired_ablation_v246.cjs");
const v264=require("./research_activity_continuous_v264.cjs");
const v258=require("./research_activity_variable_cycle_v258.cjs");
const tug=require("./research_activity_wrist_tug_v192.cjs");
const api=research(v243,v246,v264,v258,tug);
const oldPins=[["s01/s01_01_sw.csv","9a6708bb7fe5c7ebf7ac71ae98ab4468e223c3b7"],["s02/s02_01_sw.csv","2a3bfd9efe3c46c773b052c85f1b56a250e5dea7"],["s03/s03_01_sw.csv","5f17d3d1a40202686537de7a05514d86831e394b"],["s04/s04_01_sw.csv","fe4e01fac41cf5762ced86ffbf62d01a6252cae2"],["s05/s05_01_sw.csv","3f0fbe631a3b154ae5005107f806447a9d9935e1"],["s06/s06_01_sw.csv","6ec27b6e04519538fbad78a0fd0b41d630a7a2d7"],["s07/s07_01_sw.csv","c4aa1f2bc8df9679b3084b42e0671fc951e8282e"],["s08/s08_01_sw.csv","edb232f9409908e8483f26c84593436e2fcd712f"],["s09/s09_01_sw.csv","6faee5dc0e09663646def59fa6259197a6588378"],["s10/s10_01_sw.csv","460946590fb54d06090c5a98d93a161c1ac90448"]];
const freshPins=[["s11/s11_01_sw.csv","b8e714a300ad9f5d128aef39bd0aa5f64bff0619"],["s12/s12_01_sw.csv","92e404f0fcf1c41439b487b1109c6418349a6aa2"],["s13/s13_01_sw.csv","59e769c976bee5416bdec5b5a8e8e001d50794a2"],["s14/s14_01_sw.csv","b4de46c78234d2e67f10e113f858da596c09b1b6"],["s15/s15_01_sw.csv","2e16eaa935494530452d88141206c5ea3b123db6"],["s16/s16_01_sw.csv","7317d7fdc5088eea468a5f2c97426add8f52506a"],["s17/s17_01_sw.csv","5b5abd53794789824dc5d7796732c4c7b3d58b1e"],["s18/s18_01_sw.csv","7cc4d4645279255cdbd05d2d03360a2acd8568c6"],["s19/s19_01_sw.csv","ea28b33e6e031438d72a9f0c0aeff1f3554978d5"],["s20/s20_01_sw.csv","9da6adc048bec3cf8a02a72707a4557757bcb918"],["s21/s21_01_sw.csv","3b860760ed603979b12fbbc1f9343a386f6a276c"],["s22/s22_01_sw.csv","b2717c7eda9e419227b9e3816134f5abed1579ea"],["s23/s23_01_sw.csv","fdc7e1c782a8295a863819f8f1f1eb606d2591b9"]];
function replay(root,tugRoot,previous){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),assert=require("node:assert/strict");
 const read=(root,name,sha)=>{
   const b=fs.readFileSync(path.join(root,name));
   if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch "+name);
   return b.toString("utf8");
 };
 const p=v243.parse(read(root,"recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),
   read(root,"samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),api.describe);
 const {groups,samples,sets,excluded}=p;
 const cohorts=Object.fromEntries(Object.entries(groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}]));
 assert.equal(samples,232046);assert.equal(sets,99);assert.equal(excluded,5);
 assert.deepEqual(cohorts,{train:{sets:58,people:27},cal:{sets:20,people:8},dev:{sets:16,people:8}});
 assert.equal(previous.matchedV258,true);assert.equal(previous.productionEligible,false);assert.deepEqual(cohorts,previous.cohorts);
 const known=oldPins.map(([n,s])=>tug.parse(read(tugRoot,n,s)));
 const fresh=freshPins.map(([n,s])=>tug.parse(read(tugRoot,n,s)));
 assert.equal(known.length,10);assert.equal(fresh.length,13);
 const result=api.evaluate(groups,known,fresh);
 assert.deepEqual(result.development.baseline,previous.development.combined);
 assert.deepEqual(result.trainingFolds.baseline,previous.trainingFolds.combined);
 for(const key of ["fine","bridge"])for(const [k,v] of Object.entries(result.segmentation.development[key]))assert.equal(v,previous.segmentation[key][k],key+":"+k);
 return {scope:"Reused RecoFit development and stitched sets; TUG s01-10 selection diagnostics, fresh s11-23 negative evaluation; no natural strength streams or MG",matchedV264:true,verifiedBlobs:25,samples,sets,excluded,cohorts,...result};
}
module.exports={...api,replay};
if(require.main===module){
 const [root,tugRoot,previous]=process.argv.slice(2);
 if(!root||!tugRoot||!previous||process.argv.length!==5)throw Error("usage: node script.cjs RECOFIT_ROOT TUG_ROOT V264_JSON");
 console.log(JSON.stringify(replay(root,tugRoot,JSON.parse(require("node:fs").readFileSync(previous,"utf8"))),null,2));
}
