"use strict";
// V141-V146 standalone research. RecoFit 50 Hz complete labeled sets; no production use.
function mean(a){return a.reduce((s,x)=>s+x,0)/a.length;}

function quant(a,p){const b=[...a].sort((x,y)=>x-y);return b[Math.floor((b.length-1)*p)];}

function seriesStats(a){const m=mean(a),v=a.map(x=>x-m),e=v.reduce((s,x)=>s+x*x,0);return [m,Math.sqrt(e/a.length),quant(a,.9)-quant(a,.1),...[5,10,20,30].map(l=>e>1e-12?v.slice(l).reduce((s,x,i)=>s+x*v[i],0)/e:0)];}

function describe(rows){
  const a=Array.from({length:9},()=>[]);
  for(let i=0;i+5<=rows.length;i+=5){
    const w=rows.slice(i,i+5);
    for(let j=0;j<6;j++)a[j].push(mean(w.map(r=>r[j])));
    a[6].push(mean(w.map(r=>Math.hypot(...r.slice(0,3)))));
    a[7].push(mean(w.map(r=>Math.hypot(...r.slice(3)))));
    a[8].push(mean(w.map(r=>{const n=Math.hypot(...r.slice(0,3));return n>1e-9?Math.abs(r[0]*r[3]+r[1]*r[4]+r[2]*r[5])/n:0;})));
  }
  const s=a.map(seriesStats);
  // Instantaneous acceleration direction is not verified gravity.
  const coarse=[...s.slice(6).flat(),...s.slice(0,3).map(v=>v[1]).sort((x,y)=>x-y),...s.slice(3,6).map(v=>v[1]).sort((x,y)=>x-y)];
  const fine=[...s.flat()];
  for(let i=0;i<6;i++)for(let j=i+1;j<6;j++){const u=a[i],v=a[j],m=mean(u),n=mean(v),den=Math.sqrt(u.reduce((t,x)=>t+(x-m)**2,0)*v.reduce((t,x)=>t+(x-n)**2,0));fine.push(den>1e-12?u.reduce((t,x,k)=>t+(x-m)*(v[k]-n),0)/den:0);}
  return {coarse,fine};
}

function family(label){if(label==="Lateral Raise")return "raise";if(["Chest Press (rack)","Squat Rack Shoulder Press"].includes(label))return "press";throw Error("unexpected exercise: "+label);}

function parse(metaText,sampleText){
  const meta=new Map(),lines=metaText.trimEnd().split(/\r?\n/);
  if(lines.shift()!=="record_uid,activity_name,subject_row_index,subject_id,recording_id,activity_reps,incomplete_data,master_sample_rows")throw Error("metadata schema");
  for(const l of lines){const [id,label,sub,sid,record,reps,incomplete,n,...extra]=l.split(",");if(extra.length||!id||!sid||!record||meta.has(id)||![sub,reps,incomplete,n].every(v=>/^\d+$/.test(v)&&Number.isSafeInteger(+v))||+n<1||+sub<1)throw Error("metadata integrity");family(label);meta.set(id,{id,label,subject:+sub,sid,reps:+reps,incomplete:+incomplete,n:+n,rows:[],last:null,bad:false});}
  let count=0;const lines2=sampleText.trimEnd().split(/\r?\n/);
  if(lines2.shift()!=="record_uid,activity_name,sample_index,time_s,accel_x_g,accel_y_g,accel_z_g,gyro_x_dps,gyro_y_dps,gyro_z_dps")throw Error("sample schema");
  for(const l of lines2){const p=l.split(","),[id,label,index,t,...axes]=p,m=meta.get(id);if(!m)throw Error("unknown record");const x=axes.map(Number),ts=Number(t);if(p.length!==10||!t.trim()||axes.some(y=>!y.trim())||x.some(y=>!Number.isFinite(y))||!Number.isFinite(ts)||!/^\d+$/.test(index)||+index!==m.rows.length+1||label!==m.label||(m.last!==null&&(ts-m.last<.015||ts-m.last>.025)))m.bad=true;m.last=ts;m.rows.push(x);count++;}
  const groups={train:[],cal:[],dev:[]},excluded={metadata:0,integrity:0};const identities=new Map(),reverse=new Map();
  for(const m of meta.values()){
    if((identities.has(m.subject)&&identities.get(m.subject)!==m.sid)||(reverse.has(m.sid)&&reverse.get(m.sid)!==m.subject))throw Error("participant identity inconsistent");
    identities.set(m.subject,m.sid);reverse.set(m.sid,m.subject);
    if(m.incomplete||m.reps<5){excluded.metadata++;continue;}if(m.bad||m.rows.length!==m.n||m.n<250){excluded.integrity++;continue;}
    const d=describe(m.rows);if([...d.coarse,...d.fine].some(x=>!Number.isFinite(x)))throw Error("nonfinite features");
    groups[m.subject%5===0?"dev":m.subject%5===1?"cal":"train"].push({id:m.id,label:m.label,subject:m.subject,...d});
  }
  return {groups,excluded,rows:count,records:meta.size};
}

function fitRank(train,mode,target){
  const w=train[0]?.[mode]?.length;if(!w||train.some(r=>r[mode].length!==w||r[mode].some(x=>!Number.isFinite(x))))throw Error("training features");
  const labels=[...new Set(train.map(target))].sort();if(labels.length<2)throw Error("class coverage");
  const center=Array.from({length:w},(_,j)=>mean(train.map(r=>r[mode][j])));
  const scale=center.map((m,j)=>Math.max(1e-6,Math.sqrt(mean(train.map(r=>(r[mode][j]-m)**2)))));
  const z=r=>r[mode].map((x,j)=>(x-center[j])/scale[j]);
  const bank=train.map(r=>({label:target(r),subject:r.subject,v:z(r)}));
  return r=>{if(r[mode].length!==w||r[mode].some(x=>!Number.isFinite(x)))throw Error("inference features");const v=z(r),ranking=labels.map(label=>{
    const byPerson=new Map();
    for(const t of bank)if(t.label===label){const d=mean(v.map((x,j)=>(x-t.v[j])**2));byPerson.set(t.subject,Math.min(byPerson.get(t.subject)??Infinity,d));}
    // Fixed one-nearest-per-person, average of three distinct people; no development tuning.
    const ds=[...byPerson.values()].sort((a,b)=>a-b).slice(0,3);if(ds.length<3)throw Error("insufficient training people");return {label,d:mean(ds)};
  }).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...ranking[0],margin:(ranking[1].d-ranking[0].d)/Math.max(ranking[1].d,1e-12)};};
}

function calibrate(rank,cal,target){
  const rows=cal.map(r=>({...rank(r),truth:target(r),person:r.subject})),gates={};
  for(const l of new Set(rows.map(r=>r.label))){
    const good=rows.filter(r=>r.label===l&&r.truth===l&&r.margin>0),bad=rows.filter(r=>r.label===l&&r.truth!==l&&r.margin>0);let best=null;
    for(const d of [...new Set(good.map(r=>r.d))].sort((a,b)=>a-b)){
      const bound=Math.max(0,...bad.filter(r=>r.d<=d).map(r=>r.margin));
      const accepted=good.filter(r=>r.d<=d&&r.margin>bound),people=new Set(accepted.map(r=>r.person)).size;
      if(accepted.length<3||people<2)continue;
      const g={d,margin:Math.min(...accepted.map(r=>r.margin)),support:accepted.length,people};
      if(!best||g.support>best.support||(g.support===best.support&&g.people>best.people))best=g;
    }
    if(best)gates[l]=best;
  }
  const accepts=r=>{const g=gates[r.label];return !!g&&r.margin>0&&r.margin>=g.margin&&r.d<=g.d;};
  if(rows.some(r=>accepts(r)&&r.label!==r.truth))throw Error("calibration false acceptance");
  return {gates,accepts};
}

function evaluate(groups){
  const {train,cal,dev}=groups,people=[train,cal,dev].map(g=>new Set(g.map(r=>r.subject)));
  if(people.some(x=>!x.size)||people.some((s,i)=>people.slice(i+1).some(t=>[...s].some(x=>t.has(x)))))throw Error("participant overlap");
  const target=r=>r.label,fam=r=>family(r.label),pTrain=train.filter(r=>fam(r)==="press"),pCal=cal.filter(r=>fam(r)==="press");
  const flat=fitRank(train,"fine",target),coarse=fitRank(train,"coarse",fam),press=fitRank(pTrain,"fine",target);
  const fg=calibrate(flat,cal,target),cg=calibrate(coarse,cal,fam),pg=calibrate(press,pCal,target);
  const predictFlat=r=>{const x=flat(r);return {label:x.label,accepted:fg.accepts(x)};};
  const predictHier=r=>{const x=coarse(r);if(x.label==="raise")return {label:"Lateral Raise",accepted:cg.accepts(x)};const y=press(r);return {label:y.label,accepted:cg.accepts(x)&&pg.accepts(y)};};
  const score=(g,predict)=>{const out={n:g.length,forcedCorrect:0,accepted:0,correctAccepted:0,wrongAccepted:0,confusion:{},perClass:{}};for(const r of g){const p=predict(r),ok=p.label===r.label;out.forcedCorrect+=+ok;out.accepted+=+p.accepted;out.correctAccepted+=+(p.accepted&&ok);out.wrongAccepted+=+(p.accepted&&!ok);const c=out.perClass[r.label]??={n:0,forced:0,accepted:0,correctAccepted:0};c.n++;c.forced+=+ok;c.accepted+=+p.accepted;c.correctAccepted+=+(p.accepted&&ok);const row=out.confusion[r.label]??={};row[p.label]=(row[p.label]??0)+1;}return out;};
  const fcal=score(cal,predictFlat),hcal=score(cal,predictHier);if(fcal.wrongAccepted||hcal.wrongAccepted)throw Error("integrated calibration false acceptance");
  return {flat:score(dev,predictFlat),hierarchy:score(dev,predictHier),calibration:{flat:fcal,hierarchy:hcal,gates:{flat:fg.gates,family:cg.gates,press:pg.gates}},coarseCorrect:dev.filter(r=>coarse(r).label===fam(r)).length,pressOracleCorrect:dev.filter(r=>fam(r)==="press"&&press(r).label===r.label).length,pressOracleN:dev.filter(r=>fam(r)==="press").length};
}

function stream(windows,options={}){
  const {windowMs=2000,confirm=3,endRest=3}=options;if(![windowMs,confirm,endRest].every(x=>Number.isSafeInteger(x)&&x>0))throw Error("invalid stream policy");
  const events=[];let prev=null,active=null,run=null,rest=null;
  function close(reason,at){if(active)events.push({type:"end",start:active.start,end:active.lastActiveEnd,observed:at,reason});active=null;run=null;rest=null;}
  for(const w of windows){
    if(!Number.isSafeInteger(w.end)||!Number.isSafeInteger(w.start)||w.end-w.start!==windowMs||!["workout","rest","unknown"].includes(w.kind)||typeof w.qualified!=="boolean")throw Error("invalid evidence window");
    if(prev&&w.start<prev.end)throw Error("overlap or order");
    if(prev&&(w.start!==prev.end||w.source!==prev.source||w.clock!==prev.clock))close("discontinuity",w.end);
    prev=w;if(typeof w.source!=="string"||!w.source||typeof w.clock!=="string"||!w.clock||!w.qualified||w.kind==="unknown"){close("unqualified",w.end);continue;}
    if(w.kind==="workout"){rest=null;if(active){active.lastActiveEnd=w.end;continue;}if(!run)run={start:w.start,n:0};run.n++;if(run.n>=confirm){active={start:run.start,lastActiveEnd:w.end};events.push({type:"start",start:run.start,observed:w.end});run=null;}}
    else{run=null;if(active){if(!rest)rest={n:0};rest.n++;if(rest.n>=endRest)close("rest",w.end);}}
  }
  return {events,open:active?{start:active.start,lastActiveEnd:active.lastActiveEnd}:null};
}

function selftest(){
  let n=0;const check=x=>{if(!x)throw Error("selftest "+n);n++;};const throws=fn=>{let yes=false;try{fn();}catch(e){yes=true;}check(yes);};
  const d=describe(Array.from({length:250},(_,i)=>[Math.sin(i/5),0,1,0,Math.sin(i/5)*30,0]));
  check(d.coarse.length===27&&d.fine.length===78);check([...d.coarse,...d.fine].every(Number.isFinite));
  const w=(i,kind="workout",qualified=true,source="s",clock="c")=>({start:i*2000,end:(i+1)*2000,kind,qualified,source,clock});
  const a=stream([w(0),w(1),w(2),w(3,"rest"),w(4,"rest"),w(5),w(6,"rest"),w(7,"rest"),w(8,"rest")]);
  check(a.events.length===2&&a.events[0].start===0&&a.events[0].observed===6000);check(a.events[1].end===12000&&a.events[1].observed===18000&&a.events[1].reason==="rest");check(a.open===null);
  check(stream([w(0),w(1),w(3),w(4)]).events.length===0);
  check(stream([w(0),w(1),w(2,"unknown"),w(3),w(4)]).events.length===0);
  check(stream([w(0),w(1),w(2),w(3,"workout",false)]).events[1].reason==="unqualified");
  check(stream([w(0),w(1),w(2),w(3,"workout",true,"new")]).events[1].reason==="discontinuity");
  check(stream([w(0),w(1),w(2)]).open.lastActiveEnd===6000);
  throws(()=>stream([w(0),w(0)]));throws(()=>stream([w(0)],{confirm:0}));
  throws(()=>family("unknown"));
  const toy=[];for(let i=0;i<3;i++){toy.push({label:"Lateral Raise",subject:i,coarse:[0],fine:[0]},{label:"Chest Press (rack)",subject:i,coarse:[5],fine:[5]},{label:"Squat Rack Shoulder Press",subject:i,coarse:[5],fine:[10]});}
  const rank=fitRank(toy,"fine",r=>r.label);check(rank({fine:[10]}).label==="Squat Rack Shoulder Press");
  const c=calibrate(rank,[{label:"Squat Rack Shoulder Press",subject:7,fine:[10]},{label:"Squat Rack Shoulder Press",subject:8,fine:[10]},{label:"Squat Rack Shoulder Press",subject:8,fine:[10]}],r=>r.label);
  check(c.accepts(rank({fine:[10]})));check(!c.accepts(rank({fine:[5]})));
  throws(()=>evaluate({train:toy,cal:toy,dev:toy}));return n;
}

function run(meta,samples){const p=parse(meta,samples);return {checks:selftest(),rows:p.rows,records:p.records,excluded:p.excluded,cohorts:Object.fromEntries(Object.entries(p.groups).map(([k,g])=>[k,{sets:g.length,people:new Set(g.map(x=>x.subject)).size}])),results:evaluate(p.groups)};}

module.exports={run,selftest,stream};
if(require.main===module){const fs=require("node:fs"),path=require("node:path");if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks:selftest()}));else if(process.argv.length===3){const root=process.argv[2];console.log(JSON.stringify(run(fs.readFileSync(path.join(root,"recordings.csv"),"utf8"),fs.readFileSync(path.join(root,"samples.csv"),"utf8")),null,2));}else throw Error("usage: node script.cjs DATA_ROOT | --selftest");}
