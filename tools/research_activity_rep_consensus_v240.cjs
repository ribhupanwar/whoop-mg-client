"use strict";
// V211-V240 research: fixed exploratory periodic-channel consensus; not production.
// uLift 10-sample blocks, not verified native-MG timebase. Uses annotated boundaries
// only for oracle replay. No ground-truth count enters the candidate.
function adaptive(blocks){
 const q=(a,p)=>a[Math.floor((a.length-1)*p)];
 const out=[];
 for(const b of blocks){
 if(!Array.isArray(b)||b.length<40||b.some(r=>!Array.isArray(r)||r.length!==4||r.some(v=>!Number.isFinite(v))))return {count:null,reason:"invalid-or-short-block"};
 const axes=[];
 for(let axis=0;axis<4;axis++){
 const a=b.map(r=>r[axis]),sorted=a.slice().sort((x,y)=>x-y),lo=q(sorted,.2),hi=q(sorted,.8);
 if(hi-lo<.15)continue;
 const m=a.reduce((s,x)=>s+x,0)/a.length,z=a.map(x=>x-m);
 const lags=[];
 for(let k=5;k<=Math.min(80,Math.floor(a.length/3));k++){
 let xy=0,xx=0,yy=0;for(let i=k;i<a.length;i++){xy+=z[i]*z[i-k];xx+=z[i]*z[i];yy+=z[i-k]*z[i-k];}
 lags.push({k,c:xy/Math.sqrt(xx*yy||1)});
 }
 const peaks=lags.filter((x,i)=>i>0&&i<lags.length-1&&x.c>=.5&&x.c>=lags[i-1].c&&x.c>lags[i+1].c);
 if(!peaks.length)continue;
 const best=Math.max(...peaks.map(x=>x.c)),p=peaks.find(x=>x.c>=.9*best);
 let start=null,high=false,n=0,intervals=[];
 for(let i=0;i<a.length;i++){
 if(start!==null&&i-start>1.8*p.k){start=null;high=false;}
 if(a[i]<=lo){if(start!==null&&high&&i-start>=.45*p.k){n++;intervals.push(i-start);start=i;high=false;}else if(!high)start=i;}
 else if(start!==null&&a[i]>=hi)high=true;
 }
 if(n>=3)axes.push({axis,n,c:p.c,period:p.k});
 }
 axes.sort((a,b)=>b.c-a.c||a.axis-b.axis);
 if(axes.length<2)return {count:null,reason:"insufficient-periodic-channels"};
 const [a,c]=axes;
 if(a.n!==c.n||Math.abs(a.period-c.period)>.2*Math.max(a.period,c.period))return {count:null,reason:"channel-disagreement"};
 out.push(a.n);
 }
 return {count:out.length?out.reduce((a,b)=>a+b,0):null,reason:out.length?"agreement":"empty"};
}
function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("adaptive check "+n);n++;};
 const b=Array.from({length:240},(_,i)=>{const x=Math.cos(2*Math.PI*i/20);return [x,2*x,0,9.8]});
 const a=adaptive([b]);ck(a.count!==null);ck(a.count>=10&&a.count<=12);
 ck(adaptive([b.map(()=>[0,0,0,9.8])]).count===null);
 ck(adaptive([b.map(r=>[r[0],0,0,9.8])]).count===null);
 ck(adaptive([b.slice(0,10)]).count===null);
 ck(adaptive([b,b]).count===a.count*2);return n;
}
function main(){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
 const base=require("./benchmark_activity_gym_reps.cjs"),prior=require("./benchmark_activity_gym_reps_v17.cjs");
 const root=process.argv[2];
 if(root==="--selftest"){console.log(JSON.stringify({checks:selftest()}));return;}
 if(!root||process.argv.length!==3)throw Error("usage: node script.cjs DATA_ROOT | --selftest");
 const plan=prior.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json")).filter(s=>s.id>=16&&s.id<=20);
 if(plan.length!==15||new Set(plan.map(s=>s.id)).size!==5)throw Error("wrong cohort");
 function load(file,sha){const b=fs.readFileSync(path.join(root,file));if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("input hash mismatch "+file);return b.toString("utf8");}
 const rows=plan.map(s=>{
 const parsed=base.parseSegment(load(s.csv,s.csvSha));
 const actual=base.parseInfo(load(s.info,s.infoSha),s.csv.split("/")[0],s.label);
 const p=prior.evaluate({...parsed,id:s.id,label:s.label,reps:actual});
 const a=adaptive(parsed.blocks);
 return {id:s.id,label:s.label,actual,prior:p.count,priorQualified:p.qualified,adaptive:a.count,reason:a.reason,stats:parsed.stats};
 });
 const metrics=(rs,k)=>{const a=rs.filter(r=>r[k]!==null),err=a.reduce((n,r)=>n+Math.abs(r[k]-r.actual),0);return {eligible:rs.length,scored:a.length,coverage:a.length/rs.length,mae:a.length?err/a.length:null,exact:a.filter(r=>r[k]===r.actual).length,withinOne:a.filter(r=>Math.abs(r[k]-r.actual)<=1).length};};
 const summarize=rs=>Object.fromEntries(["prior","priorQualified","adaptive"].map(k=>[k,metrics(rs,k)]));
 console.log(JSON.stringify({scope:"oracle boundary/count diagnostics, development only; no model selection or production qualification",verifiedBlobs:30,checks:selftest(),summary:summarize(rows),byLabel:Object.fromEntries(base.LABELS.map(l=>[l,summarize(rows.filter(r=>r.label===l))])),rows},null,2));
}
module.exports={adaptive,selftest};
if(require.main===module)main();
