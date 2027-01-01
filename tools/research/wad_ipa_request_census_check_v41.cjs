'use strict';
// Pinned V40 report qualification. Static references only, not classifier discovery.
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e";
const ROOTS=[
  [
    "postDetectedRequest",
    4473579648,
    4459329244,
    4496050208,
    4428044940,
    4428045092
  ],
  [
    "postActivityWithIdRequest",
    4473305952,
    4458302604,
    4495412320,
    4400378600,
    4400378900
  ],
  [
    "processNowTriggerPublisher",
    4472723576,
    4455554344,
    4485403800,
    4324770136,
    4324770396
  ],
  [
    "processNowReadyToUploadTrigger",
    4472723644,
    4455554604,
    4485404552,
    4324770472,
    4324781632
  ],
  [
    "processNowTriggerSender",
    4472723928,
    4455555400,
    4485405040,
    4324770084,
    4324770116
  ]
];
function check(ok,msg){if(!ok)throw Error(msg);}
function qualify(r){
 check(r.format==="STRAP_WAD_REQUEST_PROVENANCE_V40"&&r.program_sha256===SHA,"wrong report provenance");
 const rows=ROOTS.map(([label,type,conf,pattern,entry,site])=>{
  const c=r.conformances.rows.filter(x=>x.type===type&&x.descriptor===conf&&x.flags===0&&x.witness_pattern===pattern);
  const a=r.reference_census.filter(x=>x.address===conf);
  check(c.length===1&&a.length===1&&!a[0].capped,"missing/ambiguous conformance: "+label);
  const hits=a[0].hits.filter(x=>x.kind==="ADRP_ADD_SLOT_ADDRESS"&&x.slot===pattern&&x.entry===entry&&x.site===site&&x.second===site+4&&x.site>=x.entry&&x.second<x.upper);
  check(hits.length===1,"missing/ambiguous materialization: "+label);
  return {label,conformance:conf,pattern,entry,site,previous_span_inspected:[...r.fixed_function_spans,...r.inbound_candidate_spans].some(x=>x.entry===entry&&x.status==="complete_static_span")};
 });
 return {program_sha256:SHA,qualified_patterns:rows.length,previously_uninspected:rows.filter(x=>!x.previous_span_inspected).length,rows,scope:"Static pattern address references only, not actual calls, values or classifier execution."};
}
function fixture(){
 return {format:"STRAP_WAD_REQUEST_PROVENANCE_V40",program_sha256:SHA,conformances:{rows:ROOTS.map(([label,type,descriptor,witness_pattern])=>({type,descriptor,witness_pattern,flags:0}))},reference_census:ROOTS.map(([label,type,address,slot,entry,site])=>({address,capped:false,hits:[{kind:"ADRP_ADD_SLOT_ADDRESS",slot,entry,site,second:site+4,upper:site+8}]})),fixed_function_spans:[],inbound_candidate_spans:[{entry:ROOTS[3][4],status:"complete_static_span"}]};
}
function selfTest(){
 check(qualify(fixture()).previously_uninspected===4,"positive fixture");
 const bads=[r=>r.program_sha256="wrong",r=>r.reference_census[0].capped=true,r=>r.reference_census[0].hits[0].slot+=8,r=>r.conformances.rows[0].flags=1,r=>r.reference_census[0].hits[0].second+=4];
 for(const corrupt of bads){const r=fixture();corrupt(r);let rejected=false;try{qualify(r);}catch{rejected=true;}check(rejected,"invalid evidence accepted");}
 return 6;
}
module.exports={qualify,selfTest};
if(require.main===module){
 const fs=require("node:fs"),a=process.argv.slice(2);
 if(a.length===1&&a[0]==="--self-test")console.log(JSON.stringify({fixtureGroupsPassed:selfTest()}));
 else{check(a.length===1,"usage: node wad_ipa_request_census_check_v41.cjs V40_REPORT");const st=fs.statSync(a[0]);check(st.isFile()&&st.size<=2*1024*1024,"report size");console.log(JSON.stringify(qualify(JSON.parse(fs.readFileSync(a[0],"utf8").replace(/^\uFEFF/,""))),null,2));}
}
