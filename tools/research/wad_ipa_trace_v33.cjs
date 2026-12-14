'use strict';
// Owner-local, read-only bounded trace of pinned WAD reference functions.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240;
const FOCUS={
  "sipUploadPathReference": 4324557308,
  "spectrumNameReference": 4320801644,
  "sipRequestDescriptorReference": 4324556572,
  "activityDetectionSettingsA": 4420756064,
  "activityDetectionSettingsB": 4420756284,
  "activityDetectionSettingsC": 4420756320,
  "detectedModelAccessor": 4428434960,
  "newWorkoutAccessor": 4298694500,
  "processNowFeatureAccessor": 4324714460
};
function check(ok,msg){if(!ok)throw Error(msg);}

function span(starts,site,textEnd){
 let lo=0,hi=starts.length;
 while(lo<hi){const mid=(lo+hi)>>>1;if(starts[mid]<=site)lo=mid+1;else hi=mid;}
 check(lo>0&&site<textEnd&&site%4===0,"site outside linker spans");
 return {entry:starts[lo-1],upper:starts[lo]??textEnd};
}

function signed(v,n){return v>=2**(n-1)?v-2**n:v;}

function codeWindow(bytes,va,starts,site){
 const {entry,upper}=span(starts,site,va+bytes.length);
 check(entry>=va&&upper<=va+bytes.length&&upper>entry,"invalid linker span");
 const start=upper-entry<=512?entry:Math.max(entry,Math.min(site-128,upper-512));
 const end=Math.min(upper,start+512);
 check(start%4===0&&end%4===0&&site>=start&&site<end,"bad focus window");
 const view=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),branches=[];
 for(let pc=start;pc<end;pc+=4){
  const w=view.getUint32(pc-va,true);
  if(((w&0x7c000000)>>>0)===0x14000000)branches.push({site:pc,kind:w>>>31?"BL":"B",target:pc+4*signed(w&0x3ffffff,26)});
  else if(((w&0xfffffc1f)>>>0)===0xd63f0000||((w&0xfffffc1f)>>>0)===0xd61f0000)branches.push({site:pc,kind:((w&0xfffffc1f)>>>0)===0xd63f0000?"BLR":"BR",reg:(w>>>5)&31});
 }
 return {entry,upper,window_start:start,window_end:end,truncated:upper-entry>end-start,branches,code_hex:Array.from(bytes.subarray(start-va,end-va),x=>x.toString(16).padStart(2,"0")).join("")};
}

function branchCensus(bytes,va,starts,targets,cap=64){
 const wanted=new Map([...new Set(targets)].map(t=>[t,{address:t,total:0,hits:[]}]));
 check(wanted.size>0&&wanted.size<=64&&bytes.length%4===0&&cap>=1&&cap<=64,"invalid caller census bounds");
 const view=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);
 for(let i=0;i<bytes.length;i+=4){
  const w=view.getUint32(i,true);if(((w&0x7c000000)>>>0)!==0x14000000)continue;
  const site=va+i,target=site+4*signed(w&0x3ffffff,26),row=wanted.get(target);if(!row)continue;
  row.total++;
  if(row.hits.length<cap){const p=site>=starts[0]?span(starts,site,va+bytes.length):{entry:null,upper:starts[0]};row.hits.push({site,kind:w>>>31?"BL":"B",entry_candidate:p.entry,span_upper_bound:p.upper});}
 }
 return [...wanted.values()].map(x=>({...x,capped:x.total>x.hits.length}));
}

function pickCallerSites(census,focusEntries,cap=12){
 const selected=[],seen=new Set(focusEntries);
 for(const target of census){
  if(target.capped)continue;
  for(const h of target.hits){
   if(h.entry_candidate===null||seen.has(h.entry_candidate))continue;
   seen.add(h.entry_candidate);if(selected.length===cap)return selected;selected.push(h.site);
  }
 }
 return selected;
}

function audit(bytes,layout){
 const {text,starts}=layout(bytes),body=bytes.subarray(text.off,text.off+text.len);
 const focus=Object.entries(FOCUS).map(([label,site])=>({label,site,...codeWindow(body,text.va,starts,site)}));
 const expected=[0x101c381e0,0x1018a3320,0x101c37efc];
 check(expected.every((e,i)=>focus[i].entry===e),"V31 reference span mismatch");
 const entries=[...new Set(focus.map(f=>f.entry))],census=branchCensus(body,text.va,starts,entries);
 const callerSites=pickCallerSites(census,entries),callers=callerSites.map(site=>({site,...codeWindow(body,text.va,starts,site)}));
 const frontier=[...new Set(callers.map(x=>x.entry))];
 return {format:"STRAP_WAD_TRACE_V33",program_sha256:SHA,function_starts:starts.length,focus,direct_caller_census:census,caller_windows:callers,second_level_direct_callers:frontier.length?branchCensus(body,text.va,starts,frontier):[],caller_window_limit:12,scope:"Private bounded code windows from owner-supplied executable and static B/BL candidates. No runtime call, Swift witness dispatch, server logic, or sport producer established."};
}

function selfTest(){
 function equal(a,b){check(JSON.stringify(a)===JSON.stringify(b),"fixture mismatch");}
 function fail(fn){let failed=false;try{fn()}catch(e){failed=true;}check(failed,"expected failure");}
 const va=0x100001000,b=new Uint8Array(32),v=new DataView(b.buffer);
 [0x94000004,0x14000003,0xd63f0100,0xd61f0200,0xd503201f,0x17fffffb,0xd503201f,0xd503201f].forEach((w,i)=>v.setUint32(4*i,w,true));
 const starts=[va,va+16,va+24];
 equal(span(starts,va+8,va+32),{entry:va,upper:va+16});
 equal(codeWindow(b,va,starts,va+8).branches.map(x=>x.kind),["BL","B","BLR","BR"]);
 equal(codeWindow(b,va,starts,va+8).code_hex.length,32);
 const c=branchCensus(b,va,starts,[va+16,va],1);
 equal(c.map(x=>[x.total,x.capped]),[[2,true],[1,false]]);
 equal(c[1].hits[0].site,va+20);
 equal(pickCallerSites(c,[va]),[va+20]);
 const big=new Uint8Array(1024),w=codeWindow(big,va,[va],va+800);
 equal([w.window_start,w.window_end,w.truncated],[va+512,va+1024,true]);
 fail(()=>codeWindow(b,va,starts,va+32));fail(()=>branchCensus(b,va,starts,[],1));
 return 7;
}

module.exports={selfTest};
if(require.main===module){
 if(process.argv[2]==='--self-test'&&process.argv.length===3){console.log(JSON.stringify({fixtureGroupsPassed:selfTest()}));}
 else {
  if(process.argv.length!==3)throw Error('Usage: node wad_ipa_trace_v33.cjs EXTRACTED_EXECUTABLE');
  const fs=require('node:fs'),crypto=require('node:crypto'),{readLayout}=require('./wad_ipa_xrefs.cjs');
  const fd=fs.openSync(process.argv[2],'r');let bytes;
  try{const st=fs.fstatSync(fd);check(st.isFile()&&st.size===SIZE,'unexpected executable size');bytes=fs.readFileSync(fd);}finally{fs.closeSync(fd);}
  check(bytes.length===SIZE&&crypto.createHash('sha256').update(bytes).digest('hex')===SHA,'pinned executable hash mismatch');
  console.log(JSON.stringify(audit(bytes,readLayout),null,2));
 }
}
