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

function census(im,targets){
 const targetNames=new Map(Object.entries(targets).map(([name,va])=>[va,name]));
 const exact=new Map(Object.entries(targets).map(([label,va])=>[label,{descriptor:va,ownerMatches:0,fieldMatches:0,hits:[],indirectCandidates:0,lexicalCandidates:0}]));
 const targetSpelling=new Map(Object.entries(targets).map(([label,va])=>[label,owner(im,va).name]));
 const typeSections=im.sections.filter(s=>s.name==="__swift5_types"||s.name==="__swift5_types2");
 let records=0,descriptorFailures=0,fieldFailures=0,parsedFields=0,nominalOwners=0,indirectRefs=0;
 const seen=new Set(),fieldStatus={};
 for(const section of typeSections){
  requireOk(section.size%4===0&&section.size/4<=100000,"unexpected type section size");
  for(let p=section.va;p<section.va+section.size;p+=4){
   records++;
   let row;
   try{const va=im.relative(p);if(va===null||seen.has(va))continue;seen.add(va);row=owner(im,va);nominalOwners++;}
   catch{descriptorFailures++;continue;}
   const perOwner=new Set();
   for(const field of row.fields){
    let t;try{t=parseTypeRef(im,field.typeRef);}catch{fieldFailures++;continue;}
    fieldStatus[t.status]=(fieldStatus[t.status]??0)+1;
    if(t.status!=="terminated")continue;
    parsedFields++;indirectRefs+=t.indirect.length;
    const matching=new Set(t.refs.map(a=>targetNames.get(a)).filter(Boolean));
    for(const [label,name] of targetSpelling){
     const item=exact.get(label);
     if(t.lexical.some(x=>x.includes(name)))item.lexicalCandidates++;
     if(t.indirect.length&&t.lexical.some(x=>x.includes(name)))item.indirectCandidates++;
    }
    for(const label of matching){
     const hit=exact.get(label);hit.fieldMatches++;perOwner.add(label);
     if(hit.hits.length<64)hit.hits.push({owner:row.name,module:row.module,descriptor:row.va,accessor:row.accessor,field:field.name,typeRef:field.typeRef});
    }
   }
   for(const label of perOwner)exact.get(label).ownerMatches++;
  }
 }
 return {records,nominalOwners,descriptorFailures,parsedFields,fieldFailures,fieldStatus,indirectRefs,targets:Object.fromEntries([...exact.entries()].map(([k,v])=>[k,{...v,capped:v.fieldMatches>v.hits.length}]))};
}

function selfTest(){
 const b=new Uint8Array(1200),d=new DataView(b.buffer),base=0x100000000;
 const w=(p,n)=>d.setUint32(p,n>>>0,true),q=(p,n)=>{w(p,n%4294967296);w(p+4,Math.floor(n/4294967296));},str=(p,s)=>{for(let i=0;i<s.length;i++)b[p+i]=s.charCodeAt(i);};
 // One segment and three mapped reflection sections; descriptors in same segment.
 w(0,0xfeedfacf);w(4,0x0100000c);w(16,1);w(20,312);w(32,0x19);w(36,312);str(40,"__TEXT");q(56,base);q(64,b.length);q(72,0);q(80,b.length);w(96,3);
 for(const [i,name,off,size] of [[0,"__swift5_types",360,8],[1,"__swift5_fieldmd",640,128],[2,"__swift5_typeref",800,128]]){
  const p=104+i*80;str(p,name);str(p+16,"__TEXT");q(p+32,base+off);q(p+40,size);w(p+48,off);
 }
 w(360,400-360);w(364,480-364);
 w(400,17);w(408,560-408);str(560,"Detected");w(416,640-416);d.setUint16(650,12,true);w(652,0);
 w(480,17);w(488,580-488);str(580,"Parent");w(496,680-496);d.setUint16(690,12,true);w(692,1);w(700,800-700);w(704,600-704);str(600,"detected");
 b[800]=1;w(801,400-801);b[805]=0;
 let im=reflectionImage(b),target={detected:base+400};let result=census(im,target);
 requireOk(result.records===2&&result.nominalOwners===2&&result.targets.detected.fieldMatches===1&&result.targets.detected.hits[0].owner==="Parent","owner edge");
 requireOk(parseTypeRef(im,base+800).refs[0]===base+400,"signed direct symbolic ref");
 b[800]=2;result=census(im,target);requireOk(result.targets.detected.fieldMatches===0&&result.indirectRefs===1,"indirect not promoted");
 b[927]=1;requireOk(parseTypeRef(im,base+927).status==="truncated_symbolic","truncated type ref");
 requireOk(parseTypeRef(im,base+560).status==="outside_typeref","mapped wrong section guard");
 b[800]=1;w(801,400-801);b[805]=0;
 d.setUint16(690,1,true);result=census(im,target);requireOk(result.descriptorFailures===1&&result.targets.detected.fieldMatches===0,"field bound failure");
 return 6;
}
if(require.main===module){if(process.argv.length===3&&process.argv[2]==='--self-test'){console.log(JSON.stringify({fixtureGroupsPassed:selfTest()}));}else{requireOk(process.argv.length===3,'usage: node wad_ipa_result_owners_v36.cjs EXTRACTED_EXECUTABLE');const fs=require('node:fs'),crypto=require('node:crypto'),fd=fs.openSync(process.argv[2],'r');let b;try{const st=fs.fstatSync(fd);requireOk(st.isFile()&&st.size===SIZE,'unexpected size');b=fs.readFileSync(fd);}finally{fs.closeSync(fd);}requireOk(b.length===SIZE&&crypto.createHash('sha256').update(b).digest('hex')===SHA,'pinned hash mismatch');console.log(JSON.stringify({format:'STRAP_WAD_RESULT_OWNERS_V36',program_sha256:SHA,...census(reflectionImage(b),TARGETS),scope:'Exact direct symbolic nominal references only. Indirect pointers, lexical candidates, runtime call paths and server execution unverified. No personal data or vendor code bytes emitted.'},null,2));}}
