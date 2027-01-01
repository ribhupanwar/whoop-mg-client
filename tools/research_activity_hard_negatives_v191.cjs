"use strict";
// V189-V191 research only. No production imports.
// Gate thresholds and metric weights use training participants only; calibration uses separate participants.
const avg=a=>a.reduce((s,x)=>s+x,0)/a.length;
function amplitude(seq){
  if(!seq)return null;
  if(seq.length!==16||seq.some(r=>r.length!==6||r.some(x=>!Number.isFinite(x))))throw Error("invalid template");
  const m=[0,1,2].map(j=>avg(seq.map(r=>r[j])));
  return [Math.sqrt(avg(seq.map(r=>r.slice(0,3).reduce((s,x,j)=>s+(x-m[j])**2,0)))),Math.sqrt(avg(seq.map(r=>r.slice(3).reduce((s,x)=>s+x*x,0))))];
}
function motionGate(train){
  const a=train.map(r=>amplitude(r.sensor)).filter(Boolean);
  if(!a.length)throw Error("no motion training");
  // Conservative lower bound: half of the minimum observed positive motion per modality.
  const limits=[0,1].map(j=>Math.min(...a.map(v=>v[j]))*.5);
  return {limits,allow:r=>{const v=amplitude(r.sensor);return !!v&&v.some((x,j)=>x>=limits[j]&&x>0)}};
}
function weightedDistance(bank,phaseDistance){
  // Estimate channel reliability from within- vs between-exercise differences.
  // Include the hardest pair of class centroids in the score, not test labels.
  const labels=[...new Set(bank.map(r=>r.label))].sort(),good=bank.filter(r=>r.sensor);
  if(labels.length<2||!good.length)throw Error("invalid directional training");
  const width=good[0].sensor[0].length;
  // Mean absolute channel value is phase-invariant. Weight bounded to [0.5,2].
  const values=good.map(r=>({...r,x:Array.from({length:width},(_,j)=>avg(r.sensor.map(v=>Math.abs(v[j]))))}));
  const weights=Array.from({length:width},(_,j)=>{
    const means=labels.map(l=>avg(values.filter(r=>r.label===l).map(r=>r.x[j])));
    const within=avg(values.map(r=>(r.x[j]-means[labels.indexOf(r.label)])**2));
    const pair=[];for(let a=0;a<means.length;a++)for(let b=a+1;b<means.length;b++)pair.push((means[a]-means[b])**2);
    const ratio=(avg(pair)+Math.min(...pair))/(2*Math.max(within,1e-12));
    return Math.sqrt(Math.min(4,Math.max(.25,ratio)));
  });
  return {weights,dist:(a,b)=>phaseDistance(a.map(r=>r.map((x,j)=>x*weights[j])),b.map(r=>r.map((x,j)=>x*weights[j])))};
}
function lockModel(train,cal,held,mode,v158,v176,v182,v185,id){
  const bank=train.filter(r=>r.label!==held),labels=[...new Set(bank.map(r=>r.label))].sort();
  const gate=motionGate(bank);
  const transform=r=>({...r,sensor:v185.directional(r.sensor)});
  const b=bank.map(transform),metric=mode==="weighted"?weightedDistance(b,v158.phaseDistance):{weights:null,dist:v158.phaseDistance};
  const rank=v182.rankSensor(b,metric.dist);
  const model=id(held,mode,b,metric.weights,gate.limits);
  const score=(r,person,id)=>{const p=gate.allow(r)?rank(transform(r)):null;return {model,person,id,truth:r.label,candidate:p?.label??null,d:p?.d??null,margin:p?.margin??null}};
  const cr=cal.map((r,i)=>score(r,String(r.subject),String(i))),lock=v176.calibrate({model,labels,trainPeople:[...new Set(bank.map(r=>String(r.subject)))],rows:cr});
  if(cr.some(r=>v176.accepted(r,lock)!==null&&v176.accepted(r,lock)!==r.truth))throw Error("calibration false accept");
  return {score,lock,limits:gate.limits,weights:metric.weights,calAccepted:cr.filter(r=>v176.accepted(r,lock)!==null).length};
}
function evaluate(groups,v158,v176,v182,v185,id){
  const {train,cal,dev}=groups,labels=[...new Set(train.map(r=>r.label))].sort(),arms=[];
  const p=[train,cal,dev].map(g=>new Set(g.map(r=>r.subject)));
  if(p.some((x,i)=>!x.size||p.slice(i+1).some(y=>[...x].some(z=>y.has(z)))))throw Error("participant leakage");
  for(const held of [null,...labels])for(const mode of ["motion","weighted"]){
    const m=lockModel(train,cal,held,mode,v158,v176,v182,v185,id);
    const result=v176.testGate(m.lock,dev.map((r,i)=>m.score(r,String(r.subject),String(i))));
    arms.push({held,mode,limits:m.limits,weights:m.weights,calAccepted:m.calAccepted,...result});
  }
  return arms;
}
function negativeAudit(groups,sessions,v158,v176,v182,v185,v188,id){
  const models=["motion","weighted"].map(mode=>lockModel(groups.train,groups.cal,null,mode,v158,v176,v182,v185,id));
  // Map new modes to existing audit slots; consensus is an actual agreement.
  return v188.audit(sessions,(rows,person,key)=>{
    const d=v158.cycle(rows,50),r={label:"out-of-vocabulary",...d};
    const a=models.map(m=>v176.accepted(m.score(r,person,key),m.lock));
    return {sensor:a[0],directional:a[1],consensus:a[0]!==null&&a[0]===a[1]?a[0]:null,descriptorAvailable:d.sensor!==null};
  });
}
function selftest(){
  let n=0;const ck=x=>{if(!x)throw Error("check "+(n+1));n++};
  const steady=Array.from({length:16},()=>[0,0,1,0,0,0]);
  const moving=Array.from({length:16},(_,i)=>[Math.sin(i*Math.PI/8),0,1,20*Math.cos(i*Math.PI/8),0,0]);
  ck(amplitude(null)===null);ck(amplitude(steady).every(x=>x===0));
  const g=motionGate([{sensor:moving}]);ck(g.allow({sensor:moving}));ck(!g.allow({sensor:steady}));ck(!g.allow({sensor:null}));
  const rot=moving.map(r=>[r[2],r[0],r[1],r[5],r[3],r[4]]);ck(amplitude(moving).every((x,j)=>Math.abs(x-amplitude(rot)[j])<1e-10));
  const metric=weightedDistance([{label:"a",sensor:moving},{label:"b",sensor:steady}],(a,b)=>a[0][0]-b[0][0]);
  ck(metric.weights.length===6&&metric.weights.every(x=>x>=.5&&x<=2));ck(metric.dist(moving,moving)===0);
  return n;
}
module.exports={amplitude,motionGate,weightedDistance,lockModel,evaluate,negativeAudit,selftest};
if(require.main===module){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  function read(file,sha){const b=fs.readFileSync(file);if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch: "+path.basename(file));return b.toString("utf8")}
  const deps=[["benchmark_activity_geometry_dtw_v158.cjs","04be890527a2fc1b9f0befbff65b5bcf3a265b76"],["research_activity_paired_validation_v176.cjs","445a709b3801b493d52f1e42844c91cbc45fe5c0"],["research_activity_open_set_v182.cjs","b81ab836b1e336b6f9f7fdccfd247017dff1ef5c"],["research_activity_directional_consensus_v185.cjs","3fc91265766e5ed4059c149662ecff0786acf0e0"],["research_activity_hapt_negatives_v188.cjs","ec90725968786051604fcfb1eb439e0841f1876e"]];
  for(const [name,sha] of deps)read(path.join(__dirname,name),sha);
  const [v158,v176,v182,v185,v188]=deps.map(([n])=>require("./"+n)),checks=selftest();
  if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks}));
  else if(process.argv.length===3||process.argv.length===4){
    const root=process.argv[2],p=v158.parse(read(path.join(root,"recordings.csv"),"bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read(path.join(root,"samples.csv"),"68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"));
    const id=(held,mode,bank,weights,limits)=>crypto.createHash("sha256").update(JSON.stringify({domain:"V191",held,mode,bank,weights,limits})).digest("hex");
    const result={checks,rows:p.rows,records:p.records,excluded:p.excluded,arms:evaluate(p.groups,v158,v176,v182,v185,id)};
    if(process.argv[3]){
      const root=process.argv[3],files=[["labels.txt","ee1a0e50d7fe7c776ae6eb86d0eaa724e8d978ce"],["acc_exp01_user01.txt","73bffe4722fb0347b91a654b91e384ed49852f53"],["gyro_exp01_user01.txt","3c9312cf598cd999dca75ce8632b2fd734c35d7d"],["acc_exp03_user02.txt","b1f865043bb16addd71cbdb11ffc8d8870174934"],["gyro_exp03_user02.txt","a8ca90208fa015a92c3eeea409d9201314d3fd62"],["acc_exp05_user03.txt","781d701f10b2c98025ea03710769a4f5f7f3bfc6"],["gyro_exp05_user03.txt","4049db564031cf6034586cd3d3ad32292c22ba7a"]];
      const [labels,...raw]=files.map(([n,s])=>read(path.join(root,n),s));
      result.hapt=negativeAudit(p.groups,[1,3,5].map((e,i)=>v188.makeSession(e,i+1,raw[2*i],raw[2*i+1],labels)),v158,v176,v182,v185,v188,id);
    }
    console.log(JSON.stringify(result,null,2));
  }else throw Error("usage: node script.cjs RECOFIT_ROOT [HAPT_ROOT] | --selftest");
}
