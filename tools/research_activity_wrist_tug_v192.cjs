"use strict";
// V192: independent wrist TUG negative exposure only. Raw duplicate timestamps averaged; no labels in model.
const N=1200,allowed=new Set(["SEATED","STANDING_UP","WALKING","TURNING","SITTING_DOWN"]);
function parse(text){
 const lines=text.trimEnd().split(/\r?\n/);if(lines.shift()!=="x_acc,y_acc,z_acc,x_gyro,y_gyro,z_gyro,timestamp,label")throw Error("header");
 const rows=[];let dup=0,prev=-Infinity;
 for(const l of lines){
  const p=l.split(","),t=Number(p[6]),v=p.slice(0,6).map(Number);
  if(p.length!==8||p.slice(0,7).some(x=>!x.trim())||!Number.isSafeInteger(t)||t<prev||v.some(x=>!Number.isFinite(x))||!allowed.has(p[7]))throw Error("raw row");
  if(t===prev){const last=rows.at(-1);last.n++;last.sum=last.sum.map((x,j)=>x+v[j]);dup++;}
  else rows.push({t,sum:v,n:1});prev=t;
 }
 return {raw:lines.length,dup,rows:rows.map(r=>({t:r.t,v:r.sum.map(x=>x/r.n)}))};
}
function grid(rows,scale,gap){
 if(rows.length<2||![1,180/Math.PI].includes(scale)||![30,60].includes(gap))throw Error("grid inputs");
 const start=rows[0].t,end=rows.at(-1).t;if(end-start>3600000)throw Error("duration");
 let j=0;const out=[];
 for(let t=start;t<=end;t+=10){
  while(j+1<rows.length&&rows[j+1].t<t)j++;
  const a=rows[j],b=rows[j+1];
  const v=t===a.t?a.v:b&&t===b.t?b.v:!b||b.t-a.t>gap?null:a.v.map((x,k)=>x+(b.v[k]-x)*(t-a.t)/(b.t-a.t));
  out.push(v&&v.map((x,k)=>k<3?x/9.80665:x*scale));
 }
 return out;
}
function evaluate(sessions,score){
 const result={people:sessions.length,rawRows:sessions.reduce((s,r)=>s+r.raw,0),duplicateRows:sessions.reduce((s,r)=>s+r.dup,0),rawSpanSeconds:sessions.reduce((s,r)=>s+(r.rows.at(-1).t-r.rows[0].t)/1000,0),arms:[]};
 for(const scale of [1,180/Math.PI])for(const gap of [30,60]){
  const a={scale,gap,windows:0,qualified:0,gapWindows:0,tailSamples:0,descriptor:0,motion:0,weighted:0,consensus:0};
  for(const s of sessions){
   const g=grid(s.rows,scale,gap);a.tailSamples+=g.length%N;
   for(let i=0;i+N<=g.length;i+=N){a.windows++;const w=g.slice(i,i+N);if(w.some(v=>v===null)){a.gapWindows++;continue}
    a.qualified++;const p=score(w,s.person,String(i));a.descriptor+=+p.descriptor;for(const m of ["motion","weighted","consensus"])a[m]+=+(p[m]!==null);
   }
  }
  a.seconds=a.qualified*12;result.arms.push(a);
 }
 return result;
}
function scorer(groups,v158,v176,v182,v185,v191,id){
 const models=["motion","weighted"].map(m=>v191.lockModel(groups.train,groups.cal,null,m,v158,v176,v182,v185,id));
 return (rows,person,key)=>{const d=v158.cycle(rows,100),r={label:"non-strength",...d},a=models.map(m=>v176.accepted(m.score(r,person,key),m.lock));return {motion:a[0],weighted:a[1],consensus:a[0]!==null&&a[0]===a[1]?a[0]:null,descriptor:d.sensor!==null};};
}
function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("check "+(n+1));n++},bad=f=>{let t=false;try{f()}catch{t=true}ck(t)};
 const h="x_acc,y_acc,z_acc,x_gyro,y_gyro,z_gyro,timestamp,label\n";
 const a=parse(h+"0,0,9.80665,1,0,0,100,SEATED\n0,0,9.80665,3,0,0,100,SEATED\n0,0,9.80665,2,0,0,120,WALKING");
 ck(a.raw===3&&a.dup===1&&a.rows.length===2);ck(a.rows[0].v[3]===2);ck(grid(a.rows,1,30).length===3);ck(grid(a.rows,1,30)[1][2]===1);
 ck(Math.abs(grid(a.rows,180/Math.PI,30)[0][3]-360/Math.PI)<1e-10);
 const r=[a.rows[0],{...a.rows[1],t:150}];ck(grid(r,1,30)[1]===null);ck(grid(r,1,60)[1]!==null);
 bad(()=>parse(h+"0,0,1,1,0,0,100,UNKNOWN"));bad(()=>parse(h+"0,0,1,1,0,0,100,SEATED\n0,0,1,1,0,0,90,WALKING"));
 const s={person:"TUG:test",raw:1200,dup:0,rows:Array.from({length:1200},(_,i)=>({t:i*10,v:[0,0,9.80665,0,0,0]}))};
 const z=evaluate([s],()=>({motion:null,weighted:"x",consensus:null,descriptor:true}));ck(z.arms.every(a=>a.qualified===1&&a.weighted===1&&a.seconds===12));return n;
}
module.exports={parse,grid,evaluate,scorer,selftest};
if(require.main===module){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
 const read=(f,s)=>{const b=fs.readFileSync(f);if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==s)throw Error("blob mismatch "+f);return b.toString("utf8")};
 const deps=[["benchmark_activity_geometry_dtw_v158.cjs","04be890527a2fc1b9f0befbff65b5bcf3a265b76"],["research_activity_paired_validation_v176.cjs","445a709b3801b493d52f1e42844c91cbc45fe5c0"],["research_activity_open_set_v182.cjs","b81ab836b1e336b6f9f7fdccfd247017dff1ef5c"],["research_activity_directional_consensus_v185.cjs","3fc91265766e5ed4059c149662ecff0786acf0e0"],["research_activity_hapt_negatives_v188.cjs","ec90725968786051604fcfb1eb439e0841f1876e"],["research_activity_hard_negatives_v191.cjs","928a50da6f2255657e262e1f18991518931b4ca1"]];for(const [n,s] of deps)read(path.join(__dirname,n),s);
 const [v158,v176,v182,v185,,v191]=deps.map(([n])=>require("./"+n)),checks=selftest();
 if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks}));
 else if(process.argv.length===4){
  const r=process.argv[2],t=process.argv[3],p=v158.parse(read(path.join(r,"recordings.csv"),"bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),read(path.join(r,"samples.csv"),"68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"));
  const pins=[["s01/s01_01_sw.csv","9a6708bb7fe5c7ebf7ac71ae98ab4468e223c3b7"],["s02/s02_01_sw.csv","2a3bfd9efe3c46c773b052c85f1b56a250e5dea7"],["s03/s03_01_sw.csv","5f17d3d1a40202686537de7a05514d86831e394b"],["s04/s04_01_sw.csv","fe4e01fac41cf5762ced86ffbf62d01a6252cae2"],["s05/s05_01_sw.csv","3f0fbe631a3b154ae5005107f806447a9d9935e1"],["s06/s06_01_sw.csv","6ec27b6e04519538fbad78a0fd0b41d630a7a2d7"],["s07/s07_01_sw.csv","c4aa1f2bc8df9679b3084b42e0671fc951e8282e"],["s08/s08_01_sw.csv","edb232f9409908e8483f26c84593436e2fcd712f"],["s09/s09_01_sw.csv","6faee5dc0e09663646def59fa6259197a6588378"],["s10/s10_01_sw.csv","460946590fb54d06090c5a98d93a161c1ac90448"]],ss=pins.map(([n,s],i)=>({person:"TUG:"+String(i+1),...parse(read(path.join(t,n),s))}));
  const id=(held,mode,bank,weights,limits)=>crypto.createHash("sha256").update(JSON.stringify({domain:"V191",held,mode,bank,weights,limits})).digest("hex");
  console.log(JSON.stringify({checks,...evaluate(ss,scorer(p.groups,v158,v176,v182,v185,v191,id))},null,2));
 }else throw Error("usage: node script.cjs RECOFIT_ROOT TUG_DATA_ROOT | --selftest");
}
