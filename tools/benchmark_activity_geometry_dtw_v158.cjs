"use strict";
// V153-V157 isolated research. No production imports, inference activation or persistence.
function mean(a){return a.reduce((s,v)=>s+v,0)/a.length}

function sd(a){const m=mean(a);return Math.sqrt(mean(a.map(v=>(v-m)**2)))}

function norm(a){return Math.hypot(...a)}

function dot(a,b){return a.reduce((s,v,i)=>s+v*b[i],0)}

function unit(a){const n=norm(a);if(!(n>1e-9))throw Error("invalid gravity");return a.map(x=>x/n)}

function cross(a,b){return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]]}

function gravity(rows,hz){
  // Experimental estimate. Stationary prefix is required for initialization.
  const warm=rows.slice(0,Math.ceil(.4*hz));
  if(warm.length<.4*hz||warm.some(r=>Math.abs(norm(r.slice(0,3))-1)>.05||norm(r.slice(3))>5))return null;
  let g=unit([0,1,2].map(j=>mean(warm.map(r=>r[j]))));
  if(warm.some(r=>dot(unit(r.slice(0,3)),g)<.995))return null;
  let corrections=0;
  const series=rows.map(r=>{
    const a=r.slice(0,3),w=r.slice(3),speed=norm(w);
    if(speed>1e-9){const axis=unit(w),t=speed*Math.PI/180/hz,c=Math.cos(t),s=Math.sin(t),p=dot(axis,g),v=cross(axis,g);g=unit(g.map((x,j)=>c*x-s*v[j]+(1-c)*p*axis[j]));}
    if(Math.abs(norm(a)-1)<=.05&&speed<=20&&dot(unit(a),g)>=Math.cos(Math.PI/6)){const m=unit(a),alpha=1-Math.pow(.98,100/hz);g=unit(g.map((v,j)=>(1-alpha)*v+alpha*m[j]));corrections++}
    const linear=a.map((v,j)=>v-g[j]),av=dot(linear,g),wv=dot(w,g);
    return [av,norm(linear.map((v,j)=>v-av*g[j])),wv,norm(w.map((v,j)=>v-wv*g[j]))];
  });
  return {series,corrections}; // acceleration projections are not displacement or joint angle.
}

function cycle(rows,hz){
  if(![50,100].includes(hz)||!Array.isArray(rows)||rows.length<5*hz||rows.some(r=>!Array.isArray(r)||r.length!==6||r.some(x=>!Number.isFinite(x))))throw Error("invalid IMU rows/rate");
  const bin=hz/10,down=r=>{const out=[];for(let i=0;i+bin<=r.length;i+=bin){const w=r.slice(i,i+bin);out.push(Array.from({length:r[0].length},(_,j)=>mean(w.map(a=>a[j]))));}return out};
  const x=down(rows),g=gravity(rows,hz),geo=g?down(g.series):null;
  const ch=Array.from({length:8},(_,j)=>x.map(r=>j<6?r[j]:norm(r.slice(j===6?0:3,j===6?3:6))));
  const z=ch.map(a=>{const m=mean(a),s=sd(a);return s>1e-8?a.map(v=>(v-m)/s):null});
  const scores=[];
  for(let lag=8;lag<=Math.min(70,Math.floor(x.length/4));lag++){
    const cs=z.filter(Boolean).map(a=>{let ab=0,aa=0,bb=0;for(let i=lag;i<a.length;i++){ab+=a[i]*a[i-lag];aa+=a[i]*a[i];bb+=a[i-lag]*a[i-lag]}return aa*bb>1e-12?ab/Math.sqrt(aa*bb):0});
    scores.push({lag,s:cs.length?mean(cs):0});
  }
  const peaks=scores.filter((p,i)=>i>0&&i+1<scores.length&&p.s>=.25&&p.s>=scores[i-1].s&&p.s>scores[i+1].s);
  if(!peaks.length)return {sensor:null,geometry:null,cycleCount:null,gravityQualified:!!g};
  const best=Math.max(...peaks.map(p=>p.s)),lag=peaks.find(p=>p.s>=best*.9).lag;
  const axes=z.slice(0,3).map((a,j)=>({j,s:a?mean(a.slice(lag).map((v,i)=>v*a[i])):-Infinity})).sort((a,b)=>b.s-a.s||a.j-b.j);
  if(!Number.isFinite(axes[0].s))return {sensor:null,geometry:null,cycleCount:null,gravityQualified:!!g};
  const a=z[axes[0].j].slice(0,lag),start=a.indexOf(Math.max(...a)),starts=[];
  for(let i=start;i+lag<=x.length;i+=lag)starts.push(i);
  if(starts.length<3)return {sensor:null,geometry:null,cycleCount:null,gravityQualified:!!g};
  function template(data){return Array.from({length:16},(_,k)=>{const t=k*lag/16,j=Math.floor(t),f=t-j;return Array.from({length:data[0].length},(_,c)=>mean(starts.map(s=>data[s+j][c]*(1-f)+data[s+((j+1)%lag)][c]*f)));});}
  return {sensor:template(x),geometry:geo?template(geo):null,cycleCount:starts.length,periodSeconds:lag/10,gravityQualified:!!g,gravityCorrections:g?.corrections??0};
}

function dtw(a,b,band=3){
  if(!a.length||!b.length||Math.abs(a.length-b.length)>band||!a[0].length||[...a,...b].some(r=>r.length!==a[0].length||r.some(x=>!Number.isFinite(x))))throw Error("invalid DTW inputs");
  let prev=Array(b.length+1).fill(Infinity);prev[0]=0;
  for(let i=1;i<=a.length;i++){const cur=Array(b.length+1).fill(Infinity);for(let j=Math.max(1,i-band);j<=Math.min(b.length,i+band);j++){
    let d=0;for(let k=0;k<a[0].length;k++)d+=(a[i-1][k]-b[j-1][k])**2;
    cur[j]=d/a[0].length+Math.min(prev[j-1],prev[j],cur[j-1]);
  }prev=cur}
  return prev[b.length]/(a.length+b.length);
}

function phaseDistance(a,b){let best=Infinity;for(let k=0;k<b.length;k+=2){const r=b.slice(k).concat(b.slice(0,k));best=Math.min(best,dtw(a,r,3))}return best}

function parse(meta,samples){
  const labels=["Chest Press (rack)","Squat Rack Shoulder Press","Lateral Raise"],ids=new Map(),reverse=new Map(),records=new Map();
  const lines=meta.trimEnd().split(/\r?\n/);if(lines.shift()!=="record_uid,activity_name,subject_row_index,subject_id,recording_id,activity_reps,incomplete_data,master_sample_rows")throw Error("metadata header");
  for(const l of lines){const p=l.split(","),[id,label,sub,sid,rec,reps,inc,n]=p;
    if(p.length!==8||!id||!sid||!rec||records.has(id)||!labels.includes(label)||![sub,reps,inc,n].every(x=>/^\d+$/.test(x)&&Number.isSafeInteger(+x))||+sub<1||+n<1||![0,1].includes(+inc))throw Error("metadata row");
    if((ids.has(+sub)&&ids.get(+sub)!==sid)||(reverse.has(sid)&&reverse.get(sid)!==+sub))throw Error("identity mapping");
    ids.set(+sub,sid);reverse.set(sid,+sub);records.set(id,{label,subject:+sub,reps:+reps,inc:+inc,n:+n,rows:[],last:null,bad:false});
  }
  const ls=samples.trimEnd().split(/\r?\n/);if(ls.shift()!=="record_uid,activity_name,sample_index,time_s,accel_x_g,accel_y_g,accel_z_g,gyro_x_dps,gyro_y_dps,gyro_z_dps")throw Error("samples header");
  let rows=0;for(const line of ls){const p=line.split(","),[id,label,i,t,...v]=p,r=records.get(id);if(!r)throw Error("unknown record");
    const x=v.map(Number),ts=Number(t);
    if(p.length!==10||!t.trim()||v.some(s=>!s.trim())||x.some(a=>!Number.isFinite(a))||!Number.isFinite(ts)||!/^\d+$/.test(i)||+i!==r.rows.length+1||label!==r.label||(r.last!==null&&(ts-r.last<.015||ts-r.last>.025)))r.bad=true;
    r.last=ts;r.rows.push(x);rows++;
  }
  const groups={train:[],cal:[],dev:[]},excluded={metadata:0,integrity:0};
  for(const r of records.values()){if(r.inc||r.reps<5){excluded.metadata++;continue}if(r.bad||r.rows.length!==r.n||r.n<250){excluded.integrity++;continue}
    const d=cycle(r.rows,50);groups[r.subject%5===0?"dev":r.subject%5===1?"cal":"train"].push({label:r.label,subject:r.subject,reps:r.reps,...d});
  }return {rows,records:records.size,excluded,groups};
}

function ranker(train,mode){
  const bank=train.filter(r=>r[mode]),labels=[...new Set(train.map(r=>r.label))].sort();
  if(labels.length<2||!bank.length||labels.some(l=>new Set(bank.filter(r=>r.label===l).map(r=>r.subject)).size<3))throw Error("fewer than three training participants per class");
  const width=bank[0][mode][0].length;
  const c=Array.from({length:width},(_,j)=>mean(bank.map(r=>mean(r[mode].map(x=>x[j])))));
  const s=c.map((m,j)=>Math.max(1e-6,Math.sqrt(mean(bank.map(r=>mean(r[mode].map(x=>(x[j]-m)**2)))))));
  const z=r=>r[mode].map(x=>x.map((v,j)=>(v-c[j])/s[j]));
  const templates=bank.map(r=>({subject:r.subject,label:r.label,seq:z(r)}));
  return r=>{if(!r[mode])return null;const v=z(r);const scores=labels.map(label=>{
    const people=new Map();for(const b of templates)if(b.label===label){const d=phaseDistance(v,b.seq);people.set(b.subject,Math.min(people.get(b.subject)??Infinity,d))}
    return {label,d:mean([...people.values()].sort((a,b)=>a-b).slice(0,3))};
  }).sort((a,b)=>a.d-b.d||a.label.localeCompare(b.label));return {...scores[0],margin:(scores[1].d-scores[0].d)/Math.max(1e-12,scores[1].d)}};
}

function calibrate(rank,cal){
  const rows=cal.map(r=>({r,p:rank(r)})).filter(x=>x.p),gates={};
  for(const label of new Set(rows.map(x=>x.p.label))){
    const good=rows.filter(x=>x.p.label===label&&x.r.label===label&&x.p.margin>0),bad=rows.filter(x=>x.p.label===label&&x.r.label!==label);
    let best=null;for(const d of [...new Set(good.map(x=>x.p.d))].sort((a,b)=>a-b)){
      const bound=Math.max(0,...bad.filter(x=>x.p.d<=d).map(x=>x.p.margin));
      const a=good.filter(x=>x.p.d<=d&&x.p.margin>bound),people=new Set(a.map(x=>x.r.subject)).size;
      if(a.length>=3&&people>=2&&(!best||a.length>best.support||(a.length===best.support&&people>best.people)))best={d,margin:Math.min(...a.map(x=>x.p.margin)),support:a.length,people};
    }if(best)gates[label]=best;
  }
  const accept=p=>!!p&&!!gates[p.label]&&p.d<=gates[p.label].d&&p.margin>=gates[p.label].margin&&p.margin>0;
  if(rows.some(x=>accept(x.p)&&x.p.label!==x.r.label))throw Error("calibration wrong accept");
  return {accept,gates};
}

function evaluate(groups){
  const {train,cal,dev}=groups,people=[train,cal,dev].map(g=>new Set(g.map(r=>r.subject)));
  if(people.some((a,i)=>!a.size||people.slice(i+1).some(b=>[...a].some(x=>b.has(x)))))throw Error("participant leakage or empty cohort");
  const result={};for(const mode of ["sensor","geometry"]){let rank;try{rank=ranker(train,mode)}catch(e){result[mode]={blocked:e.message};continue}const gate=calibrate(rank,cal);
    const score=rs=>{const s={n:rs.length,available:0,forcedCorrect:0,accepted:0,correctAccepted:0,wrongAccepted:0,confusion:{},perClass:{}};for(const r of rs){
      const p=rank(r),a=gate.accept(p),correct=p?.label===r.label,k=p?.label??"unavailable",c=s.perClass[r.label]??={n:0,available:0,forcedCorrect:0,accepted:0,correctAccepted:0};
      c.n++;c.available+=+!!p;c.forcedCorrect+=+correct;c.accepted+=+a;c.correctAccepted+=+(a&&correct);
      s.available+=+!!p;s.forcedCorrect+=+correct;s.accepted+=+a;s.correctAccepted+=+(a&&correct);s.wrongAccepted+=+(a&&!correct);
      const row=s.confusion[r.label]??={};row[k]=(row[k]??0)+1;
    }return s};
    result[mode]={cal:score(cal),dev:score(dev),gates:gate.gates};
  }return result;
}

function replay(meta,samples){const p=parse(meta,samples);return {rows:p.rows,records:p.records,excluded:p.excluded,cohorts:Object.fromEntries(Object.entries(p.groups).map(([k,g])=>[k,{sets:g.length,people:new Set(g.map(r=>r.subject)).size,sensor:g.filter(r=>r.sensor).length,geometry:g.filter(r=>r.geometry).length,stationaryPrefix:g.filter(r=>r.gravityQualified).length}])),results:evaluate(p.groups),devPseudoCycles:{available:p.groups.dev.filter(r=>r.cycleCount!==null).length,absoluteErrorSum:p.groups.dev.filter(r=>r.cycleCount!==null).reduce((s,r)=>s+Math.abs(r.cycleCount-r.reps),0),exact:p.groups.dev.filter(r=>r.cycleCount===r.reps).length}}}

function continuousEvidence(windows){
  // Consumes causal, independently scored 2 s windows, not ground-truth activity labels.
  // Unknown evidence does not bridge an event. No persistence, no production thresholds.
  const events=[];let active=null,candidate=null,prior=null;
  const close=()=>{if(active)events.push(active);active=null;candidate=null};
  for(const w of windows){
    if(!w||typeof w.source!=="string"||!w.source||typeof w.session!=="string"||!w.session||!Number.isSafeInteger(w.start)||!Number.isSafeInteger(w.end)||w.end-w.start!==2000||!["workout","rest","other","unknown"].includes(w.kind)||typeof w.qualified!=="boolean")throw Error("invalid scored window");
    if(prior&&w.source===prior.source&&w.session===prior.session&&w.start<prior.end)throw Error("overlap or reversed window");
    if(prior&&(w.source!==prior.source||w.session!==prior.session||w.start!==prior.end))close();
    if(!w.qualified||w.kind==="unknown"||w.kind==="other"||w.kind==="rest")close();
    else if(active)active.end=w.end;
    else if(candidate){active={source:w.source,session:w.session,start:candidate.start,end:w.end,confirmedAt:w.end};candidate=null}
    else candidate=w;
    prior=w;
  }close();return events;
}

function repMatch(predicted,truth,toleranceMs){
  if(!Number.isFinite(toleranceMs)||toleranceMs<0||predicted.length>500||truth.length>500||[predicted,truth].some(a=>!Array.isArray(a)||a.some((x,i)=>!Number.isFinite(x)||(i>0&&x<=a[i-1]))))throw Error("invalid rep event timestamps");
  // Dynamic programming: maximize one-to-one matches, then minimize total absolute error.
  const better=(a,b)=>a.n>b.n||(a.n===b.n&&a.err<b.err)?a:b;
  let p=Array.from({length:truth.length+1},()=>({n:0,err:0}));
  for(const t of predicted){const c=[{n:0,err:0}];for(let j=1;j<=truth.length;j++){let b=better(p[j],c[j-1]);const err=Math.abs(t-truth[j-1]);if(err<=toleranceMs)b=better(b,{n:p[j-1].n+1,err:p[j-1].err+err});c.push(b)}p=c}
  const v=p[truth.length];return {matched:v.n,missed:truth.length-v.n,extra:predicted.length-v.n,absoluteErrorMs:v.err,maeMs:v.n?v.err/v.n:null};
}

function selftest(){
  let n=0;const ck=x=>{if(!x)throw Error("selftest "+(n+1));n++},throws=f=>{let ok=false;try{f()}catch{ok=true}ck(ok)};
  const fixture=(hz,vertical=true,rotate=false)=>Array.from({length:20*hz},(_,i)=>{const t=(i-hz)*2*Math.PI/(2*hz),q=i<hz?0:.25*Math.sin(t),a=vertical?[0,0,1+q]:[q,0,1],w=[0,0,0],turn=v=>rotate?[v[2],v[0],v[1]]:v;return [...turn(a),...turn(w)]});
  const v=gravity(fixture(50),50),h=gravity(fixture(50,false),50);
  ck(v&&h);ck(mean(v.series.map(r=>Math.abs(r[0])))>.1);ck(mean(v.series.map(r=>r[1]))<1e-9);ck(mean(h.series.map(r=>r[1]))>.1);
  const rot=gravity(fixture(50,true,true),50);ck(v.series.every((r,i)=>r.every((x,j)=>Math.abs(x-rot.series[i][j])<1e-9)));
  ck(gravity(fixture(50).map((r,i)=>i<20?[0,0,1,20,0,0]:r),50)===null);
  const c=cycle(fixture(50),50);ck(c.sensor.length===16&&c.geometry.length===16);ck(Math.abs(c.periodSeconds-2)<.2);
  ck(cycle(fixture(100),100).geometry.length===16);
  ck(cycle(Array.from({length:500},()=>[0,0,1,0,0,0]),50).sensor===null);
  throws(()=>cycle([[1,2]],50));ck(dtw([[0],[1],[0]],[[0],[1],[0]])===0);ck(dtw([[0],[1],[0]],[[0],[-1],[0]])>0);ck(phaseDistance([[0],[1],[2],[3]],[[2],[3],[0],[1]])===0);
  const w=(i,kind="workout",qualified=true,session="s")=>({source:"p",session,start:i*2000,end:(i+1)*2000,kind,qualified});
  const e=continuousEvidence([w(0),w(1),w(2,"rest"),w(3),w(4,"other"),w(5),w(6),w(7,"unknown"),w(8),w(9,"workout",false)]);
  ck(e.length===2&&e[0].start===0&&e[0].confirmedAt===4000&&e[0].end===4000&&e[1].start===10000);
  ck(continuousEvidence([w(0),w(2)]).length===0);ck(continuousEvidence([w(0),w(1,"workout",true,"t")]).length===0);throws(()=>continuousEvidence([w(0),w(0)]));
  const m=repMatch([100,190,320],[110,300],30);ck(m.matched===2&&m.extra===1&&m.missed===0&&m.absoluteErrorMs===30);
  ck(repMatch([],[],10).maeMs===null);throws(()=>repMatch([2,1],[1],5));ck(repMatch([100],[90,110],20).matched===1);
  throws(()=>evaluate({train:[{subject:1}],cal:[{subject:1}],dev:[{subject:2}]}));
  return n;
}

module.exports={gravity,cycle,dtw,phaseDistance,parse,evaluate,replay,continuousEvidence,repMatch,selftest};
if(require.main===module){const fs=require("node:fs"),path=require("node:path");if(process.argv[2]==="--selftest")console.log(JSON.stringify({checks:selftest()}));else if(process.argv.length===3){const root=process.argv[2];console.log(JSON.stringify(replay(fs.readFileSync(path.join(root,"recordings.csv"),"utf8"),fs.readFileSync(path.join(root,"samples.csv"),"utf8")),null,2));}else throw Error("usage: node script.cjs DATA_ROOT | --selftest");}
