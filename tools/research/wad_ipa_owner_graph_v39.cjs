'use strict';
// Pinned owner-local Swift ownership graph, conservative dyld chain membership.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240,TARGETS={
  "activityDetected": 4473583792,
  "pillarActivity": 4472924140,
  "newWorkout": 4472315996,
  "workout": 4472295076,
  "preferences": 4473495876,
  "processNowFeature": 4472723476,
  "newCycleRecord": 4472315804,
  "cycleStrain": 4472295016,
  "processNowTriggerMetadata": 4472723504,
  "postActivityData": 4473305888
};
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
 if(hi>>>31)return {status:"external_bind",next};
 const high8=(hi>>>4)&255,reserved=(hi>>>12)&127;
 if(high8!==0||reserved!==0)return {status:"tagged_or_reserved",next};
 const raw=lo+4294967296*(hi&15);
 return {status:"internal_rebase_candidate",target:format===6?base+raw:raw,next};
}

function chainSlots(bytes,wanted){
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
    if(wanted.has(slot)){
     requireSafe(!result.has(slot),"duplicate wanted chain slot");
     if(info.status==="internal_rebase_candidate"){
      const mapped=segments.some(g=>g.fs>0&&info.target>=g.va&&info.target+4<=g.va+g.fs);
      result.set(slot,mapped?{status:"mapped_internal_rebase",target:info.target,format}:{status:"unmapped_rebase"});
     }else result.set(slot,{status:info.status});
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

function graph(im,bytes,targets){
 const nodes=new Map(),records=[],wanted=new Set(),coverage={type_records:0,nominal_owners:0,descriptor_failures:0,field_parse_failures:0,terminated_field_refs:0,null_field_refs:0,other_field_refs:0};
 for(const sec of im.sections.filter(s=>s.name==="__swift5_types"||s.name==="__swift5_types2")){
  requireSafe(sec.size%4===0&&sec.size/4<=100000,"unexpected type records");
  for(let p=sec.va;p<sec.va+sec.size;p+=4){
   coverage.type_records++;
   try{const addr=im.relative(p);if(addr===null||nodes.has(addr))continue;const o=owner(im,addr);nodes.set(addr,o);coverage.nominal_owners++;}
   catch{coverage.descriptor_failures++;}
  }
 }
 for(const o of nodes.values())for(const field of o.fields){
  try{
   const t=parseTypeRef(im,field.typeRef);
   if(t.status!=="terminated"){if(t.status==="null")coverage.null_field_refs++;else coverage.other_field_refs++;continue;}
   coverage.terminated_field_refs++;
   for(const slot of t.indirect)wanted.add(slot);
   if(t.refs.length||t.indirect.length)records.push({owner:o.va,field:field.name,typeRef:field.typeRef,direct:t.refs,indirect:t.indirect});
  }catch{coverage.field_parse_failures++;}
 }
 let fixups;
 try{fixups=chainSlots(bytes,wanted);}catch(e){fixups={result:new Map(),stats:{status:"chain_validation_failed",reason:String(e.message),requested_slots:wanted.size}};}
 const incoming=new Map(),edgeKeys=new Set(),stats={direct_edges:0,rebase_edges:0,unresolved_slots:0,external_bind_slots:0,rebases_to_non_nominal:0};
 function add(target,r,kind,slot){
  if(!nodes.has(target))return false;
  const key=target+":"+r.owner+":"+r.field+":"+kind+":"+(slot??"");
  if(edgeKeys.has(key))return true;
  edgeKeys.add(key);requireSafe(edgeKeys.size<=1000000,"edge limit");
  const a=incoming.get(target)??[];
  a.push({owner:r.owner,field:r.field,typeRef:r.typeRef,kind,...(slot===undefined?{}:{slot})});incoming.set(target,a);
  stats[kind==="direct_context"?"direct_edges":"rebase_edges"]++;return true;
 }
 for(const r of records){
  for(const t of new Set(r.direct))add(t,r,"direct_context");
  for(const slot of new Set(r.indirect)){
   const q=fixups.result.get(slot);
   if(q?.status==="mapped_internal_rebase"){if(!add(q.target,r,"chained_local_context",slot))stats.rebases_to_non_nominal++;}
   else if(q?.status==="external_bind")stats.external_bind_slots++;
   else stats.unresolved_slots++;
  }
 }
 const describe=addr=>{const o=nodes.get(addr);return o?{descriptor:addr,name:o.name,module:o.module,accessor:o.accessor}:null;};
 const result={};
 for(const [name,root] of Object.entries(targets)){
  const levels=[],seen=new Set([root]);let frontier=[root];
  for(let depth=1;depth<=3&&frontier.length;depth++){
   const candidates=[],newOwners=new Set();let total=0;
   for(const child of frontier)for(const edge of incoming.get(child)??[]){
    total++;if(candidates.length<96)candidates.push({child:describe(child),parent:describe(edge.owner),field:edge.field,kind:edge.kind,typeRef:edge.typeRef,...(edge.slot===undefined?{}:{slot:edge.slot})});
    if(!seen.has(edge.owner))newOwners.add(edge.owner);
   }
   const all=[...newOwners].sort((a,b)=>a-b);for(const n of all)seen.add(n);
   levels.push({depth,frontier_count:frontier.length,total_edges:total,edges:candidates,edges_capped:total>candidates.length,next_owner_count:all.length,next_frontier_capped:all.length>48});
   frontier=all.slice(0,48);
  }
  result[name]={root:describe(root),levels};
 }
 return {coverage,fixups:fixups.stats,graph:stats,roots:result};
}

function tests(){
 const base=0x100000000;
 const a=decodeChain64(0x1234,3<<19,6,base);requireSafe(a.target===base+0x1234&&a.next===3,"offset rebase");
 const b=decodeChain64(0x1234,1,2,base);requireSafe(b.target===base+0x1234,"absolute rebase");
 requireSafe(decodeChain64(0,0x80000000,6,base).status==="external_bind","bind excluded");
 requireSafe(decodeChain64(0,16,6,base).status==="tagged_or_reserved","tagged excluded");
 const bytes=new Uint8Array(8192),d=new DataView(bytes.buffer),w=(p,v)=>d.setUint32(p,v>>>0,true),h=(p,v)=>d.setUint16(p,v,true),q=(p,v)=>{w(p,v%4294967296);w(p+4,Math.floor(v/4294967296));};
 w(0,0xfeedfacf);w(4,0x0100000c);w(16,2);w(20,88);w(32,0x19);w(36,72);
 for(const [i,c] of Array.from("__TEXT").entries())bytes[40+i]=c.charCodeAt(0);
 q(56,base);q(64,8192);q(72,0);q(80,8192);
 w(104,0x80000034);w(108,16);w(112,4096);w(116,64);
 w(4100,28);w(4124,1);w(4128,8);w(4132,26);h(4136,4096);h(4138,6);q(4140,0);h(4152,2);h(4154,0x200);h(4156,65535);
 w(512,0x300);w(516,2<<19);w(520,0);w(524,0x80000000);
 const x=chainSlots(bytes,new Set([base+512,base+520,base+528]));
 requireSafe(x.stats.visited_slots===2&&x.result.get(base+512).target===base+768&&x.result.get(base+520).status==="external_bind"&&!x.result.has(base+528),"validated chain membership");
 h(4138,9);const y=chainSlots(bytes,new Set([base+512]));requireSafe(y.stats.unsupported_segments===1&&y.result.size===0,"unsupported format excluded");
 h(4138,6);w(516,1<<19);let rejected=false;try{chainSlots(bytes,new Set([base+512]));}catch{rejected=true;}requireSafe(rejected,"overlap rejected");
 return 7;
}
if(require.main===module){if(process.argv.length===3&&process.argv[2]==='--self-test'){console.log(JSON.stringify({fixtureGroupsPassed:tests()}));}else{requireSafe(process.argv.length===3,'usage: node wad_ipa_owner_graph_v39.cjs EXTRACTED_EXECUTABLE');const fs=require('node:fs'),crypto=require('node:crypto'),fd=fs.openSync(process.argv[2],'r');let b;try{const st=fs.fstatSync(fd);requireSafe(st.isFile()&&st.size===SIZE,'unexpected size');b=fs.readFileSync(fd);}finally{fs.closeSync(fd);}requireSafe(b.length===SIZE&&crypto.createHash('sha256').update(b).digest('hex')===SHA,'pinned hash mismatch');console.log(JSON.stringify({format:'STRAP_WAD_OWNER_GRAPH_V39',program_sha256:SHA,...graph(reflectionImage(b),b,TARGETS),scope:'Direct symbolic references and validated local DYLD_CHAINED_PTR_64/64_OFFSET rebase slots only. External binds, tagged pointers, unsupported formats, multi-start pages and runtime dispatch not promoted. No raw executable bytes or user data.'},null,2));}}
