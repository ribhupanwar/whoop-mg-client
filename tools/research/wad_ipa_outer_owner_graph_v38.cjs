'use strict';
// Fixed owner-authorized image; report nominal type-reference ownership, not private data.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240,TARGETS={
  "activityDetected": 4473583792,
  "pillarActivity": 4472924140,
  "newWorkout": 4472315996,
  "workout": 4472295076,
  "preferences": 4473495876,
  "processNowFeature": 4472723476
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


function rawSlotCandidate(im,slot,byVA){
 if(!Number.isSafeInteger(slot)||slot%8!==0)return null;
 // Only named mapped data sections. A bytewise pointer match is not proof of a dyld fixup or runtime pointer.
 const s=im.sections.find(x=>["__DATA","__DATA_CONST","__DATA_DIRTY","__AUTH","__AUTH_CONST"].includes(x.segment)&&["__got","__auth_got","__const","__data"].includes(x.name)&&slot>=x.va&&slot+8<=x.va+x.size);
 if(!s)return null;
 try{const value=im.read32(slot)+4294967296*im.read32(slot+4);return Number.isSafeInteger(value)&&byVA.has(value)?value:null;}catch{return null;}
}

function traceGraph(index,seed,{maxDepth=3,nodeCap=128,edgeCap=96}={}){
 if(!index.has(seed))return {status:"no_direct_incoming_edges",depths:[],edges:[],nodes:1,capped:false};
 const seen=new Map([[seed,0]]),edges=[],keys=new Set(),depths=[];
 let frontier=[seed],nodeCapReached=false,totalEdges=0,edgeCapReached=false;
 for(let depth=1;depth<=maxDepth&&frontier.length;depth++){
  const next=[];let matched=0;
  for(const target of frontier){
   for(const edge of index.get(target)??[]){
    const key=[target,edge.owner,edge.fieldIndex].join(":");
    if(keys.has(key))continue;
    keys.add(key);matched++;totalEdges++;
    if(edges.length<edgeCap)edges.push({...edge,target,depth});else edgeCapReached=true;
    if(!seen.has(edge.owner)){
     if(seen.size>=nodeCap){nodeCapReached=true;continue;}
     seen.set(edge.owner,depth);next.push(edge.owner);
    }
   }
  }
  depths.push({depth,expanded:frontier.length,unique_edges:matched,new_owners:next.length});
  frontier=next;
 }
 return {status:"bounded_direct_graph",nodes:seen.size,totalEdges,depths,edges,capped:nodeCapReached||edgeCapReached,nodeCapReached,edgeCapReached,unexpanded_frontier:frontier.length,depthLimit:maxDepth};
}

function collectGraph(im,seeds){
 const records=[],byVA=new Map(),stats={typeRecords:0,descriptorFailures:0,fieldFailures:0,nonnullTerminated:0,nullTypeRefs:0,indirectRefs:0,rawPointerMatches:0,unmatchedIndirectRefs:0};
 for(const s of im.sections.filter(x=>x.name==="__swift5_types"||x.name==="__swift5_types2")){
  requireOk(s.size%4===0&&s.size/4<=100000,"type section bounds");
  for(let p=s.va;p<s.va+s.size;p+=4){
   stats.typeRecords++;
   try{const va=im.relative(p);if(va===null||byVA.has(va))continue;const r=owner(im,va);records.push(r);byVA.set(va,r);}catch{stats.descriptorFailures++;}
  }
 }
 const direct=new Map(),raw=new Map(),seedRows={};
 for(const [label,va] of Object.entries(seeds)){const r=byVA.get(va);requireOk(!!r,"seed not present: "+label);seedRows[label]={descriptor:va,name:r.name,module:r.module,accessor:r.accessor,fields:r.fields.map(x=>x.name)};}
 function insert(map,target,edge){if(!map.has(target))map.set(target,[]);map.get(target).push(edge);}
 for(const r of records){
  for(let i=0;i<r.fields.length;i++){
   const field=r.fields[i];let type;
   try{type=parseTypeRef(im,field.typeRef);}catch{stats.fieldFailures++;continue;}
   if(type.status==="null"){stats.nullTypeRefs++;continue;}
   if(type.status!=="terminated"){stats.fieldFailures++;continue;}
   stats.nonnullTerminated++;
   const edge={owner:r.va,ownerName:r.name,module:r.module,accessor:r.accessor,field:field.name,fieldIndex:i,typeRef:field.typeRef};
   for(const target of new Set(type.refs))if(byVA.has(target))insert(direct,target,edge);
   for(const slot of new Set(type.indirect)){
    stats.indirectRefs++;
    const candidate=rawSlotCandidate(im,slot,byVA);
    if(candidate===null){stats.unmatchedIndirectRefs++;continue;}
    stats.rawPointerMatches++;insert(raw,candidate,{...edge,slot,provenance:"unvalidated_raw_pointer_slot"});
   }
  }
 }
 return {stats:{...stats,nominalOwners:records.length},targets:Object.fromEntries(Object.entries(seeds).map(([label,va])=>{
  const candidates=raw.get(va)??[];
  return [label,{seed:seedRows[label],directGraph:traceGraph(direct,va),rawPointerCandidates:{total:candidates.length,rows:candidates.slice(0,64),capped:candidates.length>64}}];
 }))};
}

function newSelfTest(){
 let groups=0;
 const edge=(owner,fieldIndex=0)=>({owner,fieldIndex,field:"fixture"});
 const index=new Map([[1,[edge(2),edge(2),edge(3)]],[2,[edge(4)]],[3,[edge(4)]],[4,[edge(1),edge(5)]]]);
 const a=traceGraph(index,1);
 if(a.totalEdges!==6||a.nodes!==5||a.depths.length!==3||a.unexpanded_frontier!==1)throw Error("deduplicated transitive traversal");groups++;
 const b=traceGraph(index,1,{nodeCap:2,edgeCap:1});
 if(!b.capped||!b.nodeCapReached||!b.edgeCapReached||b.edges.length!==1)throw Error("cap accounting");groups++;
 if(traceGraph(index,9).status!=="no_direct_incoming_edges")throw Error("missing direct owner");groups++;
 const va=0x100010000,slot=0x100020000,byVA=new Map([[va,{}]]);
 const im={sections:[{segment:"__DATA_CONST",name:"__got",va:slot,size:16}],read32:p=>p===slot?va%4294967296:Math.floor(va/4294967296)};
 if(rawSlotCandidate(im,slot,byVA)!==va||rawSlotCandidate(im,slot+4,byVA)!==null)throw Error("aligned pointer candidate");groups++;
 if(rawSlotCandidate({...im,sections:[{segment:"__TEXT",name:"__const",va:slot,size:16}]},slot,byVA)!==null)throw Error("data section guard");groups++;
 if(rawSlotCandidate(im,slot,new Map())!==null)throw Error("nominal address guard");groups++;
 return groups;
}
const GRAPH_SEEDS={
  "newWorkout": 4472315996,
  "newCycleRecord": 4472315804,
  "workout": 4472295076,
  "cycleStrain": 4472295016,
  "processNowFeature": 4472723476,
  "processNowTriggerMetadata": 4472723504,
  "activityDetected": 4473583792,
  "pillarActivity": 4472924140,
  "postActivity": 4473305888,
  "coreDetailsActivity": 4473305832,
  "preferences": 4473495876
};
if(require.main===module){
 if(process.argv.length===3&&process.argv[2]==="--self-test"){console.log(JSON.stringify({fixtureGroupsPassed:newSelfTest()}));}
 else{
  requireOk(process.argv.length===3,"usage: node wad_ipa_outer_owner_graph_v38.cjs EXTRACTED_EXECUTABLE");
  const fs=require("node:fs"),crypto=require("node:crypto"),fd=fs.openSync(process.argv[2],"r");
  let bytes;try{const st=fs.fstatSync(fd);requireOk(st.isFile()&&st.size===SIZE,"unexpected size");bytes=fs.readFileSync(fd);}finally{fs.closeSync(fd);}
  requireOk(bytes.length===SIZE&&crypto.createHash("sha256").update(bytes).digest("hex")===SHA,"pinned hash mismatch");
  const report=collectGraph(reflectionImage(bytes),GRAPH_SEEDS);
  console.log(JSON.stringify({format:"STRAP_WAD_OUTER_OWNER_GRAPH_V38",program_sha256:SHA,...report,scope:"Static symbolic nominal ownership only. Raw pointer-slot candidates are unvalidated and excluded from direct graph traversal. No inference location, HTTP execution, model parameters, or personal data established."},null,2));
 }
}
module.exports={traceGraph,rawSlotCandidate,collectGraph,newSelfTest};
