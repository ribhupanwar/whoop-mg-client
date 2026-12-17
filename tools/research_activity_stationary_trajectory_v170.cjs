"use strict";
// Research only. Units: milliseconds, g, degrees/sec; no production imports.
function mean(a){return a.reduce((s,v)=>s+v,0)/a.length}

function norm(a){return Math.hypot(...a)}

function dot(a,b){return a.reduce((s,v,i)=>s+v*b[i],0)}

function vec(x,n){return Array.isArray(x)&&x.length===n&&x.every(Number.isFinite)}

function valid(r){return r&&typeof r.source==="string"&&r.source.length>0&&typeof r.session==="string"&&r.session.length>0&&Number.isFinite(r.t)&&vec(r.a,3)&&vec(r.w,3)}

function continuous(p,r,hz){return p&&p.source===r.source&&p.session===r.session&&Math.abs(r.t-p.t-1000/hz)<=.2*1000/hz+1e-7}

function order(p,r){if(p&&p.source===r.source&&p.session===r.session&&r.t<=p.t)throw Error("nonmonotonic input")}

function stillAndBias(rows,hz){
  if(![50,100].includes(hz)||!Array.isArray(rows))throw Error("invalid stream");
  let p=null,ring=[],bias=null;const n=Math.ceil(.6*hz)+1,out=[];
  for(const r of rows){
    if(!valid(r))throw Error("invalid sample");order(p,r);
    if(!continuous(p,r,hz)){ring=[];bias=null}
    ring.push(r);if(ring.length>n)ring.shift();
    let still=false;
    if(ring.length===n){
      const a=[0,1,2].map(j=>mean(ring.map(x=>x.a[j]))),w=[0,1,2].map(j=>mean(ring.map(x=>x.w[j])));
      // Conservative candidate only: constant linear acceleration can be indistinguishable from gravity.
      still=Math.abs(norm(a)-1)<=.025&&norm(w)<=3&&ring.every(x=>Math.abs(norm(x.a)-1)<=.035&&norm(x.a.map((v,j)=>v-a[j]))<=.025&&norm(x.w.map((v,j)=>v-w[j]))<=.6&&norm(x.w)<=4);
      if(still)bias=bias?bias.map((v,j)=>.99*v+.01*w[j]):w;
    }
    out.push({...r,w:bias?r.w.map((v,j)=>v-bias[j]):r.w.slice(),stationaryEvidence:still,bias:bias?.slice()??null});
    p=r;
  }return out;
}

function trajectory(rows,hz){
  if(![50,100].includes(hz)||!Array.isArray(rows)||rows.length<.5*hz||rows.length>10*hz||rows.some((r,i)=>!r||!vec(r.q,4)||Math.abs(norm(r.q)-1)>1e-3||![r.vertical,r.horizontal,r.gyroVertical,r.gyroHorizontal].every(Number.isFinite)||(i&&(!continuous(rows[i-1],r,hz)||r.epoch!==rows[0].epoch))))return null;
  // Quaternion sign ambiguity handled; angle is relative wrist orientation, not joint angle.
  const q0=rows[0].q,raw=rows.map(r=>[r.vertical,r.horizontal,r.gyroVertical/180,r.gyroHorizontal/180,2*Math.acos(Math.min(1,Math.abs(dot(q0,r.q))))/Math.PI]);
  return Array.from({length:32},(_,i)=>{const t=i*(raw.length-1)/31,j=Math.floor(t),f=t-j;return raw[j].map((v,k)=>v*(1-f)+raw[Math.min(j+1,raw.length-1)][k]*f)});
}

function distance(a,b,band=5){
  if(!Array.isArray(a)||!Array.isArray(b)||a.length!==32||b.length!==32||!a.every(x=>vec(x,5))||!b.every(x=>vec(x,5))||!Number.isInteger(band)||band<0||band>12)throw Error("invalid trajectory");
  let p=Array(33).fill(Infinity);p[0]=0;
  for(let i=1;i<=32;i++){const c=Array(33).fill(Infinity);for(let j=Math.max(1,i-band);j<=Math.min(32,i+band);j++){const cost=mean(a[i-1].map((v,k)=>(v-b[j-1][k])**2));c[j]=cost+Math.min(p[j],c[j-1],p[j-1])}p=c}
  return p[32]/64;
}

function rankCycle(seq,bank){
  if(!Array.isArray(bank)||!bank.length||bank.some(x=>!x||typeof x.label!=="string"||!x.label||typeof x.person!=="string"||!x.person))throw Error("invalid template bank");
  const labels=[...new Set(bank.map(x=>x.label))];if(labels.length<2||labels.some(l=>new Set(bank.filter(x=>x.label===l).map(x=>x.person)).size<3))throw Error("insufficient distinct template participants");
  const scores=labels.map(label=>{const people=new Map();for(const t of bank.filter(x=>x.label===label)){const d=distance(seq,t.seq);people.set(t.person,Math.min(people.get(t.person)??Infinity,d))}return {label,d:mean([...people.values()].sort((a,b)=>a-b).slice(0,3))}}).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));
  return {...scores[0],margin:scores[1].d-scores[0].d}; // ranking only; no production acceptance
}

function evaluateContinuous(truth,predicted){
  const labels=["workout","rest","other","unknown"],key=x=>JSON.stringify([x.person,x.source,x.session]);
  function check(rows,isTruth){const last=new Map();for(const r of rows){if(!r||![r.person,r.source,r.session].every(x=>typeof x==="string"&&x.length>0)||!Number.isFinite(r.start)||!Number.isFinite(r.end)||r.end<=r.start||(isTruth?!labels.includes(r.label):r.label!=="workout"))throw Error("invalid interval");const k=key(r);if(last.has(k)&&r.start<last.get(k))throw Error("overlap or reversal");last.set(k,r.end)}}
  check(truth,true);check(predicted,false);const groups=new Map();
  for(const t of truth){const k=key(t);if(!groups.has(k))groups.set(k,[]);groups.get(k).push(t)}
  let workoutMs=0,negativeMs=0,unknownMs=0,tpMs=0,fpMs=0,unscoredMs=0,negativeEvents=0,mixedEvents=0;
  for(const t of truth){const ms=t.end-t.start;if(t.label==="workout")workoutMs+=ms;else if(t.label==="unknown")unknownMs+=ms;else negativeMs+=ms}
  for(const p of predicted){let a=0,b=0;for(const t of groups.get(key(p))??[]){const ms=Math.max(0,Math.min(t.end,p.end)-Math.max(t.start,p.start));if(t.label==="workout")a+=ms;else if(t.label!=="unknown")b+=ms}
    tpMs+=a;fpMs+=b;unscoredMs+=p.end-p.start-a-b;if(b>0&&a===0&&b===p.end-p.start)negativeEvents++;else if(b>0)mixedEvents++;
  }
  return {workoutMs,negativeMs,unknownMs,tpMs,fpMs,unscoredMs,negativeEvents,mixedEvents,negativeEventsPerHour:negativeMs?negativeEvents*3600000/negativeMs:null,recall:workoutMs?tpMs/workoutMs:null,precision:tpMs+fpMs?tpMs/(tpMs+fpMs):null};
}

function selftest(){
  let n=0;const ck=a=>{if(!a)throw Error("check "+(n+1));n++},throws=f=>{let ok=false;try{f()}catch{ok=true}ck(ok)};
  const make=(hz,count,b=[.5,-.2,.1])=>Array.from({length:count},(_,i)=>({source:"synthetic",session:"s",t:i*1000/hz,a:[0,0,1],w:b.slice()}));
  for(const hz of [50,100]){
    const m=make(hz,hz*2),o=stillAndBias(m,hz),i=Math.ceil(.6*hz);
    ck(o.slice(0,i).every(x=>!x.stationaryEvidence&&x.bias===null));ck(o[i].stationaryEvidence&&norm(o[i].w)<1e-8);
    const p=make(hz,hz*2).map((x,j)=>({...x,a:[.2*Math.sin(j*2*Math.PI/hz),0,1]}));ck(stillAndBias(p,hz).every(x=>!x.stationaryEvidence));
    const g=stillAndBias(m.concat([{...m.at(-1),t:m.at(-1).t+1000}]),hz).at(-1);ck(!g.stationaryEvidence&&g.bias===null);
    ck(stillAndBias(m.slice().map(x=>({...x,w:[10,0,0]})),hz).every(x=>!x.stationaryEvidence));
  }
  throws(()=>stillAndBias([make(100,2)[1],make(100,2)[0]],100));
  const oriented=(horizontal,scale=1,sign=1)=>Array.from({length:100},(_,i)=>({source:"p",session:"s",epoch:1,t:i*10,q:[sign,0,0,0],vertical:horizontal?0:Math.sin(2*Math.PI*i/99)*scale,horizontal:horizontal?Math.abs(Math.sin(2*Math.PI*i/99)*scale):0,gyroVertical:0,gyroHorizontal:0}));
  const v=trajectory(oriented(false),100),h=trajectory(oriented(true),100);ck(v.length===32&&v[0].length===5);ck(distance(v,v)===0);ck(distance(v,h)>0);ck(distance(v,trajectory(oriented(false,1,-1),100))===0);
  ck(trajectory(oriented(false).map((r,i)=>({...r,epoch:i<50?1:2})),100)===null);
  const warped=v.map((_,i)=>v[Math.round(31*(i/31)**1.1)]);ck(distance(v,warped,5)<=distance(v,warped,0));
  const bank=["vertical","horizontal"].flatMap((label,j)=>Array.from({length:3},(_,i)=>({label,person:"p"+i,seq:j?h:v})));ck(rankCycle(v,bank).label==="vertical");ck(rankCycle(h,bank).label==="horizontal");throws(()=>rankCycle(v,bank.slice(0,4)));
  const id={person:"p",source:"s",session:"r"},t=[{...id,start:0,end:1000,label:"workout"},{...id,start:1000,end:3000,label:"rest"},{...id,start:3000,end:4000,label:"unknown"}],p=[{...id,start:0,end:500,label:"workout"},{...id,start:1500,end:2000,label:"workout"},{...id,start:3500,end:4500,label:"workout"}];
  const e=evaluateContinuous(t,p);ck(e.tpMs===500&&e.fpMs===500&&e.unscoredMs===1000);ck(e.negativeEvents===1&&e.negativeEventsPerHour===1800);ck(e.recall===.5&&e.precision===.5);throws(()=>evaluateContinuous(t,[p[0],p[0]]));ck(evaluateContinuous(t,[{...id,start:500,end:1500,label:"workout"}]).mixedEvents===1);
  return n;
}
module.exports={stillAndBias,trajectory,distance,rankCycle,evaluateContinuous,selftest};
if(require.main===module){if(process.argv[2]!=="--selftest")throw Error("usage: node script.cjs --selftest");console.log(JSON.stringify({checks:selftest()}));}
