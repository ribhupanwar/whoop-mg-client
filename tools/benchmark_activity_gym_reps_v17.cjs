// V17: frozen V16 counter policies on independent development annotations.
// The selection comes only from the earlier V16 two-set calibration, NOT from
// the development replay. These oracle-label/boundary results are research only.
"use strict";
const b=require("./benchmark_activity_gym_reps.cjs");
const r=require("./benchmark_activity_gym_reps_v16.cjs");
const P={
  0:{fixed:{axis:3,sign:1,low:9.062423642997507,high:10.868135505370805,min:8,max:80},
     relative:{axis:2,sign:1,floor:0.3147499999999999,fraction:.6,min:3,max:50,lookback:40},
     calibrationMAE:{fixed:5,relative:1}},
  7:{fixed:{axis:0,sign:-1,low:8.72,high:12.008999999999999,min:5,max:40},
     relative:{axis:2,sign:-1,floor:0.46435000000000004,fraction:.25,min:8,max:50,lookback:40},
     calibrationMAE:{fixed:.5,relative:1.5}},
  10:{fixed:{axis:3,sign:-1,low:-11.433596269648888,high:-9.448917062595305,min:5,max:40},
      relative:{axis:3,sign:1,floor:0.202924920309402,fraction:.6,min:3,max:50,lookback:40},
      calibrationMAE:{fixed:0,relative:.5}}
};
function selection(label){
  const p=P[label];if(!p)throw Error("unsupported label");
  return p.calibrationMAE.relative<p.calibrationMAE.fixed?"relative":"fixed";
}
function validateManifest(m){
  if(m.tree!=="fd2ba9eedadae5566a1c657309fe4216dc022ee2"||!Array.isArray(m.segments)||m.segments.length!==30)
    throw Error("invalid development manifest");
  const keys=new Set(),files=new Set();
  for(const s of m.segments){
    const key=s.id+"/"+s.label;
    if(!Number.isInteger(s.id)||s.id<11||s.id>20||!b.LABELS.includes(s.label)||keys.has(key)||
      !/^Subject\d+\/Subject\d+_[\d_]+_segment\d+_\d+\.csv$/.test(s.csv)||
      s.info!==s.csv.replace(/\.csv$/,".info")||
      !/^[a-f0-9]{40}$/.test(s.csvSha)||!/^[a-f0-9]{40}$/.test(s.infoSha)||files.has(s.csv))throw Error("invalid segment");
    keys.add(key);files.add(s.csv);
  }
  return m.segments;
}
function evaluate(row){
  if(!Number.isInteger(row.id)||row.id<11||row.id>20||!b.LABELS.includes(row.label)||
    !Number.isSafeInteger(row.reps)||row.reps<1||!Array.isArray(row.blocks)||!row.blocks.length)throw Error("invalid development row");
  const p=P[row.label],fixed=b.count(row.blocks,p.fixed),relative=r.relativeCycles(row.blocks,p.relative);
  const selected=selection(row.label),count=selected==="fixed"?fixed:relative.n;
  const agreement=r.qualify(fixed,relative);
  return {id:row.id,label:row.label,actual:row.reps,fixed,relative:relative.n,selected,count,
    qualified:agreement.count===null?null:count,reason:agreement.reason,samples:row.stats?.samples??null};
}
function summarize(rows){
  if(!rows.length||new Set(rows.map(x=>x.id+"/"+x.label)).size!==rows.length)throw Error("empty/duplicate rows");
  const result={};
  for(const label of b.LABELS){
    const a=rows.filter(x=>x.label===label);if(!a.length)continue;
    const metrics=k=>{const q=a.filter(x=>x[k]!==null);
      return {n:q.length,absError:q.reduce((n,x)=>n+Math.abs(x[k]-x.actual),0),
        exact:q.filter(x=>x[k]===x.actual).length,withinOne:q.filter(x=>Math.abs(x[k]-x.actual)<=1).length};};
    result[label]={n:a.length,selected:selection(label),fixed:metrics("fixed"),relative:metrics("relative"),
      hybrid:metrics("count"),qualified:metrics("qualified")};
  }
  return result;
}
function selfTest(){
  const a=require("node:assert/strict");a.equal(selection(0),"relative");a.equal(selection(7),"fixed");
  a.equal(selection(10),"fixed");a.throws(()=>selection(1));
  a.throws(()=>evaluate({id:21,label:0,reps:1,blocks:[[[]]]}));
  a.throws(()=>validateManifest({tree:"wrong",segments:[]}));
  a.throws(()=>summarize([]));
  const row={id:11,label:0,actual:10,fixed:1,relative:10,count:10,qualified:null};
  const s=summarize([row])[0];a.equal(s.fixed.absError,9);a.equal(s.hybrid.exact,1);a.equal(s.qualified.n,0);
  a.throws(()=>summarize([row,row]));
  return 11;
}
function main(){
  if(process.argv.length===3&&process.argv[2]==="--self-test"){console.log("V17 reps: "+selfTest()+" assertions passed");return;}
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),m=require("./activity_gym_ulift_rep_dev_manifest.json");
  const root=process.argv[2];if(!root||process.argv.length!==3)throw Error("usage: node tools/benchmark_activity_gym_reps_v17.cjs DATA_ROOT");
  function load(file,sha){const v=fs.readFileSync(path.join(root,file));
    if(crypto.createHash("sha1").update("blob "+v.length+"\0").update(v).digest("hex")!==sha)throw Error("hash mismatch "+file);
    return v.toString("utf8");}
  const rows=validateManifest(m).map(s=>evaluate({...b.parseSegment(load(s.csv,s.csvSha)),id:s.id,label:s.label,
    reps:b.parseInfo(load(s.info,s.infoSha),s.csv.split("/")[0],s.label)}));
  console.log(JSON.stringify({scope:"oracle labels and set boundaries; development only",verifiedBlobs:rows.length*2,
    rows,summary:summarize(rows)},null,2));
}
module.exports={P,selection,validateManifest,evaluate,summarize,selfTest};
if(require.main===module)main();
