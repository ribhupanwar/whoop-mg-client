'use strict';
// Exact owner-local type references; no network or device access.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240,ROOTS=[
  {
    "label": "detectedActivityMetadata",
    "descriptor": 4472924140,
    "fields": [
      "detectedActivityMetadata"
    ]
  },
  {
    "label": "workoutProvenance",
    "descriptor": 4472295076,
    "fields": [
      "source",
      "sportId",
      "state"
    ]
  },
  {
    "label": "workoutDTOProvenance",
    "descriptor": 4472315996,
    "fields": [
      "source",
      "sportId",
      "autoDetected",
      "state"
    ]
  },
  {
    "label": "detectedSubmissionProvenance",
    "descriptor": 4473583792,
    "fields": [
      "source",
      "sportId"
    ]
  }
];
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
 return {format:"STRAP_WAD_DETECTED_METADATA_V47",program_sha256:SHA,nominal_census:n.stats,import_status,levels,scope:"Exact rooted fields and two forward nominal levels. Only validated local symbolic references or named imports; fragments uninterpreted. No proof of runtime values, prediction confidence, transport direction or classifier execution. No code bytes, personal data, device or network operations."};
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
if(require.main===module){if(process.argv.length===3&&process.argv[2]==='--self-test'){console.log(JSON.stringify({fixtureGroupsPassed:selftest()}));}else{requireSafe(process.argv.length===3,'usage: node wad_ipa_detected_metadata_v47.cjs EXTRACTED_EXECUTABLE');const fs=require('node:fs'),crypto=require('node:crypto'),fd=fs.openSync(process.argv[2],'r');let b;try{const st=fs.fstatSync(fd);requireSafe(st.isFile()&&st.size===SIZE,'unexpected executable size');b=fs.readFileSync(fd);}finally{fs.closeSync(fd);}requireSafe(b.length===SIZE&&crypto.createHash('sha256').update(b).digest('hex')===SHA,'pinned hash mismatch');console.log(JSON.stringify(audit(b),null,2));}}
