"use strict";
// V197 research-only press pair specialist. Mean acceleration direction is not verified gravity.
function pressDescriptor(seq){
 if(!Array.isArray(seq)||seq.length!==16||seq.some(r=>!Array.isArray(r)||r.length!==6||r.some(x=>!Number.isFinite(x))))return null;
 const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
 const rms=a=>Math.sqrt(mean(a.map(x=>x*x)));
 const center=[0,1,2].map(j=>mean(seq.map(r=>r[j])));
 const a=seq.map(r=>r.slice(0,3).map((x,j)=>x-center[j]));
 const g=seq.map(r=>r.slice(3));
 const energy=x=>[0,1,2].map(j=>mean(x.map(r=>r[j]**2)));
 const ae=energy(a),ge=energy(g),norm=v=>{const s=v.reduce((a,b)=>a+b,0);return s>1e-12?v.map(x=>x/s).sort((a,b)=>b-a):[0,0,0]};
 const dot=(a,b)=>a.reduce((s,x,j)=>s+x*b[j],0);
 const c=Math.hypot(...center);
 const proj=c>.1?rms(a.map(r=>dot(r,center)/c)):0;
 const total=rms(a.map(r=>Math.hypot(...r)));
 return [...norm(ae),...norm(ge),Math.log1p(total),Math.log1p(rms(g.map(r=>Math.hypot(...r)))),total>1e-9?proj/total:0];
}

function fitPress(train,labels){
 if(!Array.isArray(labels)||labels.length!==2||new Set(labels).size!==2)throw Error("two distinct press labels required");
 const bank=train.filter(r=>labels.includes(r.label)).map(r=>({...r,x:pressDescriptor(r.sensor)})).filter(r=>r.x);
 if(labels.some(l=>new Set(bank.filter(r=>r.label===l).map(r=>r.subject)).size<3))throw Error("insufficient training people");
 const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
 const mu=bank[0].x.map((_,j)=>mean(bank.map(r=>r.x[j])));
 const sd=mu.map((m,j)=>Math.max(.001,Math.sqrt(mean(bank.map(r=>(r.x[j]-m)**2)))));
 const z=x=>x.map((v,j)=>(v-mu[j])/sd[j]);
 const rows=bank.map(r=>({...r,z:z(r.x)}));
 return seq=>{
 const x=pressDescriptor(seq);if(!x)return null;const v=z(x);
 const scores=labels.map(label=>{const by=new Map();for(const r of rows)if(r.label===label){const d=mean(v.map((x,j)=>(x-r.z[j])**2));by.set(r.subject,Math.min(by.get(r.subject)??Infinity,d));}return {label,d:mean([...by.values()].sort((a,b)=>a-b).slice(0,3))};}).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));
 return {...scores[0],margin:(scores[1].d-scores[0].d)/Math.max(1e-12,scores[1].d)};
 };
}

function evaluatePress(groups,labels,gate,model){
 const cohorts=["train","cal","dev"].map(k=>new Set(groups[k].map(r=>String(r.subject))));
 if(cohorts.some((s,i)=>!s.size||cohorts.slice(i+1).some(t=>[...s].some(p=>t.has(p)))))throw Error("participant overlap");
 const rank=fitPress(groups.train,labels);
 const score=(r,i)=>{const p=rank(r.sensor);return {model,person:String(r.subject),id:String(i),truth:r.label,candidate:p?.label??null,d:p?.d??null,margin:p?.margin??null}};
 const rows=groups.cal.map(score),lock=gate.calibrate({model,labels,trainPeople:[...cohorts[0]],rows});
 if(rows.some(r=>gate.accepted(r,lock)!==null&&gate.accepted(r,lock)!==r.truth))throw Error("wrong calibration accept");
 return {gates:lock.gates,dev:gate.testGate(lock,groups.dev.map(score))};
}

function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("check "+(n+1));n++};
 const a=Array.from({length:16},(_,i)=>[0,0,1+.2*Math.sin(i*Math.PI/8),10*Math.cos(i*Math.PI/8),0,0]);
 const b=a.map(r=>[r[2]-1,0,1,0,r[3]*3,0]);
 const rot=a.map(r=>[r[2],r[0],r[1],r[5],r[3],r[4]]);
 ck(pressDescriptor(a).length===9);ck(pressDescriptor(null)===null);ck(pressDescriptor(a).every((v,j)=>Math.abs(v-pressDescriptor(rot)[j])<1e-9));
 const train=[...Array.from({length:3},(_,i)=>({label:"a",subject:i,sensor:a})),...Array.from({length:3},(_,i)=>({label:"b",subject:i,sensor:b}))];
 const rank=fitPress(train,["a","b"]);ck(rank(a).label==="a");ck(rank(b).label==="b");ck(rank(null)===null);ck(rank(a).margin>0);
 return n;
}
module.exports={pressDescriptor,fitPress,evaluatePress,selftest};
if(require.main===module){const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks:selftest()}));else if(process.argv.length===3){const root=process.argv[2];function read(p,sha){const b=fs.readFileSync(p);if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch "+p);return b.toString("utf8");}read(path.join(__dirname,"benchmark_activity_geometry_dtw_v158.cjs"),"04be890527a2fc1b9f0befbff65b5bcf3a265b76");read(path.join(__dirname,"research_activity_paired_validation_v176.cjs"),"445a709b3801b493d52f1e42844c91cbc45fe5c0");const v158=require("./benchmark_activity_geometry_dtw_v158.cjs"),gate=require("./research_activity_paired_validation_v176.cjs");const p=v158.parse(read(path.join(root,"recordings.csv"),"bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read(path.join(root,"samples.csv"),"68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"));const labels=["Chest Press (rack)","Squat Rack Shoulder Press"];const model=crypto.createHash("sha256").update(fs.readFileSync(__filename)).update(JSON.stringify({labels,train:p.groups.train})).digest("hex");console.log(JSON.stringify({checks:selftest(),rows:p.rows,...evaluatePress(p.groups,labels,gate,model)},null,2));}else throw Error("usage: node script.cjs DATA_ROOT | --selftest");}
