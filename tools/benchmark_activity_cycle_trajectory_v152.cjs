"use strict";
// Research only: converted RecoFit 50 Hz complete sets, not native MG or verified rep boundaries.
function mean(a){return a.reduce((s,x)=>s+x,0)/a.length;}

function sd(a){const m=mean(a);return Math.sqrt(mean(a.map(x=>(x-m)**2)));}

function rms(a){return Math.sqrt(mean(a.map(x=>x*x)));}

function describe(rows){
 if(!Array.isArray(rows)||rows.length<250||rows.some(r=>r.length!==6||r.some(x=>!Number.isFinite(x))))throw Error("invalid 50 Hz input");
 const bins=[];for(let i=0;i+5<=rows.length;i+=5){const b=rows.slice(i,i+5);bins.push(Array.from({length:6},(_,j)=>mean(b.map(r=>r[j]))));}
 const channels=Array.from({length:8},(_,j)=>bins.map(r=>j<6?r[j]:Math.hypot(...r.slice(j===6?0:3,j===6?3:6))));
 const global=channels.flatMap(a=>[mean(a),sd(a),rms(a)]);
 const centered=channels.map(a=>{const m=mean(a),s=sd(a);return s>1e-8?a.map(x=>(x-m)/s):null;});
 const scores=[];for(let lag=8;lag<=Math.min(70,Math.floor(bins.length/4));lag++){
  const corr=centered.filter(Boolean).map(a=>{const x=a.slice(0,-lag),y=a.slice(lag),den=Math.sqrt(x.reduce((s,z)=>s+z*z,0)*y.reduce((s,z)=>s+z*z,0));return den>1e-8?x.reduce((s,z,i)=>s+z*y[i],0)/den:0;});
  scores.push({lag,score:corr.length?mean(corr):0});
 }
 const peaks=scores.filter((p,i)=>i>0&&i+1<scores.length&&p.score>=scores[i-1].score&&p.score>scores[i+1].score&&p.score>=.25);
 if(!peaks.length)return {global,cycle:null,period:null,cycles:0};
 const best=Math.max(...peaks.map(p=>p.score)),p=peaks.find(p=>p.score>=best*.9),lag=p.lag;
 // Phase is aligned on maximum of a signed acceleration axis with highest normalized periodicity, not on annotated repetition boundaries.
 const axes=centered.slice(0,3).map((a,j)=>({j,score:a?mean(a.slice(lag).map((v,i)=>v*a[i])):-Infinity})).sort((a,b)=>b.score-a.score||a.j-b.j);
 if(!Number.isFinite(axes[0].score))return {global,cycle:null,period:null,cycles:0};
 const anchor=centered[axes[0].j],first=anchor.slice(0,lag),offset=first.indexOf(Math.max(...first));
 const cycles=[];for(let start=offset;start+lag<=bins.length;start+=lag){
  const slice=bins.slice(start,start+lag);
  // Eight temporal bins, signed sensor-frame means; acceleration and angular velocity magnitudes, angular travel (not joint angle).
  const feat=[];for(let k=0;k<8;k++){const x=slice.slice(Math.floor(k*lag/8),Math.floor((k+1)*lag/8));for(let j=0;j<6;j++)feat.push(mean(x.map(r=>r[j])));feat.push(mean(x.map(r=>Math.hypot(...r.slice(0,3)))),mean(x.map(r=>Math.hypot(...r.slice(3)))));}
  for(let j=3;j<6;j++)feat.push(slice.reduce((s,r)=>s+Math.abs(r[j])*.1,0));
  cycles.push(feat);
 }
 if(cycles.length<3)return {global,cycle:null,period:null,cycles:0};
 const trajectory=Array.from({length:cycles[0].length},(_,i)=>mean(cycles.map(c=>c[i])));
 return {global,cycle:[lag/10,p.score,...trajectory],period:lag/10,cycles:cycles.length};
}

function parse(metaText,sampleText){
 const meta=new Map(),ml=metaText.trimEnd().split(/\r?\n/);
 if(ml.shift()!=="record_uid,activity_name,subject_row_index,subject_id,recording_id,activity_reps,incomplete_data,master_sample_rows")throw Error("meta header");
 const labels=["Chest Press (rack)","Squat Rack Shoulder Press","Lateral Raise"],ids=new Map(),reverse=new Map();
 for(const line of ml){const p=line.split(","),[id,label,sub,sid,record,reps,incomplete,n]=p;if(p.length!==8||!id||!sid||!record||!labels.includes(label)||meta.has(id)||![sub,reps,incomplete,n].every(v=>/^\d+$/.test(v)&&Number.isSafeInteger(+v))||+sub<1||+n<1||![0,1].includes(+incomplete))throw Error("meta row");
 if((ids.has(+sub)&&ids.get(+sub)!==sid)||(reverse.has(sid)&&reverse.get(sid)!==+sub))throw Error("participant identity");ids.set(+sub,sid);reverse.set(sid,+sub);
 meta.set(id,{id,label,subject:+sub,reps:+reps,incomplete:+incomplete,n:+n,rows:[],last:null,bad:false});}
 const sl=sampleText.trimEnd().split(/\r?\n/);if(sl.shift()!=="record_uid,activity_name,sample_index,time_s,accel_x_g,accel_y_g,accel_z_g,gyro_x_dps,gyro_y_dps,gyro_z_dps")throw Error("sample header");
 let rows=0;for(const line of sl){const p=line.split(","),[id,label,index,t,...axes]=p,m=meta.get(id);if(!m)throw Error("unknown id");const x=axes.map(Number),ts=Number(t);if(p.length!==10||!t.trim()||axes.some(v=>!v.trim())||x.some(v=>!Number.isFinite(v))||!Number.isFinite(ts)||!/^\d+$/.test(index)||+index!==m.rows.length+1||label!==m.label||(m.last!==null&&(ts-m.last<.015||ts-m.last>.025)))m.bad=true;m.last=ts;m.rows.push(x);rows++;}
 const groups={train:[],cal:[],dev:[]},excluded={metadata:0,integrity:0};
 for(const m of meta.values()){if(m.incomplete||m.reps<5){excluded.metadata++;continue;}if(m.bad||m.rows.length!==m.n||m.n<250){excluded.integrity++;continue;}const d=describe(m.rows);groups[m.subject%5===0?"dev":m.subject%5===1?"cal":"train"].push({label:m.label,subject:m.subject,reps:m.reps,...d,combined:d.cycle?[...d.global,...d.cycle]:null});}
 return {rows,records:meta.size,groups,excluded};
}

function fit(train,mode){
 const bank=train.filter(r=>r[mode]),width=bank[0]?.[mode]?.length,labels=[...new Set(train.map(r=>r.label))].sort();
 if(!width||labels.length<2||bank.some(r=>r[mode].length!==width||r[mode].some(x=>!Number.isFinite(x)))||labels.some(l=>new Set(bank.filter(r=>r.label===l).map(r=>r.subject)).size<3))throw Error("inadequate class data");
 const center=Array.from({length:width},(_,j)=>mean(bank.map(r=>r[mode][j]))),scale=center.map((m,j)=>Math.max(1e-6,sd(bank.map(r=>r[mode][j])))),z=r=>r[mode].map((v,j)=>(v-center[j])/scale[j]);
 const vectors=bank.map(r=>({label:r.label,subject:r.subject,v:z(r)}));
 return r=>{if(!r[mode])return null;if(r[mode].length!==width||r[mode].some(x=>!Number.isFinite(x)))throw Error("bad inference vector");const v=z(r),rank=labels.map(label=>{const persons=new Map();for(const b of vectors)if(b.label===label){const d=mean(b.v.map((x,j)=>(x-v[j])**2));persons.set(b.subject,Math.min(persons.get(b.subject)??Infinity,d));}return {label,d:mean([...persons.values()].sort((a,b)=>a-b).slice(0,3))};}).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...rank[0],margin:(rank[1].d-rank[0].d)/Math.max(rank[1].d,1e-12)};};
}

function gates(rank,cal){
 const rows=cal.map(r=>({p:rank(r),label:r.label,subject:r.subject})).filter(r=>r.p),out={};
 for(const label of new Set(rows.map(r=>r.p.label))){const good=rows.filter(r=>r.p.label===label&&r.label===label&&r.p.margin>0),bad=rows.filter(r=>r.p.label===label&&r.label!==label);let best=null;for(const d of [...new Set(good.map(r=>r.p.d))].sort((a,b)=>a-b)){const bound=Math.max(0,...bad.filter(r=>r.p.d<=d).map(r=>r.p.margin)),a=good.filter(r=>r.p.d<=d&&r.p.margin>bound),people=new Set(a.map(r=>r.subject)).size;if(a.length>=3&&people>=2&&(!best||a.length>best.support||(a.length===best.support&&people>best.people)))best={d,margin:Math.min(...a.map(r=>r.p.margin)),support:a.length,people};}if(best)out[label]=best;}
 const accept=p=>!!p&&!!out[p.label]&&p.d<=out[p.label].d&&p.margin>=out[p.label].margin&&p.margin>0;
 if(rows.some(r=>accept(r.p)&&r.p.label!==r.label))throw Error("calibration false accept");return {accept,thresholds:out};
}

function evaluate(groups,modes=["global","cycle","combined"]){
 const {train,cal,dev}=groups,persons=[train,cal,dev].map(x=>new Set(x.map(r=>r.subject)));if(persons.some((a,i)=>!a.size||persons.slice(i+1).some(b=>[...a].some(x=>b.has(x)))))throw Error("participant leakage");
 const result={};for(const mode of modes){let rank;try{rank=fit(train,mode);}catch(e){result[mode]={blocked:e.message};continue;}const g=gates(rank,cal);
 const score=rows=>{const s={n:rows.length,available:0,forcedCorrect:0,accepted:0,correctAccepted:0,wrongAccepted:0,perClass:{},confusion:{}};for(const r of rows){const p=rank(r),a=g.accept(p),correct=p?.label===r.label,c=s.perClass[r.label]??={n:0,available:0,forcedCorrect:0,accepted:0,correctAccepted:0};s.n+=0;c.n++;s.available+=+!!p;c.available+=+!!p;s.forcedCorrect+=+correct;c.forcedCorrect+=+correct;s.accepted+=+a;c.accepted+=+a;s.correctAccepted+=+(a&&correct);c.correctAccepted+=+(a&&correct);s.wrongAccepted+=+(a&&!correct);const row=s.confusion[r.label]??={};const k=p?.label??"unavailable";row[k]=(row[k]??0)+1;}return s;};
 result[mode]={cal:score(cal),dev:score(dev),gates:g.thresholds};}
 return result;
}

function continuousWindows(samples){
 // Caller supplies source-qualified exact 20 Hz RecGym wrist samples, ordered and independently labeled.
 // Only contiguous full 2s homogeneous windows; mixed/unknown remain explicit unqualified evidence.
 const out=[];let group=[];
 const flush=()=>{while(group.length>=40){const w=group.splice(0,40),kind=w[0].kind,same=w.every(r=>r.kind===kind),qualified=same&&["workout","rest"].includes(kind)&&w.every(r=>r.qualified===true);const axes=Array.from({length:6},(_,j)=>w.map(r=>r.axes[j]));out.push({subject:w[0].subject,session:w[0].session,start:w[0].tick,end:w[39].tick+50,kind:qualified?kind:"unknown",qualified,features:qualified?axes.flatMap(a=>[mean(a),sd(a),rms(a)]):null});}group=[];};
 let prev=null;for(const r of samples){if(!r||!Number.isSafeInteger(r.tick)||!r.subject||!r.session||!["workout","rest","unknown"].includes(r.kind)||!Array.isArray(r.axes)||r.axes.length!==6||r.axes.some(x=>!Number.isFinite(x)))throw Error("invalid continuous sample");if(prev&&r.subject===prev.subject&&r.session===prev.session&&r.tick<=prev.tick)throw Error("duplicate or nonmonotonic time");if(prev&&(r.subject!==prev.subject||r.session!==prev.session||r.tick!==prev.tick+50))flush();group.push(r);prev=r;}flush();return out;
}

function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("selftest "+(n+1));n++;},throws=f=>{let yes=false;try{f();}catch{yes=true;}ck(yes);};
 const wave=Array.from({length:1500},(_,i)=>{const t=2*Math.PI*i/100;return [Math.sin(t),.4*Math.cos(t),1,20*Math.cos(t),10*Math.sin(t),4*Math.cos(t)];});
 const a=describe(wave);ck(a.period!==null&&Math.abs(a.period-2)<.15);ck(a.cycle.length===69);ck(a.cycle.every(Number.isFinite));ck(describe(Array.from({length:500},()=>[0,0,1,0,0,0])).cycle===null);throws(()=>describe([[0]]));
 const b=describe(wave.map(r=>[r[0],r[1],r[2],r[4],r[3],r[5]]));ck(a.cycle.some((v,i)=>Math.abs(v-b.cycle[i])>.01));
 const sample=(i,kind="workout")=>({subject:"p",session:"s",tick:i*50,kind,qualified:true,axes:[1,0,0,2,0,0]});
 const w=continuousWindows(Array.from({length:80},(_,i)=>sample(i,i<40?"workout":"rest")));ck(w.length===2&&w[0].kind==="workout"&&w[1].kind==="rest");ck(w[0].features.length===18&&w[1].start===2000);
 ck(continuousWindows(Array.from({length:40},(_,i)=>sample(i,i===20?"unknown":"workout")))[0].kind==="unknown");ck(continuousWindows(Array.from({length:40},(_,i)=>sample(i+(i>=20?1:0)))).length===0);throws(()=>continuousWindows([sample(0),sample(0)]));
 throws(()=>evaluate({train:[{subject:1}],cal:[{subject:1}],dev:[{subject:2}]}));return n;
}

function run(meta,samples){const p=parse(meta,samples);return {checks:selftest(),rows:p.rows,records:p.records,excluded:p.excluded,cohorts:Object.fromEntries(Object.entries(p.groups).map(([k,g])=>[k,{sets:g.length,people:new Set(g.map(r=>r.subject)).size,cycleSets:g.filter(r=>r.cycle).length}])),results:evaluate(p.groups)};}
module.exports={describe,parse,evaluate,continuousWindows,selftest,run};
if(require.main===module){const fs=require("node:fs"),path=require("node:path");if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks:selftest()}));else if(process.argv.length===3){const root=process.argv[2];console.log(JSON.stringify(run(fs.readFileSync(path.join(root,"recordings.csv"),"utf8"),fs.readFileSync(path.join(root,"samples.csv"),"utf8")),null,2));}else throw Error("usage: node script.cjs DATA_ROOT | --selftest");}
