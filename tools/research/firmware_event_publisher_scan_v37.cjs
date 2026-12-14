// Read-only pinned firmware event candidate scanner. No band access or binary export.
"use strict";
function check(ok,msg){if(!ok)throw Error(msg);}

function hex(n){return "0x"+n.toString(16);}

function branch(h,k,pc){
 if((h&0xf800)!==0xf000)return null;
 const kind=(k&0xd000)===0xd000?"BL":(k&0xd000)===0x9000?"B.W":null;
 if(!kind)return null;
 const s=(h>>>10)&1,j1=(k>>>13)&1,j2=(k>>>11)&1,i1=1^(j1^s),i2=1^(j2^s);
 const x=s*2**24+i1*2**23+i2*2**22+(h&1023)*4096+(k&2047)*2;
 return {kind,target:pc+4+x-(s?2**25:0)};
}

function expandImm(v){
 if(v<1024){const b=v&255;switch(v>>>8){case 0:return b;case 1:return ((b<<16)|b)>>>0;case 2:return ((b<<24)|(b<<8))>>>0;case 3:return Math.imul(b,0x01010101)>>>0;}}
 const b=128|(v&127),r=(v>>>7)&31;return ((b>>>r)|(b<<(32-r)))>>>0;
}

function imm12(h,k){return ((h>>>10)&1)*2048+((k>>>12)&7)*256+(k&255);}

function immediate(h,k){
 if((h&0xf800)===0x2000)return {kind:"MOVS",reg:(h>>>8)&7,value:h&255,width:2};
 if(k===null||(k&0x8000))return null;
 if((h&0xfbf0)===0xf240)return {kind:"MOVW",reg:(k>>>8)&15,value:(h&15)*4096+imm12(h,k),width:4};
 if((h&0xfbef)===0xf04f)return {kind:"MOV.W",reg:(k>>>8)&15,value:expandImm(imm12(h,k)),width:4};
 return null;
}

function literal(h,k,pc){
 const aligned=(pc+4)&~3;
 if((h&0xf800)===0x4800)return {reg:(h>>>8)&7,loc:aligned+(h&255)*4};
 if(k!==null&&(h===0xf8df||h===0xf85f))return {reg:k>>>12,loc:aligned+(h===0xf8df?1:-1)*(k&4095)};
 return null;
}

function scan(bytes,{base=0x49000,signal=0x4a,slot=0x1009213c,targets={allocation:0xa3c7c,allocator:0x985bc,publish:0x9830c,register:0x983d4,copy:0x400,process:0x58dd8},cap=256}={}){
 check(bytes instanceof Uint8Array&&bytes.length>=4&&bytes.length%2===0,"invalid image");
 check(Number.isInteger(cap)&&cap>0&&cap<=1024,"invalid cap");
 check(Number.isInteger(signal)&&signal>=0&&signal<=0xffff,"invalid signal");
 check(Number.isSafeInteger(base)&&base>=0&&base%2===0,"invalid static base");
 const d=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),n=bytes.length,h=p=>p>=0&&p+2<=n?d.getUint16(p,true):null,word=p=>p>=0&&p+4<=n?d.getUint32(p,true):null;
 const groups={},targetMap=new Map();
 for(const [name,t] of Object.entries(targets)){targetMap.set(t,name);groups["branch_"+name]={total:0,candidates:[]};}
 for(const name of ["signal_arg_candidates","signal_arg_near_allocation","static_header","static_header_pointer_literal_load","context_slot_literal_load","class_store","class_offset_arithmetic","context_copy_size_near_copy"])groups[name]={total:0,candidates:[]};
 function add(name,row){const g=groups[name];g.total++;if(g.candidates.length<cap)g.candidates.push(row);}
 const fixedHeaders=new Set(),slotLiterals=new Set(),signalImms=new Map(),copyImms=new Map();
 // Static message objects can be halfword-aligned (observed 0x19a at 0xd0506).
 // A zero-refcount/pool candidate is a 4-byte header, not necessarily a word-aligned object.
 for(let p=0;p+4<=n;p+=2){
  const w=word(p);
  if(w===signal){fixedHeaders.add(p);add("static_header",{file_offset:hex(p),static_address:hex(base+p),word_aligned:p%4===0});}
  if(p%4===0&&w===slot)slotLiterals.add(p);
 }
 const interesting=new Set([0xa00,0xa10,0xa12,0xa15,0x1a00,0x1a10,0x1a12,0x1a15]);
 for(let p=0;p+2<=n;p+=2){
  const a=h(p),b=h(p+2),m=immediate(a,b);
  if(m&&m.reg===2&&m.value===signal){signalImms.set(p,m);add("signal_arg_candidates",{file_offset:hex(p),kind:m.kind,register:m.reg});}
  if(m&&m.reg===2&&m.value>=0x1a16&&m.value<=0x10000)copyImms.set(p,m);
  if(b===null)continue;
  const op=a&0xfff0;
  if([0xf880,0xf8a0,0xf8c0].includes(op)&&(a&15)!==15){
   const size=op===0xf880?1:op===0xf8a0?2:4,off=b&4095;
   if(off<=0xa15&&0xa15<off+size)add("class_store",{file_offset:hex(p),base_register:a&15,value_register:b>>>12,displacement:hex(off),width:size});
  }
  if(m&&m.kind!=="MOVS"&&interesting.has(m.value))add("class_offset_arithmetic",{file_offset:hex(p),kind:m.kind,register:m.reg,value:hex(m.value)});
  if((b&0x8000)===0&&(a&0xfbf0)===0xf200&&interesting.has(imm12(a,b)))add("class_offset_arithmetic",{file_offset:hex(p),kind:"ADDW",source:a&15,register:(b>>>8)&15,value:hex(imm12(a,b))});
  if((b&0x8000)===0&&(a&0xfbf0)===0xf100){const v=expandImm(imm12(a,b));if(interesting.has(v))add("class_offset_arithmetic",{file_offset:hex(p),kind:"ADD.W",source:a&15,register:(b>>>8)&15,value:hex(v)});}
 }
 const controls={},controlSites={0xa3c82:"allocator",0xff44:"allocation",0xff5c:"publish",0x47386:"register",0x4738e:"register",0x77836:"copy",0x476fa:"process"};
 for(let p=0;p+2<=n;p+=2){
  const a=h(p),b=h(p+2),l=literal(a,b,p);
  if(l&&l.reg!==15&&l.loc%4===0){
   const w=word(l.loc);
   if(w!==null&&fixedHeaders.has(w-base))add("static_header_pointer_literal_load",{file_offset:hex(p),literal_file_offset:hex(l.loc),header_file_offset:hex(w-base),register:l.reg});
   if(slotLiterals.has(l.loc))add("context_slot_literal_load",{file_offset:hex(p),literal_file_offset:hex(l.loc),register:l.reg});
  }
  if(b===null)continue;
  const br=branch(a,b,p);if(!br||!targetMap.has(br.target))continue;
  const name=targetMap.get(br.target),row={file_offset:hex(p),kind:br.kind,target:hex(br.target)};
  add("branch_"+name,row);
  if(controlSites[p]===name)controls[hex(p)]=true;
  if(name==="allocation"||name==="allocator"||name==="copy"){
   const imms=name==="copy"?copyImms:signalImms;
   for(let q=Math.max(0,p-24);q<p;q+=2){
    const m=imms.get(q);if(!m||q+m.width>p)continue;
    add(name==="copy"?"context_copy_size_near_copy":"signal_arg_near_allocation",{...row,immediate_site:hex(q),immediate:hex(m.value),distance:p-q,argument_proven:false});
   }
  }
 }
 for(const [p,name] of Object.entries(controlSites))if(targets[name]!==undefined&&Number(p)<n&&!Object.hasOwn(controls,hex(Number(p))))controls[hex(Number(p))]=false;
 for(const g of Object.values(groups))g.truncated=g.total>g.candidates.length;
 return {format:"STRAP_FIRMWARE_EVENT_PUBLISHER_V37",scope:"Halfword-aligned encoding/static literal candidates only. No instruction boundary, register dataflow, runtime mapping or publisher proof. Static headers require zero pool and reference bytes. Nearby immediates are not established arguments.",image_bytes:n,static_base:hex(base),signal:hex(signal),positive_controls:controls,groups};
}

function selfTest(){
 let tests=0;
 check(branch(0xf7ff,0xfffe,0x100).target===0x100&&branch(0xf000,0xf805,2).target===16,"signed BL");tests++;
 check(branch(0xf000,0xb805,2).kind==="B.W"&&branch(0xf000,0x8000,2)===null,"wide branch and conditional rejection");tests++;
 check(immediate(0x224a,null).value===0x4a&&immediate(0xf240,0x024a).value===0x4a&&immediate(0xf04f,0x024a).value===0x4a,"MOV forms");tests++;
 check(expandImm(0xd80)===0x1000&&expandImm(0x1a5)===0xa500a5,"modified immediate expansion");tests++;
 check(literal(0x4801,null,0).loc===8&&literal(0xf85f,0x3004,8).loc===8,"literal PC addressing");tests++;
 const b=new Uint8Array(96),d=new DataView(b.buffer),w=(o,v)=>d.setUint16(o,v,true);
 w(0,0x224a);w(2,0xf000);w(4,0xf805);w(6,0x4802);
 d.setUint32(16,0x49020,true);d.setUint32(32,0x4a,true);
 w(24,0xf884);w(26,0x3a15);
 w(36,0x4901);d.setUint32(44,0x1009213c,true);
 const r=scan(b,{targets:{allocation:16},cap:8});
 check(r.groups.branch_allocation.total===1&&r.groups.signal_arg_near_allocation.total===1,"branch and signal proximity");tests++;
 check(r.groups.static_header_pointer_literal_load.total===1&&r.groups.context_slot_literal_load.total===1,"header and context pointer");tests++;
 check(r.groups.class_store.total===1,"class-byte overlap");tests++;
 const c=new Uint8Array([0x4a,0x22,0x4a,0x22,0x4a,0x22,0,0]),v=scan(c,{targets:{},cap:1});
 check(v.groups.signal_arg_candidates.total===3&&v.groups.signal_arg_candidates.truncated,"cap accounting");tests++;
 const u=new Uint8Array(64),v2=new DataView(u.buffer);
 v2.setUint16(0,0x4901,true); // LDR r1 from aligned literal at +8
 v2.setUint32(8,0x49016,true); // points to a halfword-only aligned header
 v2.setUint32(22,0x19a,true);
 const q=scan(u,{signal:0x19a,targets:{},cap:8});
 check(q.groups.static_header.candidates.some(x=>x.file_offset==="0x16"&&x.word_aligned===false),"halfword header");
 check(q.groups.static_header_pointer_literal_load.candidates.some(x=>x.file_offset==="0x0"&&x.register===1&&x.header_file_offset==="0x16"),"halfword header literal reference");
 tests++;
 let invalid=0;for(const signal of [-1,65536,1.5])try{scan(u,{signal});}catch{invalid++;}
 check(invalid===3,"invalid signal rejection");tests++;
 return tests;
}

const SHA="74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80";
const SIZE=1734960;
if(require.main===module){
 if(process.argv.length===3&&process.argv[2]==="--self-test"){console.log(JSON.stringify({fixtureGroupsPassed:selfTest()}));}
 else {
  check(process.argv.length===3||(process.argv.length===5&&process.argv[3]==="--signal"&&/^0x[0-9a-fA-F]{1,4}$/.test(process.argv[4])),"Usage: node firmware_event_publisher_scan_v37.cjs EXPANDED_REFERENCE_IMAGE [--signal 0xNNNN]");
  const signal=process.argv.length===5?Number(process.argv[4]):0x4a;
  const fs=require("node:fs"),crypto=require("node:crypto"),fd=fs.openSync(process.argv[2],"r");
  let bytes;try{const st=fs.fstatSync(fd);check(st.isFile()&&st.size===SIZE,"unexpected firmware size");bytes=fs.readFileSync(fd);}finally{fs.closeSync(fd);}
  check(bytes.length===SIZE&&crypto.createHash("sha256").update(bytes).digest("hex")===SHA,"pinned firmware hash mismatch");
  const report=scan(bytes,{signal});report.image_sha256=SHA;report.runtime_mapping_verified=false;report.producer_verified=false;report.installed_firmware_equivalence_verified=false;report.manufacturer_authenticity_verified=false;report.installation_authorized=false;
  console.log(JSON.stringify(report,null,2));
 }
}
module.exports={scan,branch,immediate,literal,selfTest};
