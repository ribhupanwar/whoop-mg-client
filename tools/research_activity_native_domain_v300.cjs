"use strict";
// V297-V300 native domain adapter, research only. No raw captures committed.
function nativeAPI(){
 const channels=new Set(["fd4b0003_cmd","fd4b0004_evt","fd4b0005_data"]);
 const u16=(b,i)=>b[i]+256*b[i+1];
 const u32=(b,i)=>(b[i]+256*b[i+1]+65536*b[i+2]+16777216*b[i+3])>>>0;
 const i16=(b,i)=>{const n=u16(b,i);return n>=32768?n-65536:n;};
 function crc16(b){let c=65535;for(const x of b){c^=x;for(let k=0;k<8;k++)c=(c>>>1)^((c&1)?0xa001:0);}return c;}
 function crc32(b){let c=0xffffffff;for(const x of b){c^=x;for(let k=0;k<8;k++)c=(c>>>1)^((c&1)?0xedb88320:0);}return (c^0xffffffff)>>>0;}
 function hex(s){if(typeof s!=="string"||s.length%2||!/^[a-f0-9]*$/i.test(s))throw Error("hex");return Array.from({length:s.length/2},(_,i)=>parseInt(s.slice(i*2,i*2+2),16));}
 function reassemble(records){
   const pending=new Map(),frames=[],logged=[];
   for(const r of records){
     if(r.type==="frame"&&channels.has(r.frame?.char))logged.push({channel:r.frame.char,bytes:hex(r.frame.inner)});
     if(r.type!=="chunk"||!channels.has(r.char))continue;
     const a=hex(r.chunk);if(a.length!==r.len)throw Error("chunk length");
     const b=pending.get(r.char)??[];b.push(...a);pending.set(r.char,b);
     while(b.length>=8){
       const n=u16(b,2),total=n+8;
       if(b[0]!==170||b[1]!==1||u16(b,4)!==1||n<8||n%4||total>65535||crc16(b.slice(0,6))!==u16(b,6))throw Error("header CRC or envelope");
       if(b.length<total)break;
       const bytes=b.slice(8,total-4);if(crc32(bytes)!==u32(b,total-4))throw Error("payload CRC");
       frames.push({channel:r.char,bytes});b.splice(0,total);
     }
   }
   if([...pending.values()].some(b=>b.length))throw Error("incomplete tail");
   if(frames.length!==logged.length||frames.some((f,i)=>f.channel!==logged[i].channel||f.bytes.length!==logged[i].bytes.length||f.bytes.some((v,j)=>v!==logged[i].bytes[j])))throw Error("frame log mismatch");
   return frames;
 }
 function decode(b){
   if(b.length!==1232||b[0]!==43||b[1]!==21)return {reason:"length_or_route"};
   const a=u16(b,16),g=u16(b,622),tick=u32(b,7)*32768+u16(b,11),index=u32(b,3);
   if(a>100||g>100||!(a||g)||u16(b,11)>=32768)return {reason:"invalid_header"};
   const rails=[0,0],samples=[];
   for(const [n,offsets,k] of [[a,[20,220,420],0],[g,[632,832,1032],1]])for(let i=0;i<n;i++)if(offsets.some(o=>[-32768,32767].includes(i16(b,o+2*i))))rails[k]++;
   const header={a,g,tick,index,rails};
   if(a!==100||g!==100)return {...header,reason:"partial"};
   if(b[13]!==4||u16(b,14)!==100||u16(b,18)!==3||u16(b,620)!==100||b[624]!==5||b[625]!==2||b.slice(626,632).some(x=>x!==0))return {...header,reason:"configuration"};
   if(rails.some(Boolean))return {...header,reason:"saturation"};
   for(let i=0;i<100;i++){
     const z=[20,220,420,632,832,1032].map(o=>i16(b,o+2*i));
     samples.push(z.map((x,j)=>j<3?x/4096:x*2000/32768));
   }
   return {...header,reason:"qualified",samples};
 }
 function downsample(samples){if(samples.length%2||samples.some(a=>a.length!==6||a.some(x=>!Number.isFinite(x))))throw Error("sample shape");const out=[];for(let i=0;i<samples.length;i+=2)out.push(samples[i].map((x,j)=>(x+samples[i+1][j])/2));return out;}
 function audit(records){
   const frames=reassemble(records),live=frames.filter(f=>f.bytes[0]===43&&f.bytes[1]===21),counts={},runs=[];let current=[],last=null,headers=0,a=0,g=0,ar=0,gr=0,timePairs=0,indexPairs=0;
   function end(){if(current.length)runs.push(current);current=[];}
   for(const f of live){
     const x=decode(f.bytes);counts[x.reason]=(counts[x.reason]??0)+1;
     if(x.a!==undefined){headers++;a+=x.a;g+=x.g;ar+=x.rails[0];gr+=x.rails[1];}
     if(last){timePairs+=Number(x.tick===last.tick+32768);indexPairs+=Number(x.index===(last.index+1)>>>0);}
     if(x.reason!=="qualified"){end();last=x;continue;}
     if(!last||x.tick!==last.tick+32768||x.index!==((last.index+1)>>>0)||last.reason!=="qualified")end();
     current.push(x.samples);last=x;
   }
   end();
   const seconds=runs.map(r=>r.length),rows=runs.map(r=>downsample(r.flat()));
   if(rows.some((r,i)=>r.length!==seconds[i]*50))throw Error("resample conservation");
   return {scope:"CRC-reassembled live R21 clock and units adapter; no fitted native classifier",crcValidFrames:frames.length,liveR21:live.length,headers,accelVectors:a,gyroVectors:g,accelRailVectors:ar,gyroRailVectors:gr,contiguousTimePairs:timePairs,consecutiveIndexPairs:indexPairs,qualification:counts,qualifiedRunSeconds:seconds,downsampledRows:rows.reduce((n,r)=>n+r.length,0),tenSecondWindows:seconds.reduce((n,s)=>n+Math.floor(s/10),0),domain:"mg-live-r21-50hz-pairmean-g-dps",labelsEmitted:0,countsEmitted:0,workoutsPersisted:0};
 }
 return {crc16,crc32,decode,downsample,reassemble,audit};
}
module.exports=nativeAPI();
if(require.main===module){
 const fs=require("node:fs"),path=process.argv[2];
 if(!path||process.argv.length!==3)throw Error("PRIVATE_CAPTURE.jsonl");
 const records=fs.readFileSync(path,"utf8").split(/\r?\n/).filter(x=>x.trim()).map(JSON.parse);
 console.log(JSON.stringify(module.exports.audit(records),null,2));
}
