"use strict";
// V25: research-only incremental uLift-domain repetition evidence. No MG model,
// production caller, or new thresholds. A known exercise and qualified set must
// be supplied by an upstream detector; a gap censors rather than completes it.
const base=require("./benchmark_activity_gym_reps.cjs");
const relative=require("./benchmark_activity_gym_reps_v16.cjs");
const prior=require("./benchmark_activity_gym_reps_v17.cjs");
const v19=require("./benchmark_activity_gym_v19.cjs");
const DOMAIN="ulift-accel-mean10-rep-v19";
const quantile=(a,p)=>a[Math.floor(p*(a.length-1))];

class LiveRepetitionReference {
  constructor(label,domain){
    if(!base.LABELS.includes(label)||domain!==DOMAIN)throw Error("unsupported exercise or domain");
    this.label=label;this.p=prior.P[label];this.positions=[];
    this.fixed=0;this.relative=0;this.periods=[];this.window=[];
    this.fixedStart=null;this.peak=false;this.low=null;this.lowAt=0;this.high=null;
    this.closed=false;this.censored=false;
  }
  invalidate(){
    this.closed=true;this.censored=true;
    this.positions=[];this.window=[];
    return {count:null,reason:"censored"};
  }
  ingest(index,v){
    if(this.closed)throw Error("closed repetition stream");
    if(index!==this.positions.length||!Array.isArray(v)||v.length!==4||
       !v.every(Number.isFinite)||this.positions.length>=6000)
      return this.invalidate();
    this.positions.push(v.slice());
    // Preserve the exact V17 fixed counter state and threshold semantics.
    const f=this.p.fixed,z=v[f.axis]*f.sign;
    if(this.fixedStart!==null&&index-this.fixedStart>f.max){this.fixedStart=null;this.peak=false;}
    if(z<=f.low){
      if(this.fixedStart!==null&&this.peak&&index-this.fixedStart>=f.min)this.fixed++;
      this.fixedStart=index;this.peak=false;
    }else if(this.fixedStart!==null&&z>=f.high)this.peak=true;
    // Preserve V16 relative-excursion causal state, including the finite lookback.
    const p=this.p.relative,x=v[p.axis]*p.sign;
    this.window.push(x);if(this.window.length>p.lookback)this.window.shift();
    const rise=Math.max(p.floor,p.fraction*(Math.max(...this.window)-Math.min(...this.window)));
    if(this.low===null||index-this.lowAt>p.max){this.low=x;this.lowAt=index;this.high=null;}
    else if(this.high===null){
      if(x<=this.low){this.low=x;this.lowAt=index;}
      else if(x-this.low>=rise)this.high=x;
    }else{
      this.high=Math.max(this.high,x);
      if(x<=this.low+.25*(this.high-this.low)){
        const d=index-this.lowAt;
        if(d>=p.min&&d<=p.max){this.relative++;this.periods.push(d);}
        this.low=x;this.lowAt=index;this.high=null;
      }
    }
    return this.snapshot();
  }
  evidence(){
    const sorted=[...this.periods].sort((a,b)=>a-b);
    const median=sorted.length?quantile(sorted,.5):null;
    const mad=median===null?null:quantile(this.periods.map(x=>Math.abs(x-median)).sort((a,b)=>a-b),.5);
    return {n:this.relative,median,madRatio:median===null?null:mad/median,periods:[...this.periods]};
  }
  snapshot(){
    if(this.censored)return {count:null,reason:"censored"};
    const q=relative.qualify(this.fixed,this.evidence());
    return {fixed:this.fixed,relative:this.relative,
      count:q.count===null?null:(prior.selection(this.label)==="fixed"?this.fixed:this.relative),
      reason:q.reason,provisional:true};
  }
  finish(observedEnd){
    if(this.censored)return {count:null,reason:"censored"};
    if(this.closed)throw Error("closed repetition stream");
    if(observedEnd!==true)return this.invalidate();
    this.closed=true;
    const s=this.snapshot(),third=v19.independentCadence([this.positions]);
    const result=v19.reconcile(this.fixed,this.evidence(),s.count,third);
    this.positions=[];this.window=[];
    return {...result,provisional:false};
  }
}

function replay(block,label){
  const live=new LiveRepetitionReference(label,DOMAIN),p=prior.P[label];
  let prefixes=0;
  for(let i=0;i<block.length;i++){
    const state=live.ingest(i,block[i]),prefix=block.slice(0,i+1);
    const f=base.count([prefix],p.fixed),rel=relative.relativeCycles([prefix],p.relative);
    const q=relative.qualify(f,rel),count=q.count===null?null:(prior.selection(label)==="fixed"?f:rel.n);
    if(state.fixed!==f||state.relative!==rel.n||state.count!==count||
       JSON.stringify(live.evidence().periods)!==JSON.stringify(rel.periods))
      throw Error("prefix mismatch");
    prefixes++;
  }
  const f=base.count([block],p.fixed),rel=relative.relativeCycles([block],p.relative);
  const q=relative.qualify(f,rel),old=q.count===null?null:(prior.selection(label)==="fixed"?f:rel.n);
  const expected=v19.reconcile(f,rel,old,v19.independentCadence([block]));
  const final=live.finish(true);
  if(final.count!==expected.count||final.reason!==expected.reason)throw Error("final mismatch");
  return {prefixes,final};
}

module.exports={DOMAIN,LiveRepetitionReference,replay};
