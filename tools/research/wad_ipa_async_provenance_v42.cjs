'use strict';
// Owner-local hash-pinned async caller evidence; no device or network access.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240,HIT_LIMIT=64;
const ROOTS={
  "detectedEntry": 4428044912,
  "detectedResume": 4428044940,
  "detectedCompletion": 4428045132,
  "detectedCopyHelper": 4428045852,
  "postWithIdEntry": 4400378488,
  "postWithIdResume": 4400378600,
  "postWithIdCompletion": 4400378964
},CONTEXT_MINIMUMS={
  "detectedEntry": 304,
  "postWithIdEntry": 512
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


function requireOk(ok,msg){if(!ok)throw Error(msg);}

function reflectionImage(bytes){
 const d=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);
 const u32=p=>d.getUint32(p,true);
 const u64=p=>{const n=u32(p)+4294967296*u32(p+4);requireOk(Number.isSafeInteger(n),"large u64");return n;};
 const ascii=(p,n)=>String.fromCharCode(...bytes.subarray(p,p+n)).split("\0")[0];
 requireOk(bytes.length>=32&&u32(0)===0xfeedfacf&&u32(4)===0x0100000c,"invalid arm64 image");
 const end=32+u32(20),n=u32(16);
 requireOk(end<=bytes.length&&n<=4096,"bad commands");
 const segs=[],sections=[];
 let p=32;
 for(let i=0;i<n;i++){
  requireOk(p+8<=end,"short command");
  const c=u32(p),len=u32(p+4);requireOk(len>=8&&p+len<=end,"bad command");
  if(c===0x19){
   requireOk(len>=72,"short segment");
   const name=ascii(p+8,16),va=u64(p+24),vs=u64(p+32),off=u64(p+40),fs=u64(p+48),ns=u32(p+64);
   requireOk(fs<=vs&&off+fs<=bytes.length&&72+ns*80<=len,"bad segment");
   if(fs)segs.push({va,end:va+fs,off});
   for(let j=0;j<ns;j++){
    const q=p+72+j*80;
    sections.push({segment:name,name:ascii(q,16),va:u64(q+32),size:u64(q+40),off:u32(q+48)});
   }
  }
  p+=len;
 }
 requireOk(p===end,"load command end mismatch");
 function fileOffset(va,len){
  requireOk(Number.isSafeInteger(va)&&Number.isSafeInteger(len)&&len>=0,"invalid address");
  const m=segs.filter(s=>va>=s.va&&va+len<=s.end);
  requireOk(m.length===1,"unmapped VA");return m[0].off+va-m[0].va;
 }
 const read8=va=>d.getUint8(fileOffset(va,1)),read16=va=>d.getUint16(fileOffset(va,2),true),read32=va=>u32(fileOffset(va,4));
 function relative(va){const v=d.getInt32(fileOffset(va,4),true);return v?va+v:null;}
 function identifier(va){
  requireOk(va!==null,"null name");
  let name="";
  for(let i=0;i<256;i++){
   const z=read8(va+i);
   if(!z){requireOk(/^[A-Za-z_$][A-Za-z0-9_.$-]{0,254}$/.test(name),"nonidentifier");return name;}
   requireOk(z>=32&&z<127,"nonascii name");name+=String.fromCharCode(z);
  }
  throw Error("identifier too long");
 }
 return {sections,read8,read16,read32,relative,identifier,fileOffset};
}

function parseTypeRef(im,va,limit=1024){
 const refs=[],indirect=[],lexical=[];let n=0,s="";
 if(va===null)return {refs,indirect,lexical,status:"null"};
 // Only accept symbolic type strings contained in the designated mapped typeref section.
 const section=im.sections.find(x=>x.name==="__swift5_typeref"&&va>=x.va&&va<x.va+x.size);
 if(!section)return {refs,indirect,lexical,status:"outside_typeref"};
 const max=Math.min(limit,section.va+section.size-va);
 function flush(){if(s){lexical.push(s);s="";}}
 while(n<max){
  const c=im.read8(va+n);
  if(c===0){flush();return {refs,indirect,lexical,status:"terminated"};}
  if(c>=1&&c<=0x17){
   flush();if(n+5>max)return {refs:[],indirect:[],lexical:[],status:"truncated_symbolic"};
   const target=im.relative(va+n+1);
   if(target!==null&&c===1)refs.push(target);
   else if(target!==null&&c===2)indirect.push(target);
   n+=5;continue;
  }
  if(c>=0x18&&c<=0x1f){flush();if(n+9>max)return {refs:[],indirect:[],lexical:[],status:"truncated_pointer"};n+=9;continue;}
  if(c>=32&&c<127)s+=String.fromCharCode(c);else flush();
  n++;
 }
 return {refs:[],indirect:[],lexical:[],status:"unterminated"};
}

function owner(im,va){
 const kind=im.read32(va)&31;
 requireOk([16,17,18].includes(kind),"not nominal descriptor");
 const name=im.identifier(im.relative(va+8)),fp=im.relative(va+16);
 let module=null;
 const parentRaw=im.read32(va+4);
 // Indirectable parent references: do not guess unresolved pointer slots.
 if(parentRaw&&!(parentRaw&1)){try{
  const parent=im.relative(va+4);
  if(parent!==null&&(im.read32(parent)&31)===0)module=im.identifier(im.relative(parent+8));
 }catch{}}
 const fields=[];
 if(fp!==null){
  const sec=im.sections.find(x=>x.name==="__swift5_fieldmd"&&fp>=x.va&&fp+16<=x.va+x.size);
  requireOk(!!sec,"field descriptor outside fieldmd");
  const stride=im.read16(fp+10),count=im.read32(fp+12);
  requireOk(stride>=12&&stride<=256&&count<=512&&fp+16+stride*count<=sec.va+sec.size,"field descriptor bounds");
  for(let i=0;i<count;i++){
   const p=fp+16+i*stride;
   fields.push({name:im.identifier(im.relative(p+8)),typeRef:im.relative(p+4)});
  }
 }
 return {va,name,module,kind,accessor:im.relative(va+12),fields};
}


function requireSafe(ok,msg){if(!ok)throw Error(msg);}

function decodeChain64(lo,hi,format,base){
 requireSafe(format===2||format===6,"unsupported format");
 const next=(hi>>>19)&4095;
 if(hi>>>31){if((hi&0x7ffff)!==0)return {status:"reserved_bind_bits",next};return {status:"external_bind",next,ordinal:lo&0xffffff,addend:lo>>>24};}
 const high8=(hi>>>4)&255,reserved=(hi>>>12)&127;
 if(high8!==0||reserved!==0)return {status:"tagged_or_reserved",next};
 const raw=lo+4294967296*(hi&15);
 return {status:"internal_rebase_candidate",target:format===6?base+raw:raw,next};
}

function chainSlots(bytes,wanted,localTargets=new Set()){
 const d=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),u32=p=>d.getUint32(p,true),u16=p=>d.getUint16(p,true);
 const u64=p=>{const v=u32(p)+4294967296*u32(p+4);requireSafe(Number.isSafeInteger(v),"unsafe u64");return v;};
 const ascii=(p,n)=>String.fromCharCode(...bytes.subarray(p,p+n)).split("\0")[0];
 requireSafe(bytes.length>=32&&u32(0)===0xfeedfacf&&u32(4)===0x0100000c,"wrong Mach-O");
 const end=32+u32(20),n=u32(16),segments=[];
 requireSafe(end<=bytes.length&&n<=4096,"bad load commands");
 let p=32,fix=null;
 for(let i=0;i<n;i++){
  requireSafe(p+8<=end,"short command");
  const c=u32(p),len=u32(p+4);requireSafe(len>=8&&p+len<=end,"invalid command");
  if(c===0x19){requireSafe(len>=72,"short segment");const s={name:ascii(p+8,16),va:u64(p+24),vs:u64(p+32),off:u64(p+40),fs:u64(p+48)};requireSafe(s.fs<=s.vs&&s.off+s.fs<=bytes.length,"segment file bound");segments.push(s);}
  else if(c===0x80000034){requireSafe(len>=16&&!fix,"duplicate/short fixups command");fix={off:u32(p+8),size:u32(p+12)};}
  p+=len;
 }
 requireSafe(p===end,"load command end");
 const result=new Map(),stats={status:"no_chained_fixups",requested_slots:wanted.size,formats:{},visited_slots:0,resolved_wanted:0,unsupported_segments:0,skipped_multi_pages:0};
 if(!fix)return {result,stats};
 const bases=segments.filter(s=>s.name==="__TEXT"&&s.off===0&&s.fs>0);
 requireSafe(bases.length===1,"no unique image base");const base=bases[0].va,F=fix.off,Z=F+fix.size;
 requireSafe(fix.size>=28&&Z<=bytes.length&&u32(F)===0,"invalid fixup header");
 const starts=F+u32(F+4);
 requireSafe(starts>=F+28&&starts+4<=Z,"invalid starts offset");
 const count=u32(starts);requireSafe(count<=segments.length&&starts+4+4*count<=Z,"bad segment offsets");
 stats.status="chained_fixups_parsed";
 for(let i=0;i<count;i++){
  const rel=u32(starts+4+4*i);if(!rel)continue;
  const q=starts+rel;requireSafe(q>=starts+4+4*count&&q+22<=Z,"short segment starts");
  const size=u32(q),page=u16(q+4),format=u16(q+6),segOffset=u64(q+8),pages=u16(q+20),s=segments[i];
  requireSafe(size>=22+2*pages&&q+size<=Z&&[4096,16384].includes(page)&&s.va===base+segOffset&&pages*page<=s.vs+page-1,"invalid page metadata");
  stats.formats[format]=(stats.formats[format]??0)+1;
  if(format!==2&&format!==6){stats.unsupported_segments++;continue;}
  for(let pg=0;pg<pages;pg++){
   const first=u16(q+22+2*pg);
   if(first===65535)continue;
   if(first&32768){stats.skipped_multi_pages++;continue;}
   let pos=first;
   requireSafe(pos%4===0,"unaligned chain start");
   for(let step=0;step<page/4;step++){
    const relPos=pg*page+pos;
    requireSafe(pos+8<=page&&relPos+8<=s.fs,"chain outside file page");
    const slot=s.va+relPos,off=s.off+relPos;
    const info=decodeChain64(u32(off),u32(off+4),format,base);
    stats.visited_slots++;
    if(wanted.has(slot)||(info.status==="internal_rebase_candidate"&&localTargets.has(info.target))){
     requireSafe(!result.has(slot),"duplicate wanted chain slot");
     if(info.status==="internal_rebase_candidate"){
      const mapped=segments.some(g=>g.fs>0&&info.target>=g.va&&info.target+4<=g.va+g.fs);
      result.set(slot,mapped?{status:"mapped_internal_rebase",target:info.target,format}:{status:"unmapped_rebase"});
     }else result.set(slot,{status:info.status,...(info.status==="external_bind"?{ordinal:info.ordinal,addend:info.addend}:{})});
    }
    if(!info.next)break;
    requireSafe(info.next>=2,"overlapping 64-bit chain slots");
    pos+=4*info.next;
   }
  }
 }
 stats.resolved_wanted=result.size;
 return {result,stats};
}



function scanRequestRefs(body,va,starts,targets,slotMap){
 const out=new Map(),d=new DataView(body.buffer,body.byteOffset,body.byteLength),end=va+body.length;
 for(const t of targets)out.set(t,{address:t,direct_total:0,slot_total:0,hits:[]});
 function add(target,site,kind,slot,second){
  const row=out.get(target);if(!row)return;const [entry,upper]=ownerSpan(starts,site,end);if(entry===null||(second!==null&&second>=upper))return;
  if(slot===null)row.direct_total++;else row.slot_total++;
  if(row.hits.length<48)row.hits.push({site,kind,slot,second,entry,upper});
 }
 for(let i=0;i<body.length;i+=4){
  const pc=va+i,w=d.getUint32(i,true),adr=(w&0x9f000000)>>>0;
  if(((w&0x7c000000)>>>0)===0x14000000){add(pc+4*signed(w&0x3ffffff,26),pc,w>>>31?"BL":"B",null,null);continue;}
  if(adr!==0x10000000&&adr!==0x90000000)continue;
  const reg=w&31;if(reg===31)continue;
  const delta=signed(((w>>>5)&0x7ffff)*4+((w>>>29)&3),21);
  if(adr===0x10000000){
   const address=pc+delta;add(address,pc,"ADR",null,null);if(slotMap.has(address))add(slotMap.get(address),pc,"ADR_SLOT_ADDRESS",address,null);continue;
  }
  if(i+8>body.length)continue;
  const next=d.getUint32(i+4,true);if(((next>>>5)&31)!==reg||(next&31)===31)continue;
  const page=pc-pc%4096+4096*delta;
  if(((next&0xff800000)>>>0)===0x91000000){
   const address=page+((next>>>10)&4095)*((next&(1<<22))?4096:1);
   add(address,pc,"ADRP_ADD",null,pc+4);if(slotMap.has(address))add(slotMap.get(address),pc,"ADRP_ADD_SLOT_ADDRESS",address,pc+4);
  }else if(((next&0xffc00000)>>>0)===0xf9400000){
   const slot=page+8*((next>>>10)&4095);if(slotMap.has(slot))add(slotMap.get(slot),pc,"ADRP_LDR_LOCAL_REBASE",slot,pc+4);
  }
 }
 return [...out.values()].map(x=>({...x,capped:x.direct_total+x.slot_total>x.hits.length}));
}



function boundedWindow(bytes,va,starts,entry,site){
 const end=va+bytes.length,[lo,hi]=ownerSpan(starts,entry,end);
 if(lo!==entry||entry<va||hi>end||site<lo||site>=hi)return {status:"not_qualified_window"};
 const start=hi-lo<=512?lo:Math.max(lo,Math.min(site-128,hi-512)),upper=Math.min(hi,start+512);
 requireSafe(start%4===0&&upper%4===0,"unaligned window");
 return {status:"bounded_code_window",entry,span_upper:hi,start,end:upper,focus:site,truncated:upper-start<hi-lo,code_hex:Array.from(bytes.subarray(start-va,upper-va),x=>x.toString(16).padStart(2,"0")).join("")};
}


function relativeDataScan(bytes,sections,targets,cap=48){
 const d=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),rows=new Map();
 for(const address of targets)rows.set(address,{address,total:0,hits:[]});
 let words=0;
 for(const sec of sections){
  requireSafe(sec.va%4===0&&sec.off>=0&&sec.off+sec.size<=bytes.length,"section bound");
  for(let i=0;i+4<=sec.size;i+=4){
   const delta=d.getInt32(sec.off+i,true);if(!delta)continue;
   const site=sec.va+i,target=site+delta,r=rows.get(target);
   if(!r)continue;
   r.total++;
   if(r.hits.length<cap)r.hits.push({site,section:sec.name,segment:sec.segment,next_u32:i+8<=sec.size?d.getUint32(sec.off+i+4,true):null});
  }
  words+=Math.floor(sec.size/4);
 }
 return {words,rows:[...rows.values()].map(x=>({...x,capped:x.total>x.hits.length}))};
}

function findAsyncDescriptors(rows,contextByAddress){
 const candidates=[];
 for(const row of rows){
  const min=contextByAddress.get(row.address);if(min===undefined)continue;
  for(const hit of row.hits){
   const size=hit.next_u32;
   if(size!==null&&size>=min&&size<=1048576&&size%8===0)candidates.push({entry:row.address,address:hit.site,context_size:size,minimum_context_size:min,section:hit.section,segment:hit.segment,provenance:"relative_pointer_plus_plausible_context_size_candidate"});
  }
 }
 return candidates;
}

function chooseDataSections(im,bytes){
 const selected=[],excluded=[];
 for(const sec of im.sections){
  // Examine named mapped data, reflection, and constant sections, not instructions, strings, zero-fill, or debug sections.
  if(!(/^__(TEXT|DATA|DATA_CONST|DATA_DIRTY|AUTH|AUTH_CONST)$/.test(sec.segment)&&/^(?:__const.*|__data.*|__swift5_.*|__objc_const|__objc_data|__got|__auth_got|__auth_ptr|__mod_init_func)$/.test(sec.name)))continue;
  if(!sec.size||sec.va%4!==0||sec.off%4!==0){excluded.push({segment:sec.segment,name:sec.name,reason:"empty_or_unaligned"});continue;}
  try{requireSafe(im.fileOffset(sec.va,sec.size)===sec.off&&sec.off+sec.size<=bytes.length,"mapping mismatch");selected.push(sec);}
  catch{excluded.push({segment:sec.segment,name:sec.name,reason:"not_entirely_file_mapped"});}
 }
 return {selected,excluded};
}

function rankCallers(rows,descriptors,roots,exclude,cap=20){
 const seen=new Map();
 for(const row of rows){
  if(row.capped)continue;
  for(const hit of row.hits){
   if(exclude.has(hit.entry))continue;
   const isEntry=roots.has(row.address),isDescriptor=descriptors.has(row.address);
   const score=(isEntry?8:0)+(isDescriptor?8:0)+(hit.kind==="BL"?6:hit.kind==="B"?3:0)+(hit.kind==="ADRP_LDR_LOCAL_REBASE"?2:0);
   if(!score)continue;
   const old=seen.get(hit.entry);
   if(old){old.references++;if(score>old.score){old.score=score;old.site=hit.site;old.target=row.address;old.kind=hit.kind;}}
   else seen.set(hit.entry,{entry:hit.entry,site:hit.site,target:row.address,kind:hit.kind,score,references:1});
  }
 }
 const a=[...seen.values()].sort((a,b)=>b.score-a.score||b.references-a.references||a.entry-b.entry);
 return {total:a.length,selected:a.slice(0,cap)};
}

function asyncAudit(bytes){
 const im=reflectionImage(bytes),{text,starts}=readLayout(bytes),body=bytes.subarray(text.off,text.off+text.len),startSet=new Set(starts),rootSet=new Set(Object.values(ROOTS));
 const contextByAddress=new Map(Object.entries(CONTEXT_MINIMUMS).map(([k,v])=>[ROOTS[k],v]));
 for(const entry of contextByAddress.keys())requireSafe(startSet.has(entry),"async entry missing from pinned linker starts");
 const sec=chooseDataSections(im,bytes),data=relativeDataScan(bytes,sec.selected,rootSet);
 const descriptors=findAsyncDescriptors(data.rows,contextByAddress);
 requireSafe(descriptors.length<=96,"too many descriptor candidates");
 const descSet=new Set(descriptors.map(r=>r.address)),secondary=relativeDataScan(bytes,sec.selected,descSet);
 // Retain descriptor candidates with a full census. Data references are not semantic proof.
 const targets=new Set([...rootSet,...descSet]);
 const chain=chainSlots(bytes,new Set(),targets),slotMap=new Map();
 for(const [slot,info] of chain.result)if(info.status==="mapped_internal_rebase"&&targets.has(info.target))slotMap.set(slot,info.target);
 const refs=scanRequestRefs(body,text.va,starts,targets,slotMap);
 const source=image(bytes),cache=new Map();
 const resolve=addr=>{if(!cache.has(addr)){const v=guarded(()=>source.resolveStub(addr));cache.set(addr,v.status==="resolved_classic_stub"?v.symbol:null);}return cache.get(addr);};
 const first=rankCallers(refs,descSet,new Set(contextByAddress.keys()),rootSet,20);
 const firstRows=first.selected.map(r=>({...r,...resultSpan(body,text.va,starts,r.entry,resolve),window:boundedWindow(body,text.va,starts,r.entry,r.site)}));
 const nextTargets=new Set(first.selected.map(r=>r.entry));
 const nextChain=chainSlots(bytes,new Set(),nextTargets),nextSlots=new Map();
 for(const [slot,v] of nextChain.result)if(v.status==="mapped_internal_rebase"&&nextTargets.has(v.target))nextSlots.set(slot,v.target);
 const nextRefs=nextTargets.size?scanRequestRefs(body,text.va,starts,nextTargets,nextSlots):[];
 const second=rankCallers(nextRefs,new Set(),nextTargets,new Set([...rootSet,...nextTargets]),16);
 const secondRows=second.selected.map(r=>({...r,...resultSpan(body,text.va,starts,r.entry,resolve),window:boundedWindow(body,text.va,starts,r.entry,r.site)}));
 const rootRows=Object.entries(ROOTS).map(([label,entry])=>({label,...resultSpan(body,text.va,starts,entry,resolve),window:boundedWindow(body,text.va,starts,entry,entry)}));
 return {format:"STRAP_WAD_ASYNC_PROVENANCE_V42",program_sha256:SHA,function_starts:starts.length,sections:sec.selected.map(({segment,name,va,size})=>({segment,name,va,size})),excluded_sections:sec.excluded,relative_data_references:data,descriptor_candidates:descriptors,descriptor_data_references:secondary,chain_stats:chain.stats,chain_slot_references:[...slotMap].map(([slot,target])=>({slot,target})),text_references:refs,root_spans:rootRows,first_layer_count:first.total,first_layer_cap:20,first_layer:firstRows,second_chain_stats:nextChain.stats,second_layer_references:nextRefs,second_layer_count:second.total,second_layer_cap:16,second_layer:secondRows,scope:"Bounded static relative data references, plausible Swift async function pointer layout, validated local fixups, adjacent text address references, direct branch candidates, and two capped caller layers. Not verified invocation, argument provenance, classifier or server location. Private code windows only; no network or device access."};
}

function testsV42(){
 const base=0x100004000,b=new Uint8Array(32),d=new DataView(b.buffer),sec=[{segment:"__TEXT",name:"__const",va:base,off:0,size:32}];
 const write=(p,n)=>d.setUint32(p,n>>>0,true),entry=base-0x1000;
 write(0,entry-base);write(4,0x130);write(8,entry-base-8);write(12,8);
 const out=relativeDataScan(b,sec,new Set([entry]));
 requireSafe(out.words===8&&out.rows[0].total===2,"relative signed match count");
 const a=findAsyncDescriptors(out.rows,new Map([[entry,0x130]]));
 requireSafe(a.length===1&&a[0].address===base&&a[0].context_size===0x130,"context minimum guard");
 requireSafe(relativeDataScan(b,sec,new Set([entry]),1).rows[0].capped,"capped reference census");
 write(16,base-(base+16));write(20,0x140);
 requireSafe(relativeDataScan(b,sec,new Set([base])).rows[0].hits.some(h=>h.site===base+16),"descriptor reverse ref");
 const code=new Uint8Array(16),c=new DataView(code.buffer);c.setUint32(0,0x94000002,true);
 const refs=scanRequestRefs(code,base,[base,base+8],new Set([base+8]),new Map());
 const ranked=rankCallers(refs,new Set(),new Set([base+8]),new Set(),20);
 requireSafe(ranked.total===1&&ranked.selected[0].entry===base&&ranked.selected[0].kind==="BL","caller score");
 requireSafe(rankCallers(refs,new Set(),new Set([base+8]),new Set([base])).total===0,"exclude visited roots");
 requireSafe(rankCallers([{...refs[0],capped:true}],new Set(),new Set([base+8]),new Set()).total===0,"capped census excluded");
 const selected=chooseDataSections({sections:[...sec,{segment:"__TEXT",name:"__text",va:base,off:0,size:32}],fileOffset:()=>0},b);
 requireSafe(selected.selected.length===1&&selected.selected[0].name==="__const","exclude executable text");
 return 8;
}
if(require.main===module){if(process.argv.length===3&&process.argv[2]==='--self-test'){console.log(JSON.stringify({fixtureGroupsPassed:testsV42()}));}else{requireSafe(process.argv.length===3,'usage: node wad_ipa_async_provenance_v42.cjs EXTRACTED_EXECUTABLE');const fs=require('node:fs'),crypto=require('node:crypto'),fd=fs.openSync(process.argv[2],'r');let b;try{const st=fs.fstatSync(fd);requireSafe(st.isFile()&&st.size===SIZE,'unexpected executable size');b=fs.readFileSync(fd);}finally{fs.closeSync(fd);}requireSafe(b.length===SIZE&&crypto.createHash('sha256').update(b).digest('hex')===SHA,'pinned hash mismatch');console.log(JSON.stringify(asyncAudit(b),null,2));}}
