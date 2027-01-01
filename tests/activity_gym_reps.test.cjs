const test=require("node:test"),a=require("node:assert/strict");
const {parseInfo,parseSegment,count,fitPolicy,evaluate,TRAIN}=require("../tools/benchmark_activity_gym_reps.cjs");
const p={axis:0,sign:1,low:0,high:2,min:2,max:10};
const block=xs=>xs.map(x=>[x,0,0,Math.abs(x)]);
test("strict annotation count, no demographic fields returned",()=>{
  a.equal(parseInfo("Subject999,0,unused\n0,SQUAT,10","Subject999",0),10);
  for(const s of ["Subject999\n7,PUSH_PRESS,10","Subject999\n0,SQUAT,0","Subject999\n0,SQUAT,1.2"])a.throws(()=>parseInfo(s,"Subject999",0));
});
test("receipt duplicates retained and partial blocks discarded on gaps",()=>{
  const rows=Array.from({length:19},(_,i)=>"1,"+Math.floor(i/2)+",1,2,3").concat(Array.from({length:10},(_,i)=>"1,"+(2000+i)+",2,3,4"));
  const r=parseSegment(rows.join("\n"));a.equal(r.stats.samples,29);a.equal(r.stats.breaks,1);a.equal(r.stats.duplicates,9);a.equal(r.stats.discarded,9);a.equal(r.blocks.length,2);
});
test("completed causal cycles only, no bridging across gaps",()=>{
  a.equal(count([block([0,3,0,3,0])],p),2);
  a.equal(count([block([0,3]),block([0,3])],p),0);
  a.equal(count([block([0,3,3])],p),0);
});
test("training and holdout participant gates",()=>{
  const row=id=>({id,label:0,reps:2,blocks:[block([0,3,0,3,0,3,0,3,0])]});
  const fit=fitPolicy(TRAIN.map(row),0);a.ok(fit.candidates>0);
  a.throws(()=>fitPolicy([...TRAIN.slice(0,5).map(row),row(1)],0));
  a.throws(()=>evaluate([row(3),row(6)],0,fit.policy,"test"));
  a.equal(evaluate([row(1),row(6)],0,fit.policy,"test").sets.length,2);
});
