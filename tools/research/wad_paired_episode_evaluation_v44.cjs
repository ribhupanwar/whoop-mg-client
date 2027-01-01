'use strict';
// Independent WAD episode agreement benchmark. No model fitting or production effects.
// All times are capture-relative integer milliseconds, in one declared clock domain.
function check(ok,msg){if(!ok)throw Error(msg);}
const LIMIT=512;
function interval(x){return x&&Number.isSafeInteger(x.start_ms)&&Number.isSafeInteger(x.end_ms)&&x.start_ms>=0&&x.end_ms>x.start_ms&&x.end_ms<=Number.MAX_SAFE_INTEGER/4;}
function label(x){return typeof x==="string"&&/^[a-z][a-z0-9_]{0,63}$/.test(x);}
function overlap(a,b){return Math.max(0,Math.min(a.end_ms,b.end_ms)-Math.max(a.start_ms,b.start_ms));}
function iou(a,b){const n=overlap(a,b);return n/(a.end_ms-a.start_ms+b.end_ms-b.start_ms-n);}
function ordered(rows,kind){
 check(Array.isArray(rows)&&rows.length<=LIMIT,"invalid "+kind+" count");
 for(let i=0;i<rows.length;i++){
  const x=rows[i];check(interval(x),"invalid "+kind+" interval");
  check(!i||rows[i-1].end_ms<=x.start_ms,"overlap or unordered "+kind);
 }
 return rows;
}
function coverageRows(rows){
 ordered(rows,"coverage");
 const merged=[];
 for(const x of rows){
  const prev=merged[merged.length-1];
  if(prev&&prev.end_ms===x.start_ms)prev.end_ms=x.end_ms;
  else merged.push({start_ms:x.start_ms,end_ms:x.end_ms});
 }
 return merged;
}
function contains(c,x,end=x.end_ms){return c.some(w=>w.start_ms<=x.start_ms&&w.end_ms>=end);}
function sum(a){return a.reduce((n,x)=>n+x,0);}
function mean(a){return a.length?sum(a)/a.length:null;}
function rate(n,d){return d?n/d:null;}
function errors(a){return {n:a.length,mean_signed_ms:mean(a),mean_absolute_ms:mean(a.map(Math.abs))};}
// Nonoverlapping ordered episodes cannot have crossing positive-overlap matches.
// Optimize cardinality first, then summed IoU, with deterministic tie order.
// Never use activity labels to select matches.
function match(ref,pred,minIou){
 const n=ref.length,m=pred.length,w=m+1;
 const counts=new Uint16Array((n+1)*w),weights=new Float64Array((n+1)*w),choice=new Uint8Array((n+1)*w);
 function better(c,s,bc,bs){return c>bc||(c===bc&&s>bs+1e-12);}
 for(let i=n-1;i>=0;i--)for(let j=m-1;j>=0;j--){
  const k=i*w+j,down=k+w,right=k+1,diag=down+1;
  let c=counts[down],s=weights[down],step=1;
  if(better(counts[right],weights[right],c,s)){c=counts[right];s=weights[right];step=2;}
  const v=iou(ref[i],pred[j]);
  if(v>0&&v>=minIou&&better(counts[diag]+1,weights[diag]+v,c,s)){c=counts[diag]+1;s=weights[diag]+v;step=3;}
  counts[k]=c;weights[k]=s;choice[k]=step;
 }
 const pairs=[];let i=0,j=0;
 while(i<n&&j<m){const step=choice[i*w+j];if(step===3){pairs.push([i,j]);i++;j++;}else if(step===1)i++;else j++;}
 return pairs;
}
function evaluate(input){
 check(input?.format==="STRAP_WAD_PAIRED_EVALUATION_V44"&&input.clock==="capture_relative_ms","invalid schema/clock");
 check(input.reference_kind==="independent_annotation"||input.reference_kind==="vendor_result","explicit reference provenance required");
 check(input.coverage_mode==="fully_annotated"||input.coverage_mode==="positive_only","explicit annotation coverage required");
 check(input.prediction_provenance==="frozen_causal_replay","frozen causal replay declaration required");
 check(typeof input.min_iou==="number"&&Number.isFinite(input.min_iou)&&input.min_iou>0&&input.min_iou<=1,"explicit IoU policy required");
 const c=coverageRows(input.coverage),r=ordered(input.references,"references"),p=ordered(input.predictions,"predictions");
 for(const x of r)check(label(x.label),"invalid reference label");
 for(const x of p){
  check(x.label===null||label(x.label),"invalid prediction label");
  check(x.state==="completed"||x.state==="censored","invalid prediction state");
  check(Number.isSafeInteger(x.confirmed_ms)&&x.confirmed_ms>=x.start_ms&&x.confirmed_ms<=Number.MAX_SAFE_INTEGER/4,"invalid confirmation");
  check(Number.isSafeInteger(x.observed_ms)&&x.observed_ms>=Math.max(x.confirmed_ms,x.end_ms)&&x.observed_ms<=Number.MAX_SAFE_INTEGER/4,"invalid final observation");
 }
 const eligibleRef=r.filter(x=>contains(c,x));
 const excludedRef=r.filter(x=>!contains(c,x));
 // A censored or partially observed reference is not a negative example.
 const eligiblePred=p.filter(x=>x.state==="completed"&&contains(c,x,x.observed_ms)&&!excludedRef.some(y=>overlap(x,y)>0));
 const pairs=match(eligibleRef,eligiblePred,input.min_iou);
 const named=pairs.filter(([i,j])=>eligiblePred[j].label!==null);
 const correct=named.filter(([i,j])=>eligibleRef[i].label===eligiblePred[j].label);
 const matchedPred=new Set(pairs.map(x=>x[1])),matchedRef=new Set(pairs.map(x=>x[0]));
 const censorOnly=p.filter(x=>x.state==="censored").length;
 const falseScorable=input.coverage_mode==="fully_annotated";
 const unmatchedPred=eligiblePred.length-matchedPred.size;
 const onset=pairs.map(([i,j])=>eligiblePred[j].start_ms-eligibleRef[i].start_ms);
 const offset=pairs.map(([i,j])=>eligiblePred[j].end_ms-eligibleRef[i].end_ms);
 const confirmation=pairs.map(([i,j])=>eligiblePred[j].confirmed_ms-eligibleRef[i].start_ms);
 const completion=pairs.map(([i,j])=>eligiblePred[j].observed_ms-eligibleRef[i].end_ms);
 const finalization=pairs.map(([i,j])=>eligiblePred[j].observed_ms-eligiblePred[j].end_ms);
 const labels=[...new Set(eligibleRef.map(x=>x.label))].sort();
 return {
  format:"STRAP_WAD_PAIRED_AGGREGATE_V44",reference_kind:input.reference_kind,coverage_mode:input.coverage_mode,min_iou:input.min_iou,
  annotation_qualified_ms:sum(c.map(x=>x.end_ms-x.start_ms)),
  reference_count:r.length,eligible_references:eligibleRef.length,excluded_references:excludedRef.length,
  prediction_count:p.length,eligible_predictions:eligiblePred.length,excluded_predictions:p.length-eligiblePred.length,explicitly_censored_predictions:censorOnly,
  matched:pairs.length,missed_eligible_references:eligibleRef.length-matchedRef.size,unmatched_eligible_predictions:unmatchedPred,
  detection_recall:rate(pairs.length,eligibleRef.length),detection_precision:falseScorable?rate(pairs.length,eligiblePred.length):null,
  false_positive_episodes:falseScorable?unmatchedPred:null,unmatched_predictions_unscored:falseScorable?0:unmatchedPred,
  named_matches:named.length,correct_named_matches:correct.length,abstained_matches:pairs.length-named.length,
  conditional_named_accuracy:rate(correct.length,named.length),end_to_end_correct_label_recall:rate(correct.length,eligibleRef.length),
  mean_interval_iou:mean(pairs.map(([i,j])=>iou(eligibleRef[i],eligiblePred[j]))),
  estimated_onset:errors(onset),estimated_end:errors(offset),
  confirmation_from_reference_onset:errors(confirmation),completion_from_reference_end:errors(completion),completion_from_estimated_end:errors(finalization),
  per_reference_label:labels.map(y=>({label:y,references:eligibleRef.filter(x=>x.label===y).length,detected:pairs.filter(([i])=>eligibleRef[i].label===y).length,correctly_named:correct.filter(([i])=>eligibleRef[i].label===y).length})),
  scope:"Caller-declared reference provenance, annotation/sensor coverage and causal prediction provenance are not independently authenticated. Vendor results measure agreement, not ground-truth accuracy. Positive-only unmatched predictions are unscored, not false positives. No absolute times, device identifiers, raw signals or paired episode rows emitted."
 };
}
function tests(){
 let n=0;
 const R=(start_ms,end_ms,label="running")=>({start_ms,end_ms,label});
 const P=(start_ms,end_ms,label="running",confirmed_ms=start_ms+5,observed_ms=end_ms+10,state="completed")=>({start_ms,end_ms,label,confirmed_ms,observed_ms,state});
 const base=()=>({format:"STRAP_WAD_PAIRED_EVALUATION_V44",clock:"capture_relative_ms",reference_kind:"independent_annotation",coverage_mode:"fully_annotated",prediction_provenance:"frozen_causal_replay",min_iou:.5,coverage:[R(0,500)],references:[R(100,200)],predictions:[P(90,195,"running",120,230)]});
 let x=evaluate(base());check(x.matched===1&&x.correct_named_matches===1&&x.estimated_onset.mean_signed_ms===-10&&x.estimated_end.mean_signed_ms===-5&&x.confirmation_from_reference_onset.mean_signed_ms===20&&x.completion_from_reference_end.mean_signed_ms===30&&x.completion_from_estimated_end.mean_signed_ms===35,"separate clocks");n++;
 let b=base();b.predictions=[P(90,195,"cycling",120,230)];x=evaluate(b);check(x.matched===1&&x.correct_named_matches===0&&x.detection_recall===1&&x.end_to_end_correct_label_recall===0,"label independent matching");n++;
 b.predictions=[P(90,195,null,120,230)];x=evaluate(b);check(x.abstained_matches===1&&x.conditional_named_accuracy===null,"abstention");n++;
 b=base();b.predictions.push(P(300,350));x=evaluate(b);check(x.false_positive_episodes===1&&x.detection_precision===.5,"negative exposure");n++;
 b.coverage_mode="positive_only";x=evaluate(b);check(x.false_positive_episodes===null&&x.detection_precision===null&&x.unmatched_predictions_unscored===1,"unannotated negative not scored");n++;
 b=base();b.coverage=[R(0,150),R(160,500)];x=evaluate(b);check(x.excluded_references===1&&x.excluded_predictions===1&&x.detection_recall===null,"coverage gap");n++;
 b=base();b.coverage=[R(0,200)];x=evaluate(b);check(x.eligible_references===1&&x.excluded_predictions===1&&x.detection_recall===0,"completion beyond coverage");n++;
 b=base();b.predictions=[P(100,200,"running",120,230,"censored")];x=evaluate(b);check(x.explicitly_censored_predictions===1&&x.matched===0,"censored output");n++;
 b=base();b.coverage=[R(0,150),R(150,500)];check(evaluate(b).matched===1,"adjacent coverage merge");n++;
 b=base();b.references=[R(0,100),R(100,200)];b.predictions=[P(0,40),P(40,150)];b.min_iou=.3;x=evaluate(b);check(x.matched===2,"cardinality over locally best overlap");n++;
 b=base();b.references=[];b.predictions=[];x=evaluate(b);check(x.detection_recall===null&&x.detection_precision===null&&x.mean_interval_iou===null,"empty denominators");n++;
 b=base();b.predictions=[P(0,100),P(100,200)];check(evaluate(b).matched===1,"touching not overlap");n++;
 for(const corrupt of [a=>a.clock="wall",a=>a.reference_kind="unknown",a=>a.prediction_provenance="retrospective",a=>a.min_iou=0,a=>a.references.push(R(150,220)),a=>a.predictions[0].observed_ms=180,a=>a.predictions[0].confirmed_ms=80,a=>a.coverage=[R(0,250),R(200,400)]]){b=base();corrupt(b);let rejected=false;try{evaluate(b);}catch{rejected=true;}check(rejected,"invalid input admitted");}n++;
 return n;
}
module.exports={evaluate,match,tests};
if(require.main===module){
 const fs=require("node:fs"),args=process.argv.slice(2);
 check(args.length===1,"usage: node wad_paired_episode_evaluation_v44.cjs --self-test | PRIVATE_EVALUATION.json");
 if(args[0]==="--self-test")console.log(JSON.stringify({fixture_groups_passed:tests()}));
 else{const st=fs.statSync(args[0]);check(st.isFile()&&st.size<=2*1024*1024,"input size");console.log(JSON.stringify(evaluate(JSON.parse(fs.readFileSync(args[0],"utf8").replace(/^\uFEFF/,""))),null,2));}
}
