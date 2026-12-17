"use strict";
// Research only: scores and labels supplied by independent frozen-model/capture pipeline. No native caller.
function str(x){return typeof x==="string"&&x.trim().length>0}

function assert(ok,why){if(!ok)throw Error(why)}

function mean(v){return v.length?v.reduce((s,x)=>s+x,0)/v.length:null}

function scoreRow(r,model,labels){assert(r&&str(r.person)&&str(r.truth)&&r.model===model,"invalid score provenance");if(r.candidate===null)return;assert(labels.includes(r.candidate)&&Number.isFinite(r.d)&&r.d>=0&&Number.isFinite(r.margin)&&r.margin>=0,"invalid ranking")}

function calibrate({model,labels,trainPeople,rows}){
  assert(typeof model==="string"&&/^[0-9a-f]{64}$/.test(model)&&Array.isArray(labels)&&labels.length>=2&&labels.every(str)&&new Set(labels).size===labels.length,"invalid frozen model identity");
  assert(Array.isArray(trainPeople)&&trainPeople.length>=3&&trainPeople.every(str)&&new Set(trainPeople).size===trainPeople.length,"invalid training cohort");
  assert(Array.isArray(rows)&&rows.length>0&&rows.length<=10000,"invalid calibration cohort");
  const seen=new Set(),train=new Set(trainPeople),calPeople=new Set();
  for(const r of rows){scoreRow(r,model,labels);assert(!train.has(r.person)&&str(r.id)&&!seen.has(JSON.stringify([r.person,r.id])),"cohort overlap or duplicate");seen.add(JSON.stringify([r.person,r.id]));calPeople.add(r.person)}
  const gates={};
  for(const label of labels){
    const pos=rows.filter(r=>r.truth===label&&r.candidate===label&&r.margin>0),neg=rows.filter(r=>r.truth!==label&&r.candidate===label);
    let best=null;
    // For a fixed distance, the lowest observed positive margin strictly above
    // every eligible negative maximizes support; avoid a cubic threshold search.
    const negatives=neg.slice().sort((a,b)=>a.d-b.d);
    const distances=[...new Set(pos.map(r=>r.d))].sort((a,b)=>a-b);
    let ni=0,highestNegative=-Infinity;
    for(const d of distances){
      while(ni<negatives.length&&negatives[ni].d<=d){highestNegative=Math.max(highestNegative,negatives[ni].margin);ni++}
      const accepted=pos.filter(r=>r.d<=d&&r.margin>highestNegative);
      const people=new Set(accepted.map(r=>r.person)).size;
      if(accepted.length<3||people<2)continue;
      const margin=accepted.reduce((m,r)=>Math.min(m,r.margin),Infinity);
      const c={d,margin,support:accepted.length,people};
      if(!best||c.support>best.support||(c.support===best.support&&(c.people>best.people||(c.people===best.people&&(c.d<best.d||(c.d===best.d&&c.margin>best.margin))))))best=c;
    }
    // Avoid inherited property names in labels by defining own keys.
    Object.defineProperty(gates,label,{value:best,enumerable:true,writable:false,configurable:false});
  }
  return {model,labels:labels.slice(),trainPeople:[...train],calPeople:[...calPeople],gates};
}

function accepted(r,lock){scoreRow(r,lock.model,lock.labels);if(r.candidate===null||r.margin===0||!Object.prototype.hasOwnProperty.call(lock.gates,r.candidate))return null;const g=lock.gates[r.candidate];return g&&r.d<=g.d&&r.margin>=g.margin?r.candidate:null}

function testGate(lock,rows){
  assert(Array.isArray(rows)&&rows.length>0,"empty evaluation");
  const seen=new Set(),excluded=new Set([...lock.trainPeople,...lock.calPeople]),perClass=Object.create(null);
  let forcedCorrect=0,acceptedCount=0,correct=0,neg=0,negAccepted=0;
  for(const r of rows){scoreRow(r,lock.model,lock.labels);const k=JSON.stringify([r.person,r.id]);assert(str(r.id)&&!seen.has(k)&&!excluded.has(r.person),"evaluation leakage or duplicate");seen.add(k);const known=lock.labels.includes(r.truth),p=accepted(r,lock);if(!known){neg++;if(p!==null)negAccepted++}
    if(r.candidate===r.truth&&known)forcedCorrect++;
    const m=perClass[r.truth]??(perClass[r.truth]={n:0,accepted:0,correct:0});m.n++;
    if(p!==null){acceptedCount++;m.accepted++;if(p===r.truth&&known){correct++;m.correct++}}
  }
  return {n:rows.length,known:rows.length-neg,forcedCorrect,accepted:acceptedCount,correctAccepted:correct,coverage:acceptedCount/rows.length,acceptedPrecision:acceptedCount?correct/acceptedCount:null,negativeExamples:neg,negativeAccepted:negAccepted,perClass};
}

function qualifyNative(blocks){
  assert(Array.isArray(blocks)&&blocks.length>0&&blocks.length<=86400,"invalid block list");let previous=null,qualified=0,segments=0,current=0,maxContiguous=0;const reasons=Object.create(null),lastQualified=new Map();
  for(const b of blocks){
    let reason=null;
    if(!b||![b.source,b.session,b.clock].every(str)||!Number.isInteger(b.index)||b.index<0||b.index>0xffffffff||!Number.isSafeInteger(b.q15Tick)||b.q15Tick<0)reason="identity_or_time";
    else if(b.crcVerified!==true||b.profileVerified!==true||b.hz!==100||b.accelCount!==100||b.gyroCount!==100)reason="qualification";
    else if(!Array.isArray(b.accel)||!Array.isArray(b.gyro)||[b.accel,b.gyro].some(v=>v.length!==100||v.some(t=>!Array.isArray(t)||t.length!==3||t.some(x=>!Number.isInteger(x)||x<=-32768||x>=32767))))reason="samples";
    if(reason){reasons[reason]=(reasons[reason]??0)+1;previous=null;current=0;continue}
    const key=JSON.stringify([b.source,b.session,b.clock]);
    if(lastQualified.has(key)&&b.q15Tick<=lastQualified.get(key))throw Error("nonmonotonic or duplicate qualified block clock");
    lastQualified.set(key,b.q15Tick);
    const same=previous&&["source","session","clock"].every(k=>b[k]===previous[k]);
    const continuous=same&&b.q15Tick-previous.q15Tick===32768&&b.index===((previous.index+1)>>>0);
    if(!continuous){segments++;current=0}
    qualified++;current++;maxContiguous=Math.max(maxContiguous,current);previous=b;
  }
  return {blocks:blocks.length,qualified,qualifiedVectors:qualified*100,segments,maxContiguousSeconds:maxContiguous,reasons};
}

function overlap(a,b){return Math.max(0,Math.min(a.end,b.end)-Math.max(a.start,b.start))}

function iou(a,b){const o=overlap(a,b);return o/(a.end-a.start+b.end-b.start-o)}

function validateIntervals(rows,s,truth){
  assert(Array.isArray(rows)&&rows.length<=512,"invalid interval list");
  let end=s.start;
  for(const r of rows){assert(r&&Number.isFinite(r.start)&&Number.isFinite(r.end)&&r.start>=end&&r.end>r.start&&r.end<=s.end&&(truth?str(r.label):(r.label===null||str(r.label))),"interval order, bounds or label");if(!truth&&r.firstObservedAt!=null)assert(Number.isFinite(r.firstObservedAt)&&r.firstObservedAt>=r.start,"invalid observation time");end=r.end}
}

function matchIntervals(truth,pred,threshold=.5){
  const n=truth.length,m=pred.length,width=m+1;const count=new Uint16Array((n+1)*width),sum=new Float64Array((n+1)*width),move=new Uint8Array((n+1)*width);
  for(let i=1;i<=n;i++)for(let j=1;j<=m;j++){
    const k=i*width+j,a=k-width,b=k-1,c=a-1;
    let nBest=count[a],sBest=sum[a],dir=1;
    if(count[b]>nBest||(count[b]===nBest&&sum[b]>sBest)){nBest=count[b];sBest=sum[b];dir=2}
    const v=iou(truth[i-1],pred[j-1]);
    if(v>=threshold&&(count[c]+1>nBest||(count[c]+1===nBest&&sum[c]+v>=sBest))){nBest=count[c]+1;sBest=sum[c]+v;dir=3}
    count[k]=nBest;sum[k]=sBest;move[k]=dir;
  }
  let i=n,j=m;const pairs=[];
  while(i>0&&j>0){const d=move[i*width+j];if(d===3){pairs.push([i-1,j-1]);i--;j--}else if(d===1)i--;else j--}
  return pairs.reverse();
}

function auditPaired(sessions,threshold=.5){
  assert(Array.isArray(sessions)&&sessions.length>0&&Number.isFinite(threshold)&&threshold>0&&threshold<=1,"invalid paired evaluation");
  const seen=new Set(),people=new Set(),stat=()=>({tp:0,fp:0,fn:0,named:0,correct:0,negativeEvents:0,mixedUnmatched:0,onset:[],end:[],iou:[],observedAfterEnd:[]}),w=stat(),s=stat();
  let truthCount=0,negativeMs=0,bothMatched=0,bothNamed=0,sameName=0,bothCorrect=0,onlyWhoop=0,onlyStrap=0;
  for(const x of sessions){
    assert(x&&[x.person,x.session,x.clock].every(str)&&x.fullAnnotation===true&&x.independentTruth===true&&Number.isFinite(x.start)&&Number.isFinite(x.end)&&x.end>x.start,"unqualified paired session");
    const key=JSON.stringify([x.person,x.session]);assert(!seen.has(key),"duplicate paired session");seen.add(key);people.add(x.person);
    for(const k of ["truth","whoop","strap"])validateIntervals(x[k],x,k==="truth");
    truthCount+=x.truth.length;negativeMs+=x.end-x.start-x.truth.reduce((z,t)=>z+t.end-t.start,0);
    const maps=[];
    for(const [name,out] of [["whoop",w],["strap",s]]){
      const p=x[name],pairs=matchIntervals(x.truth,p,threshold),used=new Set(pairs.map(z=>z[1])),map=new Map(pairs);
      maps.push(map);out.tp+=pairs.length;out.fp+=p.length-pairs.length;out.fn+=x.truth.length-pairs.length;
      for(const [i,j] of pairs){const a=x.truth[i],b=p[j];out.onset.push(b.start-a.start);out.end.push(b.end-a.end);out.iou.push(iou(a,b));if(b.label!==null){out.named++;if(b.label===a.label)out.correct++}if(b.firstObservedAt!=null)out.observedAfterEnd.push(b.firstObservedAt-a.end)}
      for(let j=0;j<p.length;j++)if(!used.has(j)){if(x.truth.every(t=>overlap(t,p[j])===0))out.negativeEvents++;else out.mixedUnmatched++}
    }
    for(let i=0;i<x.truth.length;i++){
      const a=maps[0].get(i),b=maps[1].get(i);
      if(a===undefined||b===undefined){if(a!==undefined)onlyWhoop++;if(b!==undefined)onlyStrap++;continue}
      bothMatched++;const p=x.whoop[a].label,q=x.strap[b].label;
      if(p!==null&&q!==null){bothNamed++;if(p===q)sameName++;if(p===x.truth[i].label&&q===p)bothCorrect++}
    }
  }
  function summary(x){const {onset,end,iou,observedAfterEnd,...rest}=x;return {...rest,detectionPrecision:x.tp+x.fp?x.tp/(x.tp+x.fp):null,detectionRecall:truthCount?x.tp/truthCount:null,namedAccuracy:x.named?x.correct/x.named:null,truthLevelNameRecall:truthCount?x.correct/truthCount:null,negativeEventsPerHour:negativeMs?x.negativeEvents*3600000/negativeMs:null,meanSignedOnsetMs:mean(onset),meanAbsoluteOnsetMs:mean(onset.map(Math.abs)),meanSignedEndMs:mean(end),meanAbsoluteEndMs:mean(end.map(Math.abs)),meanIoU:mean(iou),observedTimeCount:observedAfterEnd.length,meanFirstObservedRelativeToTruthEndMs:mean(observedAfterEnd)}}
  return {people:people.size,sessions:sessions.length,truthCount,negativeMs,threshold,whoop:summary(w),strap:summary(s),bothMatched,bothNamed,sameName,bothCorrect,onlyWhoop,onlyStrap,conditionalNameAgreement:bothNamed?sameName/bothNamed:null,allTruthSameNameRate:truthCount?sameName/truthCount:null};
}

function selftest(){
  let n=0;const ck=v=>{assert(v,"check "+(n+1));n++},bad=f=>{let fail=false;try{f()}catch{fail=true}ck(fail)};
  const model="a".repeat(64),labels=["press","row"],base={model},r=(person,id,truth,candidate,d=.2,margin=.4)=>({...base,person,id,truth,candidate,d,margin});
  const rows=[r("c1","1","press","press"),r("c2","1","press","press",.3),r("c2","2","press","press",.4),r("c3","1","other","press",.5),r("c1","2","row","row"),r("c2","3","row","row"),r("c3","2","row","row"),r("c3","3","other","row",.1,.5)];
  const lock=calibrate({model,labels,trainPeople:["t1","t2","t3"],rows});
  // Cross-check optimized calibration against the original exhaustive policy.
  for(let seed=1;seed<=24;seed++){
    let v=seed;const rand=()=>{v=(Math.imul(v,1664525)+1013904223)>>>0;return v%9};
    const samples=Array.from({length:36},(_,i)=>r("p"+(i%4),String(i),i%5===0?"other":labels[i%2],labels[i%2],rand()/10,rand()/10));
    const actual=calibrate({model,labels,trainPeople:["t1","t2","t3"],rows:samples});
    for(const l of labels){let best=null;
      const pos=samples.filter(x=>x.truth===l&&x.candidate===l&&x.margin>0),neg=samples.filter(x=>x.truth!==l&&x.candidate===l);
      for(const d of new Set(pos.map(x=>x.d)))for(const margin of new Set(pos.map(x=>x.margin))){
        const pass=x=>x.d<=d&&x.margin>=margin;
        if(neg.some(pass))continue;
        const a=pos.filter(pass),people=new Set(a.map(x=>x.person)).size;
        if(a.length<3||people<2)continue;
        const c={d,margin,support:a.length,people};
        if(!best||c.support>best.support||(c.support===best.support&&(c.people>best.people||(c.people===best.people&&(c.d<best.d||(c.d===best.d&&c.margin>best.margin))))))best=c;
      }
      ck(JSON.stringify(actual.gates[l])===JSON.stringify(best));
    }
  }
  ck(lock.gates.press.support===3&&lock.gates.press.d===.4);ck(lock.gates.row===null);ck(accepted(r("z","1","press","press",.41),lock)===null);ck(accepted(r("z","1","press","press",.2,0),lock)===null);
  const result=testGate(lock,[r("z","1","press","press"),r("z","2","row","row"),r("z","3","other","press",.9),r("z","4","press",null)]);
  ck(result.n===4&&result.correctAccepted===1&&result.coverage===.25);ck(result.negativeExamples===1&&result.negativeAccepted===0);
  bad(()=>testGate(lock,[r("c1","1","press","press")]));bad(()=>testGate(lock,[r("t1","1","press","press")]));bad(()=>testGate(lock,[{...r("z","1","press","press"),model:"b".repeat(64)}]));bad(()=>testGate(lock,[r("z","1","press","press"),r("z","1","press","press")]));
  const make=(index,q15Tick)=>({source:"a",session:"s",clock:"x",index,q15Tick,crcVerified:true,profileVerified:true,hz:100,accelCount:100,gyroCount:100,accel:Array.from({length:100},()=>[1,2,4096]),gyro:Array.from({length:100},()=>[0,1,2])});
  const q=qualifyNative([make(0xffffffff,0),make(0,32768),make(2,98304),{...make(3,131072),crcVerified:false},make(4,163840)]);
  ck(q.qualified===4&&q.qualifiedVectors===400&&q.segments===3&&q.maxContiguousSeconds===2);ck(q.reasons.qualification===1);ck(qualifyNative([{...make(1,0),gyroCount:99}]).qualified===0);
  const rail=make(1,0);rail.accel[0][0]=32767;ck(qualifyNative([rail]).reasons.samples===1);bad(()=>qualifyNative([make(1,32768),make(2,0)]));
  bad(()=>qualifyNative([make(1,0),{...make(2,32768),source:"b"},make(1,0)]));
  bad(()=>qualifyNative([make(1,0),{...make(2,32768),crcVerified:false},make(1,0)]));
  const a=(start,end,label,firstObservedAt)=>({start,end,label,firstObservedAt});
  const x={person:"u",session:"s",clock:"x",start:0,end:10000,independentTruth:true,fullAnnotation:true,truth:[a(1000,3000,"press"),a(5000,7000,"row")],whoop:[a(1100,3100,"press",3200),a(5000,7000,"row",7500)],strap:[a(900,2800,"press",2900),a(5000,7000,null),a(8000,9000,"row")]};
  const m=auditPaired([x]);ck(m.truthCount===2&&m.negativeMs===6000);ck(m.whoop.tp===2&&m.whoop.correct===2&&m.whoop.fp===0);ck(m.strap.tp===2&&m.strap.correct===1&&m.strap.fp===1);ck(m.strap.namedAccuracy===1&&m.strap.truthLevelNameRecall===.5);ck(m.bothMatched===2&&m.bothNamed===1&&m.sameName===1&&m.allTruthSameNameRate===.5);ck(m.strap.negativeEvents===1&&m.strap.negativeEventsPerHour===600);ck(m.whoop.meanAbsoluteOnsetMs===50&&m.whoop.meanFirstObservedRelativeToTruthEndMs===350);ck(m.strap.observedTimeCount===1&&m.strap.meanFirstObservedRelativeToTruthEndMs===-100);
  bad(()=>auditPaired([{...x,fullAnnotation:false}]));bad(()=>auditPaired([{...x,independentTruth:false}]));bad(()=>auditPaired([x,x]));bad(()=>auditPaired([{...x,strap:[a(100,300,"row"),a(200,400,"row")]}]));
  ck(matchIntervals([a(0,100,"x"),a(100,200,"x")],[a(50,150,"x")],.3).length===1);
  ck(auditPaired([{...x,truth:[],whoop:[],strap:[]}]).whoop.detectionRecall===null);
  return n;
}
module.exports={calibrate,accepted,testGate,qualifyNative,auditPaired,selftest};
if(require.main===module){if(process.argv[2]!=="--selftest")throw Error("usage: node script.cjs --selftest");console.log(JSON.stringify({checks:selftest()}));}
