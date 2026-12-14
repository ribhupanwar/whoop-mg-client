'use strict';
// Read-only, private local vendor-interval coverage census. No classifier or model fitting.
function check(ok,msg){if(!ok)throw Error(msg);}
const DAY=86400, LIMIT=512, MAX_ROWS=2000000;
const int=Number.isSafeInteger;
function csvRows(input){
 check(typeof input==="string"&&input.length<=2*1024*1024,"CSV size limit");
 const s=input.replace(/^\uFEFF/,""),rows=[];let row=[],field="",quoted=false,closed=false;
 function cell(){row.push(field);field="";closed=false;}
 function end(){cell();if(row.some(x=>x!==""))rows.push(row);row=[];}
 for(let i=0;i<s.length;i++){
  const c=s[i];
  if(quoted){if(c==='"'){if(s[i+1]==='"'){field+='"';i++;}else{quoted=false;closed=true;}}else field+=c;continue;}
  if(c===","){cell();continue;}
  if(c==="\r"||c==="\n"){if(c==="\r"&&s[i+1]==="\n")i++;end();continue;}
  check(!closed,"unexpected text after CSV quote");
  if(c==='"'){check(field==="","unexpected quote");quoted=true;}else field+=c;
 }
 check(!quoted,"unterminated CSV quote");
 if(field||row.length||closed)end();
 check(rows.length>0&&rows.length<=LIMIT+1,"CSV row count");
 const header=rows.shift();check(new Set(header).size===header.length,"duplicate CSV headers");
 check(rows.every(r=>r.length===header.length),"ragged CSV");
 return {header,rows};
}
function utcSecond(ts,zone){
 const a=/^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})$/.exec(ts.trim());
 check(a,"unsupported timestamp");
 const [,y,m,d,h,n,s]=a.map(Number);
 check(y>=2000&&y<=2099&&m>=1&&m<=12&&d>=1&&d<=31&&h<24&&n<60&&s<60,"invalid timestamp");
 const wall=Date.UTC(y,m-1,d,h,n,s),v=new Date(wall);
 check(v.getUTCFullYear()===y&&v.getUTCMonth()===m-1&&v.getUTCDate()===d,"invalid calendar day");
 const z=zone.trim().toUpperCase();
 if(z==="UTC"||z==="Z")return wall/1000;
 const k=/^(?:UTC)?([+-])(\d{2}):(\d{2})$/.exec(z);
 check(k&&+k[2]<=14&&+k[3]<60&&(+k[2]<14||+k[3]===0),"explicit numeric timezone required");
 return wall/1000-(k[1]==="-"?-1:1)*(+k[2]*3600 + +k[3]*60);
}
function intervals(text,cols){
 const {header,rows}=csvRows(text);
 const indices=cols.map(x=>header.indexOf(x));check(indices.every(x=>x>=0)&&new Set(indices).size===3,"configured workout columns missing or ambiguous");
 const out=rows.map(r=>{const [a,b,z]=indices.map(i=>r[i]);const start=utcSecond(a,z),end=utcSecond(b,z);check(end>start&&end-start<=DAY,"invalid workout duration");return {start,end};}).sort((a,b)=>a.start-b.start||a.end-b.end);
 check(out.reduce((n,x)=>n+x.end-x.start,0)<=31*DAY,"total workout duration bound");
 // Do not merge overlapping or duplicate vendor rows: disclose and fail closed.
 for(let i=1;i<out.length;i++)check(out[i-1].end<=out[i].start,"overlapping or duplicate vendor intervals");
 return out;
}
function hrStats(rows,iv){
 let count=0,longest=0,run=0,prev=null,invalid=0,last=null;
 for(const r of rows){
  check(int(r.unix)&&r.unix>=iv.start&&r.unix<iv.end&&(last===null||r.unix>last),"unexpected HR row order/range");
  last=r.unix;let h=null;
  try{h=JSON.parse(r.json)?.heartRate;}catch{}
  if(!Number.isFinite(h)||h<35||h>220){invalid++;prev=null;run=0;continue;}
  count++;run=prev!==null&&r.unix===prev+1?run+1:1;longest=Math.max(longest,run);prev=r.unix;
 }
 return {seconds:count,longest,invalid};
}
function view(b){return new DataView(b.buffer,b.byteOffset,b.byteLength);}
function key(r){return r.epoch+":"+r.subsec+":"+r.sequence;}
function equalBody(a,b){return a.length===b.length&&a.every((x,i)=>i===0||x===b[i]);}
function profile(b){
 if(!(b instanceof Uint8Array)||b.length!==1232||![43,47].includes(b[0])||b[1]!==21)return null;
 const d=view(b),u16=i=>d.getUint16(i,true);
 if(u16(16)!==100||u16(622)!==100||u16(11)>=32768)return null;
 if(b[13]!==4||u16(14)!==100||b[18]!==3||b[19]!==0||u16(620)!==100||b[624]!==5||b[625]!==2||b.subarray(626,632).some(x=>x!==0))return null;
 for(const off of [20,220,420,632,832,1032])for(let i=0;i<100;i++){const n=d.getInt16(off+2*i,true);if(n===-32768||n===32767)return null;}
 return {seq:d.getUint32(3,true),epoch:d.getUint32(7,true),sub:d.getUint16(11,true)};
}
function motionStats(rows,conflicts,iv){
 let records=0,live=0,historical=0,eligible=0,duplicate=0,ambiguous=0,rejected=0,longest=0,run=0,windows=0,prev=null,lastEpoch=null,group=[];
 function close(){if(run){longest=Math.max(longest,run);windows+=Math.floor(run/10);}run=0;prev=null;}
 function flush(){
  if(!group.length)return;
  // One complete physical second must have exactly one unique header/body.
  const unique=new Map();let bad=false;
  for(const r of group){
   const k=key(r),old=unique.get(k);
   if(conflicts.has(k)||!(r.payload instanceof Uint8Array)||![43,47].includes(r.payload[0])||r.payload[1]!==21){bad=true;continue;}
   if(old){if(equalBody(old.payload,r.payload))duplicate++;else bad=true;}
   else unique.set(k,r);
  }
  if(bad||unique.size!==1){ambiguous++;close();group=[];return;}
  const r=unique.values().next().value,b=profile(r.payload);
  if(!b||b.seq!==r.sequence||b.epoch!==r.epoch||b.sub!==r.subsec||b.epoch+(b.sub/32768)+1>iv.end){rejected++;close();group=[];return;}
  eligible++;
  if(prev&&b.epoch===prev.epoch+1&&b.sub===prev.sub&&b.seq===((prev.seq+1)>>>0))run++;
  else{close();run=1;}
  prev=b;group=[];
 }
 for(const r of rows){
  check(int(r.epoch)&&r.epoch>=iv.start&&r.epoch<iv.end&&int(r.subsec)&&int(r.sequence)&&r.subsec>=0&&r.subsec<=65535&&r.sequence>=0&&r.sequence<=0xffffffff,"invalid stored motion key");
  check(lastEpoch===null||r.epoch>=lastEpoch,"unexpected motion row order");
  if(lastEpoch!==null&&r.epoch!==lastEpoch)flush();
  lastEpoch=r.epoch;records++;
  if(r.payload?.[0]===43)live++;else if(r.payload?.[0]===47)historical++;
  group.push(r);check(group.length<=128,"too many records per second");
 }
 flush();close();
 return {records,live,historical,eligible,duplicate,ambiguous,rejected,longest,windows};
}
function summary(ivs,hr,sourceRows){
 const h={workouts_with_any:0,workouts_with_at_least_120_seconds:0,workouts_with_full_integer_second_coverage:0,valid_hr_seconds:0,longest_contiguous_hr_seconds:0,invalid_hr_rows:0};
 const duration=ivs.reduce((a,x)=>a+x.end-x.start,0);
 for(const iv of ivs){const r=hrStats(hr(iv),iv);h.workouts_with_any+=+(r.seconds>0);h.workouts_with_at_least_120_seconds+=+(r.seconds>=120);h.workouts_with_full_integer_second_coverage+=+(r.seconds===iv.end-iv.start);h.valid_hr_seconds+=r.seconds;h.longest_contiguous_hr_seconds=Math.max(h.longest_contiguous_hr_seconds,r.longest);h.invalid_hr_rows+=r.invalid;}
 const sources=sourceRows.map((source,i)=>{
  const s={source_ordinal:i+1,stored_rows:0,live_rows:0,historical_rows:0,qualified_blocks:0,equivalent_duplicate_rows:0,ambiguous_seconds:0,rejected_seconds:0,workouts_with_qualified_blocks:0,workouts_with_disjoint_10_block_window:0,disjoint_10_block_windows:0,longest_contiguous_blocks:0};
  for(const iv of ivs){const r=motionStats(source.rows(iv),source.conflicts(iv),iv);s.stored_rows+=r.records;s.live_rows+=r.live;s.historical_rows+=r.historical;s.qualified_blocks+=r.eligible;s.equivalent_duplicate_rows+=r.duplicate;s.ambiguous_seconds+=r.ambiguous;s.rejected_seconds+=r.rejected;s.workouts_with_qualified_blocks+=+(r.eligible>0);s.workouts_with_disjoint_10_block_window+=+(r.windows>0);s.disjoint_10_block_windows+=r.windows;s.longest_contiguous_blocks=Math.max(s.longest_contiguous_blocks,r.longest);}
  return s;
 });
 return {format:"STRAP_WAD_REFERENCE_COVERAGE_V45",vendor_workout_intervals:ivs.length,vendor_interval_seconds:duration,hr_unscoped_availability:h,stored_motion_source_count:sources.length,motion_by_unverified_source_key:sources,scope:"Positive vendor intervals only; no rest annotation, source identity or automatic-vs-manual provenance established. HR table is not source-scoped. Motion keys remain separate, not matched to the vendor device. Strict stored R21 body/profile and continuity are not independent CRC or calibration proof. No predictions, precision, recall or sport accuracy measured. No labels, source IDs or timestamps emitted."};
}
function tests(){
 let n=0;
 const C=["Workout start time","Workout end time","Cycle timezone"];
 const head=C.join(",")+"\r\n",line="2026-12-12 05:30:00,2026-12-12 05:32:00,UTC+05:30";
 check(intervals(head+line,C)[0].start===Date.UTC(2026,11,12)/1000,"UTC normalization");n++;
 check(utcSecond("2026-12-12 00:00:00","UTC-03:30")===Date.UTC(2026,11,12,3,30)/1000,"negative offset");n++;
 check(csvRows('a,b\r\n"x,y","q""r"\r\n').rows[0].join("|")==='x,y|q"r',"quoted CSV");n++;
 for(const f of [()=>utcSecond("2026-02-30 00:00:00","UTC"),()=>utcSecond("2026-12-12 00:00:00",""),()=>intervals(head+line+"\n"+line,C),()=>csvRows("a,a\n1,2"),()=>csvRows('a,b\n"x,2')]){let bad=false;try{f()}catch{bad=true;}check(bad,"invalid input accepted");}n++;
 const iv={start:100,end:120},hr=[{unix:100,json:'{"heartRate":80}'},{unix:101,json:'{"heartRate":0}'},{unix:102,json:'{"heartRate":90}'},{unix:103,json:'{"heartRate":91}'}];
 const h=hrStats(hr,iv);check(h.seconds===3&&h.longest===2&&h.invalid===1,"HR gaps");n++;
 function row(epoch,seq=epoch,sub=0,type=43){const b=new Uint8Array(1232),d=view(b);b[0]=type;b[1]=21;d.setUint32(3,seq,true);d.setUint32(7,epoch,true);d.setUint16(11,sub,true);b[13]=4;d.setUint16(14,100,true);d.setUint16(16,100,true);b[18]=3;d.setUint16(620,100,true);d.setUint16(622,100,true);b[624]=5;b[625]=2;return {epoch,subsec:sub,sequence:seq,payload:b};}
 const rows=Array.from({length:20},(_,i)=>row(100+i));
 let m=motionStats(rows,new Set(),iv);check(m.eligible===20&&m.longest===20&&m.windows===2,"continuous");n++;
 m=motionStats([rows[0],row(100,100,0,47),...rows.slice(1)],new Set(),iv);check(m.eligible===20&&m.duplicate===1&&m.windows===2,"cross-transport duplicate");n++;
 m=motionStats(rows,new Set([key(rows[9])]),iv);check(m.eligible===19&&m.ambiguous===1&&m.longest===10&&m.windows===1,"conflict breaks run");n++;
 const rail=row(109);view(rail.payload).setInt16(20,-32768,true);m=motionStats([...rows.slice(0,9),rail,...rows.slice(10)],new Set(),iv);check(m.rejected===1&&m.windows===1,"rail");n++;
 m=motionStats([...rows.slice(0,19),row(119,119,1)],new Set(),iv);check(m.eligible===19&&m.rejected===1,"partial endpoint");n++;
 m=motionStats([rows[0],row(100,101,1),...rows.slice(1)],new Set(),iv);check(m.ambiguous===1&&m.eligible===19,"multiple physical seconds ambiguous");n++;
 m=motionStats(rows.filter((_,i)=>i!==9),new Set(),iv);check(m.eligible===19&&m.windows===1&&m.longest===10,"gap");n++;
 const s=summary([iv],()=>hr,[{rows:()=>rows,conflicts:()=>new Set()},{rows:()=>[],conflicts:()=>new Set()}]);check(s.stored_motion_source_count===2&&s.motion_by_unverified_source_key[1].qualified_blocks===0&&s.hr_unscoped_availability.valid_hr_seconds===3,"source isolation");n++;
 const wrong=row(100,100,0,99);m=motionStats([rows[0],wrong,...rows.slice(1)],new Set(),iv);check(m.ambiguous===1&&m.eligible===19,"wrong transport cannot be deduped");n++;
 const t=temporalBreakdown({total_rows:9,integer_epoch_rows:9,before_reference_span:2,inside_reference_span:4,after_reference_span:3},1);
 check(t.partition_verified&&t.inside_span_outside_workout_rows===3,"temporal partition");n++;
 const z=temporalBreakdown({total_rows:2,integer_epoch_rows:2,before_reference_span:1,inside_reference_span:0,after_reference_span:1},0);
 check(z.partition_verified&&z.inside_span_outside_workout_rows===0,"no date overlap");n++;
 const u=temporalBreakdown({total_rows:3,integer_epoch_rows:2,before_reference_span:1,inside_reference_span:1,after_reference_span:0},0);
 check(!u.partition_verified&&u.noninteger_epoch_rows===1&&u.inside_span_outside_workout_rows===null,"unqualified epoch guard");n++;
 for(const [v,k] of [[{total_rows:2,integer_epoch_rows:2,before_reference_span:1,inside_reference_span:0,after_reference_span:0},0],[{total_rows:1,integer_epoch_rows:1,before_reference_span:0,inside_reference_span:1,after_reference_span:0},2]]){let failed=false;try{temporalBreakdown(v,k);}catch{failed=true;}check(failed,"inconsistent temporal counts accepted");}n++;
 return n;
}
// Aggregate-only reason for missing interval overlap; no timestamps or source identifiers.
function temporalBreakdown(row,selected){
 const names=["total_rows","integer_epoch_rows","before_reference_span","inside_reference_span","after_reference_span"];
 check(names.every(k=>int(row[k])&&row[k]>=0)&&int(selected)&&selected>=0,"invalid temporal aggregate");
 check(row.integer_epoch_rows<=row.total_rows&&row.before_reference_span+row.inside_reference_span+row.after_reference_span===row.integer_epoch_rows,"inconsistent temporal aggregate");
 const invalid=row.total_rows-row.integer_epoch_rows,qualified=invalid===0;
 check(!qualified||selected<=row.inside_reference_span,"interval rows exceed span rows");
 return {...row,noninteger_epoch_rows:invalid,selected_workout_rows:selected,inside_span_outside_workout_rows:qualified?row.inside_reference_span-selected:null,
   partition_verified:qualified};
}
function runDatabase(db,ivs){
 check(ivs.length>0,"at least one reference workout required");
 db.exec("PRAGMA query_only=ON");
 const tables=new Set(db.prepare("SELECT name FROM sqlite_master WHERE type='table'").all().map(x=>x.name));
 check(tables.has("history_sample")&&tables.has("revision_evidence")&&tables.has("revision_evidence_conflict"),"required archive schema missing; no conflict-safe qualification");
 const keys=db.prepare("SELECT DISTINCT source FROM revision_evidence WHERE revision=21 ORDER BY source").all().map(x=>x.source);
 check(keys.length<=32&&keys.every(x=>typeof x==="string"&&x.length>0),"source count/schema bound");
 const hr=db.prepare("SELECT unix, CAST(payload AS TEXT) AS json FROM history_sample WHERE unix>=? AND unix<? ORDER BY unix");
 const raw=db.prepare("SELECT epoch,subsec,sequence,payload FROM revision_evidence WHERE source=? AND revision=21 AND epoch>=? AND epoch<? ORDER BY epoch,subsec,sequence");
 const bad=db.prepare("SELECT DISTINCT epoch,subsec,sequence FROM revision_evidence_conflict WHERE source=? AND revision=21 AND epoch>=? AND epoch<?");
 let consumed=0;
 function* bounded(iter){for(const x of iter){check(++consumed<=MAX_ROWS,"archive row cap exceeded");yield x;}}
 const report=summary(ivs,iv=>bounded(hr.iterate(iv.start,iv.end)),keys.map(k=>({rows:iv=>bounded(raw.iterate(k,iv.start,iv.end)),conflicts:iv=>new Set([...bounded(bad.iterate(k,iv.start,iv.end))].map(key))})));
 const temporal=db.prepare(`SELECT COUNT(*) AS total_rows,
 COUNT(CASE WHEN typeof(epoch)='integer' THEN 1 END) AS integer_epoch_rows,
 COUNT(CASE WHEN typeof(epoch)='integer' AND epoch<? THEN 1 END) AS before_reference_span,
 COUNT(CASE WHEN typeof(epoch)='integer' AND epoch>=? AND epoch<? THEN 1 END) AS inside_reference_span,
 COUNT(CASE WHEN typeof(epoch)='integer' AND epoch>=? THEN 1 END) AS after_reference_span
 FROM revision_evidence WHERE source=? AND revision=21`);
 const start=ivs[0].start,end=ivs[ivs.length-1].end;
 report.motion_temporal_availability=keys.map((k,i)=>({source_ordinal:i+1,...temporalBreakdown(temporal.get(start,start,end,end,k),report.motion_by_unverified_source_key[i].stored_rows)}));
 report.temporal_scope="Stored R21 row counts relative to earliest and latest vendor workout boundaries. Gaps are unlabeled, not rest. Noninteger epochs invalidate exact partition. No raw timestamps, source IDs, labels or model results emitted.";
 return report;
}
function sqlFixture(DatabaseSync){
 // Separate synthetic fixtures; runDatabase permanently enables query_only
 // on its connection. Never turn that protection off on a real snapshot.
 const schema="CREATE TABLE history_sample(unix INTEGER PRIMARY KEY,payload BLOB NOT NULL);CREATE TABLE revision_evidence(source TEXT,revision INTEGER,epoch INTEGER,subsec INTEGER,sequence INTEGER,payload BLOB);CREATE TABLE revision_evidence_conflict(source TEXT,revision INTEGER,epoch INTEGER,subsec INTEGER,sequence INTEGER)";
 const empty=new DatabaseSync(":memory:");
 try{
 empty.exec(schema);
 empty.prepare("INSERT INTO history_sample VALUES (?,?)").run(100,'{"heartRate":81}');
 const a=runDatabase(empty,[{start:100,end:101}]);
 check(a.hr_unscoped_availability.valid_hr_seconds===1&&a.stored_motion_source_count===0&&a.motion_temporal_availability.length===0,"SQLite fixture");
 check(empty.prepare("PRAGMA query_only").get().query_only===1,"empty fixture read-only guard");
 }finally{empty.close();}
 const populated=new DatabaseSync(":memory:");
 try{
 populated.exec(schema);
 const insert=populated.prepare("INSERT INTO revision_evidence VALUES (?,?,?,?,?,?)");
 for(const epoch of [90,105,115,125,130])insert.run("fixture",21,epoch,0,epoch,new Uint8Array([43,21]));
 insert.run("fixture",20,105,0,105,new Uint8Array([43,20]));
 const b=runDatabase(populated,[{start:100,end:110},{start:120,end:130}]),t=b.motion_temporal_availability[0];
 check(b.stored_motion_source_count===1&&b.motion_by_unverified_source_key[0].stored_rows===2&&t.total_rows===5&&t.before_reference_span===1&&t.inside_reference_span===3&&t.after_reference_span===1&&t.inside_span_outside_workout_rows===1&&t.partition_verified,"SQLite temporal fixture");
 check(populated.prepare("PRAGMA query_only").get().query_only===1,"populated fixture read-only guard");
 let blocked=false;
 try{insert.run("fixture",21,140,0,140,new Uint8Array([43,21]));}catch(e){if(e.code!=="ERR_SQLITE_ERROR"||!/readonly database/i.test(e.message))throw e;blocked=true;}
 check(blocked,"read-only fixture accepted write");
 check(populated.prepare("SELECT COUNT(*) AS n FROM revision_evidence").get().n===6,"fixture rows changed");
 }finally{populated.close();}
}
module.exports={tests,intervals,summary,runDatabase,sqlFixture,temporalBreakdown};
if(require.main===module){
 try{
  const fs=require("node:fs"),{DatabaseSync}=require("node:sqlite"),args=process.argv.slice(2);
  if(args.length===1&&args[0]==="--self-test"){const n=tests();sqlFixture(DatabaseSync);console.log(JSON.stringify({fixture_groups_passed:n,sqlite_fixture:"passed"}));}
  else{
   check(args.length===2||args.length===5,"usage: node wad_reference_coverage_v45.cjs WORKOUTS.csv HISTORY.sqlite [START_COLUMN END_COLUMN TIMEZONE_COLUMN]");
   const [csv,sqlite]=args;const st=fs.statSync(csv);check(st.isFile()&&st.size<=2*1024*1024,"CSV file bound");check(fs.statSync(sqlite).isFile(),"SQLite snapshot required");
   const ivs=intervals(fs.readFileSync(csv,"utf8"),args.length===5?args.slice(2):["Workout start time","Workout end time","Cycle timezone"]);
   const db=new DatabaseSync(sqlite,{readOnly:true});
   try{console.log(JSON.stringify(runDatabase(db,ivs),null,2));}finally{db.close();}
  }
 }catch(e){console.error("Coverage audit failed; no metrics published: "+(e instanceof Error?e.message:"unknown error"));process.exitCode=1;}
}
