'use strict';
// Research-only offline, aggregate event/command provenance audit. No BLE or network.
// Inputs must be private owner-authorized Gen5 JSONL captures. No workout labels.
function crc16(a){let c=65535;for(const x of a){c^=x;for(let i=0;i<8;i++)c=(c>>>1)^((c&1)?0xa001:0);}return c;}

function crc32(a){let c=0xffffffff;for(const x of a){c^=x;for(let i=0;i<8;i++)c=(c>>>1)^((c&1)?0xedb88320:0);}return(c^0xffffffff)>>>0;}

function fromHex(s){if(typeof s!=="string"||s.length%2||!/^[0-9a-f]*$/i.test(s))throw Error("invalid hex");return Array.from(s.match(/../g)||[],x=>parseInt(x,16));}

function toHex(a){return a.map(x=>x.toString(16).padStart(2,"0")).join("");}

function le(a,p,n){return a.slice(p,p+n).reduce((v,x,i)=>v+x*256**i,0);}

function bump(o,k){o[k]=(o[k]||0)+1;}

function header(a,dir){const n=le(a,2,2);if(a.length<8||a[0]!==170||a[1]!==1||a[4]!==dir||a[5]!==1-dir||n<8||n%4||n+8>65535||crc16(a.slice(0,6))!==le(a,6,2))throw Error("invalid AA01 header");return n+8;}

function payload(a,dir){if(header(a,dir)!==a.length)throw Error("invalid AA01 length");const b=a.slice(8,-4);if(crc32(b)!==le(a,a.length-4,4))throw Error("payload CRC mismatch");return b;}

function audit(rows,windowMs=250){
  if(!Number.isFinite(windowMs)||windowMs<=0||windowMs>1000)throw Error("invalid association window");
  const channels=new Set(["fd4b0003_cmd","fd4b0004_evt","fd4b0005_data"]),pending=new Map(),frames=[],mirrors=[],cmds=[];
  let lastT=-Infinity;
  for(const r of rows){
    if(r.type==="command_tx"||(r.type==="chunk"&&channels.has(r.char))){
      if(!Number.isFinite(r.t)||r.t<lastT)throw Error("nonmonotonic capture time");
      lastT=r.t;
    }
    if(r.type==="command_tx"){const b=payload(fromHex(r.frame),0);if(b.length<4||b[0]!==35||b[1]!==r.seq||b[2]!==r.opcode)throw Error("command log mismatch");cmds.push({t:r.t,opcode:r.opcode,seq:r.seq});}
    if(r.type==="frame"&&channels.has(r.frame?.char))mirrors.push(r.frame.char+":"+toHex(fromHex(r.frame.inner)));
    if(r.type!=="chunk"||!channels.has(r.char))continue;
    const a=fromHex(r.chunk);if(a.length!==r.len)throw Error("chunk length mismatch");
    let p=(pending.get(r.char)||[]).concat(a);
    while(p.length>=8){const n=header(p,1);if(p.length<n)break;frames.push({b:payload(p.slice(0,n),1),t:r.t,c:r.char});p=p.slice(n);}
    pending.set(r.char,p);
  }
  if([...pending.values()].some(a=>a.length))throw Error("incomplete inbound tail");
  if(frames.length!==mirrors.length||frames.some((f,i)=>f.c+":"+toHex(f.b)!==mirrors[i]))throw Error("raw/log frame mismatch");
  const result={frames:frames.length,frameMirrorMatched:true,windowMs,packetTypes:{},eventIds:{},commands:{},targetEvents:{},associations:{},status:"no_sport_semantics_assigned"};
  for(const c of cmds)bump(result.commands,c.opcode);
  for(const f of frames){
    const b=f.b;bump(result.packetTypes,b[0]);if(b[0]!==48)continue;
    if(b.length<4)throw Error("truncated event ID");
    const id=le(b,2,2);bump(result.eventIds,id);
    if(id!==123&&id!==124)continue;
    if(b.length<12)throw Error("truncated target event header");
    const n=le(b,10,2),body=b.slice(12,12+n),pad=b.slice(12+n);
    if(body.length!==n||pad.length>3)throw Error("target event length mismatch");
    const s=result.targetEvents[id]??={lengths:{},prefixes:{},padding:{},channels:{}};
    const prefix=toHex(body.slice(0,id===123?3:4));
    bump(s.lengths,`${b.length}/${n}`);bump(s.prefixes,prefix);bump(s.padding,`${pad.length}/${pad.every(v=>v===0)}`);bump(s.channels,f.c);
    const candidates=cmds.filter(c=>c.t<=f.t&&(f.t-c.t)*1000<=windowMs);
    const c=candidates.at(-1);
    let k=`${id}:no_unique_preceding_command`,dt=null;
    if(c&&candidates.filter(x=>x.t===c.t).length===1){
      dt=(f.t-c.t)*1000;
      const ack=frames.some(a=>a.c==="fd4b0003_cmd"&&a.b.length>=5&&a.b[0]===36&&a.b[2]===c.opcode&&a.b[3]===c.seq&&a.b[4]===1&&a.t>=c.t&&a.t<=f.t);
      k=`${id}:${c.opcode}:${prefix}:success_ack_before_event=${ack}`;
    }
    const g=result.associations[k]??={count:0,minMs:null,maxMs:null};g.count++;
    if(dt!==null){g.minMs=Math.round(Math.min(g.minMs??dt,dt)*1000)/1000;g.maxMs=Math.round(Math.max(g.maxMs??dt,dt)*1000)/1000;}
  }
  return result;
}

function selftest(){
  const equal=(a,b)=>{if(JSON.stringify(a)!==JSON.stringify(b))throw Error("test assertion");};
  const throws=(fn)=>{let ok=false;try{fn();}catch{ok=true;}if(!ok)throw Error("expected rejection");};
  function wire(b,dir){const n=b.length+4;const h=[170,1,n&255,n>>>8,dir,1-dir];let c=crc16(h);const p=crc32(b);return h.concat(c&255,c>>>8,b,[p&255,(p>>>8)&255,(p>>>16)&255,p>>>24]);}
  function event(id,body){const b=[48,1,id&255,id>>>8,0,0,0,0,0,0,body.length,0].concat(body);while(b.length%4)b.push(0);return b;}
  const ec="fd4b0004_evt",cc="fd4b0003_cmd";
  const tx={type:"command_tx",t:1,opcode:81,seq:7,frame:toHex(wire([35,7,81,1],0))};
  const ack=[36,2,81,7,1,0,0,0];
  const ev=event(124,[1,1,1,3,0,0,0,0,0,0,0,0]);
  const chunk=(b,c,t)=>({type:"chunk",t,char:c,len:b.length,chunk:toHex(b)});
  const mirror=(b,c)=>({type:"frame",frame:{char:c,inner:toHex(b)}});
  const a=[tx,chunk(wire(ack,1),cc,1.02),mirror(ack,cc),chunk(wire(ev,1),ec,1.03),mirror(ev,ec)];
  const res=audit(a);equal(res.targetEvents["124"].lengths,{"24/12":1});equal(res.associations["124:81:01010103:success_ack_before_event=true"].count,1);
  const w=wire(ev,1);equal(audit([chunk(w.slice(0,9),ec,1),chunk(w.slice(9),ec,1.01),mirror(ev,ec)]).eventIds,{"124":1});
  const bad=w.slice();bad[bad.length-1]^=1;throws(()=>audit([chunk(bad,ec,1),mirror(ev,ec)]));
  throws(()=>audit([chunk(w,ec,1),mirror(event(123,[1,0,0,0]),ec)]));
  throws(()=>audit([chunk(w.slice(0,9),ec,1)]));
  const malformed=ev.slice();malformed[10]=50;throws(()=>audit([chunk(wire(malformed,1),ec,1),mirror(malformed,ec)]));
  const late=audit([tx,chunk(w,ec,1.5),mirror(ev,ec)]);equal(late.associations["124:no_unique_preceding_command"].count,1);
  const noack=audit([tx,chunk(w,ec,1.03),mirror(ev,ec),chunk(wire(ack,1),cc,1.04),mirror(ack,cc)]);equal(noack.associations["124:81:01010103:success_ack_before_event=false"].count,1);
  const e123=event(123,[1,18,0,0,0,0,0,0]);equal(audit([chunk(wire(e123,1),ec,1),mirror(e123,ec)]).targetEvents["123"].prefixes,{"011200":1});
  const invalidTx={...tx,seq:8};throws(()=>audit([invalidTx]));
  return 10;
}

module.exports={audit,selftest};
if(require.main===module){
  const fs=require('node:fs');
  const args=process.argv.slice(2);
  if(args.length===1&&args[0]==='--self-test'){console.log(JSON.stringify({passed:selftest()}));}
  else {if(!args.length)throw Error('usage: node activity_event_provenance_v36.cjs CAPTURE.jsonl [...]');
    console.log(JSON.stringify(args.map(path=>audit(fs.readFileSync(path,'utf8').replace(/^\uFEFF/,'').split(/\r?\n/).filter(s=>s.trim()).map(JSON.parse))),null,2));}
}
