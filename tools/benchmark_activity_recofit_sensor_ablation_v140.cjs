"use strict";
// V135-V140 research only; RecoFit 50 Hz, not native MG. No live model or persistence.
function mean(a){return a.reduce((s,x)=>s+x,0)/a.length;}

function dot(a,b){return a.reduce((s,x,i)=>s+x*b[i],0);}

function quantile(a,p){return [...a].sort((x,y)=>x-y)[Math.ceil(a.length*p)-1];}

function stats(a){const m=mean(a),v=a.map(x=>x-m),e=dot(v,v);return [m,Math.sqrt(e/a.length),...[5,10,20,30].map(l=>e>1e-12?v.slice(l).reduce((s,x,i)=>s+x*v[i],0)/e:0)];}

function descriptor(rows){
  const cols=Array.from({length:6},()=>[]),invariant=Array.from({length:4},()=>[]);
  for(let i=0;i+5<=rows.length;i+=5){
    const batch=rows.slice(i,i+5);
    for(let j=0;j<6;j++)cols[j].push(mean(batch.map(r=>r[j])));
    const inv=batch.map(r=>{
      const a=r.slice(0,3),w=r.slice(3),an=Math.hypot(...a),wn=Math.hypot(...w);
      // The instantaneous acceleration direction is NOT calibrated gravity.
      const axial=an>1e-9?dot(a,w)/an:0;
      return [an-1,wn,axial,Math.sqrt(Math.max(0,wn*wn-axial*axial))];
    });
    for(let j=0;j<4;j++)invariant[j].push(mean(inv.map(r=>r[j])));
  }
  const baseline=cols.flatMap(stats),extra=invariant.flatMap(stats);
  const ordered=[];
  for(let phase=0;phase<5;phase++){
    for(const a of invariant){
      const part=a.slice(Math.floor(phase*a.length/5),Math.floor((phase+1)*a.length/5));
      ordered.push(Math.sqrt(mean(part.map(x=>x*x))));
    }
  }
  return {acc:baseline.slice(0,18),imu:baseline,inv:[...baseline,...extra],ordered:[...baseline,...extra,...ordered],signals:[...cols,...invariant]};
}

function parse(metaText,sampleText){
  const meta=new Map();let rows=0;
  const lines=metaText.trimEnd().split(/\r?\n/);
  if(lines.shift()!=="record_uid,activity_name,subject_row_index,subject_id,recording_id,activity_reps,incomplete_data,master_sample_rows")throw Error("metadata schema");
  for(const line of lines){
    const [id,label,subject,subjectID,record,reps,incomplete,n,...extra]=line.split(",");
    if(extra.length||!id||!label||meta.has(id)||![subject,reps,incomplete,n].every(x=>/^\d+$/.test(x))||!Number.isSafeInteger(+n))throw Error("metadata integrity");
    meta.set(id,{id,label,subject:+subject,reps:+reps,incomplete:+incomplete,n:+n,rows:[],last:null,bad:false});
  }
  const data=sampleText.trimEnd().split(/\r?\n/);
  if(data.shift()!=="record_uid,activity_name,sample_index,time_s,accel_x_g,accel_y_g,accel_z_g,gyro_x_dps,gyro_y_dps,gyro_z_dps")throw Error("samples schema");
  for(const line of data){
    const parts=line.split(","),[id,label,index,t,...axes]=parts,m=meta.get(id);
    if(!m)throw Error("unknown record");
    const x=axes.map(Number),time=Number(t);
    if(parts.length!==10||axes.some(x=>!x.trim())||!t.trim()||x.some(x=>!Number.isFinite(x))||!Number.isFinite(time)||Number(index)!==m.rows.length+1||label!==m.label||(m.last!==null&&(time-m.last<.015||time-m.last>.025)))m.bad=true;
    m.last=time;m.rows.push(x);rows++;
  }
  const groups={train:[],cal:[],dev:[]},excluded={metadata:0,integrity:0};
  for(const m of meta.values()){
    if(m.incomplete||m.reps<5){excluded.metadata++;continue;}
    if(m.bad||m.rows.length!==m.n||m.n<250){excluded.integrity++;continue;}
    const v=descriptor(m.rows);
    if(Object.values(v).flat(2).some(x=>!Number.isFinite(x)))throw Error("nonfinite feature");
    groups[m.subject%5===0?"dev":m.subject%5===1?"cal":"train"].push({...m,rows:undefined,...v});
  }
  return {rows,records:meta.size,groups,excluded};
}

function repCount(a,sign,threshold){
  const v=a.map(x=>x*sign),lo=quantile(v,.1),hi=quantile(v,.9);
  if(hi-lo<threshold)return 0;
  const low=lo+.25*(hi-lo),high=lo+.75*(hi-lo);
  let start=null,peak=false,total=0;
  for(let i=0;i<v.length;i++){
    if(start!==null&&i-start>100){start=null;peak=false;}
    if(v[i]<=low){if(start!==null&&peak&&i-start>=6)total++;start=i;peak=false;}
    else if(start!==null&&v[i]>=high)peak=true;
  }return total;
}

function repPolicies(train,labels,width){
  const out={};
  for(const label of labels){
    const sets=train.filter(r=>r.label===label),choices=[];
    for(let axis=0;axis<width;axis++)for(const sign of [1,-1]){
      const threshold=axis<3||axis===6?.03:3;
      choices.push({axis,sign,threshold,mae:mean(sets.map(r=>Math.abs(repCount(r.signals[axis],sign,threshold)-r.reps)))});
    }
    choices.sort((a,b)=>a.mae-b.mae||a.axis-b.axis||b.sign-a.sign);out[label]=choices[0];
  }return out;
}

function evaluate(groups,mode,repWidth){
  const {train,cal,dev}=groups,sets=[train,cal,dev].map(g=>new Set(g.map(r=>r.subject)));
  if(sets.some(x=>!x.size)||sets.some((a,i)=>sets.slice(i+1).some(b=>[...a].some(x=>b.has(x)))))throw Error("participant overlap");
  const labels=[...new Set(train.map(r=>r.label))].sort(),width=train[0][mode].length;
  if(labels.length<2||[...cal,...dev].some(r=>!labels.includes(r.label)))throw Error("class coverage");
  const center=Array.from({length:width},(_,i)=>mean(train.map(r=>r[mode][i])));
  const scale=center.map((c,i)=>Math.max(1e-6,Math.sqrt(mean(train.map(r=>(r[mode][i]-c)**2)))));
  const z=r=>r[mode].map((x,i)=>(x-center[i])/scale[i]);
  const pools=new Map(labels.map(l=>[l,train.filter(r=>r.label===l).map(z)]));
  const rank=r=>{const x=z(r),p=labels.map(label=>({label,d:Math.min(...pools.get(label).map(v=>mean(v.map((y,i)=>(y-x[i])**2))))})).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...p[0],margin:(p[1].d-p[0].d)/Math.max(p[1].d,1e-12)};};
  const rankedCal=cal.map(r=>({r,...rank(r)})),gates={};
  // Error-aware held-person calibration: no incorrect accepted calibration rows.
  for(const label of labels){
    const correct=rankedCal.filter(x=>x.label===label&&x.r.label===label&&x.margin>0);
    const errors=rankedCal.filter(x=>x.label===label&&x.r.label!==label&&x.margin>0);
    let best=null;
    for(const d of [...new Set(correct.map(x=>x.d))].sort((a,b)=>a-b)){
      const marginFloor=Math.max(0,...errors.filter(x=>x.d<=d).map(x=>x.margin));
      const accepted=correct.filter(x=>x.d<=d&&x.margin>marginFloor);
      const people=new Set(accepted.map(x=>x.r.subject)).size;
      if(accepted.length<3||people<2)continue;
      const g={d,margin:Math.min(...accepted.map(x=>x.margin)),support:accepted.length,people};
      if(!best||g.support>best.support||(g.support===best.support&&g.people>best.people))best=g;
    }if(best)gates[label]=best;
  }
  const accepted=x=>!!(gates[x.label]&&x.margin>0&&x.d<=gates[x.label].d&&x.margin>=gates[x.label].margin);
  if(rankedCal.some(x=>accepted(x)&&x.label!==x.r.label))throw Error("calibration false acceptance");
  const policies=repPolicies(train,labels,repWidth),out={width,sets:dev.length,forcedCorrect:0,accepted:0,correctAccepted:0,wrongAccepted:0,forcedRepAE:0,acceptedRepAE:0,forcedRepExact:0,perClass:{},gates,policies,calAccepted:rankedCal.filter(accepted).length};
  for(const r of dev){
    const x=rank(r),ok=x.label===r.label,yes=accepted(x),p=policies[x.label],error=Math.abs(repCount(r.signals[p.axis],p.sign,p.threshold)-r.reps);
    out.forcedCorrect+=+ok;out.accepted+=+yes;out.correctAccepted+=+(yes&&ok);out.wrongAccepted+=+(yes&&!ok);out.forcedRepAE+=error;out.acceptedRepAE+=yes?error:0;out.forcedRepExact+=+(error===0);
    const c=out.perClass[r.label]??={n:0,forced:0,accepted:0,correctAccepted:0,repAE:0};
    c.n++;c.forced+=+ok;c.accepted+=+yes;c.correctAccepted+=+(yes&&ok);c.repAE+=error;
  }return out;
}

function mmfitPlan(){
  // Factual mapping from authors' EDA notebook; final sessions untouched.
  const participants=[2,0,1,0,1,2,0,1,0,1,0,1,3,4,0,1,5,6,7,8,9];
  const roles={train:[0,1,5,6],cal:[7,8],final:[2,3,4,9]};
  const all=Object.values(roles).flat();if(new Set(all).size!==10||all.length!==10)throw Error("invalid split");
  const split={train:[],cal:[],final:[]};
  participants.forEach((p,i)=>{const role=Object.keys(roles).find(k=>roles[k].includes(p));split[role].push("w"+String(i).padStart(2,"0"));});
  const required=split.train.concat(split.cal).flatMap(w=>[`${w}/${w}_labels.csv`,...["acc","gyr","hr"].map(x=>`${w}/${w}_sw_r_${x}.npy`)]);
  return {participants:roles,workouts:split,requiredRightWristFiles:required,finalFilesAccessed:0};
}

function selftest(){
  let n=0;function check(x){if(!x)throw Error("selftest failed "+n);n++;}
  const v=descriptor(Array.from({length:250},(_,i)=>[0,0,1,0,0,Math.sin(i/5)*90]));
  check(v.acc.length===18&&v.imu.length===36&&v.inv.length===60&&v.ordered.length===80);
  check(v.ordered.every(Number.isFinite));
  check(repCount(Array(50).fill(0),1,3)===0);
  const p=mmfitPlan();check(p.workouts.train.length===14&&p.workouts.cal.length===2&&p.workouts.final.length===5);
  check(p.requiredRightWristFiles.length===64&&p.finalFilesAccessed===0);
  const reverse=descriptor(Array.from({length:250},(_,i)=>[0,0,1,0,0,i])).ordered;
  const forward=descriptor(Array.from({length:250},(_,i)=>[0,0,1,0,0,249-i])).ordered;
  check(reverse.slice(60).some((x,i)=>Math.abs(x-forward[60+i])>1e-6));
  return n;
}

function run(meta,samples){
  const tests=selftest(),r=parse(meta,samples);
  return {selfTests:tests,rows:r.rows,records:r.records,excluded:r.excluded,cohorts:Object.fromEntries(Object.entries(r.groups).map(([k,g])=>[k,{sets:g.length,people:new Set(g.map(x=>x.subject)).size}])),modes:Object.fromEntries(["acc","imu","inv","ordered"].map(m=>[m,evaluate(r.groups,m,m==="acc"?3:m==="imu"?6:10)])),mmfitPlan:mmfitPlan()};
}

module.exports={run,selftest,mmfitPlan};
if(require.main===module){const fs=require("node:fs");const path=require("node:path");if(process.argv[2]==="--selftest")console.log(JSON.stringify({selfTests:selftest()}));else if(process.argv[2]==="--mmfit-plan")console.log(JSON.stringify(mmfitPlan(),null,2));else if(process.argv.length===3)console.log(JSON.stringify(run(fs.readFileSync(path.join(process.argv[2],"recordings.csv"),"utf8"),fs.readFileSync(path.join(process.argv[2],"samples.csv"),"utf8")),null,2));else throw Error("usage: node script.cjs DATA_ROOT | --selftest | --mmfit-plan");}
