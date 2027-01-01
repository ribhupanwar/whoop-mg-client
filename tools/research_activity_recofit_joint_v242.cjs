"use strict";
// Research only: participant-separated set-level RecoFit naming/counting benchmark.
// Oracle boundaries; no production use or final cohort access.
function extract(rows,hz=50){
 const mean=x=>x.reduce((s,v)=>s+v,0)/x.length;
 const sd=x=>{const m=mean(x);return Math.sqrt(mean(x.map(v=>(v-m)**2)))};
 if(rows.length<5*hz||rows.some(r=>r.length!==6||!r.every(Number.isFinite)))return null;
 const b=[];for(let i=0;i+5<=rows.length;i+=5){const w=rows.slice(i,i+5);b.push(Array.from({length:8},(_,j)=>mean(w.map(r=>j<6?r[j]:Math.hypot(...r.slice(j===6?0:3,j===6?3:6))))));}
 const feature=[],counts=[];
 for(let j=0;j<8;j++){
 const x=b.map(r=>r[j]),m=mean(x),s=sd(x),a=x.slice().sort((a,b)=>a-b),q=p=>a[Math.floor(p*(a.length-1))];
 feature.push(Math.log1p(s),Math.log1p(q(.9)-q(.1)),Math.log1p(mean(x.slice(1).map((v,i)=>Math.abs(v-x[i])))));
 const ac=[];for(let lag=8;lag<=Math.min(70,Math.floor(x.length/3));lag++){let xy=0,xx=0,yy=0;for(let i=lag;i<x.length;i++){const u=x[i]-m,v=x[i-lag]-m;xy+=u*v;xx+=u*u;yy+=v*v;}ac.push({lag,c:xy/Math.sqrt(xx*yy||1)});}
 const peaks=ac.filter((r,i)=>i>0&&i+1<ac.length&&r.c>=.35&&r.c>=ac[i-1].c&&r.c>ac[i+1].c);
 if(!peaks.length||s<1e-6){counts.push(null,null,null);continue;}
 const best=Math.max(...peaks.map(r=>r.c)),p=peaks.find(r=>r.c>=.9*best);
 const lo=q(.2),hi=q(.8);
 function count(sign){let start=null,peak=false,n=0;const l=sign===1?lo:-hi,h=sign===1?hi:-lo;for(let i=0;i<x.length;i++){const v=x[i]*sign;if(start!==null&&i-start>1.8*p.lag){start=null;peak=false;}if(v<=l){if(start!==null&&peak&&i-start>=.45*p.lag){n++;start=i;peak=false;}else if(!peak)start=i;}else if(start!==null&&v>=h)peak=true;}return n;}
 counts.push(Math.round(b.length/p.lag),count(1),count(-1));
 }
 // Set-level channel statistics, not a causal event detector; no truth in features.
 return {feature,counts};
}
function parse(meta,samples){
 const labels=["Chest Press (rack)","Squat Rack Shoulder Press","Lateral Raise"],records=new Map();
 const m=meta.trimEnd().split(/\r?\n/);if(m.shift()!=="record_uid,activity_name,subject_row_index,subject_id,recording_id,activity_reps,incomplete_data,master_sample_rows")throw Error("meta header");
 const identities=new Map(),reverse=new Map();
 for(const l of m){const a=l.split(","),[id,label,p,sid,rec,reps,inc,n]=a;if(a.length!==8||records.has(id)||!labels.includes(label)||![p,reps,inc,n].every(x=>/^\d+$/.test(x)&&Number.isSafeInteger(+x))||+p<1||+n<1||!sid||!rec||![0,1].includes(+inc))throw Error("meta row");if(identities.has(p)&&identities.get(p)!==sid||reverse.has(sid)&&reverse.get(sid)!==p)throw Error("participant identity");identities.set(p,sid);reverse.set(sid,p);records.set(id,{id,label,person:+p,reps:+reps,inc:+inc,n:+n,rows:[],bad:false,last:null});}
 const data=samples.trimEnd().split(/\r?\n/);if(data.shift()!=="record_uid,activity_name,sample_index,time_s,accel_x_g,accel_y_g,accel_z_g,gyro_x_dps,gyro_y_dps,gyro_z_dps")throw Error("sample header");
 for(const l of data){const a=l.split(","),[id,label,i,t,...vals]=a,r=records.get(id);if(!r)throw Error("unmapped row");const v=vals.map(Number),ts=Number(t);if(a.length!==10||!a.every(x=>x.trim())||label!==r.label||+i!==r.rows.length+1||!Number.isFinite(ts)||!v.every(Number.isFinite)||r.last!==null&&(ts-r.last<.015||ts-r.last>.025))r.bad=true;r.last=ts;r.rows.push(v);}
 const groups={train:[],cal:[],dev:[]};let excluded=0;
 for(const r of records.values()){if(r.inc||r.reps<5||r.bad||r.rows.length!==r.n){excluded++;continue;}const d=extract(r.rows);if(!d){excluded++;continue;}groups[r.person%5===0?"dev":r.person%5===1?"cal":"train"].push({person:r.person,label:r.label,reps:r.reps,...d});}
 return {groups,samples:data.length,sets:records.size,excluded};
}
function fit(groups){
 const {train,cal,dev}=groups,people=[train,cal,dev].map(x=>new Set(x.map(r=>r.person)));
 if(people.some((a,i)=>!a.size||people.slice(i+1).some(b=>[...a].some(p=>b.has(p)))))throw Error("participant overlap");
 const labels=[...new Set(train.map(r=>r.label))].sort(),mean=x=>x.reduce((s,v)=>s+v,0)/x.length;
 if(labels.length<2||labels.some(l=>new Set(train.filter(r=>r.label===l).map(r=>r.person)).size<3))throw Error("insufficient training");
 const mu=train[0].feature.map((_,j)=>mean(train.map(r=>r.feature[j]))),sd=mu.map((m,j)=>Math.max(.001,Math.sqrt(mean(train.map(r=>(r.feature[j]-m)**2))))),z=r=>r.feature.map((v,j)=>(v-mu[j])/sd[j]),bank=train.map(r=>({...r,z:z(r)}));
 function rank(r){const a=z(r),scores=labels.map(label=>{const p=new Map();for(const t of bank.filter(x=>x.label===label)){const d=mean(a.map((v,j)=>(v-t.z[j])**2));p.set(t.person,Math.min(p.get(t.person)??Infinity,d));}return {label,d:mean([...p.values()].sort((a,b)=>a-b).slice(0,3))};}).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...scores[0],margin:(scores[1].d-scores[0].d)/Math.max(1e-9,scores[1].d)};}
 const ranked=cal.map(r=>({r,p:rank(r)})),gates={};
 for(const label of labels){let best=null;const good=ranked.filter(x=>x.r.label===label&&x.p.label===label&&x.p.margin>0),bad=ranked.filter(x=>x.r.label!==label&&x.p.label===label);for(const d of [...new Set(good.map(x=>x.p.d))]){const floor=Math.max(0,...bad.filter(x=>x.p.d<=d).map(x=>x.p.margin)),a=good.filter(x=>x.p.d<=d&&x.p.margin>floor);if(a.length>=3&&new Set(a.map(x=>x.r.person)).size>=2&&(!best||a.length>best.n))best={d,margin:Math.min(...a.map(x=>x.p.margin)),n:a.length};}if(best)gates[label]=best;}
 const name=r=>{const p=rank(r),g=gates[p.label];return g&&p.d<=g.d&&p.margin>=g.margin&&p.margin>0?p.label:null;};
 return {labels,rank,name,gates};
}

function fitCounters({train,cal},labels){
 // Choose only on training data; agreement gate evaluated only on calibration.
 const policies={};for(const label of labels){const rows=train.filter(r=>r.label===label),ranked=[];for(let k=0;k<24;k++){const a=rows.filter(r=>Number.isInteger(r.counts[k]));if(a.length<Math.ceil(.8*rows.length))continue;ranked.push({k,loss:(a.reduce((s,r)=>s+Math.abs(r.counts[k]-r.reps),0)+(rows.length-a.length)*5)/rows.length});}ranked.sort((a,b)=>a.loss-b.loss||a.k-b.k);const selected=[];for(const p of ranked)if(!selected.some(k=>Math.floor(k/3)===Math.floor(p.k/3))){selected.push(p.k);if(selected.length===3)break;}policies[label]={selected,maxSpread:null};}
 function count(r,label,spread){const ks=policies[label]?.selected??[],a=ks.map(k=>r.counts[k]);if(ks.length<3||!a.every(Number.isInteger))return null;a.sort((a,b)=>a-b);return a[2]-a[0]<=spread?a[1]:null;}
 for(const label of labels){const rows=cal.filter(r=>r.label===label);for(const spread of [0,1,2]){const a=rows.map(r=>({r,n:count(r,label,spread)})).filter(x=>x.n!==null);if(a.length>=3&&new Set(a.map(x=>x.r.person)).size>=2&&a.every(x=>Math.abs(x.n-x.r.reps)<=1))policies[label].maxSpread=spread;}}
 const predict=(r,label)=>{
   const spread=policies[label]?.maxSpread;
   return spread==null ? null : count(r,label,spread);
 };
 return {policies,count,predict};
}

function evaluate(groups){
 const {cal,dev}=groups;
 const {labels,gates,rank,name}=fit(groups);
 const {policies,predict}=fitCounters(groups,labels);
 const mean=x=>x.reduce((s,v)=>s+v,0)/x.length;
 function score(rows){const a=rows.map(r=>{const label=name(r),oracle=predict(r,r.label),joint=label===null?null:predict(r,label);return {truth:r.label,actual:r.reps,label,forced:rank(r).label,oracle,joint};});const metric=(k,correctName=false)=>{const scored=a.filter(x=>x[k]!==null&&(!correctName||x.label===x.truth));return {n:scored.length,exact:scored.filter(x=>x[k]===x.actual).length,withinOne:scored.filter(x=>Math.abs(x[k]-x.actual)<=1).length,mae:scored.length?mean(scored.map(x=>Math.abs(x[k]-x.actual))):null};};return {n:a.length,truthCountDistribution:a.reduce((m,r)=>(m[r.actual]=(m[r.actual]??0)+1,m),{}),forcedCorrect:a.filter(x=>x.forced===x.truth).length,named:a.filter(x=>x.label!==null).length,correctNamed:a.filter(x=>x.label===x.truth).length,wrongNamed:a.filter(x=>x.label!==null&&x.label!==x.truth).length,oracle:metric("oracle"),joint:metric("joint",true),wrongNamedCount:a.filter(x=>x.joint!==null&&x.label!==x.truth).length,byLabel:Object.fromEntries(labels.map(l=>[l,{n:a.filter(x=>x.truth===l).length,correct:a.filter(x=>x.truth===l&&x.label===l).length}]))};}
 return {gates,policies,cal:score(cal),dev:score(dev)};
}
function selftest(){let n=0;const ck=x=>{if(!x)throw Error("check "+n);n++;};const wave=Array.from({length:1000},(_,i)=>{const x=Math.sin(2*Math.PI*i/100);return [x,.4*x,1,20*x,0,0]});const f=extract(wave);ck(f.feature.length===24&&f.counts.length===24);ck(f.counts.some(x=>x!==null));ck(extract(wave.slice(0,20))===null);ck(extract(wave.map(()=>[0,0,1,0,0,0])).counts.every(x=>x===null));let bad=false;try{evaluate({train:[{person:1}],cal:[{person:1}],dev:[{person:2}]})}catch{bad=true;}ck(bad);return n;}
function main(){const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");const root=process.argv[2];if(root==="--selftest"){console.log(JSON.stringify({checks:selftest()}));return;}if(!root||process.argv.length!==3)throw Error("DATA_ROOT | --selftest");const read=(f,sha)=>{const b=fs.readFileSync(path.join(root,f));if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch");return b.toString("utf8");};const p=parse(read("recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read("samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"));console.log(JSON.stringify({scope:"oracle set boundaries, development only",checks:selftest(),samples:p.samples,sets:p.sets,excluded:p.excluded,cohorts:Object.fromEntries(Object.entries(p.groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}])),result:evaluate(p.groups)},null,2));}
module.exports={extract,parse,fit,fitCounters,evaluate,selftest};
if(require.main===module)main();
