// V17 research-only causal fusion of frozen V14 CNN and V15 hierarchy.
// No production inference, physiology, BLE or native settings are modified.
"use strict";
const {decodeSets,aggregate}=require("./activity_gym_set_decoder.cjs");
const {fit}=require("./benchmark_activity_gym_v15.cjs");
const {pilot,entries,parseSession}=require("./benchmark_activity_gym_pilot.cjs");
const {selectFresh}=require("./benchmark_activity_gym_fresh.cjs");
const REST=15,UNKNOWN=-1,TRAIN=[3,4,5,8,9,10],CAL=[2,7],TEST=[1,6];
function split(s,ids){return s.filter(x=>ids.includes(x.id));}
function checkCohort(s,ids){
  if(s.length!==ids.length||new Set(s.map(x=>x.id)).size!==ids.length||
    s.some(x=>!ids.includes(x.id)||!x.windows.length))throw Error("unexpected cohort");
}
function metrics(sessions,labeler){
  let actual=0,accepted=0,correct=0,wrong=0,restFalse=0,mixedFalse=0;
  const classes=Array.from({length:15},()=>({actual:0,correct:0,predicted:0}));
  for(const s of sessions)for(const w of s.windows){
    const y=labeler(w),pure=w.y>=0&&w.y<REST,named=y>=0&&y<REST;
    if(pure){actual++;classes[w.y].actual++;}
    if(named){accepted++;classes[y].predicted++;
      if(y===w.y){correct++;classes[y].correct++;}
      else{wrong++;restFalse+=Number(w.y===REST);mixedFalse+=Number(w.y<0);}
    }
  }
  return {actual,accepted,correct,wrong,restFalse,mixedFalse,
    precision:accepted?correct/accepted:null,recall:actual?correct/actual:null,classes};
}
function scores(sessions,model,v14Threshold){
  return sessions.map(s=>{
    let prev=null;
    const windows=s.windows.map(w=>{
      const z=model.infer(w.v);
      if(!Number.isFinite(w.work)||w.work<0||w.work>1||!Number.isInteger(w.pred)||
        w.pred<0||w.pred>REST||!Number.isFinite(w.margin)||!Number.isFinite(z.work)||
        z.work<0||z.work>1||!Number.isInteger(z.pred)||z.pred<0||z.pred>=REST||!Number.isFinite(z.margin))
        throw Error("bad model evidence");
      const a=w.work>=v14Threshold&&w.pred<REST?w.pred:UNKNOWN;
      const b=z.work>=model.threshold?z.pred:UNKNOWN;
      const current={...w,work14:w.work,work15:z.work,pred14:a,pred15:b,
        margin14:w.margin,margin15:z.margin,accepted15:model.accept(z)};
      const contiguous=prev&&w.block===prev.block&&w.start===prev.end+1;
      current.agree=a>=0&&a===b?a:UNKNOWN;
      current.consensus14=contiguous&&a>=0&&prev.pred14===a?a:UNKNOWN;
      current.consensus15=contiguous&&b>=0&&prev.pred15===b?b:UNKNOWN;
      prev=current;
      return current;
    });
    return {...s,windows};
  });
}
function withWork(sessions,mix){
  if(!Number.isFinite(mix)||mix<0||mix>1)throw Error("invalid mix");
  return sessions.map(s=>({...s,windows:s.windows.map(w=>({...w,work:(1-mix)*w.work14+mix*w.work15}))}));
}
function setScore(s,p){return aggregate(withWork(s,p.mix),p);}
function chooseSets(cal,baseline){
  checkCohort(cal,CAL);const base=setScore(cal,baseline);
  if(!base.truth||!base.restWindows)throw Error("missing calibration truth/rest");
  let best={policy:baseline,metrics:base},n=0,eligible=0;
  for(const mix of [0,.25,.5,.75,1])for(const enter of [.5,.6,.7,.8,.9,.94])
    for(const exit of [enter,enter-.1])for(const on of [2,3])for(const off of [2,3]){
      const p={mix,enter,exit,on,off},m=setScore(cal,p);n++;
      // Do not buy improved precision with lower calibration recall.
      if(m.matched<base.matched||m.falseSets>base.falseSets)continue;
      eligible++;
      if(m.f1>best.metrics.f1+1e-12||
        (m.f1>=best.metrics.f1&&m.matched>=best.metrics.matched&&
         m.falseSets<=best.metrics.falseSets&&m.falseRestWindows<best.metrics.falseRestWindows))
        best={policy:p,metrics:m};
    }
  return {...best,baseline:base,candidates:n,eligible};
}
const MODES=["v14","v15","agreement","repeat14","repeat15"];
function proposal(w,mode){
  switch(mode){
    case "v14":return [w.pred14,w.margin14];
    case "v15":return [w.pred15,w.margin15];
    case "agreement":return [w.agree,w.margin15];
    case "repeat14":return [w.consensus14,w.margin14];
    case "repeat15":return [w.consensus15,w.margin15];
    default:throw Error("invalid name mode");
  }
}
function nameLabel(w,p){
  if(p.mode==="baseline")return w.accepted15;
  const [label,margin]=proposal(w,p.mode),gate=p.gates[label];
  return label>=0&&label<REST&&Number.isFinite(gate)&&margin>=gate&&margin>0?label:UNKNOWN;
}
function fitName(cal){
  checkCohort(cal,CAL);
  const baseline={mode:"baseline"},base=metrics(cal,w=>nameLabel(w,baseline));
  let best={policy:baseline,metrics:base};
  for(const mode of MODES){
    const pool=cal.flatMap(s=>s.windows.map(w=>({y:w.y,p:proposal(w,mode)})));
    const gates=Array.from({length:15},(_,c)=>{
      const group=pool.filter(w=>w.p[0]===c&&w.p[1]>0);
      // Every observed positive calibration margin is eligible. Training and
      // calibration remain disjoint; final and development labels never fit gates.
      const thresholds=[...new Set(group.map(w=>w.p[1]))];
      let winner=null;
      for(const t of thresholds){
        const a=group.filter(w=>w.p[1]>=t),k=a.filter(w=>w.y===c).length;
        if(a.length<3||k/a.length<.7)continue;
        if(!winner||k>winner.k||(k===winner.k&&a.length<winner.n))winner={t,k,n:a.length};
      }
      return winner?winner.t:null;
    });
    const p={mode,gates},m=metrics(cal,w=>nameLabel(w,p));
    // Baseline is a legitimate result; no forced promotion.
    if(m.correct>=base.correct&&m.precision!==null&&m.precision>=(base.precision??0)&&
      (m.correct>best.metrics.correct||(m.correct===best.metrics.correct&&m.wrong<best.metrics.wrong)))
      best={policy:p,metrics:m};
  }
  return {...best,baseline:base};
}
function report(s,modelPolicy,priorPolicy,setPolicy,namePolicy){
  return {subjects:new Set(s.map(x=>x.id)).size,sessions:s.length,windows:s.reduce((n,x)=>n+x.windows.length,0),
    sets:{v14:setScore(s,priorPolicy),v15:setScore(s,modelPolicy),v17:setScore(s,setPolicy)},
    naming:{v15:metrics(s,w=>w.accepted15),v17:metrics(s,w=>nameLabel(w,namePolicy))}};
}
function run(original,dev){
  checkCohort(original,Array.from({length:10},(_,i)=>i+1));
  if(dev.some(s=>s.id<11||s.id>20)||new Set(dev.map(s=>s.id)).size!==dev.length)
    throw Error("development only; final subjects forbidden");
  const p=pilot(original,dev),m=fit(original);
  const old={mix:0,...p.setDecoderV13.selected.policy},base={mix:1,...m.policy};
  const cal=scores(split(original,CAL),m,p.threshold),test=scores(split(original,TEST),m,p.threshold);
  const sets=chooseSets(cal,base),names=fitName(cal);
  // Calibration choices are frozen before any external result is scored.
  return {selection:{sets,names,trainIds:TRAIN,calIds:CAL,originalTestIds:TEST},
    original:report(test,base,old,sets.policy,names.policy),
    development:dev.length?report(scores(dev,m,p.threshold),base,old,sets.policy,names.policy):null};
}
function selfTest(){
  const a=require("node:assert/strict");
  const mock={threshold:.5,infer:v=>({work:v[0],pred:v[1],margin:v[2]}),accept:z=>z.work>=.5?z.pred:15};
  const w=(i,y=0,block=0)=>({block,start:i*250,end:i*250+249,startT:i*250,endT:i*250+249,
    y,work:.8,pred:0,margin:1,v:[.8,0,.9]});
  const s={id:2,windows:[w(0),w(1),w(3),w(4,15)],truth:[]};
  const r=scores([s],mock,.7)[0].windows;
  a.equal(r[0].consensus14,-1);a.equal(r[1].consensus14,0);
  a.equal(r[2].consensus14,-1);a.equal(r[2].consensus15,-1);
  a.equal(r[3].consensus15,0);a.equal(r[0].agree,0);
  const q=metrics([{windows:r}],x=>x.accepted15);
  a.equal(q.correct,3);a.equal(q.restFalse,1);a.equal(q.precision,.75);
  a.equal(nameLabel(r[0],{mode:"agreement",gates:Array(15).fill(null)}),-1);
  a.equal(nameLabel(r[0],{mode:"agreement",gates:Array(15).fill(.8)}),0);
  a.throws(()=>fitName([{...s,id:21}]));
  a.throws(()=>chooseSets([{...s,id:21}],{mix:1,enter:.5,exit:.5,on:2,off:2}));
  a.throws(()=>run([],[]));
  const sample=withWork([{windows:r}],.5)[0].windows[0];
  a.equal(sample.work,.8);a.throws(()=>withWork([],1.1));
  const events=decodeSets([{...w(0),work:.9},{...w(1),work:.9},
    {...w(3),work:.1},{...w(4),work:.1}],{enter:.5,exit:.5,on:2,off:2});
  a.equal(events.events.length,0);a.equal(events.censored.length,1);
  return 18;
}
function main(){
  if(process.argv.length===3&&process.argv[2]==="--self-test"){console.log("V17 "+selfTest()+" assertions passed");return;}
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const manifest=require("./activity_gym_ulift_manifest.json");
  const root=process.argv[2],start=Number(process.argv[3]??11),end=Number(process.argv[4]??20);
  if(!root||!Number.isInteger(start)||!Number.isInteger(end)||start<11||end>20||start>end||process.argv.length>5)
    throw Error("usage: node tools/benchmark_activity_gym_v17.cjs DATA_ROOT [11..20] [11..20]");
  function load(name,sha,id){const b=fs.readFileSync(path.join(root,name));
    if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("hash mismatch "+name);
    return parseSession(b.toString("utf8"),id);}
  const original=entries.map(([p,h],i)=>load(p,h,i+1));
  const dev=selectFresh(manifest,entries).filter(x=>x.id>=start&&x.id<=end).map(x=>load(x.path,x.sha,x.id));
  if(dev.length!==end-start+1)throw Error("incomplete development batch");
  console.log(JSON.stringify({verifiedBlobs:original.length+dev.length,result:run(original,dev)},null,2));
}
module.exports={scores,metrics,withWork,chooseSets,fitName,nameLabel,run,selfTest};
if(require.main===module)main();
