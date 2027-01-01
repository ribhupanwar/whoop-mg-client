'use strict';
// Exact owner-local type references; no network or device access.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240,ROOTS=[{"label":"sportId","descriptor":4472272652,"fields":["rawValue"]},{"label":"activityTypeResponse","descriptor":4473453820,"fields":["activityType"]},{"label":"sportsListRequest","descriptor":4472301308,"fields":["url"]}];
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




function taggedRelative(im,address){
 const raw=im.read32(address),target=im.relative(address);
 if(target===null)return {kind:"null"};
 return raw&1?{kind:"indirect",slot:target-1}:{kind:"direct",target};
}

function importTable(b,off,size){
 const d=new DataView(b.buffer,b.byteOffset,b.byteLength),u32=p=>d.getUint32(p,true);
 const end=off+size;requireSafe(off>=0&&size>=28&&end<=b.length&&u32(off)===0,"invalid imports header");
 const table=off+u32(off+8),symbols=off+u32(off+12),count=u32(off+16),format=u32(off+20),compression=u32(off+24);
 const stride={1:4,2:8,3:16}[format];
 requireSafe(stride&&compression===0&&count<=1000000&&table>=off+28&&symbols>=table+count*stride&&symbols<=end,"unsupported import layout");
 function name(ordinal){
  requireSafe(Number.isInteger(ordinal)&&ordinal>=0&&ordinal<count,"ordinal outside table");
  const p=table+ordinal*stride,w=u32(p),offset=format===3?u32(p+4):w>>>9;
  const start=symbols+offset;requireSafe(start<end,"symbol outside pool");
  let s="";
  for(let i=0;i<512&&start+i<end;i++){
   const c=b[start+i];
   if(c===0){requireSafe(/^[A-Za-z_$][A-Za-z0-9_.$]{0,510}$/.test(s),"non-symbol");const tableAddend=format===1?false:format===2?u32(p+4)!==0:u32(p+8)!==0||u32(p+12)!==0;return {symbol:s,table_addend_nonzero:tableAddend};}
   requireSafe(c>=32&&c<127,"nonascii symbol");s+=String.fromCharCode(c);
  }
  throw Error("unterminated/capped symbol");
 }
 return {format,count,name};
}

function findImportTable(bytes){
 const d=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),u32=p=>d.getUint32(p,true);
 requireSafe(bytes.length>=32&&u32(0)===0xfeedfacf&&u32(4)===0x0100000c,"wrong image");
 const end=32+u32(20),n=u32(16);requireSafe(end<=bytes.length&&n<=4096,"bad commands");
 let p=32,hit=null;
 for(let i=0;i<n;i++){
  requireSafe(p+8<=end,"short command");const c=u32(p),size=u32(p+4);requireSafe(size>=8&&p+size<=end,"bad command size");
  if(c===0x80000034){requireSafe(size>=16&&!hit,"duplicate/short fixup command");hit={off:u32(p+8),size:u32(p+12)};}
  p+=size;
 }
 requireSafe(p===end&&hit,"missing fixup imports");
 return importTable(bytes,hit.off,hit.size);
}

function explainReference(ref,chains,table){
 if(ref.kind!=="indirect")return ref;
 const x=chains.get(ref.slot);
 if(!x)return {...ref,status:"not_qualified_chain_slot"};
 if(x.status!=="external_bind")return {...ref,...x};
 if(!table)return {...ref,...x,import_status:"import_table_unavailable"};
 try{const i=table.name(x.ordinal);return {...ref,...x,...i,import_status:!x.addend&&!i.table_addend_nonzero?"named_zero_addend_bind":"named_bind_nonzero_addend"};}
 catch(e){return {...ref,...x,import_status:"unresolved",reason:String(e.message)};}
}


function nominalIndex(im){
 const set=new Set();let records=0,invalid=0;
 for(const sec of im.sections.filter(s=>s.name==="__swift5_types"||s.name==="__swift5_types2")){
  requireSafe(sec.size%4===0&&sec.size/4<=100000,"nominal section bounds");
  for(let p=sec.va;p<sec.va+sec.size;p+=4){records++;try{const a=im.relative(p);if(a!==null&&[16,17,18].includes(im.read32(a)&31))set.add(a);else invalid++;}catch{invalid++;}}
 }
 return {set,stats:{records,unique_nominal_candidates:set.size,invalid_or_non_nominal:invalid}};
}

function collect(im,items,nominals){
 const owners=[],rows=[],wanted=new Set();
 for(const item of items){
  requireSafe(nominals.has(item.descriptor),"unqualified nominal");
  const o=owner(im,item.descriptor),fields=item.fields===null?o.fields:o.fields.filter(x=>item.fields.includes(x.name));
  requireSafe(item.fields===null||fields.length===item.fields.length,"pinned field mismatch");
  owners.push({descriptor:o.va,name:o.name,module:o.module,accessor:o.accessor,kind:o.kind,declared_fields:o.fields.length,selected_fields:Math.min(64,fields.length),capped:fields.length>64});
  for(const v of fields.slice(0,64)){
   let t;try{t=parseTypeRef(im,v.typeRef);}catch(e){t={status:"parse_failed",reason:String(e.message),refs:[],indirect:[],lexical:[]};}
   const ok=t.status==="terminated",direct=ok?[...new Set(t.refs)]:[],indirect=ok?[...new Set(t.indirect)]:[];
   indirect.forEach(a=>wanted.add(a));
   rows.push({owner:o.va,field:v.name,type_ref:v.typeRef,status:t.status,reason:t.reason??null,direct,indirect,uninterpreted_fragments:ok?t.lexical.slice(0,16).map(x=>x.slice(0,96)):[]});
  }
 }
 return {owners,rows,wanted};
}

function resolveRows(im,rows,nominals,chains,table){
 function local(target){if(!nominals.has(target))return {status:"not_indexed_nominal",target};try{const o=owner(im,target);return {status:"verified_nominal_reference",target,name:o.name,module:o.module,kind:o.kind,accessor:o.accessor};}catch(e){return {status:"nominal_parse_failed",target,reason:String(e.message)};}}
 return rows.map(r=>({...r,direct:r.direct.map(local),indirect:r.indirect.map(slot=>{const x=explainReference({kind:"indirect",slot},chains,table);return x.status==="mapped_internal_rebase"?{...x,nominal:local(x.target)}:x;})}));
}

function nextOwners(rows,seen,cap){
 const a=new Set();
 for(const row of rows)for(const v of [...row.direct,...row.indirect.map(x=>x.nominal).filter(Boolean)])if(v.status==="verified_nominal_reference"&&!seen.has(v.target))a.add(v.target);
 const all=[...a].sort((x,y)=>x-y);return {total:all.length,capped:all.length>cap,selected:all.slice(0,cap)};
}

function audit(bytes){
 const im=reflectionImage(bytes),n=nominalIndex(im),seen=new Set(ROOTS.map(x=>x.descriptor));let table=null,import_status;
 try{table=findImportTable(bytes);import_status={status:"available",format:table.format,count:table.count};}catch(e){import_status={status:"unavailable",reason:String(e.message)};}
 let items=ROOTS,levels=[];
 for(let depth=0;depth<=2&&items.length;depth++){
  const b=collect(im,items,n.set),c=chainSlots(bytes,b.wanted),rows=resolveRows(im,b.rows,n.set,c.result,table),next=nextOwners(rows,seen,20);
  levels.push({depth,owners:b.owners,fields:rows,fixups:c.stats,next_owner_count:next.total,next_capped:next.capped,not_followed_due_to_depth:depth===2?next.total:0});
  next.selected.forEach(x=>seen.add(x));items=next.selected.map(descriptor=>({descriptor,fields:null}));
 }
 return {format:"STRAP_WAD_SPORT_FIELD_TYPES_V56",program_sha256:SHA,nominal_census:n.stats,import_status,levels,scope:"Exact rooted fields and two forward nominal levels. Only validated local symbolic references or named imports; fragments uninterpreted. No proof of runtime values, prediction confidence, transport direction or classifier execution. No code bytes, personal data, device or network operations."};
}

function selftest(){
 const a=0x100001000,b=a+256,c=b+256;
 const fake={sections:[{name:"__swift5_types",size:12,va:a}],relative:p=>p===a?b:p===a+4?c:null,read32:p=>p===b?17:3};
 const n=nominalIndex(fake);requireSafe(n.stats.records===3&&n.set.size===1&&n.stats.invalid_or_non_nominal===2,"nominal validation");
 const row={direct:[{status:"verified_nominal_reference",target:b}],indirect:[{nominal:{status:"verified_nominal_reference",target:c}}]};
 let q=nextOwners([row],new Set([a]),1);requireSafe(q.total===2&&q.selected[0]===b&&q.capped,"bounded traversal");
 requireSafe(nextOwners([row],new Set([a,b,c]),20).total===0,"cycle guard");
 requireSafe(nextOwners([{direct:[{status:"not_indexed_nominal",target:b}],indirect:[]}],new Set(),20).total===0,"unqualified exclusion");
 const slots=new Map([[a,{status:"mapped_internal_rebase",target:c,format:6}],[b,{status:"external_bind",ordinal:0,addend:0}]]),t={name:()=>({symbol:"_$sFixture",table_addend_nonzero:false})};
 const x=resolveRows({},[{owner:a,direct:[b],indirect:[a,b,c]}],new Set(),slots,t)[0];
 requireSafe(x.direct[0].status==="not_indexed_nominal"&&x.indirect[0].nominal.status==="not_indexed_nominal","not guessed nominal");
 requireSafe(x.indirect[1].import_status==="named_zero_addend_bind"&&x.indirect[2].status==="not_qualified_chain_slot","named bind vs unresolved");
 return 6;
}

const ANCHORS=[4295622500,4414004408,4297246232];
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


function tablePrefix(pattern,descriptor,chains,starts,max=16){
 const first=chains.get(pattern);
 if(first?.status!=="mapped_internal_rebase"||first.target!==descriptor)return {status:"unqualified_pattern_header",header:first??null,entries:[]};
 const startSet=starts instanceof Set?starts:new Set(starts),entries=[];
 let stop="candidate_limit";
 for(let i=1;i<=max;i++){
  const slot=pattern+8*i,info=chains.get(slot);
  if(!info){stop="no_qualified_contiguous_slot";break;}
  if(info.status!=="mapped_internal_rebase"||!startSet.has(info.target)){stop="first_non_linker_entry";break;}
  entries.push({slot,target:info.target,index:i});
 }
 return {status:"qualified_conformance_pointer_prefix",header:first,entries,stop,exact_table_length_verified:false};
}


function exactConformances(im,roots){
 const seen=new Set(),rows=[];let records=0,invalid=0,otherKinds=0;
 for(const sec of im.sections.filter(x=>x.name==="__swift5_proto")){
  requireSafe(sec.size%4===0&&sec.size/4<=150000,"conformance section bound");
  for(let p=sec.va;p<sec.va+sec.size;p+=4){
   records++;
   try{
    const d=im.relative(p);
    if(d===null||seen.has(d))continue;
    seen.add(d);
    const flags=im.read32(d+12),kind=(flags>>>3)&7;
    if(kind!==0){otherKinds++;continue;}
    const type=im.relative(d+4);
    if(!roots.has(type))continue;
    const pattern=im.relative(d+8),proto=taggedRelative(im,d),resilient=[];
    if(flags===0x30000){
     const count=im.read32(d+16);requireSafe(count<=32,"resilient count");
     for(let i=0;i<count;i++){
      const q=d+20+8*i;
      resilient.push({requirement:taggedRelative(im,q),function_candidate:im.relative(q+4)});
     }
    }
    rows.push({descriptor:d,type,flags,pattern,proto,resilient});
   }catch{invalid++;}
  }
 }
 requireSafe(rows.length<=96,"sport conformance bound");
 return {records,invalid,otherKinds,rows};
}

function sportTrace(bytes){
 const fields=audit(bytes),im=reflectionImage(bytes),{text,starts}=readLayout(bytes),body=bytes.subarray(text.off,text.off+text.len),startSet=new Set(starts),roots=new Set(ROOTS.map(x=>x.descriptor)),cf=exactConformances(im,roots),wanted=new Set(),targets=new Set([...roots,...ANCHORS]),entrySet=new Set(ANCHORS);
 const add=r=>{if(r.kind==="indirect")wanted.add(r.slot);};
 for(const row of cf.rows){
  targets.add(row.descriptor);add(row.proto);
  if(row.pattern!==null){targets.add(row.pattern);for(let i=0;i<=16;i++)wanted.add(row.pattern+8*i);}
  for(const w of row.resilient){add(w.requirement);if(startSet.has(w.function_candidate)){entrySet.add(w.function_candidate);targets.add(w.function_candidate);}}
 }
 const first=chainSlots(bytes,wanted),table=guarded(()=>findImportTable(bytes)),imports=typeof table.name==="function"?table:null;
 const conformances=cf.rows.map(row=>{
  const prefix=row.pattern===null?null:tablePrefix(row.pattern,row.descriptor,first.result,startSet,16);
  for(const f of prefix?.entries??[]){entrySet.add(f.target);targets.add(f.target);}
  return {...row,proto:explainReference(row.proto,first.result,imports),resilient:row.resilient.map(w=>({...w,requirement:explainReference(w.requirement,first.result,imports),exact_linker_start:startSet.has(w.function_candidate)})),prefix};
 });
 requireSafe(targets.size<=256&&entrySet.size<=96,"focus bound");
 const second=chainSlots(bytes,new Set(),targets),slotMap=new Map();
 for(const [slot,x] of second.result)if(x.status==="mapped_internal_rebase"&&targets.has(x.target))slotMap.set(slot,x.target);
 const refs=scanRequestRefs(body,text.va,starts,targets,slotMap);
 const imageInfo=image(bytes),cache=new Map();
 const resolve=addr=>{if(!cache.has(addr)){const x=guarded(()=>imageInfo.resolveStub(addr));cache.set(addr,x.status==="resolved_classic_stub"?x.symbol:null);}return cache.get(addr);};
 const callers=new Map();
 for(const rr of refs)if(!rr.capped)for(const h of rr.hits){
  if(entrySet.has(h.entry)||!startSet.has(h.entry))continue;
  const score=(rr.address===ROOTS[1].descriptor?8:0)+(entrySet.has(rr.address)?4:0)+(h.kind==="BL"?2:0);
  const prev=callers.get(h.entry);
  if(!prev||score>prev.score)callers.set(h.entry,{entry:h.entry,site:h.site,kind:h.kind,target:rr.address,score});
 }
 const ranked=[...callers.values()].sort((a,b)=>b.score-a.score||a.entry-b.entry);
 return {format:"STRAP_WAD_SPORT_CONTRACT_V56",program_sha256:SHA,fields,function_starts:starts.length,conformance_census:{records:cf.records,invalid:cf.invalid,unsupported_type_reference_kinds:cf.otherKinds},conformances,fixups:first.stats,reference_fixups:second.stats,reference_census:refs,exact_entry_candidates:[...entrySet].map(entry=>resultSpan(body,text.va,starts,entry,resolve)),caller_count:ranked.length,caller_capped:ranked.length>24,callers:ranked.slice(0,24).map(row=>({...row,span:resultSpan(body,text.va,starts,row.entry,resolve)})),scope:"Three exact rooted ID/type/URL contracts, direct nominal conformances, qualified witness prefixes and bounded static reference candidates. Other conformance kinds, indirect dispatch and inlined code not excluded. Not a proven prediction or runtime call graph. No code bytes, personal data, model weights or network requests."};
}

function testsV56(){
 let a=0x1000,d=0x2000,t=0x3000;
 let im={sections:[{name:"__swift5_proto",va:a,size:12}],relative:p=>({[a]:d,[a+4]:d,[a+8]:d+0x40,[d]:0x4001,[d+4]:t,[d+8]:0x5000}[p]??null),read32:p=>p===d?1:p===d+0x40+12?8:0};
 let result=exactConformances(im,new Set([t]));
 requireSafe(result.records===3&&result.rows.length===1&&result.rows[0].type===t&&result.rows[0].proto.slot===0x4000&&result.otherKinds===1,"conformance qualification and duplicate guard");
 requireSafe(exactConformances(im,new Set([t+4])).rows.length===0,"non-target exclusion");
 return selftest()+2;
}
if(require.main===module){if(process.argv.length===3&&process.argv[2]==='--self-test'){console.log(JSON.stringify({fixtureGroupsPassed:testsV56()}));}else{requireSafe(process.argv.length===3,'usage: node wad_ipa_sport_contract_v56.cjs EXTRACTED_EXECUTABLE');const fs=require('node:fs'),crypto=require('node:crypto'),fd=fs.openSync(process.argv[2],'r');let b;try{const st=fs.fstatSync(fd);requireSafe(st.isFile()&&st.size===SIZE,'unexpected executable size');b=fs.readFileSync(fd);}finally{fs.closeSync(fd);}requireSafe(b.length===SIZE&&crypto.createHash('sha256').update(b).digest('hex')===SHA,'pinned hash mismatch');console.log(JSON.stringify(sportTrace(b),null,2));}}
