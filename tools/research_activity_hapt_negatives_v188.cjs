"use strict";
// V188 research-only cross-device negative exposure. No positive strength labels in HAPT.
const HZ=50,WINDOW=600,MODES=["sensor","directional","consensus"];
function matrix(text,width){
  if(typeof text!=="string"||!text.trim())throw Error("empty matrix");
  return text.trim().split(/\r?\n/).map(line=>{const x=line.trim().split(/\s+/).map(Number);if(x.length!==width||x.some(v=>!Number.isFinite(v)))throw Error("invalid matrix row");return x;});
}
function makeSession(exp,person,accText,gyroText,labelsText){
  if(!Number.isSafeInteger(exp)||!Number.isSafeInteger(person)||exp<1||person<1)throw Error("invalid identity");
  const a=matrix(accText,3),g=matrix(gyroText,3);if(a.length!==g.length)throw Error("unpaired sensor rows");
  const ranges=matrix(labelsText,5).filter(r=>r[0]===exp);
  if(!ranges.length||ranges.some(r=>r[1]!==person||r.some(v=>!Number.isSafeInteger(v))||r[2]<1||r[2]>12||r[3]<0||r[4]<r[3]||r[4]>a.length))throw Error("invalid label ranges");
  ranges.sort((a,b)=>a[3]-b[3]);if(ranges.some((r,i)=>i>0&&r[3]<=ranges[i-1][4]))throw Error("overlap");
  return {exp,person,rows:a.map((r,i)=>[...r,...g[i].map(x=>x*180/Math.PI)]),ranges};
}
function frozenScorer(groups,v158,v176,v182,v185,idFor){
  const {train,cal}=groups,people=[...new Set(train.map(r=>String(r.subject)))],labels=[...new Set(train.map(r=>r.label))].sort();
  const transform=(r,mode)=>mode==="sensor"?r:{...r,sensor:v185.directional(r.sensor)};
  const models=MODES.slice(0,2).map(mode=>{
    const b=train.map(r=>transform(r,mode)),rank=v182.rankSensor(b,v158.phaseDistance),model=idFor(mode,b);
    const score=(r,person,id)=>{const x=rank(transform(r,mode));return {model,person,id,truth:r.label,candidate:x?.label??null,d:x?.d??null,margin:x?.margin??null};};
    const cr=cal.map((r,i)=>score(r,String(r.subject),String(i))),lock=v176.calibrate({model,labels,trainPeople:people,rows:cr});
    if(cr.some(r=>{const x=v176.accepted(r,lock);return x!==null&&x!==r.truth;}))throw Error("calibration error");
    return {mode,run:(r,person,id)=>v176.accepted(score(r,person,id),lock)};
  });
  return (rows,person,id)=>{const d=v158.cycle(rows,HZ),r={label:"out-of-vocabulary",...d},s=models[0].run(r,person,id),t=models[1].run(r,person,id);return {sensor:s,directional:t,consensus:s!==null&&s===t?s:null,descriptorAvailable:d.sensor!==null};};
}
function audit(sessions,score){
  if(!Array.isArray(sessions)||!sessions.length||new Set(sessions.map(s=>s.exp)).size!==sessions.length)throw Error("duplicate experiment or empty sessions");
  const result={people:new Set(sessions.map(s=>s.person)).size,sessions:[],samples:0,windows:0,scoredWindows:0,unscoredWindows:0,tailSamples:0,descriptorWindows:0,scoredDescriptorWindows:0,byActivity:{},modes:Object.fromEntries(MODES.map(m=>[m,{accepted:0,unscoredAccepted:0,contiguousAcceptedRuns:0,labels:{}}]))};
  for(const s of sessions){
    const local={exp:s.exp,person:s.person,samples:s.rows.length,scored:0,unscored:0,modes:Object.fromEntries(MODES.map(m=>[m,0]))},last=Object.fromEntries(MODES.map(m=>[m,null]));
    result.samples+=s.rows.length;result.tailSamples+=s.rows.length%WINDOW;
    for(let start=0;start+WINDOW<=s.rows.length;start+=WINDOW){
      // Interior-only guard handles possible zero/one-based inclusive index ambiguity.
      const label=s.ranges.find(r=>start>=r[3]+1&&start+WINDOW-1<=r[4]-1)?.[2]??null;
      const x=score(s.rows.slice(start,start+WINDOW),"HAPT:"+s.person,String(s.exp)+":"+start);
      if(!x||typeof x.descriptorAvailable!=="boolean"||MODES.some(m=>x[m]!==null&&(typeof x[m]!=="string"||!x[m])))throw Error("invalid prediction");
      if(x.consensus!==null&&(x.consensus!==x.sensor||x.consensus!==x.directional))throw Error("invalid consensus");
      result.windows++;result.descriptorWindows+=+x.descriptorAvailable;
      if(label===null){result.unscoredWindows++;local.unscored++;for(const m of MODES){result.modes[m].unscoredAccepted+=+(x[m]!==null);last[m]=null;}continue;}
      result.scoredWindows++;local.scored++;result.scoredDescriptorWindows+=+x.descriptorAvailable;
      const b=result.byActivity[label]??(result.byActivity[label]={windows:0,sensor:0,directional:0,consensus:0});b.windows++;
      for(const m of MODES){const p=x[m],z=result.modes[m];if(p!==null){z.accepted++;b[m]++;local.modes[m]++;z.labels[p]=(z.labels[p]??0)+1;if(last[m]!==p)z.contiguousAcceptedRuns++;}last[m]=p;}
    }
    result.sessions.push(local);
  }
  result.scoredSeconds=result.scoredWindows*WINDOW/HZ;
  for(const m of MODES){const z=result.modes[m];z.acceptedFraction=result.scoredWindows?z.accepted/result.scoredWindows:null;z.acceptedWindowsPerHour=result.scoredSeconds?z.accepted*3600/result.scoredSeconds:null;}
  return result;
}
function selftest(){
  let n=0;const ck=x=>{if(!x)throw Error("assertion "+(n+1));n++};const bad=f=>{let t=false;try{f()}catch{t=true}ck(t)};
  const a=Array(1800).fill("0 0 1").join("\n"),g=Array(1800).fill("0 0 1").join("\n"),labels="1 1 1 0 1300\n1 1 5 1400 1799";
  const s=makeSession(1,1,a,g,labels);ck(s.rows.length===1800&&Math.abs(s.rows[0][5]-180/Math.PI)<1e-10);
  bad(()=>makeSession(1,1,a,"0 0 1",labels));bad(()=>makeSession(1,1,a,g,"1 2 1 0 1300"));
  bad(()=>makeSession(1,1,a,g,"1 1 1 0 1300\n1 1 2 1200 1700"));bad(()=>matrix("1 2 NaN",3));
  const z=audit([s],()=>({sensor:"a",directional:"a",consensus:"a",descriptorAvailable:true}));
  ck(z.windows===3&&z.scoredWindows===1&&z.unscoredWindows===2&&z.scoredSeconds===12);
  ck(z.modes.consensus.accepted===1&&z.modes.consensus.unscoredAccepted===2&&z.modes.consensus.contiguousAcceptedRuns===1);
  bad(()=>audit([s,s],()=>null));bad(()=>audit([s],()=>({sensor:"a",directional:"b",consensus:"a",descriptorAvailable:true})));
  return n;
}
module.exports={matrix,makeSession,frozenScorer,audit,selftest};
if(require.main===module){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const verified=(file,sha)=>{const b=fs.readFileSync(file);if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch: "+path.basename(file));return b.toString("utf8");};
  const deps=[["benchmark_activity_geometry_dtw_v158.cjs","04be890527a2fc1b9f0befbff65b5bcf3a265b76"],["research_activity_paired_validation_v176.cjs","445a709b3801b493d52f1e42844c91cbc45fe5c0"],["research_activity_open_set_v182.cjs","b81ab836b1e336b6f9f7fdccfd247017dff1ef5c"],["research_activity_directional_consensus_v185.cjs","3fc91265766e5ed4059c149662ecff0786acf0e0"]];
  for(const [name,sha] of deps)verified(path.join(__dirname,name),sha);
  const [v158,v176,v182,v185]=deps.map(([name])=>require("./"+name)),checks=selftest();
  if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks}));
  else if(process.argv.length===4){
    const r=process.argv[2],h=process.argv[3],ds=[["recordings.csv","bc7179fcec292eb46aadf4d3988e07eaaa6667f8"],["samples.csv","68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"]],hs=[["labels.txt","ee1a0e50d7fe7c776ae6eb86d0eaa724e8d978ce"],["acc_exp01_user01.txt","73bffe4722fb0347b91a654b91e384ed49852f53"],["gyro_exp01_user01.txt","3c9312cf598cd999dca75ce8632b2fd734c35d7d"],["acc_exp03_user02.txt","b1f865043bb16addd71cbdb11ffc8d8870174934"],["gyro_exp03_user02.txt","a8ca90208fa015a92c3eeea409d9201314d3fd62"],["acc_exp05_user03.txt","781d701f10b2c98025ea03710769a4f5f7f3bfc6"],["gyro_exp05_user03.txt","4049db564031cf6034586cd3d3ad32292c22ba7a"]];
    const [meta,samples]=ds.map(([n,s])=>verified(path.join(r,n),s)),[labels,...raw]=hs.map(([n,s])=>verified(path.join(h,n),s));
    const p=v158.parse(meta,samples),scorer=frozenScorer(p.groups,v158,v176,v182,v185,(mode,bank)=>crypto.createHash("sha256").update(JSON.stringify({domain:"V188",mode,bank})).digest("hex"));
    console.log(JSON.stringify({checks,...audit([1,3,5].map((e,i)=>makeSession(e,i+1,raw[2*i],raw[2*i+1],labels)),scorer)},null,2));
  }else throw Error("usage: node script.cjs RECOFIT_ROOT HAPT_RAW_ROOT | --selftest");
}
