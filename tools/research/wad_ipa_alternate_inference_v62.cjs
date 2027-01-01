'use strict';
// Owner-local targeted alternate inference census; helpers copied unchanged from V48/V56.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240;
const FIXED_CONTROL=0x109725380,KNOWN=new Set([0x106ac0640,0x106ac1f2c]);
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
 return {descriptor,ident,resolveStub,sections:secs};
}

function ensure(ok,msg){if(!ok)throw Error(msg);}

function ownerSpan(starts,pc,end){
 let lo=0,hi=starts.length;
 while(lo<hi){const m=(lo+hi)>>>1;if(starts[m]<=pc)lo=m+1;else hi=m;}
 return [lo?starts[lo-1]:null,starts[lo]??end];
}

function directCensus(body,va,starts,targetSet,limit=128){
 const d=new DataView(body.buffer,body.byteOffset,body.byteLength),end=va+body.length,rows=new Map();
 for(const a of targetSet)rows.set(a,{target:a,total:0,bl:0,b:0,hits:[],owners:new Set()});
 for(let i=0;i<body.length;i+=4){
  const w=d.getUint32(i,true);if(((w&0x7c000000)>>>0)!==0x14000000)continue;
  const pc=va+i,target=pc+4*signed(w&0x3ffffff,26),r=rows.get(target);if(!r)continue;
  const [entry,upper]=ownerSpan(starts,pc,end),kind=w>>>31?"BL":"B";
  r.total++;r[kind.toLowerCase()]++;
  if(entry!==null)r.owners.add(entry);
  if(r.hits.length<limit)r.hits.push({site:pc,entry,upper,kind});
 }
 return [...rows.values()].map(({owners,...x})=>({...x,owner_count:owners.size,capped:x.total>x.hits.length}));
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






const SELECTORS = [
 "predictionFromFeatures:error:",
 "predictionFromFeatures:options:error:",
 "predictionFromFeatures:completionHandler:",
 "predictionFromFeatures:options:completionHandler:",
 "predictionsFromBatch:error:",
 "predictionsFromBatch:options:error:",
 "predictionsFromBatch:options:completionHandler:",
 "modelWithContentsOfURL:",
 "modelWithContentsOfURL:error:",
 "modelWithContentsOfURL:configuration:error:",
 "initWithContentsOfURL:error:",
 "initWithContentsOfURL:configuration:error:",
 "loadContentsOfURL:configuration:completionHandler:",
 "loadModelAsset:configuration:completionHandler:",
 "compileModelAtURL:error:",
 "compileModelAtURL:completionHandler:"
];
const selectedNames=new Set(SELECTORS);
function groupOf(name) {
 return name.startsWith("prediction")?"prediction_selector":"model_loading_selector";
}
function importGroup(symbol) {
 if (/(?:CoreML|MLModel|MLCustomModel|MLModelAsset|MLProgram)/i.test(symbol) &&
     /(?:predict|infer|forward|evaluat|load|compil)/i.test(symbol)) return "named_ml_api";
 if (/(?:BNNS(?:FilterApply|Graph|Layer)|MPSGraph.*(?:run|execute)|TFLiteInterpreterInvoke|OrtRun|onnxruntime.*Run)/i.test(symbol)) return "named_inference_api";
 if (/(?:^|_)vDSP_(?:mmul|mtrans|dotpr)(?:D|_sub)?$|(?:^|_)cblas_[sd]gem[mv]$|(?:^|_)[sd]gemm_?$/.test(symbol)) return "matrix_math_not_inference_proof";
 return null;
}
function nameCensus(body,va,wanted) {
 const out=new Map();
 for(let p=0;p<body.length;){
   let q=p;
   while(q<body.length&&body[q]!==0)q++;
   if(q===body.length)break;
   const len=q-p;
   if(len>0&&len<=160){
     const name=String.fromCharCode(...body.subarray(p,q));
     if(wanted.has(name))out.set(va+p,name);
   }
   p=q+1;
 }
 return out;
}
function boundedSection(b,s) {
 check(s.size>0&&s.off>=0&&s.off+s.size<=b.length&&s.size<=256*1024*1024,"section file bounds");
 return b.subarray(s.off,s.off+s.size);
}
function sectionHasSlot(sections,a) {
 return sections.some(s=>a>=s.va&&a+8<=s.va+s.size&&(a-s.va)%8===0);
}
function selectorPair(w,n,pc,slots) {
 // Canonical ARM64 ADRP Xr ; LDR X1,[Xr,#imm12*8].
 // Not a complete data-flow engine. Register must not be SP/XZR.
 if(((w&0x9f000000)>>>0)!==0x90000000)return null;
 const reg=w&31;
 if(reg===31||((n&0xffc00000)>>>0)!==0xf9400000||
   ((n>>>5)&31)!==reg||(n&31)!==1)return null;
 const delta=signed(((w>>>5)&0x7ffff)*4+((w>>>29)&3),21);
 const slot=pc-pc%4096+4096*delta+8*((n>>>10)&4095);
 return slots.has(slot)?{slot,selector:slots.get(slot)}:null;
}
function terminalBranch(body,d,i,pc,resolve) {
 // Common selector thunk shapes: immediate tail branch, or up to
 // four instructions terminating in BR x16/x17. Latter is only a candidate.
 for(let off=8;off<=24&&i+off+4<=body.length;off+=4){
   const w=d.getUint32(i+off,true),at=pc+off;
   if(((w&0xfc000000)>>>0)===0x14000000){
      const target=at+4*signed(w&0x03ffffff,26);
      return {kind:"direct_tail_branch",branch_site:at,target,
              target_symbol:resolve(target)??null};
   }
   if(w===0xd61f0200||w===0xd61f0220)return {kind:"indirect_tail_branch_candidate",branch_site:at};
   // Limit to usual ADRP/LDR or ADD address construction and NOP.
   const adr=((w&0x9f000000)>>>0)===0x90000000;
   const ldr=((w&0xffc00000)>>>0)===0xf9400000;
   const add=((w&0xff800000)>>>0)===0x91000000;
   if(!(adr||ldr||add||w===0xd503201f))break;
 }
 return null;
}
function scanPairs(body,va,slots,sectionName,resolve) {
 const rows=new Map(),d=new DataView(body.buffer,body.byteOffset,body.byteLength);
 for(let i=0;i+8<=body.length;i+=4){
   const hit=selectorPair(d.getUint32(i,true),d.getUint32(i+4,true),va+i,slots);
   if(!hit)continue;
   const row=rows.get(hit.selector)??{selector:hit.selector,section:sectionName,total:0,hits:[]};
   row.total++;
   if(row.hits.length<128){
     const branch=sectionName==="__objc_stubs"?terminalBranch(body,d,i,va+i,resolve):null;
     row.hits.push({address:va+i,slot:hit.slot,tail:branch});
   }
   rows.set(hit.selector,row);
 }
 return [...rows.values()].map(x=>({...x,capped:x.total>x.hits.length}));
}
function aggregateDirect(rows,labels,starts) {
 return rows.map(row=>{
   const owners=new Set(row.hits.filter(h=>h.entry!==null).map(h=>h.entry));
   return {target:row.target,label:labels.get(row.target),
     references:row.total,bl:row.bl,b:row.b,owner_count:row.owner_count,
     known_control_owners:[...owners].filter(x=>KNOWN.has(x)),
     other_owners_shown:[...owners].filter(x=>!KNOWN.has(x)).slice(0,24),
     sites:row.hits.slice(0,12),capped:row.capped};
 });
}
function audit(bytes){
 const im=image(bytes),layout=readLayout(bytes),dylibNames=[];
 const nameMap=new Map(),nameSections=im.sections.filter(s=>s.name==="__objc_methname");
 for(const s of nameSections)for(const [addr,label] of nameCensus(boundedSection(bytes,s),s.va,selectedNames))nameMap.set(addr,label);
 check(nameMap.size<=1024,"selected method-name cap");
 const sr=im.sections.filter(s=>s.name==="__objc_selrefs");
 const fx=chainSlots(bytes,new Set(),new Set(nameMap.keys()));
 const slots=new Map();
 for(const [slot,r] of fx.result){
   if(r.status==="mapped_internal_rebase"&&sectionHasSlot(sr,slot)&&nameMap.has(r.target))
     slots.set(slot,nameMap.get(r.target));
 }
 check(slots.size<=1024,"selector-slot cap");
 const stubRows=[],stubStats=[];let examined=0,unresolved=0;
 const stubCache=new Map();
 const resolve=a=>{
   if(!stubCache.has(a)){
     let r;try{r=im.resolveStub(a);}catch{r=null;}
     stubCache.set(a,r?.status==="resolved_classic_stub"?r.symbol:null);
   }
   return stubCache.get(a);
 };
 for(const s of im.sections.filter(x=>(x.flags&255)===8)){
   check(s.reserved2>=4&&s.reserved2<=64&&s.size%s.reserved2===0&&s.size/s.reserved2<=100000,"stub section bounds");
   stubStats.push({segment:s.segment,name:s.name,count:s.size/s.reserved2,entry_size:s.reserved2});
   for(let at=s.va;at<s.va+s.size;at+=s.reserved2){
      examined++;
      const sym=resolve(at);if(!sym){unresolved++;continue;}
      const group=importGroup(sym);if(group)stubRows.push({address:at,symbol:sym,group});
   }
 }
 check(stubRows.length<=1024,"named import cap");
 const objc=im.sections.filter(s=>s.name==="__objc_stubs"),pairs=[];
 for(const s of objc)pairs.push(...scanPairs(boundedSection(bytes,s),s.va,slots,s.name,resolve));
 const {text,starts}=layout,body=boundedSection(bytes,{size:text.len,off:text.off});
 const inline=scanPairs(body,text.va,slots,"__text",resolve);
 const labels=new Map();
 for(const r of stubRows)labels.set(r.address,{name:r.symbol,group:r.group});
 const candidates=[];
 for(const row of pairs){
   if(row.capped)continue;
   for(const h of row.hits){
      if(!h.tail)continue;
      candidates.push({selector:row.selector,...h});
      labels.set(h.address,{name:row.selector,group:groupOf(row.selector),static_thunk_candidate:true});
   }
 }
 const fixedResolved=candidates.find(x=>x.address===FIXED_CONTROL&&x.selector===SELECTORS[0])??null;
 // Independent known V48 target retained as positive control; if selector recovery fails
 // the new negative result is explicitly not qualified.
 if(!labels.has(FIXED_CONTROL))labels.set(FIXED_CONTROL,{name:SELECTORS[0],group:"known_V48_control"});
 check(labels.size<=2048,"branch target bound");
 const refs=directCensus(body,text.va,starts,new Set(labels.keys()),128);
 return {format:"STRAP_WAD_ALTERNATE_INFERENCE_V62",program_sha256:SHA,
  function_starts:starts.length,selector_name_sections:nameSections.map(x=>({name:x.name,bytes:x.size})),
  selector_ref_sections:sr.map(x=>({name:x.name,bytes:x.size})),
  objc_stub_sections:objc.map(x=>({name:x.name,bytes:x.size})),
  fixups:fx.stats,known_selector_control_recovered:fixedResolved!==null,
  known_selector_control:fixedResolved,selected_selector_inventory:SELECTORS.map(name=>({
    name,exact_method_name_strings:[...nameMap.values()].filter(x=>x===name).length,
    resolved_selector_slots:[...slots.values()].filter(x=>x===name).length,
    objc_pair_candidates:pairs.filter(x=>x.selector===name).reduce((n,x)=>n+x.total,0),
    inline_pair_candidates:inline.filter(x=>x.selector===name).reduce((n,x)=>n+x.total,0),
    objc_candidates_capped:pairs.some(x=>x.selector===name&&x.capped),
    inline_candidates_capped:inline.some(x=>x.selector===name&&x.capped)
  })),classic_stub_sections:stubStats,classic_stubs_examined:examined,classic_stubs_unresolved:unresolved,
  named_imports:stubRows,selector_thunk_candidates:candidates,
  inline_selector_reference_candidates:inline.map(r=>({...r,hits:r.hits.slice(0,12),shown_hits:Math.min(r.hits.length,12)})),
  direct_target_references:aggregateDirect(refs,labels,starts),
  scope:"Pinned main executable only. Exact selected method-name literals, local chained rebase slots, adjacent ADRP/LDR X1 patterns, candidate tail branches, named classic imports and direct B/BL. No receiver class or runtime prediction, indirect dispatch coverage, label mapping, other binary census, or proprietary model export. Matrix math is not proof of classification. If known selector control is not recovered, absence of alternate thunk candidates is inconclusive."};
}
function selfTest(){
 let groups=0;
 const must=(ok,msg)=>{check(ok,msg);groups++;};
 const ascii=Uint8Array.from([97,98,0,120,97,98,0,97,98,0,97,98]);
 const names=nameCensus(ascii,100,new Set(["ab"]));
 must(names.size===2&&names.get(100)==="ab"&&names.get(107)==="ab","exact terminated strings");
 const va=0x100001000,slot=va+0x40;
 const slots=new Map([[slot,SELECTORS[0]]]);
 // ADRP x1, same page; LDR x1,[x1,#64].
 const adrp=0x90000001,ldr=(0xf9400000|(8<<10)|(1<<5)|1)>>>0;
 must(selectorPair(adrp,ldr,va,slots)?.slot===slot,"selector pair");
 must(selectorPair(adrp,(ldr&~31)|2,va,slots)===null,"wrong destination");
 must(selectorPair(adrp,ldr,va,new Map())===null,"unresolved slot");
 const body=new Uint8Array(16),d=new DataView(body.buffer);
 d.setUint32(0,adrp,true);d.setUint32(4,ldr,true);d.setUint32(8,0x14000002,true);
 const rows=scanPairs(body,va,slots,"__objc_stubs",()=>"_objc_msgSend");
 must(rows.length===1&&rows[0].hits[0].tail.target===va+16,"tail branch");
 must(scanPairs(body,va,slots,"__text",()=>null)[0].hits[0].tail===null,"inline not stub");
 d.setUint32(8,0xd65f03c0,true);
 must(scanPairs(body,va,slots,"__objc_stubs",()=>null)[0].hits[0].tail===null,"reject return as thunk");
 must(importGroup("_vDSP_mmul")==="matrix_math_not_inference_proof"&&importGroup("_cblas_sgemm")==="matrix_math_not_inference_proof","math separate");
 must(importGroup("_BNNSFilterApply")==="named_inference_api"&&importGroup("_swift_task_alloc")===null,"named import gate");
 must(sectionHasSlot([{va:slot,size:16}],slot)&&!sectionHasSlot([{va:slot,size:16}],slot+4),"selref alignment");
 return groups;
}
if(require.main===module){
 if(process.argv.length===3&&process.argv[2]==="--self-test")console.log(JSON.stringify({fixtureGroupsPassed:selfTest()}));
 else{
  check(process.argv.length===3,"usage: node wad_ipa_alternate_inference_v62.cjs EXTRACTED_EXECUTABLE");
  const fs=require("node:fs"),crypto=require("node:crypto"),fd=fs.openSync(process.argv[2],"r");
  let bytes;try{const st=fs.fstatSync(fd);check(st.isFile()&&st.size===SIZE,"unexpected executable size");bytes=fs.readFileSync(fd);}finally{fs.closeSync(fd);}
  check(bytes.length===SIZE&&crypto.createHash("sha256").update(bytes).digest("hex")===SHA,"pinned executable hash mismatch");
  console.log(JSON.stringify(audit(bytes),null,2));
 }
}
