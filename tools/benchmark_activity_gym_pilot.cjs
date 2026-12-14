// Independent research-only temporal CNN pilot. Run with Node 18+.
// Input: ten pinned public uLift whole-session files in manifest order. No raw data stored.
const fs = require("node:fs");
const crypto = require("node:crypto");
const path = require("node:path");
const entries = [
  [
    "Subject105/Subject105_2019_0111_131319_whole.csv",
    "cfbd0f00743a98f6e5890eb12595f41a754400b3"
  ],
  [
    "Subject132/Subject132_2018_1221_160004_whole.csv",
    "395dfb7ac22ddb137becbdf4a9184e56b2aa382f"
  ],
  [
    "Subject139/Subject139_2019_0114_141445_whole.csv",
    "2ec63ab4bb787c6bab28440b27ad9e53401defe0"
  ],
  [
    "Subject147/Subject147_2018_1206_141935_whole.csv",
    "98552af3f964b408c294f7d17735a07fad7bc476"
  ],
  [
    "Subject226/Subject226_2018_1205_110956_whole.csv",
    "0240731f854ae488eeb39abc79a7c09cc4191966"
  ],
  [
    "Subject232/Subject232_2019_0102_200212_whole.csv",
    "f2d884d03fb53970dd9e5efe573b52e6bfcc7cbc"
  ],
  [
    "Subject267/Subject267_2018_1121_175909_whole.csv",
    "0ecf5e83f3b13990d9954e122be35ddb5a866d12"
  ],
  [
    "Subject274/Subject274_2018_1228_153424_whole.csv",
    "151bebff48e43d5ea0e8a5b38903a2e8f51b8767"
  ],
  [
    "Subject303/Subject303_2018_1228_102151_whole.csv",
    "fcb40a2aab921eb91356cd3592571d89bc393651"
  ],
  [
    "Subject352/Subject352_2019_0108_150045_whole.csv",
    "2ba3412e2512a4829aa7104090fe1492d3a982a8"
  ]
];
function parseSession(source, id) {
  const stats={samples:0,duplicates:0,breaks:0,markers:0,discarded:0,zeroSpan:0};
  const windows=[],truth=[];let active=null,last=null,block=0,buf=[],start=null,startT=null,labels=new Set();
  for(const line of source.split(/\r?\n/)){
    if(!line.trim())continue;
    const parts=line.split(",");
    if(parts.length!==5||parts.some(x=>x.trim()===""))throw Error("malformed row");
    const [kind,t,x,y,z]=parts.map(Number);
    if(![kind,t,x,y,z].every(Number.isFinite)||!Number.isSafeInteger(t)||t<0)throw Error("malformed sample");
    if(kind===-1||kind===-2){
      if(x!==-1||y!==-1||!Number.isInteger(z)||z<0||z>14)throw Error("bad marker");
      stats.markers++;
      if(kind===-1){
        if(active)throw Error("overlap marker");
        active={label:z,start:stats.samples,startT:t,block};
      }else{
        if(!active||active.label!==z)throw Error("unmatched marker");
        if(stats.samples<=active.start||t<active.startT)throw Error("empty/reversed set");
        truth.push({...active,end:stats.samples-1,endT:t,endBlock:block});active=null;
      }continue;
    }
    if(kind!==1)throw Error("unknown row kind");
    if(last!==null){const d=t-last;if(d===0)stats.duplicates++;if(d<0||d>1000){stats.breaks++;stats.discarded+=buf.length;buf=[];labels=new Set();block++;}}
    last=t;
    if(buf.length===0){start=stats.samples;startT=t;}
    buf.push([x,y,z]);labels.add(active?active.label:15);stats.samples++;
    if(buf.length===250){
      if(t===startT)stats.zeroSpan++;
      else{
        const v=new Float64Array(75);
        for(let i=0;i<250;i++)for(let k=0;k<3;k++)v[Math.floor(i/10)*3+k]+=buf[i][k]/10;
        windows.push({id,block,start,end:stats.samples-1,startT,endT:t,y:labels.size===1?[...labels][0]:-1,v});
      }
      buf=[];labels=new Set();
    }
  }
  if(active)throw Error("unterminated marker");
  stats.discarded+=buf.length;
  return {id,windows,truth,stats};
}
function validateFreshCohort(sessions,fresh) {
  if(!Array.isArray(fresh))throw Error("invalid fresh cohort");
  if(!fresh.length)return;
  const ids=new Set(sessions.map(s=>s.id));
  if(sessions.length!==10||ids.size!==10||Array.from({length:10},(_,i)=>i+1).some(id=>!ids.has(id)))
    throw Error("fresh replay requires original ten participants");
  if(fresh.some(s=>!Number.isSafeInteger(s.id)||s.id<11||ids.has(s.id)||!Array.isArray(s.windows)||!s.windows.length))
    throw Error("invalid or overlapping fresh participant");
}
function pilot(sessions, fresh=[]) {
  validateFreshCohort(sessions,fresh);
  const C=16,F=12,K=3,L=25,P=F*2;
  const part=id=>[1,6].includes(id)?"test":[2,7].includes(id)?"cal":"train";
  const groups={train:[],cal:[],test:[]};
  for(const s of sessions)groups[part(s.id)].push(...s.windows);
  const train=groups.train.filter(w=>w.y>=0);
  const by=Array.from({length:C},(_,c)=>train.filter(w=>w.y===c));
  if(by.some(a=>!a.length)||!groups.cal.length||!groups.test.length)throw Error("incomplete split");
  const mean=[0,0,0],sd=[0,0,0];let n=0;
  for(const w of train)for(let i=0;i<L;i++){n++;for(let j=0;j<3;j++)mean[j]+=w.v[i*3+j];}
  for(let j=0;j<3;j++)mean[j]/=n;
  for(const w of train)for(let i=0;i<L;i++)for(let j=0;j<3;j++)sd[j]+=(w.v[i*3+j]-mean[j])**2;
  for(let j=0;j<3;j++)sd[j]=Math.max(1e-6,Math.sqrt(sd[j]/n));
  for(const w of sessions.flatMap(s=>s.windows))w.x=Float64Array.from(w.v,(v,i)=>(v-mean[i%3])/sd[i%3]);
  let seed=20261214>>>0;const rng=()=>{seed=(Math.imul(seed,1664525)+1013904223)>>>0;return seed/4294967296;};
  const weights=Float64Array.from({length:F*K*3},()=> (rng()-.5)*.5),bias=new Float64Array(F);
  const head=Float64Array.from({length:C*P},()=> (rng()-.5)*.25),hb=new Float64Array(C);
  const dil=f=>[1,2,4][f%3];
  function forward(x){
    const acts=new Float64Array(F*L),pool=new Float64Array(P),maxAt=new Int32Array(F);
    for(let f=0;f<F;f++){
      let max=-1,avg=0,at=0,d=dil(f);
      for(let t=0;t<L;t++){
        let a=bias[f];
        for(let k=0;k<K;k++){let q=t-k*d;if(q<0)continue;for(let j=0;j<3;j++)a+=weights[(f*K+k)*3+j]*x[q*3+j];}
        a=Math.max(0,a);acts[f*L+t]=a;avg+=a;if(a>max){max=a;at=t;}
      }
      pool[f*2]=avg/L;pool[f*2+1]=max;maxAt[f]=at;
    }
    let logits=new Float64Array(C);
    for(let c=0;c<C;c++){let s=hb[c];for(let j=0;j<P;j++)s+=head[c*P+j]*pool[j];logits[c]=s;}
    const peak=Math.max(...logits);let sum=0;
    const prob=Float64Array.from(logits,z=>{const v=Math.exp(z-peak);sum+=v;return v;});for(let c=0;c<C;c++)prob[c]/=sum;
    return {acts,pool,maxAt,logits,prob};
  }
  let loss=0,steps=0;
  for(let epoch=0;epoch<40;epoch++){
    const order=[];for(let c=0;c<C;c++)for(let k=0;k<16;k++)order.push(by[c][Math.floor(rng()*by[c].length)]);
    for(let i=order.length-1;i>0;i--){const j=Math.floor(rng()*(i+1));[order[i],order[j]]=[order[j],order[i]];}
    const lr=.012/(1+epoch/30);
    for(const w of order){
      const {acts,pool,maxAt,prob}=forward(w.x);
      if(!Number.isFinite(prob[w.y]))throw Error("nonfinite loss");
      loss-=Math.log(Math.max(prob[w.y],1e-15));steps++;
      prob[w.y]-=1;
      const dp=new Float64Array(P);
      for(let c=0;c<C;c++){const g=prob[c];for(let j=0;j<P;j++){dp[j]+=g*head[c*P+j];head[c*P+j]-=lr*g*pool[j];}hb[c]-=lr*g;}
      for(let f=0;f<F;f++){const dw=new Float64Array(K*3);let db=0,d=dil(f);for(let t=0;t<L;t++){if(acts[f*L+t]<=0)continue;const g=dp[2*f]/L+(t===maxAt[f]?dp[2*f+1]:0);db+=g;for(let k=0;k<K;k++){const q=t-k*d;if(q<0)continue;for(let j=0;j<3;j++)dw[k*3+j]+=g*w.x[q*3+j];}}for(let k=0;k<K*3;k++)weights[f*K*3+k]-=lr*dw[k];bias[f]-=lr*db;}
    }
  }
  function infer(w){const {prob,logits}=forward(w.x);const rank=Array.from({length:C},(_,c)=>c).sort((a,b)=>logits[b]-logits[a]||a-b);return {pred:rank[0],margin:logits[rank[0]]-logits[rank[1]],work:1-prob[15]};}
  for(const w of [...groups.cal,...groups.test])Object.assign(w,infer(w));
  const margins=Array.from({length:C},()=>[]);
  for(const w of groups.cal)if(w.y===w.pred)margins[w.y].push(w.margin);
  const gates=margins.map(a=>a.length>=3?a.sort((x,y)=>x-y)[Math.max(0,Math.ceil(a.length*.1)-1)]:null);
  const binary=(rows,th)=>{let tp=0,tn=0,fp=0,fn=0;for(const w of rows){if(w.y<0)continue;const actual=w.y!==15, pred=w.work>=th;if(actual&&pred)tp++;else if(actual)fn++;else if(pred)fp++;else tn++;}return {tp,tn,fp,fn,balanced:(tp/(tp+fn)+tn/(tn+fp))/2};};
  const candidates=[.3,.4,.5,.6,.7,.8,.9].map(t=>({t,...binary(groups.cal,t)}));
  candidates.sort((a,b)=>b.balanced-a.balanced||b.t-a.t);
  const threshold=candidates[0].t;
  const perClass=Array.from({length:C},()=>({n:0,correct:0,accepted:0,acceptedCorrect:0}));
  let transition=0,transitionRejected=0;
  for(const w of groups.test){
    const accept=gates[w.pred]!==null&&w.margin>=gates[w.pred]&&w.margin>0;
    if(w.y<0){transition++;transitionRejected+=!accept;continue;}
    const a=perClass[w.y];a.n++;a.correct+=w.pred===w.y;a.accepted+=accept;a.acceptedCorrect+=accept&&w.pred===w.y;
  }
  const total=perClass.reduce((a,b)=>{for(const k of Object.keys(b))a[k]+=b[k];return a;},{n:0,correct:0,accepted:0,acceptedCorrect:0});
  function sets(s){
    const predictions=[];let candidate=null,active=null,negative=null,previous=null,censored=0;
    for(const w of s.windows){
      if(previous&&(w.block!==previous.block||w.start!==previous.end+1)){if(active)censored++;active=candidate=negative=null;}
      previous=w;const work=w.work>=threshold;
      if(!active){if(work){if(candidate){active={start:candidate.start,startT:candidate.startT,confirmT:w.endT,block:w.block};candidate=null;}else candidate=w;}else candidate=null;}
      else if(work){negative=null;}
      else if(negative){predictions.push({...active,end:negative.start-1,endT:negative.startT,endConfirmT:w.endT});active=negative=null;}
      else negative=w;
    }
    if(active)censored++;
    const cover=new Map();
    for(const w of s.windows){const a=cover.get(w.block);if(a)a.end=w.end;else cover.set(w.block,{start:w.start,end:w.end});}
    const truth=s.truth.filter(a=>a.block===a.endBlock&&cover.has(a.block)&&a.start>=cover.get(a.block).start&&a.end<=cover.get(a.block).end);
    const pairs=[];
    for(let i=0;i<predictions.length;i++)for(let j=0;j<truth.length;j++){const a=predictions[i],b=truth[j];if(a.block!==b.block)continue;const overlap=Math.max(0,Math.min(a.end,b.end)-Math.max(a.start,b.start)+1),union=Math.max(a.end,b.end)-Math.min(a.start,b.start)+1;const iou=overlap/union;if(iou>=.3)pairs.push({i,j,iou});}
    pairs.sort((a,b)=>b.iou-a.iou||a.i-b.i||a.j-b.j);
    const pi=new Set(),ti=new Set();let startAbs=0,endAbs=0,delay=0,iouSum=0,early=0;
    for(const q of pairs){if(pi.has(q.i)||ti.has(q.j))continue;pi.add(q.i);ti.add(q.j);const a=predictions[q.i],b=truth[q.j];startAbs+=Math.abs(a.startT-b.startT);endAbs+=Math.abs(a.endT-b.endT);delay+=a.confirmT-b.startT;early+=a.confirmT<b.startT;iouSum+=q.iou;}
    return {truth:truth.length,excludedTruth:s.truth.length-truth.length,predicted:predictions.length,matched:pi.size,censored,startAbs,endAbs,delay,early,iouSum};
  }
  const setResults=sessions.filter(s=>part(s.id)==="test").map(sets).reduce((a,b)=>{for(const k in b)a[k]=(a[k]||0)+b[k];return a;},{});
  const {calibrateSetDecoder}=require("./activity_gym_set_decoder.cjs");
  const setDecoderV13=calibrateSetDecoder(sessions.filter(s=>part(s.id)==="cal"),sessions.filter(s=>part(s.id)==="test"),threshold);
  // External participants never enter training, normalization fitting, calibration,
  // candidate selection, or original held-out metrics.
  let freshResult=null;
  if(fresh.length){
    const {aggregate}=require("./activity_gym_set_decoder.cjs");
    const expected={enter:.94,exit:.94,on:3,off:2};
    if(JSON.stringify(setDecoderV13.selected.policy)!==JSON.stringify(expected)||threshold!==.9)
      throw Error("frozen V13 policy not reproduced");
    for(const s of fresh)for(const w of s.windows){
      w.x=Float64Array.from(w.v,(v,i)=>(v-mean[i%3])/sd[i%3]);
      Object.assign(w,infer(w));
    }
    const rows=fresh.flatMap(s=>s.windows);
    const counts=Array.from({length:C},()=>({n:0,forcedCorrect:0,accepted:0,acceptedCorrect:0}));
    let transitions=0,rejectedTransitions=0;
    for(const w of rows){
      const accept=gates[w.pred]!==null&&w.margin>=gates[w.pred]&&w.margin>0;
      if(w.y<0){transitions++;rejectedTransitions+=Number(!accept);continue;}
      const c=counts[w.y];c.n++;c.forcedCorrect+=Number(w.pred===w.y);
      c.accepted+=Number(accept);c.acceptedCorrect+=Number(accept&&w.pred===w.y);
    }
    freshResult={subjects:new Set(fresh.map(s=>s.id)).size,sessions:fresh.length,windows:rows.length,
      baseline:{policy:setDecoderV13.baseline.policy,metrics:aggregate(fresh,setDecoderV13.baseline.policy)},
      selected:{policy:expected,metrics:aggregate(fresh,expected)},classification:counts,
      transitions,rejectedTransitions};
  }
  return {freshResult,setDecoderV13,split:Object.fromEntries(Object.entries(groups).map(([k,v])=>[k,{subjects:[...new Set(v.map(x=>x.id))],windows:v.length,transition:v.filter(w=>w.y<0).length}])),steps,meanTrainingLoss:loss/steps,total,perClass,macro:perClass.filter(a=>a.n).reduce((a,b)=>a+b.correct/b.n,0)/perClass.filter(a=>a.n).length,calibrated:gates.filter(x=>x!==null).length,transition,transitionRejected,threshold,calBinary:candidates[0],testBinary:binary(groups.test,threshold),setResults};
}
function main(){
  const root=process.argv[2]; if(!root) throw Error("usage: node tools/benchmark_activity_gym_pilot.cjs /path/uLift_sensor_dataset");
  const sessions=entries.map(([name,sha],i)=>{const raw=fs.readFileSync(path.join(root,name)); const got=crypto.createHash("sha1").update("blob "+raw.length+"\0").update(raw).digest("hex");if(got!==sha)throw Error("source blob mismatch: "+(i+1));return parseSession(raw.toString("utf8"),i+1);});
  const stats=sessions.reduce((a,s)=>{for(const k in s.stats)a[k]=(a[k]||0)+s.stats[k];a.windows=(a.windows||0)+s.windows.length;a.sets=(a.sets||0)+s.truth.length;return a;},{});
  process.stdout.write(JSON.stringify({stats,result:pilot(sessions)},null,2)+"\n");
}
module.exports={parseSession,pilot,entries,validateFreshCohort};
if(require.main===module)main();
