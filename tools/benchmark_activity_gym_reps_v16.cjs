// Research-only V16 causal relative-excursion repetition benchmark.
// Oracle set boundaries and exercise labels; not production activity detection.
"use strict";
const base=require("./benchmark_activity_gym_reps.cjs");
const {TRAIN,CAL,LABELS}=base;
function q(a,p){return a[Math.floor(p*(a.length-1))];}
function relativeCycles(blocks,p){
  if(![0,1,2,3].includes(p.axis)||![1,-1].includes(p.sign)||
    !Number.isFinite(p.floor)||p.floor<=0||!Number.isFinite(p.fraction)||p.fraction<=0||p.fraction>=1||
    !Number.isInteger(p.min)||!Number.isInteger(p.max)||p.min<2||p.max<p.min||
    !Number.isInteger(p.lookback)||p.lookback<2)throw Error("invalid relative policy");
  const periods=[],perBlock=[];
  for(const block of blocks){
    let low=null,lowAt=0,high=null,window=[],n=0;
    for(let i=0;i<block.length;i++){
      const x=block[i][p.axis]*p.sign;
      if(!Number.isFinite(x)){low=null;high=null;window=[];continue;}
      window.push(x);if(window.length>p.lookback)window.shift();
      const rise=Math.max(p.floor,p.fraction*(Math.max(...window)-Math.min(...window)));
      if(low===null||i-lowAt>p.max){low=x;lowAt=i;high=null;continue;}
      if(high===null){
        if(x<=low){low=x;lowAt=i;}
        else if(x-low>=rise)high=x;
      }else{
        high=Math.max(high,x);
        if(x<=low+.25*(high-low)){
          const d=i-lowAt;
          if(d>=p.min&&d<=p.max){n++;periods.push(d);}
          low=x;lowAt=i;high=null;
        }
      }
    }
    perBlock.push(n);
  }
  const sorted=[...periods].sort((a,b)=>a-b),median=sorted.length?q(sorted,.5):null;
  const mad=median===null?null:q(periods.map(x=>Math.abs(x-median)).sort((a,b)=>a-b),.5);
  return {n:perBlock.reduce((a,b)=>a+b,0),periods,perBlock,median,madRatio:median===null?null:mad/median};
}
function check(rows,label,ids){
  if(!LABELS.includes(label)||rows.length!==ids.length||new Set(rows.map(s=>s.id)).size!==ids.length||
    rows.some(s=>!ids.includes(s.id)||s.label!==label||!Number.isSafeInteger(s.reps)||s.reps<1||
    !Array.isArray(s.blocks)||!s.blocks.length))throw Error("participant or label mismatch");
}
function fitRelative(rows,label){
  check(rows,label,TRAIN);let best=null,candidates=0;
  for(const axis of [0,1,2,3])for(const sign of [1,-1]){
    const a=rows.flatMap(s=>s.blocks.flatMap(b=>b.map(v=>v[axis]*sign))).sort((a,b)=>a-b);
    if(!a.length||!a.every(Number.isFinite))throw Error("invalid training signal");
    const floor=.05*(q(a,.9)-q(a,.1));if(!(floor>0))continue;
    for(const fraction of [.25,.4,.6])for(const min of [3,8])for(const max of [50,120]){
      const policy={axis,sign,floor,fraction,min,max,lookback:40};
      const errors=rows.map(s=>Math.abs(relativeCycles(s.blocks,policy).n-s.reps));
      const err=errors.reduce((a,b)=>a+b,0),worst=Math.max(...errors);candidates++;
      if(!best||err<best.err||(err===best.err&&worst<best.worst))best={policy,err,worst};
    }
  }
  if(!best)throw Error("no relative policy");
  return {...best,candidates};
}
function qualify(fixed,r){
  if(!Number.isSafeInteger(fixed)||fixed<1||!Number.isSafeInteger(r.n)||r.n<1)
    return {count:null,reason:"no-positive-agreement"};
  if(Math.abs(fixed-r.n)>Math.min(1,.25*Math.max(fixed,r.n)))return {count:null,reason:"counter-disagreement"};
  if(r.n>=3&&(!Number.isFinite(r.madRatio)||r.madRatio>.35))return {count:null,reason:"irregular-cadence"};
  return {count:r.n,reason:"provisional-agreement"};
}
function evaluateCalibration(rows,label,fixed,relative){
  check(rows,label,CAL);
  const sets=rows.map(s=>{
    const f=base.count(s.blocks,fixed),r=relativeCycles(s.blocks,relative),qual=qualify(f,r);
    return {id:s.id,actual:s.reps,fixed:f,relative:r.n,qualified:qual.count,reason:qual.reason,madRatio:r.madRatio};
  });
  const mae=k=>sets.reduce((n,s)=>n+Math.abs(s[k]-s.actual),0)/sets.length;
  const accepted=sets.filter(s=>s.qualified!==null);
  return {sets,fixedMAE:mae("fixed"),relativeMAE:mae("relative"),
    coverage:accepted.length/sets.length,acceptedMAE:accepted.length?
    accepted.reduce((n,s)=>n+Math.abs(s.qualified-s.actual),0)/accepted.length:null,
    screen:accepted.length===sets.length&&accepted.every(s=>Math.abs(s.qualified-s.actual)<=1)&&mae("relative")<=mae("fixed")};
}
function selfTest(){
  const a=require("node:assert/strict"),b=xs=>xs.map(x=>[x,0,0,Math.abs(x)]);
  const p={axis:0,sign:1,floor:1,fraction:.25,min:2,max:20,lookback:10};
  a.equal(relativeCycles([b([0,3,0,3,0])],p).n,2);
  a.equal(relativeCycles([b([100,103,100,103,100])],p).n,2);
  a.equal(relativeCycles([b([0,3]),b([0,3])],p).n,0);
  a.equal(relativeCycles([b([0,3,2,3])],p).n,0);
  a.equal(qualify(16,{n:10,madRatio:.1}).count,null);
  a.equal(qualify(2,{n:1,madRatio:0}).count,null);
  a.equal(qualify(10,{n:10,madRatio:.1}).count,10);
  a.equal(qualify(10,{n:10,madRatio:.8}).count,null);
  a.equal(qualify(10,{n:10,madRatio:NaN}).count,null);
  const row=id=>({id,label:0,reps:2,blocks:[b([0,1,3,1,0,1,3,1,0])]});
  const f=fitRelative(TRAIN.map(row),0);a.ok(f.candidates>0);
  a.throws(()=>fitRelative([...TRAIN.slice(0,5).map(row),row(1)],0));
  a.throws(()=>evaluateCalibration([row(1),row(6)],0,p,p));
  a.equal(evaluateCalibration(CAL.map(row),0,{axis:0,sign:1,low:0,high:2,min:2,max:20},p).sets.length,2);
  return 13;
}
function main(){
  if(process.argv.length===3&&process.argv[2]==="--self-test"){console.log("V16: "+selfTest()+" assertions passed");return;}
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const manifest=require("./activity_gym_ulift_rep_manifest.json"),root=process.argv[2];
  if(!root||process.argv.length!==3)throw Error("usage: node tools/benchmark_activity_gym_reps_v16.cjs DATA_ROOT");
  function load(file,sha){const b=fs.readFileSync(path.join(root,file));
    if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("source hash mismatch "+file);
    return b.toString("utf8");}
  const reports=LABELS.map(label=>{
    const selected=manifest.segments.filter(s=>s.label===label&&[...TRAIN,...CAL].includes(s.id));
    if(selected.length!==8||new Set(selected.map(s=>s.id)).size!==8)throw Error("manifest census mismatch");
    const rows=selected.map(s=>({...base.parseSegment(load(s.csv,s.csvSha)),id:s.id,label,
      reps:base.parseInfo(load(s.info,s.infoSha),s.csv.split("/")[0],label)}));
    const train=rows.filter(s=>TRAIN.includes(s.id)),cal=rows.filter(s=>CAL.includes(s.id));
    const fixed=base.fitPolicy(train,label),relative=fitRelative(train,label);
    return {label,verifiedBlobs:rows.length*2,samples:rows.reduce((n,s)=>n+s.stats.samples,0),
      fixed,relative,calibration:evaluateCalibration(cal,label,fixed.policy,relative.policy)};
  });
  console.log(JSON.stringify({scope:"oracle boundaries and labels; calibration only",reports},null,2));
}
module.exports={relativeCycles,fitRelative,qualify,evaluateCalibration,selfTest};
if(require.main===module)main();
