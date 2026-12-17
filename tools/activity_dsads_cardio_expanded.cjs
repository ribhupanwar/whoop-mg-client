// Offline research only; pre-registered expanded DSADS pilot.
"use strict";
function runExpandedCardio(original, expanded) {
  const domain="dsads-right-arm-25hz-five-second-hybrid-v1";
  const labels=["cycling","elliptical","rowing"];
  const known={14:"elliptical",15:"cycling",16:"cycling",17:"rowing"};
  const other={1:"unknown_sitting",9:"unknown_walking",12:"unknown_running",13:"unknown_stepper",18:"unknown_jumping",19:"unknown_basketball"};
  const path=(a,p,s)=>`data/a${String(a).padStart(2,"0")}/p${p}/s${s}.txt`;
  const expected=(newSet)=>{
    const out=new Map();
    for(let p=1;p<=8;p++)for(const a of [14,15,16,17])for(const s of newSet?[21,51]:[11,41])out.set(path(a,p,s),{a,p,s,y:known[a]});
    for(const p of newSet?[5,6,7,8]:[7,8])for(const a of [1,9,12,13,18,19])for(const s of newSet?[21,51]:[11])out.set(path(a,p,s),{a,p,s,y:other[a]});
    return out;
  };
  const seenBlobs=new Set();
  function parse(doc,newSet){
    if(doc.domain!==domain||!Array.isArray(doc.rows))throw Error("invalid descriptor domain or manifest");
    const paths=expected(newSet),seen=new Set(),rows=[];
    for(const r of doc.rows){
      if(!paths.has(r.path)||seen.has(r.path)||!(/^[0-9a-f]{40}$/).test(r.git_blob_sha1)||seenBlobs.has(r.git_blob_sha1)||!Array.isArray(r.features)||r.features.length!==32||!r.features.every(Number.isFinite))throw Error("invalid or duplicate source row: "+r.path);
      seen.add(r.path);seenBlobs.add(r.git_blob_sha1);
      rows.push({...paths.get(r.path),v:r.features});
    }
    if(seen.size!==paths.size)throw Error("incomplete frozen manifest");
    return rows.sort((a,b)=>a.p-b.p||a.a-b.a||a.s-b.s);
  }
  const old=parse(original,false),fresh=parse(expanded,true);
  const tr0=old.filter(r=>r.p<=4),ca0=old.filter(r=>r.p===5||r.p===6);
  const tr=tr0.concat(fresh.filter(r=>r.p<=4));
  const ca=ca0.concat(fresh.filter(r=>r.p===5||r.p===6));
  const test=fresh.filter(r=>r.p>=7);
  const isKnown=r=>labels.includes(r.y);
  const mean=a=>a.reduce((s,v)=>s+v,0)/a.length;
  const quantile=(a,f)=>a.slice().sort((x,y)=>x-y)[Math.ceil(a.length*f)-1];
  function model(train,k) {
    const center=Array.from({length:32},(_,i)=>mean(train.map(r=>r.v[i])));
    const scale=center.map((m,i)=>Math.max(1e-6,Math.sqrt(mean(train.map(r=>(r.v[i]-m)**2)))));
    const norm=r=>r.v.map((v,i)=>(v-center[i])/scale[i]);
    const groups=Object.fromEntries(labels.map(y=>[y,train.filter(r=>r.y===y).map(norm)]));
    if(labels.some(y=>groups[y].length<k))throw Error("not enough class exemplars");
    return r=>{
      const z=norm(r);
      const scores=labels.map(y=>[y,mean(groups[y].map(v=>mean(v.map((x,i)=>(x-z[i])**2))).sort((a,b)=>a-b).slice(0,k))]).sort((a,b)=>a[1]-b[1]||a[0].localeCompare(b[0]));
      if(scores.some(x=>!Number.isFinite(x[1])))throw Error("nonfinite distance");
      return {truth:r.y,a:r.a,p:r.p,top:scores[0][0],distance:scores[0][1],margin:(scores[1][1]-scores[0][1])/Math.max(scores[1][1],1e-12),unique:scores[0][1]<scores[1][1]};
    };
  }
  const passes=(r,g)=>Boolean(g&&r.unique&&r.distance<=g.distance&&r.margin>=g.margin);
  function gates(scored,aware) {
    const out={};
    for(const y of labels){
      const correct=scored.filter(r=>r.truth===y&&r.top===y&&r.unique);
      if(correct.length<3)continue;
      if(!aware){out[y]={distance:quantile(correct.map(r=>r.distance),.9),margin:quantile(correct.map(r=>r.margin),.1)};continue;}
      let best=null;
      for(const x of correct)for(const m of correct){
        const g={distance:x.distance,margin:m.margin};
        const accepted=scored.filter(r=>r.top===y&&passes(r,g));
        if(!accepted.length||accepted.some(r=>r.truth!==y))continue;
        const n=accepted.length;
        if(!best||n>best.n||(n===best.n&&(g.distance<best.distance||(g.distance===best.distance&&g.margin>best.margin))))best={...g,n};
      }
      if(best)out[y]={distance:best.distance,margin:best.margin};
    }
    return out;
  }
  function summarize(scored,limits) {
    const out={known:0,forced_correct:0,accepted:0,correct:0,wrong_accepted:0,unknown:0,unknown_rejected:0,per_class:{},confusion:{}};
    for(const r of scored){
      const pred=passes(r,limits[r.top])?r.top:"unknown",k=labels.includes(r.truth);
      if(k){out.known++;out.forced_correct+=Number(r.top===r.truth);out.accepted+=Number(pred!=="unknown");out.correct+=Number(pred===r.truth);out.wrong_accepted+=Number(pred!=="unknown"&&pred!==r.truth);}
      else {out.unknown++;out.unknown_rejected+=Number(pred==="unknown");}
      const a=out.per_class[r.truth]??={n:0,forced_correct:0,accepted:0,correct:0,rejected:0};
      a.n++;a.forced_correct+=Number(r.top===r.truth);a.accepted+=Number(pred!=="unknown");a.correct+=Number(pred===r.truth);a.rejected+=Number(pred==="unknown");
      const c=out.confusion[r.truth]??={};c[pred]=(c[pred]??0)+1;
    }
    return out;
  }
  function fixed(train,calibration){
    const rank=model(train,1),lim=gates(calibration.map(rank),false);
    return {k:1,limits:lim,calibration:summarize(ca.map(rank),lim),test:summarize(test.map(rank),lim)};
  }
  const candidates=[1,3,5].map(k=>{
    const rank=model(tr,k),scored=ca.map(rank),limits=gates(scored,true),summary=summarize(scored,limits);
    if(summary.wrong_accepted||summary.unknown_rejected!==summary.unknown)throw Error("calibration guard failure");
    const objective=mean(labels.map(y=>summary.per_class[y].correct/summary.per_class[y].n));
    return {k,rank,limits,summary,objective};
  });
  const selected=candidates.slice().sort((a,b)=>b.objective-a.objective||a.k-b.k)[0];
  return {domain,source_rows:seenBlobs.size,split:{original_training:tr0.length,original_calibration:ca0.length,expanded_training:tr.length,expanded_calibration_target:ca.filter(isKnown).length,expanded_calibration_other:ca.filter(r=>!isKnown(r)).length,fresh_test_target:test.filter(isKnown).length,fresh_test_other:test.filter(r=>!isKnown(r)).length},selection:candidates.map(x=>({k:x.k,macro_correct_recall:x.objective,calibration_correct:x.summary.correct,calibration_wrong:x.summary.wrong_accepted,calibration_non_target_rejected:x.summary.unknown_rejected})),v1:fixed(tr0,ca0),expanded_fixed:fixed(tr,ca.filter(isKnown)),selected:{k:selected.k,limits:selected.limits,calibration:selected.summary,test:summarize(test.map(selected.rank),selected.limits)}};
}
module.exports = {runExpandedCardio};
if (require.main === module) {
  const fs = require("node:fs");
  const path = require("node:path");
  const read = p => JSON.parse(fs.readFileSync(p, "utf8"));
  const original = process.argv[2] || path.join(__dirname, "activity_dsads_cardio_pilot_manifest.json");
  const expanded = process.argv[3] || path.join(__dirname, "activity_dsads_cardio_expanded_manifest.json");
  console.log(JSON.stringify(runExpandedCardio(read(original), read(expanded)), null, 2));
}
