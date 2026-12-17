// node --test tests/activity_gym_set_decoder.test.cjs
function selfTests(api) {
  const {decodeSets,matchSets,scoreSession,calibrateSetDecoder}=api;
  function eq(a,b){if(JSON.stringify(a)!==JSON.stringify(b))throw Error("assert: "+JSON.stringify(a)+" != "+JSON.stringify(b));}
  function ok(a){if(!a)throw Error("assert false");}
  function throws(f){let yes=false;try{f()}catch{yes=true;}ok(yes);}
  const p={enter:.9,exit:.85,on:2,off:2};
  const w=(i,work,y=15,block=0)=>({block,start:i*10,end:i*10+9,startT:i*100,endT:i*100+90,work,y});
  const t=(start,end,block=0)=>({block,endBlock:block,start:start*10,end:end*10+9,startT:start*100,endT:(end+1)*100});
  let n=0;
  const test=(name,fn)=>{fn();n++;};
  test("causal prefix and separate confirmation",()=>{
    const v=[.1,.95,.96,.86,.2,.1].map((x,i)=>w(i,x));
    eq(decodeSets(v.slice(0,5),p).events,[]);
    const a=decodeSets(v,p).events;
    eq(a,[{block:0,start:10,startT:100,confirmT:290,end:39,endT:400,endConfirmT:590}]);
    eq(decodeSets([...v,w(6,.99),w(7,.99)],p).events,a);
  });
  test("gaps and session censoring",()=>{
    const a=decodeSets([w(0,.99),w(1,.99),w(3,.99),w(4,.99)],p);
    eq(a.events,[]);eq(a.censored.map(x=>x.reason),["discontinuity","session_end"]);
    eq(a.coverage,[{block:0,start:0,end:19},{block:0,start:30,end:49}]);
    eq(scoreSession({windows:[w(0,.99),w(2,.99)],truth:[t(0,2)]},p).excludedTruth,1);
  });
  test("hysteresis does not rearm in ambiguous band",()=>{
    eq(decodeSets([w(0,.87),w(1,.87),w(2,.95),w(3,.87)],p).events,[]);
    eq(decodeSets([w(0,.87),w(1,.87),w(2,.95),w(3,.87)],p).censored,[]);
  });
  test("malformed and out-of-order windows fail closed",()=>{
    throws(()=>decodeSets([w(0,NaN)],p));
    throws(()=>decodeSets([w(1,.95),w(0,.95)],p));
    throws(()=>decodeSets([], {...p,exit:1}));
  });
  test("maximum-cardinality match avoids greedy false miss",()=>{
    const e=[{block:0,start:0,end:19},{block:0,start:20,end:25}];
    const q=[{block:0,start:0,end:5},{block:0,start:6,end:25}];
    // Greedy highest IoU chooses (0,1), leaving only one pair; DP retains two.
    eq(matchSets(e,q,.3).map(x=>[x.i,x.j]),[[0,0],[1,1]]);
    eq(matchSets(e,[{block:1,start:0,end:9}]),[]);
  });
  test("early confirmation is not negative latency cancellation",()=>{
    const s={windows:[.95,.95,.95,.95,.1,.1].map((x,i)=>w(i,x)),truth:[t(2,3)]};
    const m=scoreSession(s,p);eq(m.matched,1);eq(m.early,1);eq(m.earlyLeadMs,10);eq(m.lateDelayMs,0);
  });
  test("rest duration is measured only for consecutive matched pairs",()=>{
    const s={windows:[.1,.95,.95,.1,.1,.95,.95,.1,.1].map((x,i)=>w(i,x)),truth:[t(1,2),t(5,6)]};
    const m=scoreSession(s,p);eq(m.matched,2);eq(m.restPairs,1);eq(m.restAbsMs,0);
  });
  test("rest timing excludes gaps even within a receipt block",()=>{
    const s={windows:[w(0,.95),w(1,.95),w(2,.1),w(3,.1),w(6,.95),w(7,.95),w(8,.1),w(9,.1)],truth:[t(0,1),t(6,7)]};
    const m=scoreSession(s,p);eq(m.matched,2);eq(m.restPairs,0);
  });
  test("test cohort cannot tune policy; overlapping participants rejected",()=>{
    const s=(id,x)=>({id,windows:[.1,.95,.95,.1,.1,.1].map((v,i)=>w(i,v*x,i===1||i===2?0:15)),truth:[t(1,2)]});
    const a=calibrateSetDecoder([s(1,1)],[s(2,1)],.9);
    const b=calibrateSetDecoder([s(1,1)],[s(3,.1)],.9);
    eq(a.selected.policy,b.selected.policy);ok(a.selected.calibration.matched>=a.baseline.calibration.matched);
    throws(()=>calibrateSetDecoder([s(1,1)],[s(1,1)],.9));
  });
  return n;
}
const test=require('node:test');
const assert=require('node:assert/strict');
const api=require('../tools/activity_gym_set_decoder.cjs');
test('nine causal decoder regressions',()=>assert.equal(selfTests(api),9));
