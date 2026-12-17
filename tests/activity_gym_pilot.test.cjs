// Research-only parser regressions; node --test tests/activity_gym_pilot.test.cjs
const test = require("node:test");
const assert = require("node:assert/strict");
const {parseSession} = require("../tools/benchmark_activity_gym_pilot.cjs");

const seq = (n, base=0) => Array.from({length:n}, (_,i) =>
  `1,${base+Math.floor(i/2)},${i},2,3`);
const read = rows => parseSession(rows.join("\n"),1);

test("preserves same-millisecond receipts and ordered block means",()=>{
  const s=read(["-1,0,-1,-1,0",...seq(250),"-2,125,-1,-1,0",...seq(250,126)]);
  assert.equal(s.windows.length,2);
  assert.equal(s.windows[0].y,0);
  assert.equal(s.windows[1].y,15);
  assert.equal(s.stats.duplicates,250);
  assert.equal(s.stats.samples,500);
  assert.ok(Math.abs(s.windows[0].v[0]-4.5)<1e-10);
  assert.ok(Math.abs(s.windows[0].v[72]-244.5)<1e-10);
});
test("mixed annotations do not restart a fixed window",()=>{
  const s=read([...seq(125),"-1,63,-1,-1,1",...seq(125,64),"-2,127,-1,-1,1"]);
  assert.equal(s.windows.length,1);
  assert.equal(s.windows[0].y,-1);
});
test("a receipt gap or backward jump discards partial window",()=>{
  for(const start of [3000,0]){
    const s=read([...seq(249,100),...seq(250,start)]);
    assert.equal(s.windows.length,1);
    assert.equal(s.stats.breaks,1);
    assert.equal(s.stats.discarded,249);
    assert.equal(s.windows[0].start,249);
  }
});
test("zero-span windows never enter training",()=>{
  const s=read(Array.from({length:250},()=>"1,50,1,2,3"));
  assert.equal(s.windows.length,0);
  assert.equal(s.stats.zeroSpan,1);
});
test("malformed rows or unmatched annotations fail closed",()=>{
  for(const row of ["-2,0,-1,-1,0","-1,0,-1,-1,15","-1,0,-1,-1,1","1,0,nan,2,3","1,0,,2,3"]){
    assert.throws(()=>read([row]));
  }
});
