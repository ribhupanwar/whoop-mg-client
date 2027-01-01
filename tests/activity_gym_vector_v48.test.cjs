"use strict";
const {test}=require("node:test");
const {evidence,appendUnknown}=require("../tools/activity_gym_vector_v48.cjs");
function fixture(periods,{flat=false,rotate=false}={}){
  const points=periods.flatMap(p=>Array.from({length:p},(_,i)=>{const t=i*2*Math.PI/p,x=Math.sin(t),y=.8*Math.cos(t),z=.2*Math.sin(2*t);return flat?[1,2,3]:rotate?[-y,x,9+z]:[x,y,9+z];}));
  while(points.length%25)points.push(points.at(-1));
  const windows=Array.from({length:points.length/25},(_,i)=>({block:0,start:i*250,end:i*250+249,v:points.slice(i*25,(i+1)*25).flat()}));
  return {windows,event:{block:0,start:0,end:windows.at(-1).end,label:0}};
}
function check(x,msg){if(!x)throw Error(msg);}
test("48 finite features and no label dependency",()=>{const f=fixture([25,25,25,25,25,25]);const a=evidence(f.windows,f.event);check(a.descriptor?.length===48&&a.descriptor.every(Number.isFinite),"descriptor width");check(JSON.stringify(a)===JSON.stringify(evidence(f.windows,{...f.event,label:10,reps:99})),"label leakage");});
test("fixed recurrence retains period under rotation",()=>{const a=fixture([25,25,25,25,25,25]),b=fixture([25,25,25,25,25,25],{rotate:true});const x=evidence(a.windows,a.event),y=evidence(b.windows,b.event);check(x.recurrence[0].period===25&&y.recurrence[0].period===25,"period");check(Math.abs(x.recurrence[0].score-y.recurrence[0].score)<1e-9,"rotation");});
test("local recurrence sees tempo change without counting reps",()=>{const f=fixture([20,20,20,20,20,30,30,30,30,30]);const a=evidence(f.windows,f.event);check(a.localTempoRatio!==null&&a.localTempoRatio>1.2,"tempo "+a.localTempoRatio);check(!("reps" in a),"not a count");});
test("missing windows cannot be bridged",()=>{const f=fixture([25,25,25,25,25,25]);check(evidence(f.windows.filter((_,i)=>i!==2),f.event).reason==="invalid-or-gapped-windows","gap");});
test("flat or corrupt motion fails closed",()=>{const f=fixture([25,25,25],{flat:true});check(evidence(f.windows,f.event).reason==="no-motion","flat");f.windows[0].v[0]=NaN;check(evidence(f.windows,f.event).descriptor===null,"NaN");});
test("existing name and count are immutable; only unknown invokes rescue",()=>{const known={start:0,end:249,label:7,reps:8,repReason:"old",nameSource:"v31"},unknown={start:250,end:499,label:null,reps:null,repReason:"unknown",nameSource:"unknown"};const base={predictions:[known,unknown],rests:[{durationMs:4}],coverage:[],censored:[]};let calls=0;const out=appendUnknown(base,[],[],{},()=>10,()=>{calls++;return {count:null,reason:"ambiguous"};},()=>[1]);check(out.predictions[0]===known&&out.predictions[1].label===10&&out.predictions[1].reps===null&&calls===1&&out.rests===base.rests,"rescue drift");});
test("abstention preserves unknown and never calls counter",()=>{const p={label:null,reps:null};const out=appendUnknown({predictions:[p]},[],[],{},()=>null,()=>{throw Error("counter called");},()=>null);check(out.predictions[0]===p,"abstain");});
