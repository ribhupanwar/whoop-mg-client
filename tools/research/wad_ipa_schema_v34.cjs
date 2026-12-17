'use strict';
// Read-only named WAD and SIP metadata evidence; fixed pinned image only.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240;
const DESCRIPTORS={
  "sipRequest": 4472721444,
  "sensorEnvelope": 4472663416,
  "sensorDataType": 4472663472,
  "historicalEntry": 4472722752,
  "processNowFeature": 4472723476,
  "newWorkout": 4472315996,
  "pillarActivity": 4472924140,
  "activityDetected": 4473583792,
  "detectionPreferences": 4473495876
};
const KEYS=[4461052816,4460736000,4460736032,4460736064,4460736096,4461182048],STUBS=[4453302564,4453276164,4453248456,4453302540,4453303272,4453244508,4453244592,4453244604,4453244364,4453304400,4453304568];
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

function audit(b){const im=image(b);return {format:"STRAP_WAD_SCHEMA_V34",program_sha256:SHA,descriptors:Object.fromEntries(Object.entries(DESCRIPTORS).map(([k,v])=>[k,guarded(()=>im.descriptor(v))])),request_key_candidates:KEYS.map(va=>({address:va,...guarded(()=>({identifier:im.ident(va)}))})),import_stubs:STUBS.map(va=>({address:va,...guarded(()=>im.resolveStub(va))})),scope:"Static named metadata, exact fixed identifier strings and classic indirect import stubs. No runtime networking, payload data, credentials or model execution. Unsupported chained imports and indirect dispatch remain unresolved."};}

function selfTest(){const b=new Uint8Array(1024),d=new DataView(b.buffer);const w=(o,v)=>d.setUint32(o,v>>>0,true),q=(o,v)=>{w(o,v%4294967296);w(o+4,Math.floor(v/4294967296));},str=(o,s)=>{for(let i=0;i<s.length;i++)b[o+i]=s.charCodeAt(i);};const base=0x100000000;
 w(0,0xfeedfacf);w(4,0x0100000c);w(16,1);w(20,72);w(32,0x19);w(36,72);str(40,"__TEXT");q(56,base);q(64,b.length);q(72,0);q(80,b.length);w(96,0);
 w(128,17);w(136,64);w(140,0);w(144,96);str(200,"TestRequest");d.setUint16(250,12,true);w(252,1);w(264,36);str(300,"fileURL");
 let im=image(b),r=im.descriptor(base+128);check(r.name==="TestRequest"&&r.fields[0]==="fileURL"&&r.accessor===null,"descriptor fixture failed");check(im.ident(base+300)==="fileURL","string fixture failed");check(im.resolveStub(base+400).status==="no_classic_indirect_symbol_table","import fallback failed");check(guarded(()=>im.ident(base+1024)).status==="unresolved","mapping bound failed");w(128,3);check(guarded(()=>im.descriptor(base+128)).status==="unresolved","kind check failed");w(20,0xffffffff);check(guarded(()=>image(b)).status==="unresolved","header bound failed");return 6;}
if(require.main===module){if(process.argv.length===3&&process.argv[2]==='--self-test')console.log(JSON.stringify({fixtureGroupsPassed:selfTest()}));else{check(process.argv.length===3,'usage: node wad_ipa_schema_v34.cjs EXTRACTED_EXECUTABLE');const fs=require('node:fs'),crypto=require('node:crypto'),fd=fs.openSync(process.argv[2],'r');let b;try{const st=fs.fstatSync(fd);check(st.isFile()&&st.size===SIZE,'unexpected file size');b=fs.readFileSync(fd);}finally{fs.closeSync(fd);}check(b.length===SIZE&&crypto.createHash('sha256').update(b).digest('hex')===SHA,'pinned hash mismatch');console.log(JSON.stringify(audit(b),null,2));}}
