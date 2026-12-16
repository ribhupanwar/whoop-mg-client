"use strict";
// Research-only rotation-invariant and sensor-frame exercise descriptors.
// Oracle set boundaries, participant-separated reused development cohort; no production activation.
function describe(rows,hz=50){
 if(![50,100].includes(hz)||!Array.isArray(rows)||rows.length<5*hz||rows.some(r=>!Array.isArray(r)||r.length!==6||r.some(x=>!Number.isFinite(x))))return null;
 const mean=a=>a.reduce((s,x)=>s+x,0)/a.length, dot=(a,b)=>a.reduce((s,x,i)=>s+x*b[i],0), norm=a=>Math.hypot(...a), q=(a,p)=>a.slice().sort((x,y)=>x-y)[Math.floor((a.length-1)*p)], sd=a=>{const m=mean(a);return Math.sqrt(mean(a.map(x=>(x-m)**2)))};
 const b=[];for(let i=0;i+hz/10<=rows.length;i+=hz/10){const w=rows.slice(i,i+hz/10);b.push(Array.from({length:6},(_,j)=>mean(w.map(r=>r[j]))));}
 const av=[0,1,2].map(j=>mean(b.map(r=>r[j]))), g=norm(av);if(g<.1)return null;
 const ref=av.map(x=>x/g), a=b.map(r=>r.slice(0,3)), w=b.map(r=>r.slice(3)), c=a.map(v=>v.map((x,j)=>x-av[j]));
 const parallel=v=>dot(v,ref), perp=v=>norm(v.map((x,j)=>x-parallel(v)*ref[j]));
 const series=[a.map(norm),w.map(norm),c.map(parallel),c.map(perp),w.map(parallel),w.map(perp),a.map(v=>norm(v)>1e-9?dot(v,ref)/norm(v):0),c.map(norm)];
 function summary(x){return [Math.asinh(mean(x)),Math.log1p(sd(x)),Math.log1p(q(x,.9)-q(x,.1)),Math.log1p(mean(x.slice(1).map((v,i)=>Math.abs(v-x[i]))))];}
 function covarianceShape(v){const m=[0,1,2].map(j=>mean(v.map(r=>r[j]))),z=v.map(r=>r.map((x,j)=>x-m[j])),C=Array.from({length:3},(_,i)=>Array.from({length:3},(_,j)=>mean(z.map(r=>r[i]*r[j])))),tr=C[0][0]+C[1][1]+C[2][2];if(tr<1e-12)return [0,0,0];const det=C[0][0]*(C[1][1]*C[2][2]-C[1][2]*C[2][1])-C[0][1]*(C[1][0]*C[2][2]-C[1][2]*C[2][0])+C[0][2]*(C[1][0]*C[2][1]-C[1][1]*C[2][0]);return [Math.log1p(tr),C.flat().reduce((s,x)=>s+x*x,0)/(tr*tr),Math.max(0,det/(tr**3))];}
 function corr(a,b){const m=mean(a),n=mean(b);let xy=0,xx=0,yy=0;for(let i=0;i<a.length;i++){const x=a[i]-m,y=b[i]-n;xy+=x*y;xx+=x*x;yy+=y*y;}return xy/Math.sqrt(xx*yy||1);}
 function periodic(x){const m=mean(x),z=x.map(v=>v-m),out=[];for(let k=8;k<=Math.min(70,Math.floor(x.length/3));k++){let xy=0,xx=0,yy=0;for(let i=k;i<z.length;i++){xy+=z[i]*z[i-k];xx+=z[i]*z[i];yy+=z[i-k]*z[i-k];}out.push(xy/Math.sqrt(xx*yy||1));}return Math.max(0,...out);}
 // Mean acceleration reference is NOT a gravity estimate or a displacement measurement.
 const invariant=[Math.log1p(g),...series.flatMap(summary),...covarianceShape(a),...covarianceShape(w),corr(series[0],series[1]),corr(series[3],series[5]),Math.abs(corr(series[2],series[4])),...series.slice(0,6).map(periodic)];
 const sensor=Array.from({length:6},(_,j)=>b.map(r=>r[j])).flatMap(x=>summary(x).slice(1));
 return {invariant,sensor:[...invariant,...sensor]};
}
function parse(meta,samples,extract=describe){
 const labels=["Chest Press (rack)","Squat Rack Shoulder Press","Lateral Raise"],records=new Map(),ids=new Map(),rev=new Map();
 const m=meta.trimEnd().split(/\r?\n/);if(m.shift()!=="record_uid,activity_name,subject_row_index,subject_id,recording_id,activity_reps,incomplete_data,master_sample_rows")throw Error("metadata header");
 for(const l of m){const a=l.split(","),[id,label,p,sid,rec,reps,inc,n]=a;
 if(a.length!==8||!id||records.has(id)||!labels.includes(label)||!sid||!rec||![p,reps,inc,n].every(x=>/^\d+$/.test(x)&&Number.isSafeInteger(+x))||+p<1||+n<1||![0,1].includes(+inc))throw Error("metadata row");
 if(ids.has(+p)&&ids.get(+p)!==sid||rev.has(sid)&&rev.get(sid)!==+p)throw Error("participant mapping");ids.set(+p,sid);rev.set(sid,+p);
 records.set(id,{id,person:+p,label,reps:+reps,inc:+inc,n:+n,last:null,bad:false,rows:[]});}
 const data=samples.trimEnd().split(/\r?\n/);if(data.shift()!=="record_uid,activity_name,sample_index,time_s,accel_x_g,accel_y_g,accel_z_g,gyro_x_dps,gyro_y_dps,gyro_z_dps")throw Error("sample header");
 for(const l of data){const a=l.split(","),[id,label,i,t,...vals]=a,r=records.get(id);if(!r)throw Error("unmapped row");const v=vals.map(Number),ts=Number(t);if(a.length!==10||a.some(x=>!x.trim())||!/^\d+$/.test(i)||+i!==r.rows.length+1||label!==r.label||!Number.isFinite(ts)||v.some(x=>!Number.isFinite(x))||r.last!==null&&(ts-r.last<.015||ts-r.last>.025))r.bad=true;r.last=ts;r.rows.push(v);}
 const groups={train:[],cal:[],dev:[]};let excluded=0;
 for(const r of records.values()){if(r.inc||r.reps<5||r.bad||r.rows.length!==r.n){excluded++;continue;}const d=extract(r.rows);if(!d){excluded++;continue;}groups[r.person%5===0?"dev":r.person%5===1?"cal":"train"].push({id:r.id,person:r.person,label:r.label,reps:r.reps,...d});}
 return {groups,samples:data.length,sets:records.size,excluded};
}
function fit(groups,mode,method){
 const {train,cal,dev}=groups,people=[train,cal,dev].map(g=>new Set(g.map(r=>r.person)));
 if(people.some((p,i)=>!p.size||people.slice(i+1).some(q=>[...p].some(x=>q.has(x)))))throw Error("participant overlap");
 if(!["invariant","sensor"].includes(mode)||!["neighbors","centroid"].includes(method))throw Error("model");
 const mean=a=>a.reduce((s,x)=>s+x,0)/a.length,labels=[...new Set(train.map(r=>r.label))].sort(),size=train[0][mode].length;
 if(labels.length<2||labels.some(l=>new Set(train.filter(r=>r.label===l).map(r=>r.person)).size<3)||[...train,...cal,...dev].some(r=>r[mode].length!==size||r[mode].some(x=>!Number.isFinite(x))))throw Error("invalid training");
 // Participant-balanced scaling, no calibration or development samples used.
 const by=new Map();for(const r of train){if(!by.has(r.person))by.set(r.person,[]);by.get(r.person).push(r);}
 const mu=Array.from({length:size},(_,j)=>mean([...by.values()].map(rs=>mean(rs.map(r=>r[mode][j]))))),sd=mu.map((m,j)=>Math.max(.01,Math.sqrt(mean([...by.values()].map(rs=>mean(rs.map(r=>(r[mode][j]-m)**2)))))));
 const z=r=>r[mode].map((x,j)=>(x-mu[j])/sd[j]), bank=train.map(r=>({...r,z:z(r)}));
 const centers=Object.fromEntries(labels.map(l=>{const b=new Map();for(const r of bank.filter(x=>x.label===l)){if(!b.has(r.person))b.set(r.person,[]);b.get(r.person).push(r.z);}return [l,Array.from({length:size},(_,j)=>mean([...b.values()].map(v=>mean(v.map(r=>r[j])))))];}));
 function rank(r){if(!r||!Array.isArray(r[mode])||r[mode].length!==size||r[mode].some(x=>!Number.isFinite(x)))return null;const v=z(r),dist=a=>mean(v.map((x,j)=>(x-a[j])**2));const scores=labels.map(l=>{if(method==="centroid")return {label:l,d:dist(centers[l])};const b=new Map();for(const t of bank.filter(r=>r.label===l))b.set(t.person,Math.min(b.get(t.person)??Infinity,dist(t.z)));return {label:l,d:mean([...b.values()].sort((a,b)=>a-b).slice(0,3))};}).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...scores[0],margin:(scores[1].d-scores[0].d)/Math.max(1e-12,scores[1].d)};}
 const c=cal.map(r=>({r,p:rank(r)})),gates={};for(const l of labels){const good=c.filter(x=>x.r.label===l&&x.p.label===l&&x.p.margin>0),bad=c.filter(x=>x.r.label!==l&&x.p.label===l);let best=null;for(const d of [...new Set(good.map(x=>x.p.d))].sort((a,b)=>a-b)){const floor=Math.max(0,...bad.filter(x=>x.p.d<=d).map(x=>x.p.margin)),a=good.filter(x=>x.p.d<=d&&x.p.margin>floor),n=new Set(a.map(x=>x.r.person)).size;if(a.length>=3&&n>=2&&(!best||a.length>best.support||a.length===best.support&&n>best.people))best={d,margin:Math.min(...a.map(x=>x.p.margin)),support:a.length,people:n};}if(best)gates[l]=best;}
 const accept=r=>{const p=rank(r),g=p&&gates[p.label];return g&&p.margin>0&&p.d<=g.d&&p.margin>=g.margin?p.label:null;};
 return {mode,method,gates,rank,accept};
}
function evaluate(groups){
 const models=[fit(groups,"invariant","neighbors"),fit(groups,"invariant","centroid"),fit(groups,"sensor","neighbors"),fit(groups,"sensor","centroid")];
 function score(rs,model){const rows=rs.map(r=>({truth:r.label,forced:model.rank(r)?.label??null,name:model.accept(r)})),named=rows.filter(r=>r.name!==null),correct=named.filter(r=>r.name===r.truth);return {n:rows.length,forcedCorrect:rows.filter(r=>r.forced===r.truth).length,accepted:named.length,correct:correct.length,wrong:named.length-correct.length,precision:named.length?correct.length/named.length:null,recall:correct.length/rows.length,byLabel:Object.fromEntries([...new Set(rows.map(r=>r.truth))].map(l=>[l,{n:rows.filter(r=>r.truth===l).length,correct:correct.filter(r=>r.truth===l).length,accepted:named.filter(r=>r.truth===l).length}])),confusion:rows.reduce((o,r)=>{const k=r.name??"unknown";(o[r.truth]??={})[k]=((o[r.truth]??{})[k]??0)+1;return o;},{})};}
 const candidates=models.map(m=>({mode:m.mode,method:m.method,gates:m.gates,cal:score(groups.cal,m),dev:score(groups.dev,m)}));
 // Fixed consensus, no selection on the repeatedly reused development cohort.
 const consensus={rank:r=>models[0].rank(r),accept:r=>{const a=models.map(m=>m.accept(r));return a[0]!==null&&a.every(x=>x===a[0])?a[0]:null;}};
 return {models,candidates,consensus:{cal:score(groups.cal,consensus),dev:score(groups.dev,consensus)},consensusModel:consensus};
}
function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("check "+n);n++};
 const a=Array.from({length:1000},(_,i)=>{const t=2*Math.PI*i/100;return [.2*Math.sin(t),.1*Math.cos(t),1,30*Math.sin(t),10*Math.cos(t),5];});
 const r=a.map(v=>[v[2],v[0],v[1],v[5],v[3],v[4]]),d=describe(a),q=describe(r);ck(d&&q&&d.invariant.length===48);ck(d.invariant.every((x,i)=>Math.abs(x-q.invariant[i])<1e-8));ck(d.sensor.length>d.invariant.length);ck(describe(a.slice(0,10))===null);ck(describe(a.map(()=>[0,0,0,0,0,0]))===null);
 let bad=false;try{fit({train:[{person:1}],cal:[{person:1}],dev:[{person:2}]},"invariant","neighbors")}catch{bad=true;}ck(bad);return n;
}
function main(){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),root=process.argv[2];
 if(root==="--selftest"){console.log(JSON.stringify({checks:selftest()}));return;}
 if(!root||process.argv.length!==3)throw Error("usage: node script.cjs DATA_ROOT | --selftest");
 const read=(f,sha)=>{const b=fs.readFileSync(path.join(root,f));if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch "+f);return b.toString("utf8");};
 const p=parse(read("recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read("samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7")),e=evaluate(p.groups);
 console.log(JSON.stringify({scope:"oracle boundaries, reused development cohort, not WHOOP parity",checks:selftest(),verifiedBlobs:2,samples:p.samples,sets:p.sets,excluded:p.excluded,cohorts:Object.fromEntries(Object.entries(p.groups).map(([k,v])=>[k,{sets:v.length,people:new Set(v.map(r=>r.person)).size}])),candidates:e.candidates,consensus:e.consensus},null,2));
}
module.exports={describe,parse,fit,evaluate,selftest};
if(require.main===module)main();
