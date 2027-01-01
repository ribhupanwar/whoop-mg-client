// Research-only uLift annotated repetition benchmark.
// Ground-truth set boundaries and exercise IDs are supplied: this is oracle-boundary
// evaluation, NOT an end-to-end automatic exercise/rep detection result.
"use strict";
const LABELS=[0,7,10],TRAIN=[3,4,5,8,9,10],CAL=[2,7],TEST=[1,6];
function parseInfo(raw,subject,label){
  const lines=raw.trimEnd().split(/\r?\n/);
  if(lines.length!==2||lines[0].split(",")[0]!==subject)throw Error("annotation subject mismatch");
  const fields=lines[1].split(",");
  if(fields.length!==3||!LABELS.includes(label)||fields[0]!==String(label)||
     !/^[A-Z_]+$/.test(fields[1])||!/^\d+$/.test(fields[2]))throw Error("invalid rep annotation");
  const reps=Number(fields[2]);
  if(!Number.isSafeInteger(reps)||reps<1||reps>1000)throw Error("invalid rep count");
  // No demographic fields are returned or persisted.
  return reps;
}
function parseSegment(raw){
  let prev=null,buf=[],run=[],blocks=[],samples=0,duplicates=0,breaks=0,discarded=0;
  function end(){discarded+=buf.length;buf=[];if(run.length)blocks.push(run);run=[];}
  for(const line of raw.split(/\r?\n/)){
    if(!line.trim())continue;
    const a=line.split(",");
    if(a.length!==5||a.some(s=>!s.trim())||a[0]!=="1")throw Error("invalid sensor row");
    const [t,x,y,z]=a.slice(1).map(Number);
    if(!Number.isSafeInteger(t)||t<0||![x,y,z].every(Number.isFinite))throw Error("invalid sample");
    if(prev!==null){if(t===prev)duplicates++;if(t<prev||t-prev>1000){breaks++;end();}}
    prev=t;samples++;buf.push([x,y,z]);
    if(buf.length===10){
      const v=[0,0,0,0];
      for(const [a,b,c] of buf){v[0]+=a/10;v[1]+=b/10;v[2]+=c/10;v[3]+=Math.hypot(a,b,c)/10;}
      if(!v.every(Number.isFinite))throw Error("nonfinite sample mean");
      run.push(v);buf=[];
    }
  }
  end();if(!blocks.length)throw Error("empty segment");
  return {blocks,stats:{samples,duplicates,breaks,discarded}};
}
function count(blocks,p){
  if(![0,1,2,3].includes(p.axis)||![1,-1].includes(p.sign)||
    !Number.isFinite(p.low)||!Number.isFinite(p.high)||p.low>=p.high||
    !Number.isInteger(p.min)||!Number.isInteger(p.max)||p.min<1||p.max<p.min)throw Error("invalid policy");
  let n=0;
  for(const block of blocks){
    let start=null,peak=false;
    for(let i=0;i<block.length;i++){
      const v=block[i][p.axis]*p.sign;
      if(!Number.isFinite(v)){start=null;peak=false;continue;}
      if(start!==null&&i-start>p.max){start=null;peak=false;}
      if(v<=p.low){if(start!==null&&peak&&i-start>=p.min)n++;start=i;peak=false;}
      else if(start!==null&&v>=p.high)peak=true;
    }
  }
  return n;
}
function quantile(a,p){return a[Math.floor(p*(a.length-1))];}
function fitPolicy(train,label){
  if(!LABELS.includes(label)||train.length!==TRAIN.length||new Set(train.map(s=>s.id)).size!==TRAIN.length||
      train.some(s=>!TRAIN.includes(s.id)||s.label!==label||!Number.isSafeInteger(s.reps)||s.reps<1))
    throw Error("requires six distinct pinned training participants of one exercise");
  let best=null,candidates=0;
  for(const axis of [0,1,2,3])for(const sign of [1,-1]){
    const values=train.flatMap(s=>s.blocks.flatMap(b=>b.map(v=>v[axis]*sign))).sort((a,b)=>a-b);
    if(!values.length||!values.every(Number.isFinite))throw Error("invalid training signal");
    for(const [a,b] of [[.15,.65],[.25,.75],[.35,.65],[.35,.85]]){
      const low=quantile(values,a),high=quantile(values,b);if(low>=high)continue;
      for(const min of [3,5,8])for(const max of [40,80,120]){
        const policy={axis,sign,low,high,min,max};candidates++;
        const err=train.reduce((n,s)=>n+Math.abs(count(s.blocks,policy)-s.reps),0);
        if(!best||err<best.err)best={policy,err};
      }
    }
  }
  if(!best)throw Error("no valid training policy");
  return {...best,candidates};
}
function evaluate(rows,label,policy,cohort){
  const allowed=cohort==="test"?TEST:cohort==="calibration"?CAL:null;
  if(!allowed||rows.length!==allowed.length||new Set(rows.map(s=>s.id)).size!==allowed.length||
    rows.some(s=>!allowed.includes(s.id)||s.label!==label||!Number.isSafeInteger(s.reps)||s.reps<1))
    throw Error("evaluation participant or label mismatch");
  let err=0,exact=0,withinOne=0,actual=0,predicted=0;
  const sets=rows.map(s=>{const n=count(s.blocks,policy),e=Math.abs(n-s.reps);
    err+=e;exact+=Number(e===0);withinOne+=Number(e<=1);actual+=s.reps;predicted+=n;
    return {id:s.id,actual:s.reps,predicted:n,error:e};});
  return {sets,mae:err/sets.length,exact,withinOne,actual,predicted};
}
function main(){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),manifest=require("./activity_gym_ulift_rep_manifest.json");
  const [root,arg]=process.argv.slice(2),label=Number(arg);
  if(!root||arg===undefined||!LABELS.includes(label)||process.argv.length!==4)throw Error("usage: node tools/benchmark_activity_gym_reps.cjs DATA_ROOT 0|7|10");
  function load(file,sha){const b=fs.readFileSync(path.join(root,file));const got=crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex");if(got!==sha)throw Error("source hash mismatch "+file);return b.toString("utf8");}
  const selected=manifest.segments.filter(s=>s.label===label);
  if(selected.length!==10||new Set(selected.map(s=>s.id)).size!==10)throw Error("invalid manifest");
  const rows=selected.map(s=>({...parseSegment(load(s.csv,s.csvSha)),id:s.id,label,
    reps:parseInfo(load(s.info,s.infoSha),s.csv.split("/")[0],label)}));
  const fit=fitPolicy(rows.filter(s=>TRAIN.includes(s.id)),label);
  console.log(JSON.stringify({label,sourceHashesVerified:rows.length*2,fit,
    calibration:evaluate(rows.filter(s=>CAL.includes(s.id)),label,fit.policy,"calibration"),
    test:evaluate(rows.filter(s=>TEST.includes(s.id)),label,fit.policy,"test")},null,2));
}
module.exports={parseInfo,parseSegment,count,fitPolicy,evaluate,TRAIN,CAL,TEST,LABELS};
if(require.main===module)main();
