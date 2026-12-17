"use strict";
// RecoFit set-only research; held exercise is known to calibration, not an unseen population.
function avg(a){return a.reduce((s,v)=>s+v,0)/a.length}

function rankSensor(train,phaseDistance){
  const bank=train.filter(r=>r.sensor),labels=[...new Set(train.map(r=>r.label))].sort();
  if(labels.length<2||!bank.length||labels.some(l=>new Set(bank.filter(r=>r.label===l).map(r=>r.subject)).size<3))throw Error("fewer than three training participants per class");
  const width=bank[0].sensor[0].length;
  const c=Array.from({length:width},(_,j)=>avg(bank.map(r=>avg(r.sensor.map(x=>x[j])))));
  const s=c.map((m,j)=>Math.max(1e-6,Math.sqrt(avg(bank.map(r=>avg(r.sensor.map(x=>(x[j]-m)**2)))))));
  const z=r=>r.sensor.map(x=>x.map((v,j)=>(v-c[j])/s[j]));
  const templates=bank.map(r=>({subject:r.subject,label:r.label,seq:z(r)}));
  return r=>{if(!r.sensor)return null;const v=z(r);const scores=labels.map(label=>{
    const people=new Map();for(const b of templates)if(b.label===label){const d=phaseDistance(v,b.seq);people.set(b.subject,Math.min(people.get(b.subject)??Infinity,d))}
    return {label,d:avg([...people.values()].sort((a,b)=>a-b).slice(0,3))};
  }).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...scores[0],margin:(scores[1].d-scores[0].d)/Math.max(1e-12,scores[1].d)}};
}

function runOpenSet(groups,phaseDistance,gate,modelIdFor){
  const {train,cal,dev}=groups,cohorts=[train,cal,dev];
  if(cohorts.some(a=>!Array.isArray(a)||!a.length||a.some(r=>!Number.isSafeInteger(r.subject)||r.subject<1||typeof r.label!=="string"||!r.label)))throw Error("invalid cohorts");
  const people=cohorts.map(a=>new Set(a.map(r=>r.subject)));
  if(people.some((a,i)=>people.slice(i+1).some(b=>[...a].some(x=>b.has(x)))))throw Error("participant leakage");
  const labels=[...new Set(train.map(r=>r.label))].sort();
  if(labels.length<3||cal.some(r=>!labels.includes(r.label))||dev.some(r=>!labels.includes(r.label)))throw Error("expected fixed exercise vocabulary");
  const results=[];
  for(const held of [null,...labels]){
    const ls=labels.filter(x=>x!==held),bank=train.filter(r=>ls.includes(r.label)),rank=rankSensor(bank,phaseDistance),model=modelIdFor(held,bank);
    const convert=rs=>rs.map((r,i)=>{const s=rank(r);return {model,person:String(r.subject),id:String(i),truth:r.label,candidate:s?.label??null,d:s?.d??null,margin:s?.margin??null}});
    const cr=convert(cal),dr=convert(dev),lock=gate.calibrate({model,labels:ls,trainPeople:[...new Set(bank.map(r=>String(r.subject)))],rows:cr});
    const e=gate.testGate(lock,dr),ca=cr.filter(r=>gate.accepted(r,lock)!==null),wrong=ca.filter(r=>gate.accepted(r,lock)!==r.truth).length;
    if(wrong)throw Error("calibration false accept");
    const acceptedConfusion=Object.create(null);
    for(const r of dr){const prediction=gate.accepted(r,lock),key=prediction===null?"<abstain>":prediction;
      const row=acceptedConfusion[r.truth]??(acceptedConfusion[r.truth]=Object.create(null));
      row[key]=(row[key]??0)+1;
    }
    results.push({held,trainingSets:bank.length,calibrationSets:cr.length,calibrationAccepted:ca.length,calibrationWrong:wrong,gates:lock.gates,dev:e,acceptedConfusion});
  }
  return results;
}

function selftest(phaseDistance,gate){
  let checks=0;const ck=v=>{if(!v)throw Error("assertion "+(checks+1));checks++},throws=f=>{let ok=false;try{f()}catch{ok=true}ck(ok)};
  const row=(label,subject,v)=>({label,subject,sensor:Array.from({length:16},()=>[v])});
  const labels=["a","b","c"],groups={train:labels.flatMap((l,i)=>[1,2,3].map(p=>row(l,p,10*i))),cal:labels.flatMap((l,i)=>[4,5,6].map(p=>row(l,p,10*i))),dev:labels.map((l,i)=>row(l,7,10*i))};
  const r=runOpenSet(groups,phaseDistance,gate,held=>String(labels.indexOf(held)+2).padStart(64,"0"));
  ck(r.length===4);ck(r[0].dev.correctAccepted===3);ck(r[0].dev.accepted===3);ck(r.slice(1).every(x=>x.dev.negativeExamples===1&&x.dev.negativeAccepted===0));ck(r.slice(1).every(x=>x.dev.correctAccepted===2));ck(r.every(x=>x.calibrationWrong===0));ck(r.slice(1).every(x=>x.acceptedConfusion[x.held]["<abstain>"]===1));
  throws(()=>runOpenSet({...groups,dev:[row("a",1,0)]},phaseDistance,gate,()=>"a".repeat(64)));
  throws(()=>runOpenSet({...groups,train:groups.train.filter(r=>r.subject!==3)},phaseDistance,gate,()=>"a".repeat(64)));
  const missing={...groups,dev:[{label:"a",subject:7,sensor:null},...groups.dev.slice(1)]};
  const m=runOpenSet(missing,phaseDistance,gate,()=>"a".repeat(64));
  ck(m[0].dev.n===3&&m[0].dev.correctAccepted===2&&m[0].dev.coverage===2/3);
  return checks;
}
module.exports={rankSensor,runOpenSet,selftest};
if(require.main===module){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  function verified(file,sha){
   const b=fs.readFileSync(file),actual=crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex");
   if(actual!==sha)throw Error("Git blob SHA1 mismatch: "+path.basename(file));
   return b.toString("utf8");
 }
 verified(path.join(__dirname,"benchmark_activity_geometry_dtw_v158.cjs"),"04be890527a2fc1b9f0befbff65b5bcf3a265b76");
 verified(path.join(__dirname,"research_activity_paired_validation_v176.cjs"),"445a709b3801b493d52f1e42844c91cbc45fe5c0");
 const v158=require("./benchmark_activity_geometry_dtw_v158.cjs"),v176=require("./research_activity_paired_validation_v176.cjs");
 if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks:selftest(v158.phaseDistance,v176)}));
 else if(process.argv.length===3){
   const root=process.argv[2],meta=verified(path.join(root,"recordings.csv"),"bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),samples=verified(path.join(root,"samples.csv"),"68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7");
   const p=v158.parse(meta,samples),modelId=(held,bank)=>crypto.createHash("sha256").update(JSON.stringify({domain:"V182 sensor DTW",held,bank})).digest("hex");
   console.log(JSON.stringify({rows:p.rows,records:p.records,excluded:p.excluded,checks:selftest(v158.phaseDistance,v176),results:runOpenSet(p.groups,v158.phaseDistance,v176,modelId)},null,2));
 }else throw Error("usage: node script.cjs DATA_ROOT | --selftest");
}
