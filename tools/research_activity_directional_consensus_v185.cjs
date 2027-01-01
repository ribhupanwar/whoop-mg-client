"use strict";
// V183-V185: set-only research. Mean acceleration is a reference vector, NOT gravity.
const mean=a=>a.reduce((s,x)=>s+x,0)/a.length;
const dot=(a,b)=>a.reduce((s,x,i)=>s+x*b[i],0);
const norm=a=>Math.hypot(...a);
const sub=(a,b)=>a.map((x,i)=>x-b[i]);
const cross=(a,b)=>[a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
function directional(seq){
  if(seq===null||seq===undefined)return null;
  if(!Array.isArray(seq)||seq.length!==16||seq.some(r=>!Array.isArray(r)||r.length!==6||r.some(x=>!Number.isFinite(x))))throw Error("invalid cycle descriptor");
  const a=seq.map(r=>r.slice(0,3)),w=seq.map(r=>r.slice(3).map(x=>x/180));
  const m=[0,1,2].map(j=>mean(a.map(r=>r[j]))),n=norm(m);
  if(n<0.15)return null; // exploratory missing-reference threshold; not a stationary qualification
  const u=m.map(x=>x/n),c=a.map(x=>sub(x,m));
  return w.map((x,i)=>{
    const j=(i+4)%16,k=(i+1)%16,ap=dot(c[i],u),wp=dot(x,u);
    return [ap,norm(sub(c[i],u.map(z=>z*ap))),wp,norm(sub(x,u.map(z=>z*wp))),
      dot(c[i],x),dot(x,w[j]),dot(x,w[k]),dot(c[i],c[j]),dot(u,cross(x,w[j])),
      dot(u,cross(c[i],c[j]))];
  });
}
function compare(groups,phaseDistance,gate,rankSensor,modelId){
  const {train,cal,dev}=groups,cohorts=[train,cal,dev];
  if(cohorts.some(g=>!Array.isArray(g)||!g.length||g.some(r=>!Number.isSafeInteger(r.subject)||r.subject<1||typeof r.label!=="string"||!r.label)))throw Error("invalid cohort");
  const p=cohorts.map(g=>new Set(g.map(r=>r.subject)));
  if(p.some((x,i)=>p.slice(i+1).some(y=>[...x].some(z=>y.has(z)))))throw Error("participant leakage");
  const labels=[...new Set(train.map(r=>r.label))].sort();
  if(labels.length<3||[...cal,...dev].some(r=>!labels.includes(r.label)))throw Error("fixed vocabulary required");
  const arms=[];
  for(const held of [null,...labels]){
    const ls=labels.filter(x=>x!==held),bank=train.filter(r=>ls.includes(r.label));
    const models=["sensor","directional"].map(mode=>{
      const transform=r=>mode==="sensor"?r:{...r,sensor:directional(r.sensor)};
      const b=bank.map(transform),rank=rankSensor(b,phaseDistance),model=modelId(held,mode,b);
      const score=rs=>rs.map((r,i)=>{const x=rank(transform(r));return {model,person:String(r.subject),id:String(i),truth:r.label,candidate:x?.label??null,d:x?.d??null,margin:x?.margin??null};});
      const cr=score(cal),dr=score(dev),lock=gate.calibrate({model,labels:ls,trainPeople:[...new Set(b.map(r=>String(r.subject)))],rows:cr});
      return {mode,cal:cr.map(r=>gate.accepted(r,lock)),dev:dr.map(r=>gate.accepted(r,lock)),forced:dr.map(r=>r.candidate),gates:lock.gates};
    });
    const both=(a,b)=>a.map((x,i)=>x!==null&&x===b[i]?x:null);
    const choices=[...models,{mode:"consensus",cal:both(models[0].cal,models[1].cal),dev:both(models[0].dev,models[1].dev),forced:null}];
    function summary(rows,pred){
      const confusion=Object.create(null);let accepted=0,correct=0,negative=0,negativeAccepted=0;
      for(let i=0;i<rows.length;i++){const truth=rows[i].label,x=pred[i],r=confusion[truth]??(confusion[truth]=Object.create(null)),key=x??"<abstain>";r[key]=(r[key]??0)+1;
        accepted+=+(x!==null);correct+=+(x===truth);negative+=+(truth===held);negativeAccepted+=+(truth===held&&x!==null);}
      return {n:rows.length,accepted,correct,wrong:accepted-correct,coverage:accepted/rows.length,precision:accepted?correct/accepted:null,negative,negativeAccepted,confusion};
    }
    for(const m of choices){const c=summary(cal,m.cal);if(c.wrong)throw Error("calibration false accept");arms.push({held,mode:m.mode,cal:c,dev:summary(dev,m.dev),forcedCorrect:m.forced?m.forced.filter((x,i)=>x===dev[i].label).length:null,gates:m.gates??null});}
  }
  return arms;
}
function selftest(phaseDistance,gate,rankSensor){
  let n=0;const ck=x=>{if(!x)throw Error("assertion "+(n+1));n++};
  const bad=f=>{let t=false;try{f()}catch{t=true}ck(t)};
  const seq=Array.from({length:16},(_,i)=>{const t=i*Math.PI/8;return [.2*Math.sin(t),.1*Math.cos(t),1,30*Math.cos(t),20*Math.sin(t),5*Math.sin(2*t)]});
  const rotation=v=>[v[2],v[0],v[1]],rot=seq.map(r=>[...rotation(r.slice(0,3)),...rotation(r.slice(3))]);
  const x=directional(seq),y=directional(rot);
  ck(x.length===16&&x.every(r=>r.length===10&&r.every(Number.isFinite)));
  ck(x.every((r,i)=>r.every((v,j)=>Math.abs(v-y[i][j])<1e-10)));
  ck(directional(null)===null);ck(directional(Array.from({length:16},()=>[0,0,0,0,0,0]))===null);
  bad(()=>directional([[1,2]]));bad(()=>directional(seq.map((r,i)=>i?r:[NaN,0,1,0,0,0])));
  const flip=directional(seq.map(r=>[...r.slice(0,3),...r.slice(3).map(v=>-v)]));
  ck(x.some((r,i)=>Math.abs(r[2]-flip[i][2])>1e-6));
  const labels=["a","b","c"],row=(label,subject,j)=>({label,subject,sensor:seq.map(r=>[r[0]*(j+1),r[1]*(j+1),1,r[3]*(j+1),r[4]*(j+1),r[5]*(j+1)])});
  const groups={train:labels.flatMap((l,j)=>[1,2,3].map(p=>row(l,p,j))),cal:labels.flatMap((l,j)=>[4,5,6].map(p=>row(l,p,j))),dev:labels.map((l,j)=>row(l,7,j))};
  const ids=(h,m)=>String(1+labels.indexOf(h)+4*(m==="directional"?1:0)).padStart(64,"0");
  const a=compare(groups,phaseDistance,gate,rankSensor,ids);ck(a.length===12);ck(a.every(r=>r.cal.wrong===0));
  for(let i=0;i<a.length;i+=3){ck(a[i+2].dev.accepted<=Math.min(a[i].dev.accepted,a[i+1].dev.accepted));ck(a[i+2].dev.negativeAccepted<=Math.min(a[i].dev.negativeAccepted,a[i+1].dev.negativeAccepted));}
  bad(()=>compare({...groups,dev:[row("a",1,0)]},phaseDistance,gate,rankSensor,ids));
  return n;
}
module.exports={directional,compare,selftest};
if(require.main===module){
  const fs=require("node:fs"),path=require("node:path"),crypto=require("node:crypto");
  const verify=(file,sha)=>{const b=fs.readFileSync(file);if(crypto.createHash("sha1").update("blob "+b.length+"\0").update(b).digest("hex")!==sha)throw Error("blob SHA mismatch: "+path.basename(file));return b.toString("utf8");};
  verify(path.join(__dirname,"benchmark_activity_geometry_dtw_v158.cjs"),"04be890527a2fc1b9f0befbff65b5bcf3a265b76");
  verify(path.join(__dirname,"research_activity_paired_validation_v176.cjs"),"445a709b3801b493d52f1e42844c91cbc45fe5c0");
  verify(path.join(__dirname,"research_activity_open_set_v182.cjs"),"b81ab836b1e336b6f9f7fdccfd247017dff1ef5c");
  const v158=require("./benchmark_activity_geometry_dtw_v158.cjs"),v176=require("./research_activity_paired_validation_v176.cjs"),v182=require("./research_activity_open_set_v182.cjs");
  const checks=selftest(v158.phaseDistance,v176,v182.rankSensor);
  if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks}));
  else if(process.argv.length===3){const root=process.argv[2],m=verify(path.join(root,"recordings.csv"),"bc7179fcec292eb46aadf4d3988e07eaaa6667f8"),s=verify(path.join(root,"samples.csv"),"68ef6b4aa2d482b1c8e6d4b3cdd73fed7a5dc8d7"),p=v158.parse(m,s);
    const id=(held,mode,bank)=>crypto.createHash("sha256").update(JSON.stringify({domain:"V185",held,mode,bank})).digest("hex");
    console.log(JSON.stringify({checks,rows:p.rows,records:p.records,excluded:p.excluded,arms:compare(p.groups,v158.phaseDistance,v176,v182.rankSensor,id)},null,2));
  }else throw Error("usage: node script.cjs DATA_ROOT | --selftest");
}
