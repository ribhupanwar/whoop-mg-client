"use strict";
// V26 research-only streaming composition. Reuse V24/V25 without changing
// their models or thresholds. Prefix replay is bounded offline, not a native
// real-time latency benchmark. No raw samples, names or reps are persisted.
const {decodeSets}=require("./activity_gym_set_decoder.cjs");
const v24=require("./benchmark_activity_gym_end_to_end_v24.cjs");
const base=require("./benchmark_activity_gym_reps.cjs");
const {DOMAIN,LiveRepetitionReference}=require("./activity_gym_live_reps_v25.cjs");
const MAX_WINDOWS=3000;

class GymStreamReference {
  constructor(policy,domain){
    if(domain!==DOMAIN)throw Error("uLift repetition domain required");
    decodeSets([],policy);
    this.policy={...policy};this.windows=[];this.chunks=new Map();
    this.active=null;this.completed=[];this.closed=false;this.rests=[];
  }
  drop(){
    if(this.active?.counter&&!this.active.counter.closed)this.active.counter.finish(false);
    this.active=null;
  }
  advance(e,end,finish){
    const label=v24.setName(this.windows,{...e,end},w=>w.acceptedName,this.policy.exit);
    const supported=base.LABELS.includes(label);
    if(this.active&&(this.active.block!==e.block||this.active.start!==e.start||
       this.active.label!==label))this.drop();
    if(!this.active)this.active={block:e.block,start:e.start,label,counter:supported?new LiveRepetitionReference(label,DOMAIN):null,next:e.start};
    const a=this.active;
    if(!a.counter)return {label,count:null,reason:"unsupported-or-unknown-name"};
    // Only feed contiguous fully observed work-interval chunks. Pending rest
    // windows are withheld until work resumes (then they lie within the set).
    while(a.next<=end&&!a.counter.closed){
      const c=this.chunks.get(a.next);
      if(!c||c.block!==e.block||c.end>end)throw Error("set/chunk boundary mismatch");
      for(const value of c.positions){
        if(a.counter.closed)break;
        a.counter.ingest(a.counter.positions.length,value);
      }
      a.next=c.end+1;
    }
    if(a.counter.censored)return {label,count:null,reason:"censored"};
    const r=finish?a.counter.finish(true):a.counter.snapshot();
    return {label,count:r.count,reason:r.reason,provisional:!finish};
  }
  ingest(w,rows,label){
    if(this.closed)throw Error("closed session");
    try{
      return this._ingest(w,rows,label);
    }catch(e){
      this.drop();this.closed=true;throw e;
    }
  }
  _ingest(w,rows,label){
    if(this.windows.length>=MAX_WINDOWS||!Array.isArray(rows)||rows.length!==250||
       w.end-w.start!==249||!Number.isInteger(label)||label< -1||label>15)
      throw Error("invalid or oversized stream window");
    // Drop all non-inference fields, including y/ground truth.
    const {block,start,end,startT,endT,work}=w;
    const normalized=v24.sampleRows(rows.join("\n"));
    if(normalized.length!==250||normalized.some((x,i)=>x!==rows[i]))
      throw Error("expected normalized sensor rows only");
    const times=normalized.map(x=>Number(x.split(",")[1]));
    if(times[0]!==startT||times[249]!==endT||
       times.some((t,i)=>i>0&&(t<times[i-1]||t-times[i-1]>1000)))
      throw Error("window clock mismatch");
    const previous=this.windows[this.windows.length-1];
    if(previous&&block===previous.block&&start===previous.end+1&&
       (startT<previous.endT||startT-previous.endT>1000))
      throw Error("unmarked clock gap");
    const parsed=base.parseSegment(normalized.join("\n"));
    if(parsed.blocks.length!==1||parsed.blocks[0].length!==25||parsed.stats.discarded)
      throw Error("rep sampling domain mismatch");
    const item={block,start,end,startT,endT,work,acceptedName:label};
    this.windows.push(item);
    this.chunks.set(start,{block,end,positions:parsed.blocks[0]});
    const state=decodeSets(this.windows,this.policy);
    const emitted=[];
    for(const e of state.events.slice(this.completed.length)){
      const r=this.advance(e,e.end,true);
      const pred={...e,label:r.label,reps:r.count,repReason:r.reason};
      const prev=this.completed[this.completed.length-1];
      if(prev&&prev.block===pred.block&&pred.startT>=prev.endT&&
         state.coverage.some(c=>c.block===pred.block&&c.start<=prev.start&&c.end>=pred.end)&&
         !state.censored.some(c=>c.start>prev.end&&c.start<pred.start))
        this.rests.push({previous:this.completed.length-1,next:this.completed.length,durationMs:pred.startT-prev.endT});
      this.completed.push(pred);emitted.push(pred);this.drop();
    }
    const open=state.censored[state.censored.length-1];
    let provisional=null;
    if(open?.reason==="session_end"){
      const workEnd=this.windows.filter(x=>x.block===open.block&&x.start>=open.start&&
        x.end<=open.lastObserved&&x.work>=this.policy.exit).at(-1)?.end;
      if(workEnd===undefined)throw Error("active set lacks work evidence");
      provisional=this.advance(open,workEnd,false);
    }else this.drop();
    // Bound memory: only chunks from a not-yet-finalized run can be needed.
    // Keep unconfirmed candidate chunks (at most on consecutive windows).
    const keepFrom=open?.reason==="session_end"?open.start:
      this.windows[Math.max(0,this.windows.length-this.policy.on)]?.start??start;
    for(const key of this.chunks.keys())if(key<keepFrom)this.chunks.delete(key);
    return {completed:emitted,provisional};
  }
  finish(){
    if(this.closed)throw Error("closed session");
    this.drop();this.closed=true;
    const {censored,coverage}=decodeSets(this.windows,this.policy);
    return {predictions:this.completed.slice(),censored,coverage,rests:this.rests.slice()};
  }
}

function predictSession(windows,rows,policy,labeler){
  const stream=new GymStreamReference(policy,DOMAIN);
  for(const w of windows)stream.ingest(w,rows.slice(w.start,w.end+1),labeler(w));
  return stream.finish();
}

module.exports={GymStreamReference,predictSession};
if(require.main===module){
  if(process.argv.length!==3)throw Error("usage: node tools/activity_gym_stream_v26.cjs DATA_ROOT");
  console.log(JSON.stringify(v24.run(process.argv[2],predictSession),null,2));
}
