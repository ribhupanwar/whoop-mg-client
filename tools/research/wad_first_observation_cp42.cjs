'use strict';
// Research only. Aggregate caller-declared observations; never accesses a device or network.
const FORMAT = 'STRAP_WAD_FIRST_OBSERVATION_CP42';
const RESERVED = new Set(['activity','workout','unknown','generic','unclassified','none']);
const validLabel = x => typeof x === 'string' && /^[a-z][a-z0-9_]{0,63}$/.test(x) && !RESERVED.has(x);
const statuses = new Set(['named','generic','not_visible','unobserved']);
const sources = new Set(['automatic','external','manual','unknown','none']);
const connections = new Set(['online','offline_bluetooth_connected','unknown']);
const check = (ok,msg) => { if (!ok) throw Error(msg); };
const rate = (n,d) => d ? n/d : null;

function validateObservation(o) {
  check(o && statuses.has(o.status) && sources.has(o.source), 'invalid observation status/source');
  check(connections.has(o.connection), 'invalid connection state');
  check(typeof o.linked === 'boolean', 'explicit session linkage required');
  check(typeof o.window_complete === 'boolean', 'explicit observation-window status required');
  if (o.status === 'named') check(validLabel(o.label), 'named observation needs a specific canonical label');
  else check(o.label === null, 'non-named observation requires null label');
  if (o.status === 'named' || o.status === 'generic') check(o.source !== 'none', 'visible result has no source');
  else check(o.source === 'none' && !o.linked, 'absent/unobserved result cannot have source or linkage');
  if (o.status === 'unobserved') check(!o.window_complete, 'unobserved cannot be complete');
}
function evaluate(x) {
  check(x && x.format === FORMAT && x.reference_kind === 'independent_annotation',
    'independent annotation and explicit schema required');
  check(Array.isArray(x.sessions) && x.sessions.length <= 512, 'invalid session count');
  const seen = new Set();
  const c = {
    sessions:x.sessions.length, first_qualified:0, first_named:0, first_correct:0, first_generic:0,
    first_not_visible:0, first_excluded:0, final_linked_visible:0, final_named:0, final_correct:0,
    final_generic:0, final_external_or_manual:0, final_unknown_source:0,
    first_to_final_became_correct:0, first_to_final_lost_correct:0,
    first_qualified_with_linked_final:0, offline_named_observed:0, online_named_observed:0
  };
  const excluded = {context_unqualified:0, first_source_or_link_unknown:0, observation_incomplete:0};
  const byLabel = new Map();
  for (const s of x.sessions) {
    check(s && typeof s.key==='string' && /^[a-zA-Z0-9_-]{1,64}$/.test(s.key) && !seen.has(s.key),
      'invalid or duplicate local session key');
    seen.add(s.key);
    check(validLabel(s.actual_label), 'independent annotation must be a specific canonical sport');
    for (const k of ['fresh_session','external_imports_excluded','manual_creation_or_edit_excluded',
      'first_observation_verified']) check(typeof s[k]==='boolean','explicit observation context flags required');
    validateObservation(s.first); validateObservation(s.final);
    const a=s.first, b=s.final;
    const visible=o=>o.status==='named'||o.status==='generic';
    const firstVisible=visible(a);
    const qualifiedContext=s.fresh_session && s.external_imports_excluded &&
      s.manual_creation_or_edit_excluded && s.first_observation_verified;
    const qualifiedSource=firstVisible ? a.source==='automatic'&&a.linked : a.status==='not_visible';
    const qualifiedWindow=firstVisible || a.window_complete;
    const qualified=qualifiedContext&&qualifiedSource&&qualifiedWindow;
    const finalLinked=visible(b)&&b.linked;
    const firstCorrect=a.status==='named'&&a.label===s.actual_label;
    const finalCorrect=b.status==='named'&&b.label===s.actual_label;
    const row=byLabel.get(s.actual_label)||{label:s.actual_label,sessions:0,first_qualified:0,
      first_named:0,first_correct:0,first_generic:0,first_not_visible:0};
    row.sessions++;
    if (qualified) {
      c.first_qualified++;row.first_qualified++;
      if(a.status==='named'){
        c.first_named++;row.first_named++;
        if(firstCorrect){c.first_correct++;row.first_correct++;}
        if(a.connection==='offline_bluetooth_connected')c.offline_named_observed++;
        if(a.connection==='online')c.online_named_observed++;
      } else if (a.status==='generic'){c.first_generic++;row.first_generic++;}
      else {c.first_not_visible++;row.first_not_visible++;}
      if(finalLinked){
        c.first_qualified_with_linked_final++;
        if(!firstCorrect&&finalCorrect)c.first_to_final_became_correct++;
        if(firstCorrect&&!finalCorrect)c.first_to_final_lost_correct++;
      }
    } else {
      c.first_excluded++;
      if(!qualifiedContext)excluded.context_unqualified++;
      else if(!qualifiedWindow||a.status==='unobserved')excluded.observation_incomplete++;
      else excluded.first_source_or_link_unknown++;
    }
    if(finalLinked){
      c.final_linked_visible++;
      if(b.status==='named'){c.final_named++;if(finalCorrect)c.final_correct++;}
      else c.final_generic++;
      if(b.source==='external'||b.source==='manual')c.final_external_or_manual++;
      if(b.source==='unknown')c.final_unknown_source++;
    }
    byLabel.set(s.actual_label,row);
  }
  return {format:'STRAP_WAD_FIRST_OBSERVATION_AGGREGATE_CP42',...c,
    excluded_first_reason:excluded,
    first_named_accuracy:rate(c.first_correct,c.first_named),
    first_correct_visible_fraction_of_qualified:rate(c.first_correct,c.first_qualified),
    final_named_agreement:rate(c.final_correct,c.final_named),
    per_reference_label:[...byLabel.values()].sort((a,b)=>a.label.localeCompare(b.label)),
    scope:'Caller declarations not authenticated. First visible labels are not hidden model outputs. Not visible is a publication observation, not proof of model failure. Offline appearance does not establish an exact computation location. Final named agreement includes imported, manual and unknown-source labels; never substitute it for original automatic recognition. No session keys, times, or individual records emitted.'
  };
}

function tests(){
  const assert=require('node:assert/strict');
  const obs=(status,label=null,source='automatic',connection='online',linked=true,window_complete=true)=>
    ({status,label,source,connection,linked,window_complete});
  const s=(key,first,final=first,overrides={})=>({key,actual_label:'cycling',fresh_session:true,
    external_imports_excluded:true,manual_creation_or_edit_excluded:true,first_observation_verified:true,
    first,final,...overrides});
  const test=(sessions)=>evaluate({format:FORMAT,reference_kind:'independent_annotation',sessions});
  const good=obs('named','cycling'), wrong=obs('named','rowing'), generic=obs('generic');
  const missing=obs('not_visible',null,'none','offline_bluetooth_connected',false,true);
  const unknown=obs('named','cycling','unknown');
  const external=obs('named','cycling','external');
  const freshOffline=obs('named','cycling','automatic','offline_bluetooth_connected');
  let n=0;
  let r=test([s('a',good)]);assert.equal(r.first_named_accuracy,1);assert.equal(r.final_named_agreement,1);n++;
  r=test([s('a',generic,external)]);assert.equal(r.first_correct,0);assert.equal(r.first_generic,1);assert.equal(r.final_correct,1);assert.equal(r.first_to_final_became_correct,1);n++;
  r=test([s('a',good,wrong)]);assert.equal(r.first_to_final_lost_correct,1);n++;
  r=test([s('a',unknown)]);assert.equal(r.first_qualified,0);assert.equal(r.final_correct,1);n++;
  r=test([s('a',good,good,{external_imports_excluded:false})]);assert.equal(r.first_qualified,0);n++;
  r=test([s('a',missing,good)]);assert.equal(r.first_not_visible,1);assert.equal(r.first_named_accuracy,null);n++;
  r=test([s('a',{...missing,window_complete:false},good)]);assert.equal(r.first_qualified,0);assert.equal(r.excluded_first_reason.observation_incomplete,1);n++;
  r=test([s('a',freshOffline)]);assert.equal(r.offline_named_observed,1);n++;
  r=test([s('a',{...good,linked:false})]);assert.equal(r.first_qualified,0);assert.equal(r.final_linked_visible,0);n++;
  assert.throws(()=>test([s('a',obs('named','activity'))]));n++;
  assert.throws(()=>test([s('a',good),s('a',good)]));n++;
  r=test([s('private-key',good)]);assert(!JSON.stringify(r).includes('private-key'));n++;
  r=test([]);assert.equal(r.first_named_accuracy,null);assert.equal(r.final_named_agreement,null);n++;
  return n;
}
if(require.main===module){
  if(process.argv[2]==='--self-test') console.log(JSON.stringify({passed:tests()}));
  else {
    const fs=require('node:fs');
    const path=process.argv[2];
    check(path&&process.argv.length===3,'usage: node wad_first_observation_cp42.cjs FILE.json | --self-test');
    check(fs.statSync(path).size<=2*1024*1024,'input exceeds 2 MiB');
    console.log(JSON.stringify(evaluate(JSON.parse(fs.readFileSync(path,'utf8'))),null,2));
  }
}
module.exports={evaluate,tests};
