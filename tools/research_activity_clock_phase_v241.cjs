"use strict";
// Research-only. Sample order is preserved; packet/receipt timestamp is not an established sensor clock.
// Oracle set boundaries; no ground-truth count influences phaseCount.
function inspect(raw){
 const rows=[];let equal=0,equalDifferent=0,equalSame=0,short=0,long=0,maxGap=0,burst=1,maxBurst=1,reversals=0;
 for(const l of raw.trimEnd().split(/\r?\n/)){
  const p=l.split(","),t=Number(p[1]),v=p.slice(2).map(Number);
  if(p.length!==5||p[0]!=="1"||p.some(x=>!x.trim())||!Number.isSafeInteger(t)||t<0||v.some(x=>!Number.isFinite(x)))throw Error("invalid row");
  if(rows.length){const a=rows.at(-1),d=t-a.t;if(d<0)reversals++;
   if(d===0){equal++;burst++;if(v.every((x,i)=>x===a.v[i]))equalSame++;else equalDifferent++;}
   else {burst=1;if(d>0&&d<=2)short++;if(d>20)long++;maxGap=Math.max(maxGap,d);}
   maxBurst=Math.max(maxBurst,burst);
  }rows.push({t,v});
 }
 if(rows.length<2)throw Error("short recording");
 return {rows,clock:{samples:rows.length,equal,equalDifferent,equalSame,positiveAtMost2ms:short,positiveAbove20ms:long,maxGap,maxBurst,reversals,spanMs:rows.at(-1).t-rows[0].t}};
}
function phaseCount(rows){
 if(rows.some((r,i)=>i>0&&(r.t<rows[i-1].t||r.t-rows[i-1].t>1000)))return {count:null,reason:"clock-discontinuity"};
 const b=[];for(let i=0;i+10<=rows.length;i+=10){const x=rows.slice(i,i+10).map(r=>r.v);b.push([0,1,2,3].map(k=>x.reduce((s,v)=>s+(k===3?Math.hypot(...v):v[k]),0)/10))}
 if(b.length<40)return {count:null,reason:"short"};
 const axes=[];
 for(let k=0;k<4;k++){
  const x=b.map(r=>r[k]),s=x.slice().sort((a,b)=>a-b),q=p=>s[Math.floor(p*(s.length-1))],lo=q(.2),hi=q(.8),mid=(lo+hi)/2;
  if(hi-lo<.15)continue;
  const mean=x.reduce((a,b)=>a+b,0)/x.length,z=x.map(v=>v-mean),lags=[];
  for(let p=5;p<=Math.min(80,Math.floor(x.length/3));p++){
   let ab=0,aa=0,bb=0;for(let i=p;i<z.length;i++){ab+=z[i]*z[i-p];aa+=z[i]*z[i];bb+=z[i-p]*z[i-p]}
   lags.push({p,c:ab/Math.sqrt(aa*bb||1)});
  }
  const peaks=lags.filter((r,i)=>i>0&&i+1<lags.length&&r.c>=.5&&r.c>=lags[i-1].c&&r.c>lags[i+1].c);
  if(!peaks.length)continue;
  const best=Math.max(...peaks.map(r=>r.c)),p=peaks.find(r=>r.c>=.9*best);
  function excursions(sign){
   let armed=false,start=null,apex=null,last=null,n=0,ambiguous=false;
   for(let i=0;i<x.length;i++){
    const y=(x[i]-mid)*sign,threshold=(hi-lo)/2;
    if(y<=0){if(start!==null&&apex!==null){
      if(last!==null&&(apex-last<.45*p.p||apex-last>1.8*p.p))ambiguous=true;
      n++;last=apex;
     }armed=true;start=null;apex=null;
    }else if(armed){if(start===null)start=i;if(y>=threshold&&(apex===null||y>(x[apex]-mid)*sign))apex=i;}
   }
   return {n,ambiguous,unfinished:start!==null&&apex!==null};
  }
  const a=excursions(1),c=excursions(-1);
  if(a.ambiguous||c.ambiguous||a.unfinished||c.unfinished||a.n!==c.n||a.n<3)continue;
  axes.push({axis:k,count:a.n,p:p.p,c:p.c});
 }
 axes.sort((a,b)=>b.c-a.c||a.axis-b.axis);
 if(axes.length<2)return {count:null,reason:"insufficient-complete-phase-evidence"};
 const [a,c]=axes;
 if(a.count!==c.count||Math.abs(a.p-c.p)>.2*Math.max(a.p,c.p))return {count:null,reason:"channel-disagreement"};
 return {count:a.count,reason:"complete-phase-consensus"};
}
function selftest(){
 let n=0;const ck=x=>{if(!x)throw Error("test "+n);n++};
 const raw="1,1000,1,2,3\n1,1000,2,2,3\n1,1000,2,2,3\n1,1001,2,3,4\n1,1060,2,4,5";
 const a=inspect(raw);ck(a.clock.equal===2&&a.clock.equalDifferent===1&&a.clock.equalSame===1);ck(a.clock.maxBurst===3&&a.clock.positiveAtMost2ms===1&&a.clock.positiveAbove20ms===1);
 ck(phaseCount(a.rows).count===null);
 const still=Array.from({length:1000},(_,i)=>({t:i*10,v:[0,0,9.8]}));ck(phaseCount(still).count===null);
 ck(phaseCount(still.map((r,i)=>({...r,t:r.t+(i>=500?2000:0)}))).reason==="clock-discontinuity");
 const wave=Array.from({length:1810},(_,i)=>{const k=Math.floor(i/10);return {t:i*10,v:[Math.sin(2*Math.PI*k/20),2*Math.sin(2*Math.PI*k/20),9.8]}});
 const w=phaseCount(wave);ck(w.count===null||Math.abs(w.count-9)<=1);
 return n;
}
function main(){
 const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto"),base=require("./benchmark_activity_gym_reps.cjs"),prior=require("./benchmark_activity_gym_reps_v17.cjs");
 const root=process.argv[2];if(root==="--selftest"){console.log(JSON.stringify({checks:selftest()}));return;}
 if(!root||process.argv.length!==3)throw Error("usage: node script.cjs DATA_ROOT | --selftest");
 const plan=prior.validateManifest(require("./activity_gym_ulift_rep_dev_manifest.json")).filter(s=>s.id>=16&&s.id<=20);if(plan.length!==15)throw Error("cohort");
 const load=(name,sha)=>{const b=fs.readFileSync(path.join(root,name));if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob mismatch "+name);return b.toString("utf8");};
 const rows=plan.map(s=>{const q=inspect(load(s.csv,s.csvSha));return {id:s.id,label:s.label,actual:base.parseInfo(load(s.info,s.infoSha),s.csv.split("/")[0],s.label),...q.clock,...phaseCount(q.rows)};});
 const scored=rows.filter(r=>r.count!==null);
 console.log(JSON.stringify({scope:"oracle boundaries, development diagnostic only; no model promotion",checks:selftest(),verifiedBlobs:30,rows,summary:{eligible:rows.length,scored:scored.length,exact:scored.filter(r=>r.count===r.actual).length,mae:scored.length?scored.reduce((s,r)=>s+Math.abs(r.count-r.actual),0)/scored.length:null}},null,2));
}
module.exports={inspect,phaseCount,selftest};
if(require.main===module)main();
