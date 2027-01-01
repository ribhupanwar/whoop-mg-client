'use strict';
// Read-only targeted static evidence scan; does not recover or run a classifier.
const {auditResult,newSelfTest}=require("./wad_ipa_result_trace_v35.cjs");
const TARGETS=Object.freeze({
  "postActivityAccessor": 4400384660,
  "postActivityCodingKeysAccessor": 4400387244,
  "postActivityWitnessA": 4400385504,
  "postActivityWitnessB": 4400385584,
  "postActivityBodyA": 4400386040,
  "postActivityBodyB": 4400384676,
  "coreDetailsBodyAccessor": 4400381644,
  "coreDetailsCodingKeysAccessor": 4400383752,
  "detectedResultAccessor": 4428434960,
  "detectedResultCodingKeysAccessor": 4428434992,
  "detectedResultDecoder": 4428433820,
  "detectedResultEncoder": 4428432264,
  "newWorkoutAccessor": 4298694500,
  "newWorkoutCodingKeysAccessor": 4298698136,
  "newWorkoutBodyA": 4298682492,
  "newWorkoutBodyB": 4298681596,
  "pillarMetadataAccessor": 4347302620,
  "pillarResultAccessor": 4347317648,
  "preferencesUpdateAccessor": 4420769424,
  "preferencesUpdateCodingKeysAccessor": 4420769992,
  "preferencesDecoder": 4420768576,
  "sipBodyControl": 4324522052
});
const SHA="c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e",SIZE=218610240;
function check(ok,msg){if(!ok)throw Error(msg);}
function targetSelfTest(){check(Object.keys(TARGETS).length===22,"target count");check(new Set(Object.values(TARGETS)).size===22,"duplicate targets");check(Object.values(TARGETS).every(v=>Number.isSafeInteger(v)&&v%4===0),"ARM64 alignment");return 3;}
module.exports={TARGETS,targetSelfTest};
if(require.main===module){
 if(process.argv.length===3&&process.argv[2]==="--self-test"){console.log(JSON.stringify({sharedFixtures:newSelfTest(),targetFixtures:targetSelfTest()}));}
 else{
  check(process.argv.length===3,"usage: node wad_ipa_post_activity_trace_v37.cjs EXTRACTED_EXECUTABLE");
  const fs=require("node:fs"),crypto=require("node:crypto"),fd=fs.openSync(process.argv[2],"r");
  let b;try{const st=fs.fstatSync(fd);check(st.isFile()&&st.size===SIZE,"unexpected executable size");b=fs.readFileSync(fd);}finally{fs.closeSync(fd);}
  check(b.length===SIZE&&crypto.createHash("sha256").update(b).digest("hex")===SHA,"pinned executable hash mismatch");
  console.log(JSON.stringify(auditResult(b,TARGETS,"STRAP_WAD_POST_ACTIVITY_TRACE_V37"),null,2));
 }
}
