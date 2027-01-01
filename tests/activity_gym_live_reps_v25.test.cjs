"use strict";
const test=require("node:test"),a=require("node:assert/strict");
const {DOMAIN,LiveRepetitionReference,replay}=require("../tools/activity_gym_live_reps_v25.cjs");
const wave=Array.from({length:240},(_,i)=>{const x=4*Math.sin(i*Math.PI/10),y=3*Math.cos(i*Math.PI/10),z=8+x;return [x,y,z,Math.hypot(x,y,z)]});
test("incremental counters reproduce every frozen-policy prefix and V19 closure",()=>{
  for(const label of [0,7,10])a.equal(replay(wave,label).prefixes,240);
});
test("unsupported exercise and sensor domain reject",()=>{
  a.throws(()=>new LiveRepetitionReference(1,DOMAIN));
  a.throws(()=>new LiveRepetitionReference(0,"strap-r21"));
});
test("gap or reordered input censors and never finalizes",()=>{
  const c=new LiveRepetitionReference(0,DOMAIN);
  c.ingest(0,wave[0]);a.equal(c.ingest(2,wave[1]).reason,"censored");
  a.equal(c.finish(true).count,null);a.throws(()=>c.ingest(3,wave[2]));
});
test("nonfinite samples censor",()=>{
  const c=new LiveRepetitionReference(7,DOMAIN);
  a.equal(c.ingest(0,[1,2,3,NaN]).reason,"censored");
});
test("EOF without observed end is censoring",()=>{
  const c=new LiveRepetitionReference(10,DOMAIN);
  wave.forEach((v,i)=>c.ingest(i,v));
  a.equal(c.finish(false).reason,"censored");
});
test("live evidence is provisional, closed stream cannot accept more",()=>{
  const c=new LiveRepetitionReference(0,DOMAIN);
  a.equal(c.ingest(0,wave[0]).provisional,true);
  a.equal(c.finish(true).provisional,false);
  a.throws(()=>c.ingest(1,wave[1]));a.throws(()=>c.finish(true));
});
test("input copies prevent later mutation of end-of-set evidence",()=>{
  const c=new LiveRepetitionReference(0,DOMAIN),x=wave[0].slice();
  c.ingest(0,x);x[0]=999;
  a.equal(c.positions[0][0],wave[0][0]);
});
