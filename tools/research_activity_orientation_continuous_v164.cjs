"use strict";
// V159-V163 standalone research, g, degrees/s, ms. No production imports.
function mean(x){return x.reduce((s,v)=>s+v,0)/x.length}

function dot(a,b){return a.reduce((s,v,i)=>s+v*b[i],0)}

function norm(a){return Math.hypot(...a)}

function unit(a){const n=norm(a);if(!(n>1e-10))throw Error("zero vector");return a.map(x=>x/n)}

function cross(a,b){return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]]}

function mul(a,b){const [s,x,y,z]=a,[t,u,v,w]=b;return [s*t-x*u-y*v-z*w,s*u+x*t+y*w-z*v,s*v-x*w+y*t+z*u,s*w+x*v-y*u+z*t]}

function rotate(q,v){return mul(mul(q,[0,...v]),[q[0],-q[1],-q[2],-q[3]]).slice(1)}

function between(a,b){a=unit(a);b=unit(b);const d=Math.max(-1,Math.min(1,dot(a,b)));if(d<-.999999)return [0,...unit(cross(a,Math.abs(a[0])<.8?[1,0,0]:[0,1,0]))];return unit([1+d,...cross(a,b)])}

function stepQ(w,dt){const s=norm(w);if(s<1e-10)return [1,0,0,0];const t=s*Math.PI/180*dt/2;return [Math.cos(t),...w.map(x=>x/s*Math.sin(t))]}

function vec(v){return Array.isArray(v)&&v.length===3&&v.every(Number.isFinite)}

function valid(r){return r&&Number.isFinite(r.t)&&vec(r.a)&&vec(r.w)&&typeof r.source==="string"&&r.source.length>0&&typeof r.session==="string"&&r.session.length>0}

function contiguous(p,r,hz){return p&&p.source===r.source&&p.session===r.session&&r.t-p.t>=.8*1000/hz-1e-7&&r.t-p.t<=1.2*1000/hz+1e-7}

function checkOrder(p,r){if(p&&p.source===r.source&&p.session===r.session&&r.t<=p.t)throw Error("nonmonotonic stream")}

function trackOrientation(rows,hz){
  if(![50,100].includes(hz)||!Array.isArray(rows))throw Error("invalid rate or rows");
  let q=null,warm=[],prior=null,epoch=0,anchor=0;const result=[],z=[0,0,1],need=Math.ceil(.4*hz)+1;
  for(const r of rows){
    if(!valid(r))throw Error("invalid IMU row");checkOrder(prior,r);
    if(!contiguous(prior,r,hz)){q=null;warm=[];epoch++}
    // stationaryEvidence is external independently qualified evidence, not an activity truth label.
    const still=r.stationaryEvidence===true&&Math.abs(norm(r.a)-1)<=.05&&norm(r.w)<=5;
    if(still){warm.push(r.a);if(warm.length>need)warm.shift()}else warm=[];
    const stable=warm.length===need&&warm.every(a=>dot(unit(a),unit(warm[0]))>=.995);
    let initialized=false;
    if(q&&r.t-anchor>30000){q=null;epoch++}
    if(!q&&stable){q=between([0,1,2].map(j=>mean(warm.map(a=>a[j]))),z);anchor=r.t;initialized=true}
    else if(q&&prior){
      const dt=(r.t-prior.t)/1000,w=r.w.map((x,j)=>(x+prior.w[j])/2);
      q=unit(mul(q,stepQ(w,dt)));
      if(stable){
        const a=unit(rotate(q,r.a)),err=cross(a,z),angle=Math.acos(Math.max(-1,Math.min(1,dot(a,z))));
        if(angle<=Math.PI/6){if(norm(err)>1e-9)q=unit(mul(stepQ(unit(err).map(x=>x*angle*180/Math.PI*.02/dt),dt),q));anchor=r.t}
      }
    }
    if(!q)result.push({t:r.t,source:r.source,session:r.session,epoch,q:null});
    else {const a=rotate(q,r.a),w=rotate(q,r.w);result.push({t:r.t,source:r.source,session:r.session,epoch,q:q.slice(),initialized,anchorAgeMs:r.t-anchor,vertical:a[2]-1,horizontal:Math.hypot(a[0],a[1]),gyroVertical:w[2],gyroHorizontal:Math.hypot(w[0],w[1])})}
    prior=r;
  }return result;
}

function geometry(rows,hz){
  if(![50,100].includes(hz)||rows.length<2*hz||rows.some((r,i)=>!r.q||![r.vertical,r.horizontal,r.gyroVertical,r.gyroHorizontal].every(Number.isFinite)||(i&&(!contiguous(rows[i-1],r,hz)||r.epoch!==rows[0].epoch))))return null;
  const v=mean(rows.map(r=>r.vertical**2)),h=mean(rows.map(r=>r.horizontal**2));if(v+h<1e-6)return null;
  return {verticalEnergy:v,horizontalEnergy:h,verticalFraction:v/(v+h),gyroVerticalEnergy:mean(rows.map(r=>r.gyroVertical**2)),gyroHorizontalEnergy:mean(rows.map(r=>r.gyroHorizontal**2))};
}

function segmentCycles(rows,hz,{high,low,minMs=600,maxMs=8000}){
  if(![50,100].includes(hz)||![high,low,minMs,maxMs].every(Number.isFinite)||!(high>low&&minMs>0&&maxMs>minMs))throw Error("invalid segmentation parameters");
  let prior=null,anchor=null,armed=false,periods=[];const events=[];
  for(const r of rows){
    if(!r||!Number.isFinite(r.t)||!Number.isFinite(r.value)||typeof r.source!=="string"||!r.source||typeof r.session!=="string"||!r.session)throw Error("invalid phase row");
    checkOrder(prior,r);
    if(!contiguous(prior,r,hz)){anchor=null;armed=false;periods=[];prior=null}
    if(anchor!==null&&r.t-anchor>maxMs){anchor=null;armed=false;periods=[]}
    if(r.value<=low)armed=true;
    if(prior&&armed&&prior.value<high&&r.value>=high){
      if(anchor!==null){
        const duration=r.t-anchor,sorted=periods.slice().sort((a,b)=>a-b),m=sorted[Math.floor(sorted.length/2)];
        if(duration>=minMs&&duration<=maxMs&&(!m||(duration>=.6*m&&duration<=1.5*m))){
          events.push({source:r.source,session:r.session,start:anchor,end:r.t,confirmedAt:r.t,durationMs:duration});periods.push(duration);if(periods.length>5)periods.shift()
        }else if(duration>=minMs)periods=[];
        else {armed=false;prior=r;continue}
      }anchor=r.t;armed=false;
    }prior=r;
  }return events;
}

function features(rows,hz){
  if(![50,100].includes(hz)||rows.length!==2*hz||rows.some((r,i)=>!valid(r)||(i&&!contiguous(rows[i-1],r,hz))))return null;
  const a=rows.map(r=>norm(r.a)),w=rows.map(r=>norm(r.w)),m=mean(a),g=mean(w);
  return [m,Math.sqrt(mean(a.map(x=>(x-m)**2))),g,Math.sqrt(mean(w.map(x=>(x-g)**2))),mean(rows.slice(1).map((r,i)=>norm(r.a.map((x,j)=>x-rows[i].a[j]))*1000/(r.t-rows[i].t)))];
}

function validateCohorts(groups){
  const labels=["workout","rest","other"],seen=new Set();
  for(const name of ["train","cal","test"]){
    const rows=groups[name];if(!Array.isArray(rows)||!rows.length)throw Error("missing cohort "+name);
    const people=new Set(),last=new Map();
    for(const r of rows){
      if(!r||typeof r.person!=="string"||!r.person||typeof r.source!=="string"||!r.source||typeof r.session!=="string"||!r.session||!labels.includes(r.label)||!Number.isFinite(r.start)||r.end-r.start!==2000||!Array.isArray(r.x)||r.x.length!==5||!r.x.every(Number.isFinite))throw Error("invalid labeled feature row");
      const key=JSON.stringify([r.person,r.source,r.session]);if(last.has(key)&&r.start<last.get(key))throw Error("overlapping or unordered windows");last.set(key,r.end);people.add(r.person)
    }
    if([...people].some(p=>seen.has(p)))throw Error("participant leakage");
    for(const p of people)seen.add(p);
    if(labels.some(l=>new Set(rows.filter(r=>r.label===l).map(r=>r.person)).size<2))throw Error("insufficient class/participant support "+name);
  }
}

function independentClassifier(groups){
  validateCohorts(groups);const {train,cal,test}=groups,labels=["workout","rest","other"];
  const mu=Array.from({length:5},(_,j)=>mean(train.map(r=>r.x[j]))),sd=mu.map((m,j)=>Math.max(1e-6,Math.sqrt(mean(train.map(r=>(r.x[j]-m)**2)))));
  const z=x=>x.map((v,j)=>(v-mu[j])/sd[j]);
  const centers=labels.map(label=>({label,x:Array.from({length:5},(_,j)=>mean(train.filter(r=>r.label===label).map(r=>z(r.x)[j])))}));
  const rank=x=>{const a=z(x),d=centers.map(c=>({label:c.label,d:norm(c.x.map((v,j)=>v-a[j]))})).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...d[0],margin:d[1].d-d[0].d}};
  const c=cal.map(r=>({truth:r.label,person:r.person,...rank(r.x)})),good=c.filter(r=>r.label==="workout"&&r.truth==="workout"&&r.margin>0),bad=c.filter(r=>r.label==="workout"&&r.truth!=="workout");let gate=null;
  for(const d of [...new Set(good.map(r=>r.d))].sort((a,b)=>a-b)){
    const cutoff=Math.max(0,...bad.filter(r=>r.d<=d).map(r=>r.margin)),a=good.filter(r=>r.d<=d&&r.margin>cutoff),people=new Set(a.map(r=>r.person)).size;
    if(a.length>=3&&people>=2&&(!gate||a.length>gate.support))gate={d,margin:Math.min(...a.map(r=>r.margin)),support:a.length,people};
  }
  function score(rows){let tp=0,fp=0,fn=0,negative=0,unknown=0;const confusion={};for(const r of rows){const p=rank(r.x),label=p.label!=="workout"?p.label:gate&&p.d<=gate.d&&p.margin>=gate.margin&&p.margin>0?"workout":"unknown";const row=confusion[r.label]??={};row[label]=(row[label]??0)+1;tp+=+(r.label==="workout"&&label==="workout");fp+=+(r.label!=="workout"&&label==="workout");fn+=+(r.label==="workout"&&label!=="workout");negative+=+(r.label!=="workout");unknown+=+(label==="unknown")}
    return {n:rows.length,tp,fp,fn,unknown,negativeWindows:negative,negativeHours:negative*2/3600,precision:tp+fp?tp/(tp+fp):null,recall:tp+fn?tp/(tp+fn):null,falsePositiveWindowFraction:negative?fp/negative:null,confusion}}
  const calibration=score(cal);if(calibration.fp)throw Error("false workout accepted in calibration");
  return {gate,calibration,test:score(test)};
}

function selftest(){
  let n=0;const ck=a=>{if(!a)throw Error("check "+(n+1));n++},throws=f=>{let ok=false;try{f()}catch{ok=true}ck(ok)};
  const hz=100,r=(i,a=[0,0,1],w=[0,0,0],stationaryEvidence=false,session="s")=>({t:i*10,a,w,source:"synthetic",session,stationaryEvidence});
  const warm=Array.from({length:100},(_,i)=>r(i,[0,0,1],[0,0,0],true));
  const motion=Array.from({length:300},(_,i)=>r(i+100,[0,0,1+.25*Math.sin(i*Math.PI/50)]));
  const out=trackOrientation(warm.concat(motion),hz);ck(out.slice(0,40).every(r=>r.q===null));ck(out[40].initialized);ck(out.slice(100).every(r=>r.q));ck(geometry(out.slice(100),hz).verticalFraction>.999);
  const h=trackOrientation(warm.concat(motion.map((p,i)=>({...p,a:[.25*Math.sin(i*Math.PI/50),0,1]}))),hz);ck(geometry(h.slice(100),hz).verticalFraction<1e-8);
  ck(trackOrientation(warm.map(p=>({...p,stationaryEvidence:false})),hz).every(p=>!p.q));
  ck(trackOrientation(warm.concat([r(102)]),hz).at(-1).q===null);ck(trackOrientation(warm.concat([r(100,[0,0,1],[0,0,0],false,"new")]),hz).at(-1).q===null);
  const tilt=Array.from({length:101},(_,i)=>{const t=Math.PI/2*i/100;return r(i+100,[0,Math.sin(t),Math.cos(t)],[90,0,0])});const q=trackOrientation(warm.concat(tilt),hz).at(-1);ck(Math.abs(norm(q.q)-1)<1e-9);ck(Math.abs(q.vertical)<.01&&q.horizontal<.01);
  const upside=trackOrientation(warm.map(p=>({...p,a:[0,0,-1]})),hz).at(-1);ck(Math.abs(upside.vertical)<1e-8);throws(()=>trackOrientation([r(2),r(1)],hz));
  ck(!trackOrientation(warm.concat(Array.from({length:3100},(_,i)=>r(i+100))),hz).at(-1).q);
  const phase=Array.from({length:700},(_,i)=>({t:i*10,source:"p",session:"s",value:Math.sin(2*Math.PI*i/100)}));const seg=segmentCycles(phase,hz,{high:.5,low:-.5});ck(seg.length===5);ck(seg.every(e=>e.durationMs>=990&&e.durationMs<=1010&&e.end===e.confirmedAt));ck(segmentCycles(phase.filter((_,i)=>i<200||i>400),hz,{high:.5,low:-.5}).every(e=>e.end<2000||e.start>4000));
  ck(features(warm.concat(warm.map((p,i)=>r(i+100))),hz).length===5);ck(features(warm,hz)===null);
  const make=(g)=>["workout","rest","other"].flatMap((label,j)=>Array.from({length:4},(_,i)=>({person:g+(i%2),source:"synthetic",session:label,start:Math.floor(i/2)*2000,end:(Math.floor(i/2)+1)*2000,label,x:Array.from({length:5},(_,k)=>j*10+k+(i%2)*.1)})));
  const groups={train:make("a"),cal:make("b"),test:make("c")},fit=independentClassifier(groups);ck(fit.gate.support===4);ck(fit.test.tp===4&&fit.test.fp===0);throws(()=>independentClassifier({...groups,test:groups.train}));throws(()=>independentClassifier({...groups,cal:groups.cal.filter(r=>r.label!=="other")}));ck(fit.test.negativeWindows===8);
  return n;
}
module.exports={trackOrientation,geometry,segmentCycles,features,independentClassifier,selftest};
if(require.main===module){if(process.argv[2]!=="--selftest")throw Error("usage: node script.cjs --selftest");console.log(JSON.stringify({checks:selftest()}));}
