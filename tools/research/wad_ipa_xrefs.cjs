'use strict';
// Pinned read-only static WAD reference census. No network access, executable export or model execution.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e", SIZE=218610240, HIT_LIMIT=64;
const SEEDS={
  "sipUploadPath": 4461183376,
  "spectrumPacketName": 4461097888,
  "sipRequestDescriptor": 4472721444,
  "sensorEnvelopeDescriptor": 4472663416,
  "processNowFeatureDescriptor": 4472723476,
  "processNowFeatureAccessor": 4324714460,
  "newWorkoutDTODescriptor": 4472315996,
  "newWorkoutDTOAccessor": 4298694500,
  "activityDetectedAccessor": 4428434960,
  "activityDetectedCodingKeysAccessor": 4428434992,
  "detectionSettingsRequestAccessor": 4420758336,
  "detectionSettingsServiceAccessor": 4420760128,
  "detectionPreferencesDescriptor": 4473495876
};
function requireValue(condition,message){if(!condition)throw new Error(message);}

function viewOf(bytes){return new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);}

function readLayout(bytes){
  const d=viewOf(bytes),n=bytes.byteLength,u32=p=>d.getUint32(p,true);
  const u64=p=>{const x=u32(p)+4294967296*u32(p+4);requireValue(Number.isSafeInteger(x),"unsafe Mach-O integer");return x;};
  const name=p=>{let s="";for(let i=0;i<16&&bytes[p+i];i++)s+=String.fromCharCode(bytes[p+i]);return s;};
  requireValue(n>=32&&u32(0)===0xfeedfacf&&u32(4)===0x0100000c,"expected ARM64 Mach-O");
  const count=u32(16),end=32+u32(20);requireValue(count<=4096&&end<=n,"invalid load commands");
  let pos=32,base=null,text=null,funcs=null;
  for(let i=0;i<count;i++){
    requireValue(pos+8<=end,"short load command");
    const cmd=u32(pos),size=u32(pos+4);requireValue(size>=8&&pos+size<=end,"bad command size");
    if(cmd===0x19){
      requireValue(size>=72,"short segment");
      const vm=u64(pos+24),vs=u64(pos+32),fo=u64(pos+40),fs=u64(pos+48),ns=u32(pos+64);
      requireValue(fs<=vs&&fo+fs<=n&&72+80*ns<=size,"invalid segment bounds");
      if(name(pos+8)==="__TEXT"){
        requireValue(base===null,"duplicate __TEXT");base=vm;
        for(let j=0;j<ns;j++){
          const at=pos+72+j*80;if(name(at)!=="__text")continue;
          const va=u64(at+32),len=u64(at+40),off=u32(at+48);
          requireValue(text===null&&len>0&&len%4===0&&va%4===0&&off%4===0&&off>=fo&&off+len<=fo+fs&&va>=vm&&va+len<=vm+vs,"bad text section");text={va,off,len};
        }
      }
    }else if(cmd===0x26){
      requireValue(size>=16&&funcs===null,"invalid LC_FUNCTION_STARTS");
      funcs={off:u32(pos+8),len:u32(pos+12)};requireValue(funcs.len>0&&funcs.off+funcs.len<=n,"function starts out of bounds");
    }
    pos+=size;
  }
  requireValue(pos===end&&base!==null&&text&&funcs,"missing Mach-O layout");
  const starts=[];let current=base,value=0,factor=1,terminated=false;
  for(let p=funcs.off;p<funcs.off+funcs.len;p++){
    const b=bytes[p];value+=(b&127)*factor;requireValue(Number.isSafeInteger(value),"invalid ULEB128");
    if(b&128){factor*=128;requireValue(Number.isSafeInteger(factor),"ULEB128 overflow");continue;}
    if(value===0){requireValue(factor===1,"noncanonical terminator");terminated=true;break;}
    current+=value;requireValue(Number.isSafeInteger(current)&&current>=text.va&&current<text.va+text.len&&current%4===0,"invalid function start");
    starts.push(current);value=0;factor=1;
  }
  requireValue(terminated&&starts.length>0,"missing function starts or terminator");
  return {text,starts};
}

function signed(n,bits){return n>=2**(bits-1)?n-2**bits:n;}

function spanAt(starts,pc,end){let lo=0,hi=starts.length;while(lo<hi){const mid=Math.floor((lo+hi)/2);if(starts[mid]<=pc)lo=mid+1;else hi=mid;}return lo===0?[null,starts[0]??end]:[starts[lo-1],starts[lo]??end];}

function scanText(bytes,va,starts,seeds,cap=HIT_LIMIT){
  requireValue(bytes.byteLength%4===0&&va%4===0&&Number.isSafeInteger(va),"unaligned text");
  requireValue(starts.every((x,i)=>Number.isSafeInteger(x)&&x%4===0&&x>=va&&x<va+bytes.byteLength&&(i===0||x>starts[i-1])),"invalid starts");
  requireValue(Number.isInteger(cap)&&cap>0&&cap<=256,"invalid hit cap");
  const entries=Object.entries(seeds);requireValue(entries.length>0&&entries.length<=64&&entries.every(([,x])=>Number.isSafeInteger(x)&&x>=0),"invalid seeds");
  const targets=new Map(),out={};
  for(const [label,address] of entries){if(!targets.has(address))targets.set(address,[]);targets.get(address).push(label);out[label]={address,total:0,hits:[]};}
  const d=viewOf(bytes),end=va+bytes.byteLength;
  function add(target,site,kind,second=null){const names=targets.get(target);if(!names)return;const [entry,upper]=spanAt(starts,site,end);for(const label of names){const row=out[label];row.total++;if(row.hits.length<cap)row.hits.push({site,kind,second,entry_candidate:entry,span_upper_bound:upper});}}
  for(let off=0;off<bytes.byteLength;off+=4){
    const w=d.getUint32(off,true),pc=va+off,adr=(w&0x9f000000)>>>0;
    if(adr===0x10000000||adr===0x90000000){
      const reg=w&31;if(reg===31)continue;
      const delta=signed(((w>>>5)&0x7ffff)*4+((w>>>29)&3),21);
      if(adr===0x10000000){add(pc+delta,pc,"ADR");continue;}
      if(off+8>bytes.byteLength)continue;
      const next=d.getUint32(off+4,true);
      if(((next&0xff800000)>>>0)!==0x91000000||((next>>>5)&31)!==reg||(next&31)===31)continue;
      const [,upper]=spanAt(starts,pc,end);if(pc+4>=upper)continue;
      const page=pc-pc%4096+delta*4096,imm=((next>>>10)&4095)*((next&(1<<22))?4096:1);
      add(page+imm,pc,"ADRP_ADD_ADJACENT",pc+4);continue;
    }
    if(((w&0x7c000000)>>>0)===0x14000000)add(pc+signed(w&0x03ffffff,26)*4,pc,(w>>>31)?"BL":"B");
  }
  for(const row of Object.values(out))row.capped=row.total>row.hits.length;
  return out;
}

function audit(bytes){const {text,starts}=readLayout(bytes);const refs=scanText(bytes.subarray(text.off,text.off+text.len),text.va,starts,SEEDS);return {program_sha256:SHA,executable_bytes:SIZE,function_starts:starts.length,reference_candidates:refs,producer_verified:false,network_route_verified:false,scope:"Static ADR, adjacent same-span ADRP/ADD and direct B/BL only; misses indirect, nonadjacent and inlined references. Counts are encoding candidates, not runtime calls."};}

function selfTest(){
  function eq(a,b){requireValue(JSON.stringify(a)===JSON.stringify(b),"fixture mismatch: "+JSON.stringify(a));}
  function fails(fn){let failed=false;try{fn();}catch(e){failed=true;}requireValue(failed,"expected rejection");}
  function words(...values){const b=new Uint8Array(values.length*4),d=viewOf(b);values.forEach((w,i)=>d.setUint32(i*4,w>>>0,true));return b;}
  function adr(delta,reg,page){const imm=delta&0x1fffff;return ((page?0x90000000:0x10000000)|((imm&3)<<29)|((imm>>>2)<<5)|reg)>>>0;}
  function add(imm,src,dst,shift=false){return (0x91000000|(shift?1<<22:0)|(imm<<10)|(src<<5)|dst)>>>0;}
  let tests=0;const va=0x107f48000,t=0x10a985024,pageDelta=(Math.floor(t/4096)-Math.floor(va/4096));
  let b=words(adr(pageDelta,8,true),add(t%4096,8,9),adr(-4,4,false),0x94000001,0xd503201f),v=scanText(b,va,[va,va+16],{sip:t,back:va+4,call:va+16});
  eq(v.sip.hits.map(x=>[x.site,x.kind,x.entry_candidate]),[[va,"ADRP_ADD_ADJACENT",va]]);eq(v.back.hits.map(x=>x.kind),["ADR"]);eq(v.call.hits.map(x=>x.kind),["BL"]);tests++;
  b=words(adr(pageDelta,8,true),add(t%4096,7,9));eq(scanText(b,va,[va],{t}).t.total,0);tests++;
  b=words(adr(pageDelta,8,true),add(t%4096,8,9));eq(scanText(b,va,[va,va+4],{t}).t.total,0);tests++;
  b=words(adr(-1,3,true),add(2,3,4,true),0x17fffffe);v=scanText(b,va,[va],{page:va+4096,back:va});eq(v.page.hits.map(x=>x.kind),["ADRP_ADD_ADJACENT"]);eq(v.back.hits.map(x=>x.kind),["B"]);tests++;
  b=words(adr(0,2,false),adr(-4,2,false),adr(-8,2,false));v=scanText(b,va,[va],{a:va,b:va},1);eq([v.a.total,v.a.hits.length,v.a.capped,v.b.total],[3,1,true,3]);tests++;
  fails(()=>scanText(new Uint8Array(3),va,[va],{t}));fails(()=>scanText(words(0),va,[va+4],{t}));fails(()=>scanText(words(0),va,[va],{t},0));tests++;
  const m=new Uint8Array(512),d=viewOf(m);function u32(p,v){d.setUint32(p,v,true);}function u64(p,v){u32(p,v%4294967296);u32(p+4,Math.floor(v/4294967296));}function name(p,s){for(let i=0;i<s.length;i++)m[p+i]=s.charCodeAt(i);}
  const base=0x100000000;u32(0,0xfeedfacf);u32(4,0x0100000c);u32(16,2);u32(20,168);u32(32,0x19);u32(36,152);name(40,"__TEXT");u64(56,base);u64(64,512);u64(72,0);u64(80,512);u32(96,1);name(104,"__text");u64(136,base+256);u64(144,16);u32(152,256);u32(184,0x26);u32(188,16);u32(192,300);u32(196,4);m.set([0x80,0x02,0x08,0],300);
  eq(readLayout(m),{text:{va:base+256,off:256,len:16},starts:[base+256,base+264]});tests++;
  m[303]=0x80;fails(()=>readLayout(m));tests++;return tests;
}

module.exports={readLayout,scanText,selfTest};
if(require.main===module){
  if(process.argv.length===3&&process.argv[2]==='--self-test'){console.log(JSON.stringify({syntheticFixtureGroupsPassed:selfTest()}));}
  else{
    if(process.argv.length!==3)throw Error('Usage: node wad_ipa_xrefs.cjs PATH_TO_EXTRACTED_WHOOP_EXECUTABLE');
    const fs=require('node:fs'),crypto=require('node:crypto'),fd=fs.openSync(process.argv[2],'r');
    let bytes;try{const st=fs.fstatSync(fd);requireValue(st.isFile()&&st.size===SIZE,'unexpected executable size');bytes=fs.readFileSync(fd);}finally{fs.closeSync(fd);}
    requireValue(bytes.length===SIZE&&crypto.createHash('sha256').update(bytes).digest('hex')===SHA,'pinned executable SHA mismatch');
    console.log(JSON.stringify(audit(bytes),null,2));
  }
}
