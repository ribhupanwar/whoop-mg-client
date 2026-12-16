'use strict';
// Owner-local pinned static workout-result trace; V31/V34 helpers retained verbatim.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240,HIT_LIMIT=64;
const TARGETS={
  "newWorkoutWitnessA": 4298685232,
  "newWorkoutWitnessB": 4298685312,
  "newWorkoutBodyA": 4298682492,
  "newWorkoutBodyB": 4298681596,
  "detectedWitnessA": 4428432900,
  "detectedWitnessB": 4428432972,
  "detectedBodyA": 4428433820,
  "detectedBodyB": 4428432264,
  "pillarWitnessA": 4347305880,
  "pillarWitnessB": 4347309104,
  "pillarWitnessC": 4347309124,
  "pillarBodyA": 4347310548,
  "pillarBodyB": 4347306968,
  "pillarBodyC": 4347305884,
  "preferencesWitness": 4420768148,
  "preferencesBody": 4420768576,
  "sipWrapper": 4324557380,
  "sipBodyHelper": 4324522052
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


function check(ok,msg){if(!ok)throw Error(msg);}

function image(b){
 const d=new DataView(b.buffer,b.byteOffset,b.byteLength),u32=o=>d.getUint32(o,true),u64=o=>{const n=u32(o)+4294967296*u32(o+4);check(Number.isSafeInteger(n),"unsafe integer");return n;};
 const ascii=(o,n)=>String.fromCharCode(...b.subarray(o,o+n)).split("\0")[0];
 check(b.length>=32&&u32(0)===0xfeedfacf&&u32(4)===0x0100000c,"not ARM64 Mach-O");
 const end=32+u32(20),n=u32(16);check(end<=b.length&&n<=4096,"invalid header");
 const segs=[],secs=[];let sym=null,dysym=null,p=32;
 for(let i=0;i<n;i++){check(p+8<=end,"short command");const cmd=u32(p),len=u32(p+4);check(len>=8&&p+len<=end,"bad command");
 if(cmd===0x19){check(len>=72,"short segment");const name=ascii(p+8,16),va=u64(p+24),vs=u64(p+32),off=u64(p+40),fs=u64(p+48),ns=u32(p+64);check(fs<=vs&&off+fs<=b.length&&72+ns*80<=len,"bad segment");if(fs)segs.push({name,va,end:va+fs,off});for(let j=0;j<ns;j++){const q=p+72+j*80;secs.push({name:ascii(q,16),segment:name,va:u64(q+32),size:u64(q+40),off:u32(q+48),flags:u32(q+64),reserved1:u32(q+68),reserved2:u32(q+72)});}}
 else if(cmd===2){check(len>=24&&!sym,"bad symtab");sym={off:u32(p+8),n:u32(p+12),strings:u32(p+16),stringSize:u32(p+20)};}
 else if(cmd===11){check(len>=80&&!dysym,"bad dysymtab");dysym={off:u32(p+56),n:u32(p+60)};}
 p+=len;}
 check(p===end,"bad command end");
 function offset(va,len){const m=segs.filter(s=>va>=s.va&&va+len<=s.end);check(len>=0&&m.length===1,"unmapped address");return m[0].off+va-m[0].va;}
 function rel(va){const delta=d.getInt32(offset(va,4),true);return delta?va+delta:null;}
 function ident(va,limit=128){check(va!==null,"missing string");let s="";for(let i=0;i<limit;i++){const z=b[offset(va+i,1)];if(!z){check(/^[A-Za-z_][A-Za-z0-9_.$-]{0,127}$/.test(s),"nonidentifier");return s;}check(z>=32&&z<127,"nonascii string");s+=String.fromCharCode(z);}throw Error("unterminated identifier");}
 function descriptor(va){const kind=u32(offset(va,4))&31;check([16,17,18].includes(kind),"unsupported context kind");const name=ident(rel(va+8)),fp=rel(va+16);let fields=[];if(fp!==null){const q=offset(fp+8,8),stride=d.getUint16(q+2,true),count=u32(q+4);check(stride>=12&&stride<=256&&count<=128,"bad field bounds");for(let i=0;i<count;i++){const f=fp+16+i*stride;fields.push(ident(rel(f+8)));}}return {descriptor:va,kind,name,fields,accessor:rel(va+12)};}
 function resolveStub(va){
 if(!sym||!dysym)return {address:va,status:"no_classic_indirect_symbol_table"};
 check(sym.off+16*sym.n<=b.length&&sym.strings+sym.stringSize<=b.length&&dysym.off+4*dysym.n<=b.length,"bad symbol bounds");
 const m=secs.filter(s=>(s.flags&255)===8&&va>=s.va&&va<s.va+s.size&&s.reserved2>0&&(va-s.va)%s.reserved2===0);
 if(m.length!==1)return {address:va,status:"not_exact_classic_stub"};
 const s=m[0],idx=s.reserved1+(va-s.va)/s.reserved2;check(idx<dysym.n,"bad indirect index");const j=u32(dysym.off+4*idx);
 if(j>=sym.n)return {address:va,status:"special_or_invalid_symbol_index"};
 const strx=u32(sym.off+16*j);check(strx<sym.stringSize,"bad symbol string");const start=sym.strings+strx;let symbol="";for(let i=0;i<512&&start+i<sym.strings+sym.stringSize;i++){const z=b[start+i];if(!z){check(/^[A-Za-z_$][A-Za-z0-9_.$]{0,510}$/.test(symbol),"non-symbol");return {address:va,status:"resolved_classic_stub",symbol};}check(z>=32&&z<127,"nonascii symbol");symbol+=String.fromCharCode(z);}
 return {address:va,status:"symbol_unterminated_or_capped"};
 }
 return {descriptor,ident,resolveStub};
}

function guarded(fn){try{return fn();}catch(e){return {status:"unresolved",reason:String(e.message)};}}


function ensure(ok,msg){if(!ok)throw Error(msg);}

function ownerSpan(starts,pc,end){
 let lo=0,hi=starts.length;
 while(lo<hi){const m=(lo+hi)>>>1;if(starts[m]<=pc)lo=m+1;else hi=m;}
 return [lo?starts[lo-1]:null,starts[lo]??end];
}

function resultSpan(bytes,va,starts,entry,resolveImport){
 const end=va+bytes.length;
 const [start,upper]=ownerSpan(starts,entry,end);
 if(start!==entry||entry<va||upper<=entry||upper>end)return {entry,status:"not_exact_linker_start"};
 if(upper-entry>32768)return {entry,upper,status:"span_over_limit"};
 const view=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);
 const imports=Object.create(null),unresolved=[],indirect=[];
 let directCount=0,intra=0,unresolvedCount=0,indirectCount=0;
 for(let pc=entry;pc<upper;pc+=4){
  const w=view.getUint32(pc-va,true);
  if(((w&0x7c000000)>>>0)===0x14000000){
   directCount++;
   let delta=w&0x03ffffff;if(delta>=0x02000000)delta-=0x04000000;
   const target=pc+4*delta,kind=w>>>31?"BL":"B";
   if(target>=entry&&target<upper){intra++;continue;}
   const name=resolveImport(target);
   if(name){if(!imports[name])imports[name]={count:0,sites:[]};imports[name].count++;if(imports[name].sites.length<16)imports[name].sites.push(pc);}
   else{unresolvedCount++;if(unresolved.length<64)unresolved.push({site:pc,target,kind});}
  }else{
   const branch=(w&0xfffffc1f)>>>0;
   if(branch===0xd63f0000||branch===0xd61f0000){indirectCount++;if(indirect.length<64)indirect.push({site:pc,kind:branch===0xd63f0000?"BLR":"BR",register:(w>>>5)&31});}
  }
 }
 return {entry,upper,span_bytes:upper-entry,status:"complete_static_span",direct_count:directCount,intra_span:intra,resolved_imports:imports,unresolved_count:unresolvedCount,unresolved_sites:unresolved,unresolved_capped:unresolvedCount>unresolved.length,indirect_count:indirectCount,indirect_sites:indirect,indirect_capped:indirectCount>indirect.length};
}

function selectFollowups(rows,starts,end,known,cap){
 const set=new Set();
 for(const row of rows){
  if(row.status!=="complete_static_span"||row.unresolved_capped)continue;
  for(const hit of row.unresolved_sites){
   if(known.has(hit.target)||Math.abs(hit.target-row.entry)>0x20000)continue;
   const [lo,hi]=ownerSpan(starts,hit.target,end);
   if(lo===hit.target&&hi>lo&&hi-lo<=8192)set.add(lo);
  }
 }
 const candidates=Array.from(set).sort((x,y)=>x-y);
 return {count:candidates.length,selected:candidates.slice(0,cap)};
}

function newSelfTest(){
 const base=0x100002000;
 const b=new Uint8Array(48);
 const d=new DataView(b.buffer);
 const w=(o,v)=>d.setUint32(o,v>>>0,true);
 w(0,0x94000010);w(4,0x14000002);w(8,0xd63f0100);w(12,0x94000005);
 const starts=[base,base+32,base+40];
 const row=resultSpan(b,base,starts,base,x=>x===base+64?"_fixture_decode":null);
 ensure(row.direct_count===3&&row.intra_span===1&&row.resolved_imports._fixture_decode.count===1,"import and direct branch");
 ensure(row.unresolved_count===1&&row.unresolved_sites[0].target===base+32&&row.indirect_count===1,"callee and indirect branch");
 ensure(resultSpan(b,base,starts,base+4,()=>null).status==="not_exact_linker_start","exact entry guard");
 ensure(resultSpan(new Uint8Array(32772),base,[base],base,()=>null).status==="span_over_limit","span cap");
 const f=selectFollowups([row],starts,base+48,new Set([base]),24);
 ensure(f.count===1&&f.selected[0]===base+32,"follow-up selection");
 return 5;
}
function auditResult(bytes, targets=TARGETS, format="STRAP_WAD_RESULT_TRACE_V35"){
 ensure(Object.keys(targets).length>0&&Object.keys(targets).length<=64,"invalid target count");
 const {text,starts}=readLayout(bytes);
 const body=bytes.subarray(text.off,text.off+text.len);
 const im=image(bytes),cache=new Map();
 function resolveImport(address){
  if(!cache.has(address)){
   const hit=guarded(()=>im.resolveStub(address));
   cache.set(address,hit.status==="resolved_classic_stub"?hit.symbol:null);
  }
  return cache.get(address);
 }
 const fixed=Object.entries(targets).map(([label,entry])=>({label,...resultSpan(body,text.va,starts,entry,resolveImport)}));
 const frontier=selectFollowups(fixed,starts,text.va+body.length,new Set(Object.values(targets)),24);
 const followups=frontier.selected.map(entry=>resultSpan(body,text.va,starts,entry,resolveImport));
 return {format,program_sha256:SHA,function_starts:starts.length,fixed,followups,followup_candidates:frontier.count,followup_cap:24,exact_reference_candidates:scanText(body,text.va,starts,targets),scope:"Static linker spans and direct classic imported symbols only. No runtime call, witness role, server implementation, or classifier established by this report alone."};
}
if(require.main===module){
 if(process.argv.length===3&&process.argv[2]==="--self-test"){console.log(JSON.stringify({fixtureGroupsPassed:newSelfTest()}));}
 else{
  ensure(process.argv.length===3,"Usage: node wad_ipa_result_trace_v35.cjs EXTRACTED_EXECUTABLE");
  const fs=require("node:fs"),crypto=require("node:crypto"),fd=fs.openSync(process.argv[2],"r");
  let bytes;try{const st=fs.fstatSync(fd);ensure(st.isFile()&&st.size===SIZE,"unexpected executable size");bytes=fs.readFileSync(fd);}finally{fs.closeSync(fd);}
  ensure(bytes.length===SIZE&&crypto.createHash("sha256").update(bytes).digest("hex")===SHA,"pinned executable hash mismatch");
  console.log(JSON.stringify(auditResult(bytes),null,2));
 }
}

module.exports={auditResult,newSelfTest};
