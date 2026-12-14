// Frozen V13 generalization check. Research only; never tunes on new participants.
const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
const {entries,parseSession,pilot}=require("./benchmark_activity_gym_pilot.cjs");
const manifest=require("./activity_gym_ulift_manifest.json");
function selectFresh(manifest, entries, allUnseen=false){
  const subject=s=>s.split("/")[0],known=new Set(entries.map(e=>subject(e[0])));
  if(known.size!==10)throw Error("invalid original manifest");
  if(!Array.isArray(manifest.files)||manifest.files.length!==158||
      new Set(manifest.files.map(f=>f.path)).size!==158||
      manifest.files.some(f=>!/^Subject\d+\/Subject\d+_[\d_]+_whole\.csv$/.test(f.path)||
        !/^[a-f0-9]{40}$/.test(f.sha)||!Number.isSafeInteger(f.size)||f.size<=0))
    throw Error("invalid source manifest");
  const subjects=[...new Set(manifest.files.map(f=>subject(f.path)))].sort();
  if(subjects.length!==35||[...known].some(s=>!subjects.includes(s)))throw Error("unexpected subject census");
  for(const [path,sha] of entries)if(!manifest.files.some(f=>f.path===path&&f.sha===sha))throw Error("original source mismatch");
  const fresh=subjects.filter(s=>!known.has(s));
  const chosen=allUnseen?fresh:fresh.slice(0,10);
  return chosen.flatMap(s=>{
    const files=manifest.files.filter(f=>subject(f.path)===s).sort((a,b)=>a.path<b.path?-1:a.path>b.path?1:0);
    return (allUnseen?files:files.slice(0,1)).map(f=>({...f,id:11+fresh.indexOf(s)}));
  });
}
function main(){
  const root=process.argv[2],flag=process.argv[3];
  if(!root||(flag!==undefined&&flag!=="--all-unseen")||process.argv.length>4)
    throw Error("usage: node tools/benchmark_activity_gym_fresh.cjs DATA_ROOT [--all-unseen]");
  const selected=selectFresh(manifest,entries,flag==="--all-unseen");
  function load(name,sha,id){
    const raw=fs.readFileSync(path.join(root,name));
    const got=crypto.createHash("sha1").update("blob "+raw.length+"\0").update(raw).digest("hex");
    if(got!==sha)throw Error("source blob mismatch: "+name);
    return parseSession(raw.toString("utf8"),id);
  }
  const original=entries.map(([name,sha],i)=>load(name,sha,i+1));
  const fresh=selected.map(f=>load(f.path,f.sha,f.id));
  const stats=fresh.reduce((a,s)=>{for(const k in s.stats)a[k]=(a[k]||0)+s.stats[k];a.windows=(a.windows||0)+s.windows.length;a.sets=(a.sets||0)+s.truth.length;return a;},{});
  const result=pilot(original,fresh);
  process.stdout.write(JSON.stringify({sourceHashesVerified:original.length+fresh.length,stats,
    originalPolicy:result.setDecoderV13.selected.policy,trainingSteps:result.steps,result:result.freshResult},null,2)+"\n");
}
module.exports={selectFresh};
if(require.main===module)main();
