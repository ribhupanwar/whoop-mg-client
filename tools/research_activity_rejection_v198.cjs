"use strict";
// V195-V198 exploratory research only. No calibrated policy or production wiring.
function features(rows,hz){
 if(!Number.isFinite(hz)||hz<20||hz>200||!Array.isArray(rows)||rows.length<4*hz||rows.some(r=>!Array.isArray(r)||r.length!==6||r.some(x=>!Number.isFinite(x))))return null;
 const n=rows.length, avg=a=>a.reduce((s,x)=>s+x,0)/a.length;
 const m=[0,1,2].map(j=>avg(rows.map(r=>r[j])));
 const a=rows.map(r=>Math.hypot(...r.slice(0,3))),g=rows.map(r=>Math.hypot(...r.slice(3)));
 const ac=Math.sqrt(avg(rows.map(r=>r.slice(0,3).reduce((s,x,j)=>s+(x-m[j])**2,0))));
 const gr=Math.sqrt(avg(g.map(x=>x*x)));
 const mean=avg(a), x=a.map(v=>v-mean), varA=avg(x.map(v=>v*v));
 let best=0,lag=0;
 if(varA>1e-8)for(let k=Math.ceil(hz*.35);k<=Math.floor(hz*.85);k++){let xy=0,xx=0,yy=0;for(let i=k;i<n;i++){xy+=x[i]*x[i-k];xx+=x[i]*x[i];yy+=x[i-k]*x[i-k];}const c=xy/Math.sqrt(xx*yy||1);if(c>best){best=c;lag=k;}}
 return {ac,gr,stepCorrelation:best,stepHz:lag?hz/lag:null};
}

function reject(f,p){
 if(!f)return "invalid";
 if(!p||["stillAccel","stillGyro","stepCorrelation","stepMinAccel"].some(k=>!Number.isFinite(p[k])||p[k]<0)||p.stepCorrelation>1)throw Error("invalid policy");
 if(f.ac<=p.stillAccel&&f.gr<=p.stillGyro)return "stationary";
 if(f.ac>=p.stepMinAccel&&f.stepCorrelation>=p.stepCorrelation)return "cadence-ambiguous";
 return null;
}

function segment(windows,confirm=2,maxRest=1){
 if(!Number.isInteger(confirm)||confirm<1||!Number.isInteger(maxRest)||maxRest<0)throw Error("invalid segment policy");
 let out=[],active=null,pending=null,previous=null;
 function close(reason){if(active)out.push({...active,reason});active=null;pending=null;}
 for(const w of windows){
 if(!Number.isFinite(w.start)||!Number.isFinite(w.end)||w.end<=w.start||previous!==null&&w.start<previous)throw Error("invalid window order");
 if(previous!==null&&w.start!==previous)close("gap");previous=w.end;
 if(w.kind==="invalid"||w.kind==="negative"){close(w.kind);continue;}
 if(w.kind==="rest"){pending=null;if(active&&++active.rest>maxRest)close("rest");continue;}
 if(w.kind!=="exercise"||typeof w.label!=="string"||!w.label)throw Error("invalid kind");
 if(active&&active.label===w.label){active.end=w.end;active.rest=0;continue;}
 if(active)close("label-change");
 if(!pending||pending.label!==w.label)pending={label:w.label,start:w.start,count:0};
 if(++pending.count>=confirm){active={label:w.label,start:pending.start,end:w.end,confirmedAt:w.end,rest:0};pending=null;}
 }
 close("stream-end");return out;
}

function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("check "+(n+1));n++};
 const p={stillAccel:.02,stillGyro:2,stepCorrelation:.9,stepMinAccel:.05};
 const still=Array.from({length:600},()=>[0,0,1,0,0,0]);
 const walk=still.map((r,i)=>[0,0,1+.2*Math.sin(2*Math.PI*2*i/50),0,0,0]);
 const strength=still.map((r,i)=>[.2*Math.sin(2*Math.PI*.4*i/50),0,1,30*Math.sin(2*Math.PI*.4*i/50),0,0]);
 ck(reject(features(still,50),p)==="stationary");
 ck(reject(features(walk,50),p)==="cadence-ambiguous");
 ck(reject(features(strength,50),p)===null);
 ck(reject(features([],50),p)==="invalid");
 const w=(i,kind,label)=>({start:i*2,end:(i+1)*2,kind,label});
 let z=segment([w(0,"exercise","a"),w(1,"exercise","a"),w(2,"rest"),w(3,"exercise","a"),w(4,"negative"),w(5,"exercise","a")]);
 ck(z.length===1&&z[0].start===0&&z[0].end===8&&z[0].confirmedAt===4);
 z=segment([w(0,"exercise","a"),w(2,"exercise","a")]);ck(z.length===0);
 z=segment([w(0,"exercise","a"),w(1,"exercise","b")]);ck(z.length===0);
 z=segment([w(0,"exercise","a"),w(1,"exercise","a"),w(2,"rest"),w(3,"rest")]);ck(z[0].end===4&&z[0].reason==="rest");
 return n;
}
module.exports={features,reject,segment,selftest};
if(require.main===module) console.log(JSON.stringify({checks:selftest(),syntheticOnly:true}));
