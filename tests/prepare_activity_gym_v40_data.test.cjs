"use strict";
const {test}=require("node:test"), assert=require("node:assert/strict");
const fs=require("node:fs/promises"), os=require("node:os"), path=require("node:path"), crypto=require("node:crypto");
const {buildPlan,verifyBlob,prepare}=require("../tools/prepare_activity_gym_v40_data.cjs");
const digest=b=>crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex");
function fixture(){
  const files=Array.from({length:35},(_,i)=>{const s="Subject"+(100+i);return {path:s+"/"+s+"_2019_0101_000001_whole.csv",sha:"a".repeat(40),size:3};});
  const manifest={source:"https://github.com/JeiKeiLim/uLift-dataset",tree:"fd2ba9eedadae5566a1c657309fe4216dc022ee2",files};
  const entries=files.slice(0,10).map(f=>[f.path,f.sha]);
  const selected=files.slice(10,20).map((f,i)=>({...f,id:11+i}));
  const segments=selected.flatMap(f=>[0,7,10].map(label=>{const csv=f.path.replace("_whole.csv","_segment00_"+label+".csv");return {id:f.id,label,csv,info:csv.replace(/\.csv$/, ".info"),csvSha:f.sha,infoSha:f.sha};}));
  return {manifest,entries,selected,segments};
}
test("plan includes only 20 approved sessions and 30 dev annotation files",()=>{
  const f=fixture(),plan=buildPlan(f.manifest,f.entries,f.selected,f.segments);
  assert.equal(plan.length,50);assert.equal(plan.filter(x=>x.kind==="whole").length,20);
  assert.equal(plan.filter(x=>x.kind!=="whole").length,30);assert.equal(new Set(plan.map(x=>x.path)).size,50);
  assert.ok(plan.every(x=>x.id<=20));assert.ok(plan.filter(x=>x.kind!=="whole").every(x=>x.id>=16));
});
test("reject held-out or mismatched participant selection",()=>{
  const f=fixture();f.selected[9]={...f.manifest.files[20],id:20};
  assert.throws(()=>buildPlan(f.manifest,f.entries,f.selected,f.segments),/unexpected development selection/);
});
test("reject annotation from wrong recording or missing annotation",()=>{
  const f=fixture();f.segments.find(x=>x.id===16).csv=f.segments.find(x=>x.id===17).csv;
  assert.throws(()=>buildPlan(f.manifest,f.entries,f.selected,f.segments),/wrong repetition annotation/);
  const g=fixture();g.segments.pop();assert.throws(()=>buildPlan(g.manifest,g.entries,g.selected,g.segments),/invalid development data plan/);
});
test("verify exact bytes, size and git blob hash",()=>{
  const b=Buffer.from("abc"), f={path:"test.csv",sha:digest(b),size:3};
  assert.deepEqual(verifyBlob(f,b),b);assert.throws(()=>verifyBlob(f,Buffer.from("abd")),/input blob mismatch/);
  assert.throws(()=>verifyBlob({...f,size:4},b),/input blob mismatch/);
});
test("fetch only missing blob, then verify from local cache",async()=>{
  const root=await fs.mkdtemp(path.join(os.tmpdir(),"strap-v40-"));
  try{
    const b=Buffer.from("abc"),f={path:"Subject100/test.csv",sha:digest(b),size:3};let calls=0;
    const mock=async(url,opts)=>{calls++;assert.equal(url,"https://api.github.com/repos/JeiKeiLim/uLift-dataset/git/blobs/"+f.sha);assert.equal(opts.headers.Accept,"application/vnd.github.raw+json");return new Response(b);};
    assert.deepEqual(await prepare(root,[f],true,mock),{existing:0,downloaded:1,verifiedInputBlobs:1,finalCohortAccess:false});
    assert.deepEqual(await prepare(root,[f],false,mock),{existing:1,downloaded:0,verifiedInputBlobs:1,finalCohortAccess:false});
    assert.equal(calls,1);
    await fs.writeFile(path.join(root,f.path),"abd");await assert.rejects(prepare(root,[f],true,mock),/input blob mismatch/);assert.equal(calls,1);
  }finally{await fs.rm(root,{recursive:true,force:true});}
});
test("missing, bad response and wrong hash fail without writes",async()=>{
  const root=await fs.mkdtemp(path.join(os.tmpdir(),"strap-v40-"));
  try{
    const f={path:"Subject100/test.csv",sha:digest(Buffer.from("abc")),size:3};
    await assert.rejects(prepare(root,[f],false),/missing input/);
    await assert.rejects(prepare(root,[f],true,async()=>new Response("denied",{status:403})),/HTTP 403/);
    await assert.rejects(prepare(root,[f],true,async()=>new Response("abd")),/input blob mismatch/);
    await assert.rejects(prepare(root,[f],true,async()=>new Response("abc",{headers:{"content-length":String(9*1024*1024)}})),/oversized response/);
    await assert.rejects(fs.stat(path.join(root,f.path)),{code:"ENOENT"});
  }finally{await fs.rm(root,{recursive:true,force:true});}
});

test("pinned raw route uses the planned path, checks the same bytes and reuses verified files",async t=>{
  const root=await fs.mkdtemp(path.join(os.tmpdir(),"strap-v40-"));
  t.after(()=>fs.rm(root,{recursive:true,force:true}));
  const f=fixture(), file=buildPlan(f.manifest,f.entries,f.selected,f.segments)[0];
  const bytes=Buffer.from("abc");
  file.sha=digest(bytes);
  let calls=0;
  const request=async(url,options)=>{
    calls++;
    assert.equal(url,"https://raw.githubusercontent.com/JeiKeiLim/uLift-dataset/58edaf05c26c24fc1e856dc2383647efa2cc0be0/uLift_sensor_dataset/"+file.path);
    assert.equal(options.redirect,"error");
    assert.deepEqual(options.headers,{});
    return new Response(bytes);
  };
  assert.equal((await prepare(root,[file],true,request,"raw")).downloaded,1);
  assert.equal((await prepare(root,[file],false,request)).existing,1);
  assert.equal(calls,1);
});

test("raw downloads reject mismatched, oversized and missing bytes before writing",async t=>{
  const root=await fs.mkdtemp(path.join(os.tmpdir(),"strap-v40-"));
  t.after(()=>fs.rm(root,{recursive:true,force:true}));
  const f=fixture(), file=buildPlan(f.manifest,f.entries,f.selected,f.segments)[0];
  file.sha=digest(Buffer.from("abc"));
  const load=response=>prepare(root,[file],true,async()=>response,"raw");
  await assert.rejects(load(new Response("abd")),/input blob mismatch/);
  await assert.rejects(load(new Response("abc",{headers:{"content-length":"9000000"}})),/oversized response/);
  await assert.rejects(load(new Response("missing",{status:404})),/HTTP 404/);
  await assert.rejects(fs.stat(path.join(root,file.path)),{code:"ENOENT"});
});
