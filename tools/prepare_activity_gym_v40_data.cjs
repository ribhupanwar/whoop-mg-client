"use strict";
// Research-only: retrieve the exact V40 development inputs, never final cohort recordings.
const fs=require("node:fs/promises"), path=require("node:path"), crypto=require("node:crypto");
const SOURCE="https://github.com/JeiKeiLim/uLift-dataset";
const TREE="fd2ba9eedadae5566a1c657309fe4216dc022ee2";
// This commit contains the pinned development files under uLift_sensor_dataset.
// The manifest's size and Git blob checks remain authoritative on both transports.
const RAW_ROOT="https://raw.githubusercontent.com/JeiKeiLim/uLift-dataset/58edaf05c26c24fc1e856dc2383647efa2cc0be0/uLift_sensor_dataset/";
const LIMIT=8*1024*1024;
const subject=p=>p.split("/")[0];
const digest=b=>crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex");
function buildPlan(manifest,entries,selected,segments){
  if(manifest.source!==SOURCE||manifest.tree!==TREE||entries.length!==10||selected.length!==10)
    throw Error("unexpected pinned cohort");
  const known=new Set(entries.map(e=>subject(e[0])));
  const all=[...new Set(manifest.files.map(f=>subject(f.path)))].sort();
  if(known.size!==10||all.length!==35||[...known].some(s=>!all.includes(s)))throw Error("unexpected subject census");
  const fresh=all.filter(s=>!known.has(s)).slice(0,10);
  const whole=entries.map(([p,h],i)=>{
    const f=manifest.files.find(x=>x.path===p&&x.sha===h);
    if(!f)throw Error("original input mismatch");
    return {...f,id:i+1,kind:"whole"};
  });
  for(let i=0;i<10;i++){
    const expected=manifest.files.filter(f=>subject(f.path)===fresh[i]).sort((a,b)=>a.path<b.path?-1:a.path>b.path?1:0)[0];
    const f=selected[i];
    if(!expected||f.id!==i+11||f.path!==expected.path||f.sha!==expected.sha||f.size!==expected.size)
      throw Error("unexpected development selection");
    whole.push({...f,kind:"whole"});
  }
  const annotations=[], keys=new Set();
  for(const a of segments.filter(x=>x.id>=16&&x.id<=20)){
    const key=a.id+"/"+a.label;
    if(![0,7,10].includes(a.label)||keys.has(key)||!Number.isInteger(a.id)||
       !a.csv.startsWith(whole[a.id-1].path.replace(/_whole\.csv$/, "_segment"))||a.info!==a.csv.replace(/\.csv$/, ".info"))
      throw Error("wrong repetition annotation");
    keys.add(key);
    annotations.push({id:a.id,kind:"segment",path:a.csv,sha:a.csvSha},{id:a.id,kind:"info",path:a.info,sha:a.infoSha});
  }
  const plan=[...whole,...annotations];
  if(keys.size!==15||plan.length!==50||new Set(plan.map(f=>f.path)).size!==50||
     plan.some(f=>!/^Subject\d+\/Subject\d+_[\d_]+_(?:whole\.csv|segment\d+_\d+\.(?:csv|info))$/.test(f.path)||
       !/^[a-f0-9]{40}$/.test(f.sha)||f.id<1||f.id>20||
       (f.kind==="whole"&&(!Number.isSafeInteger(f.size)||f.size<=0||f.size>LIMIT))))
    throw Error("invalid development data plan");
  return plan;
}
function verifyBlob(f,b){
  if(!Buffer.isBuffer(b)||!b.length||b.length>LIMIT||(f.size!==undefined&&b.length!==f.size)||digest(b)!==f.sha)
    throw Error("input blob mismatch: "+f.path);
  return b;
}
async function readBounded(response){
  if(!response.ok||!response.body)throw Error("public blob fetch failed: HTTP "+response.status);
  const declared=Number(response.headers.get("content-length"));
  if(declared>LIMIT)throw Error("oversized response");
  const chunks=[];let n=0;
  for await(const chunk of response.body){
    n+=chunk.length;if(n>LIMIT)throw Error("oversized response");chunks.push(Buffer.from(chunk));
  }
  return Buffer.concat(chunks,n);
}
async function prepare(root,plan,fetchMissing=false,fetcher=fetch,transport="blob"){
  if(!["blob","raw"].includes(transport))throw Error("invalid data transport");
  let existing=0,downloaded=0;
  for(const f of plan){
    const target=path.join(root,f.path);
    try{verifyBlob(f,await fs.readFile(target));existing++;continue;}
    catch(e){if(e.code!=="ENOENT")throw e;}
    if(!fetchMissing)throw Error("missing input: "+f.path);
    const url=transport==="raw" ? RAW_ROOT+f.path : "https://api.github.com/repos/JeiKeiLim/uLift-dataset/git/blobs/"+f.sha;
    const headers=transport==="raw" ? {} : {Accept:"application/vnd.github.raw+json"};
    const response=await fetcher(url,{headers,redirect:"error",signal:AbortSignal.timeout(60000)});
    const b=verifyBlob(f,await readBounded(response));
    await fs.mkdir(path.dirname(target),{recursive:true});
    // Never overwrite a preexisting file, including on a concurrent fetch.
    await fs.writeFile(target,b,{flag:"wx"});downloaded++;
  }
  return {existing,downloaded,verifiedInputBlobs:existing+downloaded,finalCohortAccess:false};
}
async function main(){
  const [root,mode]=process.argv.slice(2);
  if(!root||!["--plan","--verify","--fetch","--fetch-raw"].includes(mode)||process.argv.length!==4)
    throw Error("usage: node tools/prepare_activity_gym_v40_data.cjs DATA_ROOT --plan|--verify|--fetch|--fetch-raw");
  const manifest=require("./activity_gym_ulift_manifest.json");
  const {entries}=require("./benchmark_activity_gym_pilot.cjs");
  const {selectFresh}=require("./benchmark_activity_gym_fresh.cjs");
  const segments=require("./benchmark_activity_gym_reps_v17.cjs").validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json"));
  const plan=buildPlan(manifest,entries,selectFresh(manifest,entries),segments);
  const report={source:SOURCE,tree:TREE,files:plan.length,wholeBytes:plan.filter(f=>f.kind==="whole").reduce((s,f)=>s+f.size,0),finalCohortAccess:false};
  const transport=mode==="--fetch-raw"?"raw":"blob";
  const result=mode==="--plan"?{plan}:await prepare(root,plan,mode==="--fetch"||mode==="--fetch-raw",fetch,transport);
  console.log(JSON.stringify({...report,...result},null,2));
}
module.exports={buildPlan,verifyBlob,prepare};
if(require.main===module)main().catch(e=>{console.error(e.message);process.exitCode=1;});
