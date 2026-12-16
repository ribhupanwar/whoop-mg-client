"use strict";
// V23 independent discriminative cardio classifier experiment, research only.
// Same previously explored DSADS 32-feature manifests, no new sensor data.
// Frozen split: train persons 1-4; calibration 5-6; test 7-8, expanded
// test segments only. No production thresholds, probabilities or sport IDs.
// Baseline feature extraction unchanged. No HR/calorie inference.
const DOMAIN="dsads-right-arm-25hz-five-second-hybrid-v1";
const LABELS=["cycling","elliptical","rowing"];
const KNOWN={14:"elliptical",15:"cycling",16:"cycling",17:"rowing"};
const OTHER={1:"unknown_sitting",9:"unknown_walking",12:"unknown_running",13:"unknown_stepper",18:"unknown_jumping",19:"unknown_basketball"};
const LAMBDAS=[.01,.1,1],D=32;
function check(ok,msg){if(!ok)throw Error(msg);}
const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
function parse(original,expanded){
  const blobs=new Set(),rows=[];
  for(const [doc,isNew] of [[original,false],[expanded,true]]){
    check(doc.domain===DOMAIN&&Array.isArray(doc.rows),"descriptor domain");
    const expected=new Map();
    const add=(a,p,s,y)=>expected.set("data/a"+String(a).padStart(2,"0")+"/p"+p+"/s"+String(s).padStart(2,"0")+".txt",{a,p,s,y});
    for(let p=1;p<=8;p++)for(const a of [14,15,16,17])for(const s of isNew?[21,51]:[11,41])add(a,p,s,KNOWN[a]);
    for(const p of isNew?[5,6,7,8]:[7,8])for(const a of [1,9,12,13,18,19])for(const s of isNew?[21,51]:[11])add(a,p,s,OTHER[a]);
    for(const r of doc.rows){
      const meta=expected.get(r.path);
      check(meta&&/^[0-9a-f]{40}$/.test(r.git_blob_sha1)&&!blobs.has(r.git_blob_sha1)&&Array.isArray(r.features)&&r.features.length===D&&r.features.every(Number.isFinite),"invalid or duplicate row "+r.path);
      expected.delete(r.path);blobs.add(r.git_blob_sha1);rows.push({...meta,v:r.features.slice(),isNew});
    }
    check(expected.size===0,"incomplete manifest");
  }
  const train=rows.filter(r=>r.p<=4),cal=rows.filter(r=>r.p===5||r.p===6),test=rows.filter(r=>r.p>=7&&r.isNew);
  check(train.length===64&&cal.length===56&&test.length===40,"frozen split count");
  check(train.every(r=>LABELS.includes(r.y)),"unexpected training class");
  return {train,cal,test};
}
const dot=(a,b)=>a.reduce((s,x,i)=>s+x*b[i],0);
function softmax(logits){
  const m=Math.max(...logits),e=logits.map(x=>Math.exp(x-m)),z=e.reduce((s,x)=>s+x,0);
  check(Number.isFinite(z)&&z>0,"invalid softmax");return e.map(x=>x/z);
}
function fit(train,lambda){
  check(LAMBDAS.includes(lambda)&&train.length&&train.every(r=>LABELS.includes(r.y)&&r.v.length===D&&r.v.every(Number.isFinite)),"invalid training input");
  const center=Array.from({length:D},(_,i)=>mean(train.map(r=>r.v[i])));
  const scale=center.map((m,i)=>Math.max(1e-6,Math.sqrt(mean(train.map(r=>(r.v[i]-m)**2)))));
  const norm=r=>r.v.map((x,i)=>(x-center[i])/scale[i]);
  const count=LABELS.map(y=>train.filter(r=>r.y===y).length);
  check(count.every(n=>n>0),"missing class");
  const examples=train.map(r=>({z:[...norm(r),1],y:LABELS.indexOf(r.y)}));
  // Equal class weight, regardless of the two cycling variants.
  const wt=examples.map(r=>1/(LABELS.length*count[r.y]));
  const W=LABELS.map(()=>Array(D+1).fill(0));
  const bound=examples.reduce((s,r,i)=>s+wt[i]*dot(r.z,r.z),0)+lambda;
  const lr=.8/Math.max(bound,1e-9);
  let previous=Infinity,initial=null,loss=null,iterations=0;
  for(let it=0;it<2000;it++){
    const G=LABELS.map(()=>Array(D+1).fill(0));loss=0;
    for(let i=0;i<examples.length;i++){
      const r=examples[i],p=softmax(W.map(w=>dot(w,r.z)));
      loss-=wt[i]*Math.log(Math.max(p[r.y],1e-300));
      for(let c=0;c<LABELS.length;c++){
        const e=wt[i]*(p[c]-(c===r.y?1:0));
        for(let j=0;j<=D;j++)G[c][j]+=e*r.z[j];
      }
    }
    for(let c=0;c<LABELS.length;c++)for(let j=0;j<D;j++){
      loss+=lambda*W[c][j]*W[c][j]/2;G[c][j]+=lambda*W[c][j];
    }
    check(Number.isFinite(loss)&&loss<=previous+1e-10,"optimization loss increased");
    if(initial===null)initial=loss;
    iterations=it+1;
    if(previous-loss<1e-10)break;
    previous=loss;
    if(it<1999)for(let c=0;c<LABELS.length;c++)for(let j=0;j<=D;j++)W[c][j]-=lr*G[c][j];
  }
  const groups=LABELS.map((y,c)=>examples.filter(r=>r.y===c).map(r=>r.z.slice(0,D)));
  function rank(r){
    const z=norm(r),p=softmax(W.map(w=>dot(w,[...z,1]))),order=LABELS.map((y,i)=>({y,i,p:p[i]})).sort((a,b)=>b.p-a.p||a.y.localeCompare(b.y));
    const best=order[0],distance=Math.min(...groups[best.i].map(a=>mean(a.map((x,i)=>(x-z[i])**2))));
    const margin=best.p-order[1].p;
    check(Number.isFinite(distance)&&Number.isFinite(margin),"invalid rank");
    // Softmax margin is a ranking statistic, NOT calibrated confidence.
    return {truth:r.y,a:r.a,p:r.p,top:best.y,distance,margin,unique:margin>1e-12};
  }
  return {rank,optimization:{lambda,iterations,initialLoss:initial,finalLoss:loss}};
}
function passes(r,g){return !!(g&&r.unique&&r.distance<=g.distance&&r.margin>=g.margin);}
function calibrate(scored){
  const limits={};
  for(const y of LABELS){
    const correct=scored.filter(r=>r.truth===y&&r.top===y&&r.unique);
    if(correct.length<3)continue;
    let best=null;
    for(const d of correct)for(const m of correct){
      const gate={distance:d.distance,margin:m.margin};
      const accepted=scored.filter(r=>r.top===y&&passes(r,gate));
      if(!accepted.length||accepted.some(r=>r.truth!==y))continue;
      const n=accepted.length;
      if(!best||n>best.n||(n===best.n&&(gate.distance<best.distance||(gate.distance===best.distance&&gate.margin>best.margin))))best={...gate,n};
    }
    if(best)limits[y]={distance:best.distance,margin:best.margin};
  }
  return limits;
}
function summarize(scored,limits){
  const out={known:0,forcedCorrect:0,accepted:0,correct:0,wrongAccepted:0,unknown:0,unknownRejected:0,perClass:{},confusion:{},perSubject:{}};
  for(const r of scored){
    const pred=passes(r,limits[r.top])?r.top:"unknown",known=LABELS.includes(r.truth);
    if(known){out.known++;out.forcedCorrect+=+(r.top===r.truth);out.accepted+=+(pred!=="unknown");out.correct+=+(pred===r.truth);out.wrongAccepted+=+(pred!=="unknown"&&pred!==r.truth);}
    else{out.unknown++;out.unknownRejected+=+(pred==="unknown");}
    for(const [map,key] of [[out.perClass,r.truth],[out.perSubject,String(r.p)]]){
      const q=map[key]??={n:0,correctTarget:0,accepted:0,wrongAccepted:0};
      q.n++;q.correctTarget+=+(known&&pred===r.truth);q.accepted+=+(pred!=="unknown");q.wrongAccepted+=+(pred!=="unknown"&&pred!==r.truth);
    }
    const c=out.confusion[r.truth]??={};c[pred]=(c[pred]??0)+1;
  }return out;
}
function run(original,expanded){
  const {train,cal,test}=parse(original,expanded);
  // Select regularization ONLY by held-calibration macro target recall
  // with zero calibration false accepts; evaluate test only afterward.
  const candidates=LAMBDAS.map(lambda=>{
    const model=fit(train,lambda),scored=cal.map(model.rank),limits=calibrate(scored),summary=summarize(scored,limits);
    check(summary.wrongAccepted===0&&summary.unknown===summary.unknownRejected,"calibration failure");
    const objective=mean(LABELS.map(y=>summary.perClass[y].correctTarget/summary.perClass[y].n));
    return {model,limits,summary,objective};
  });
  const selected=candidates.slice().sort((a,b)=>b.objective-a.objective||a.model.optimization.lambda-b.model.optimization.lambda)[0];
  return {format:"STRAP_ACTIVITY_CARDIO_V23",domain:DOMAIN,sourceRows:original.rows.length+expanded.rows.length,split:{train:train.length,calibration:cal.length,test:test.length},selection:candidates.map(x=>({optimization:x.model.optimization,objective:x.objective,calibration:x.summary,limits:x.limits})),selectedLambda:selected.model.optimization.lambda,selectedLimits:selected.limits,test:summarize(test.map(selected.model.rank),selected.limits),scope:"Exploratory reused DSADS people/segments. Model selection calibration-only; no independent deployment cohort, HR, calories, live MG or production changes."};
}
function selfTest(original,expanded){
  let n=0;const ok=(b,msg)=>{check(b,msg);n++;},throws=(f,msg)=>{let bad=false;try{f();}catch{bad=true;}ok(bad,msg);};
  ok(softmax([10000,9999,9998]).every(Number.isFinite),"stable softmax");
  ok(Math.abs(softmax([1,2,3]).reduce((s,x)=>s+x,0)-1)<1e-12,"normalized scores");
  const train=LABELS.flatMap((y,c)=>Array.from({length:8},(_,i)=>({y,v:Array.from({length:D},(_,j)=>5*c+.01*i+.001*j)})));
  const model=fit(train,.1);ok(model.optimization.finalLoss<model.optimization.initialLoss,"training loss");
  ok(train.every(r=>model.rank(r).top===r.y),"synthetic class separation");
  ok(!calibrate([{truth:"cycling",top:"cycling",unique:true,distance:0,margin:1}]).cycling,"sparse calibration rejection");
  ok(!passes({unique:true,distance:0,margin:1},null),"absent gate rejects");
  throws(()=>parse({...original,rows:original.rows.slice(1)},expanded),"missing row");
  throws(()=>parse({...original,domain:"wrong"},expanded),"domain mismatch");
  throws(()=>parse(original,{...expanded,rows:[...expanded.rows,expanded.rows[0]]}),"duplicate row");
  const a=run(original,expanded);
  const shifted={...expanded,rows:expanded.rows.map(r=>/\/p[78]\//.test(r.path)?{...r,features:r.features.map(x=>x+123.45)}:r)};
  const b=run(original,shifted);
  ok(JSON.stringify(a.selection)===JSON.stringify(b.selection)&&a.selectedLambda===b.selectedLambda&&JSON.stringify(a.selectedLimits)===JSON.stringify(b.selectedLimits),"test perturbation does not affect fit/calibration");
  return n;
}
if(typeof module!=="undefined")module.exports={run,selfTest,fit,calibrate};
if(typeof require!=="undefined"&&require.main===module){
  const fs=require("node:fs"),path=require("node:path");
  const load=name=>JSON.parse(fs.readFileSync(path.join(__dirname,"..",name),"utf8"));
  const original=load("activity_dsads_cardio_pilot_manifest.json"),expanded=load("activity_dsads_cardio_expanded_manifest.json");
  if(process.argv[2]==="--self-test")console.log(JSON.stringify({fixtureGroupsPassed:selfTest(original,expanded)}));
  else console.log(JSON.stringify(run(original,expanded),null,2));
}
