"use strict";
const test=require("node:test"), assert=require("node:assert/strict");
const {alignment,describeCycle}=require("../tools/activity_gym_variable_cycle_v37.cjs");
function fixtureTests(assert,align,describe){
  function fixture(periods,opts={}){
    const phase=[];for(const p of periods)for(let i=0;i<p;i++)phase.push(2*Math.PI*i/p);
    while(phase.length%25)phase.push(0);
    const windows=[];for(let i=0;i<phase.length;i+=25){
      const v=phase.slice(i,i+25).flatMap((p,k)=>opts.flat?[1,2,3]:[Math.sin(p),opts.single?0:.8*Math.cos(p+.2),9+.25*Math.sin(p+.8)]);
      windows.push({block:0,start:i*10,end:i*10+249,v});
    }
    return {windows,event:{block:0,start:0,end:windows.at(-1).end,label:0}};
  }
  const variable=fixture([20,27,36,25,18,28,35,24]);
  const a=align(variable.windows,variable.event);
  assert(a.reason==="qualified","variable tempo qualifies: "+a.reason);
  assert(a.support>=2&&a.cycles.length>=3&&a.coverage>=.5,"consensus and coverage");
  assert(Math.max(...a.cycles.map(c=>c.duration))/Math.min(...a.cycles.map(c=>c.duration))>1.35,"observed variable tempo");
  assert(JSON.stringify(describe(variable.windows,variable.event))===JSON.stringify(describe(variable.windows,{...variable.event,label:10,reps:999})),"label blind");
  assert(a.descriptor.every(Number.isFinite)&&a.descriptor.length===147,"fixed finite descriptor length "+a.descriptor.length);
  const missing=variable.windows.filter((_,i)=>i!==2);
  assert(align(missing,variable.event).reason==="invalid-or-gapped-windows","missing window");
  const corrupt=variable.windows.map(w=>({...w,v:w.v.slice()}));corrupt[2].v[0]=NaN;
  assert(align(corrupt,variable.event).descriptor===null,"invalid sample");
  const flat=fixture([25,25,25,25],{flat:true});
  assert(align(flat.windows,flat.event).reason==="no-motion","flat signal");
  const fixed=fixture([25,25,25,25,25,25]);
  assert(align(fixed.windows,fixed.event).reason==="qualified","fixed tempo");
  const none=fixture([25]);
  assert(align(none.windows,none.event).descriptor===null,"short input");
  return {assertions:10,variableCycles:a.cycles.length,coverage:a.coverage,support:a.support,features:a.descriptor.length};
}
test("V37-V38 bounded variable cycle alignment and conservative axis consensus",()=>fixtureTests((ok,msg)=>assert.ok(ok,msg),alignment,describeCycle));

test("V39 keeps legacy and variable evidence separate with explicit missingness",()=>{
  const {combineDescriptors:h}=require("../tools/activity_gym_variable_cycle_v37.cjs");
  const a=Array(144).fill(3),b=Array(147).fill(2);
  assert.equal(h(null,null),null);
  assert.equal(h(a,null).length,293);
  assert.deepEqual(h(null,b).slice(0,2),[0,1]);
  assert.deepEqual(h(a,b).slice(0,2),[1,1]);
  assert.ok(h(a,null).slice(146).every(x=>x===0));
  assert.ok(h(null,b).slice(2,146).every(x=>x===0));
  assert.throws(()=>h([NaN],b));
});
