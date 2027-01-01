"use strict";
const {test}=require("node:test"),assert=require("node:assert/strict"),m=require("../tools/research_activity_native_domain_v300.cjs");
function block(i){
 const b=Buffer.alloc(1232);b[0]=43;b[1]=21;b.writeUInt32LE(i>>>0,3);b.writeUInt32LE(1000+i,7);b.writeUInt16LE(42,11);b[13]=4;b.writeUInt16LE(100,14);b.writeUInt16LE(100,16);b.writeUInt16LE(3,18);b.writeUInt16LE(100,620);b.writeUInt16LE(100,622);b[624]=5;b[625]=2;
 for(let j=0;j<100;j++){b.writeInt16LE(4096,420+j*2);b.writeInt16LE(16384,632+j*2);}
 return b;
}
function record(b){
 const h=Buffer.from([170,1,0,0,1,0,0,0]);h.writeUInt16LE(b.length+4,2);h.writeUInt16LE(m.crc16(h.subarray(0,6)),6);
 const c=Buffer.alloc(4);c.writeUInt32LE(m.crc32(b));const a=Buffer.concat([h,b,c]),char="fd4b0005_data";
 return [{type:"chunk",char,len:500,chunk:a.subarray(0,500).toString("hex")},{type:"chunk",char,len:a.length-500,chunk:a.subarray(500).toString("hex")},{type:"frame",frame:{char,inner:b.toString("hex")}}];
}
test("native 100 Hz units, pair mean and exact vector conservation",()=>{const r=m.decode(block(0));assert.equal(r.reason,"qualified");assert.deepEqual(r.samples[0],[0,0,1,1000,0,0]);assert.equal(m.downsample(r.samples).length,50);const a=m.audit(Array.from({length:10},(_,i)=>record(block(i))).flat());assert.equal(a.tenSecondWindows,1);assert.equal(a.downsampledRows,500);assert.equal(a.labelsEmitted,0);});
test("clock gap, partial and rail never bridge",()=>{const a=block(2),b=block(4);a.writeUInt16LE(99,622);b.writeInt16LE(32767,632);const p=m.audit([block(0),block(1),a,block(3),b,block(6)].flatMap(record));assert.deepEqual(p.qualifiedRunSeconds,[2,1,1]);assert.equal(p.qualification.partial,1);assert.equal(p.qualification.saturation,1);assert.equal(p.tenSecondWindows,0);});
test("CRC, frame witnesses and incomplete tails fail closed",()=>{const r=record(block(0));const bad=[...r];bad[0]={...r[0],chunk:r[0].chunk.slice(0,-2)+"ff"};assert.throws(()=>m.audit(bad));assert.throws(()=>m.audit(r.slice(0,1)));assert.throws(()=>m.audit(r.slice(0,2)));});
