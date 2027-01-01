"use strict";
// Independent research only. No live caller, classifier, CRC parsing, or persistence.
function norm(v){return Math.hypot(...v);}

function dot(a,b){return a.reduce((s,x,i)=>s+x*b[i],0);}

function cross(a,b){return [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];}

function unit(v){const n=norm(v);if(!Number.isFinite(n)||n<1e-12)throw Error("invalid gravity");return v.map(x=>x/n);}

function mean(a){return a.reduce((s,x)=>s+x,0)/a.length;}

function rms(a){return Math.sqrt(mean(a.map(x=>x*x)));}

function readBlock(record,source,clock){
  // Caller must establish envelope CRC and source/clock identity.
  if(!record||record.crcVerified!==true||record.source!==source||record.clock!==clock)return null;
  const b=record.bytes;if(!(b instanceof Uint8Array)||b.length!==1232||b[0]!==0x2b||b[1]!==0x15)return null;
  const d=new DataView(b.buffer,b.byteOffset,b.byteLength);
  const u16=o=>d.getUint16(o,true),u32=o=>d.getUint32(o,true);
  if(u16(11)>=32768||b[13]!==4||u16(14)!==100||u16(16)!==100||u16(18)!==3||
      u16(620)!==100||u16(622)!==100||b[624]!==5||b[625]!==2||b.subarray(626,632).some(x=>x!==0))return null;
  const samples=[];for(let i=0;i<100;i++){
    const raw=[20,220,420,632,832,1032].map(o=>d.getInt16(o+2*i,true));
    if(raw.some(x=>x===32767||x===-32768))return null;
    samples.push({a:raw.slice(0,3).map(x=>x/4096),w:raw.slice(3).map(x=>x*2000/32768)});
  }
  return {index:u32(3),tick:u32(7)*32768+u16(11),samples};
}

function gravityStep(g,a,w){
  // Body-frame gravity prediction, nominal 100 Hz, gyro in degrees/s.
  const speed=norm(w);let predicted=g;
  if(speed>1e-12){
    const axis=w.map(x=>x/speed),theta=speed*Math.PI/180/100;
    const c=Math.cos(theta),s=Math.sin(theta),p=dot(axis,g),v=cross(axis,g);
    predicted=unit(g.map((x,i)=>c*x-s*v[i]+(1-c)*p*axis[i]));
  }
  // Independent experimental correction gate, not a recovered WHOOP coefficient.
  const magnitude=norm(a);let corrected=false;
  if(magnitude>=0.95&&magnitude<=1.05&&speed<=20){
    const measured=unit(a);
    if(dot(predicted,measured)>=Math.cos(Math.PI/6)){
      predicted=unit(predicted.map((x,i)=>0.98*x+0.02*measured[i]));corrected=true;
    }
  }
  return {g:predicted,corrected};
}

function pearson(x,y){
  const mx=mean(x),my=mean(y);const a=x.map(v=>v-mx),b=y.map(v=>v-my);
  const den=Math.sqrt(dot(a,a)*dot(b,b));if(den<=1e-12)return null;
  return Math.max(-1,Math.min(1,dot(a,b)/den));
}

function heartContext(start,source,clock,summaries,energy){
  const end=start+10*32768,found=new Map(),conflicts=new Set();
  for(const r of summaries){
    if(!r||r.source!==source||r.clock!==clock||r.sourceQualified!==true||
       !Number.isSafeInteger(r.tick)||r.tick<start||r.tick>=end||(r.tick-start)%32768!==0||
       !Number.isSafeInteger(r.availableTick)||r.availableTick<r.tick||r.availableTick>end)continue;
    const prior=found.get(r.tick);
    if(prior&&(prior.hr!==r.hr||prior.hrQualified!==r.hrQualified))conflicts.add(r.tick);
    else if(!prior)found.set(r.tick,r);
  }
  const hr=[];
  for(let i=0;i<10;i++){
    const t=start+i*32768,r=found.get(t);
    if(!conflicts.has(t)&&r&&r.hrQualified===true&&Number.isFinite(r.hr)&&r.hr>=35&&r.hr<=220)hr.push(r.hr);
  }
  return {matched:hr.length,conflicts:conflicts.size,
          meanHR:hr.length===10?mean(hr):null,deltaHR:hr.length===10?hr[9]-hr[0]:null,
          motionHRCorrelation:hr.length===10?pearson(energy,hr):null};
}

function describeWindow(records,options={}){
  const {source,clock,summaries=[]}=options;
  if(typeof source!=="string"||!source.trim()||typeof clock!=="string"||!clock.trim()||!Array.isArray(summaries))throw Error("explicit source, clock and summary array required");
  const reject=reason=>({qualified:false,reason,label:null,workoutsPersisted:0});
  // One qualified stationary initialization second, then ten seconds of data.
  if(!Array.isArray(records)||records.length!==11)return reject("window_length");
  const blocks=records.map(r=>readBlock(r,source,clock));
  if(blocks.some(b=>!b))return reject("block_integrity_or_identity");
  for(let i=1;i<blocks.length;i++){
    if(blocks[i].index!==(blocks[i-1].index+1)%4294967296||blocks[i].tick!==blocks[i-1].tick+32768)
      return reject("acquisition_gap");
  }
  const warm=blocks[0].samples;
  if(warm.some(({a,w})=>Math.abs(norm(a)-1)>0.05||norm(w)>5))return reject("stationary_initialization");
  let g=unit([0,1,2].map(j=>mean(warm.map(s=>s.a[j]))));
  if(warm.some(({a})=>dot(unit(a),g)<0.995))return reject("stationary_initialization");
  let corrections=0;const rows=[];
  for(const block of blocks.slice(1))for(const {a,w} of block.samples){
    const step=gravityStep(g,a,w);g=step.g;corrections+=Number(step.corrected);
    const linear=a.map((v,i)=>v-g[i]),av=dot(linear,g),wv=dot(w,g);
    const ah=norm(linear.map((v,i)=>v-av*g[i])),wh=norm(w.map((v,i)=>v-wv*g[i]));
    rows.push({av,ah,wv,wh});
  }
  // Fixed ordered two-second bins; not cycle alignment or a repetition count.
  const features=[];
  for(let i=0;i<5;i++){
    const r=rows.slice(i*200,(i+1)*200),col=k=>r.map(x=>x[k]);
    const v=col("av"),h=col("ah"),z=col("wv"),p=col("wh");
    features.push(mean(v),rms(v),rms(h),mean(z),
      mean(z.map(Math.abs))*2,mean(p)*2,mean(z.map((x,j)=>Math.hypot(x,p[j])))*2);
  }
  const energy=Array.from({length:10},(_,i)=>rms(rows.slice(i*100,(i+1)*100).map(r=>Math.hypot(r.av,r.ah))));
  if(!features.every(Number.isFinite)||!energy.every(Number.isFinite))return reject("nonfinite_descriptor");
  return {qualified:true,domain:"strap-r21-gravity-ordered-100hz-v134",features,
          correctionSteps:corrections,heart:heartContext(blocks[1].tick,source,clock,summaries,energy),
          label:null,naming:"unvalidated_model_abstained",workoutsPersisted:0};
}

function fixture(options={}){
  const {rotate=false,stationary=false,reverse=false,wrap=false}=options;
  const epoch=1800000000,records=[];
  for(let block=0;block<11;block++){
    const b=new Uint8Array(1232),d=new DataView(b.buffer);
    b[0]=0x2b;b[1]=0x15;d.setUint32(3,(wrap?4294967290+block:block)>>>0,true);
    d.setUint32(7,epoch+block,true);d.setUint16(11,123,true);
    b[13]=4;d.setUint16(14,100,true);d.setUint16(16,100,true);d.setUint16(18,3,true);
    d.setUint16(620,100,true);d.setUint16(622,100,true);b[624]=5;b[625]=2;
    for(let j=0;j<100;j++){
      const n=block===0||stationary?0:reverse?11-block:block;
      const f=Math.sin(j*Math.PI/50),a=[Math.round(140*n*f),Math.round(70*n*f),4096+120*n];
      const w=[Math.round(30*n*f),Math.round(20*n*f),Math.round(50*n*f)];
      const turn=v=>rotate?[v[2],v[0],v[1]]:v;
      [...turn(a),...turn(w)].forEach((v,k)=>d.setInt16([20,220,420,632,832,1032][k]+2*j,v,true));
    }
    records.push({source:"fixture",clock:"q15",crcVerified:true,bytes:b});
  }
  const start=(epoch+1)*32768+123;
  const summaries=Array.from({length:10},(_,i)=>({source:"fixture",clock:"q15",sourceQualified:true,hrQualified:true,tick:start+i*32768,availableTick:start+(i+1)*32768,hr:80+i}));
  return {records,summaries};
}

function selftest(){
  let passed=0;
  const check=(v,name)=>{if(!v)throw Error("failed: "+name);passed++;};
  const run=(f,extra={})=>describeWindow(f.records,{source:"fixture",clock:"q15",summaries:f.summaries,...extra});
  const near=(a,b)=>a.length===b.length&&a.every((v,i)=>Math.abs(v-b[i])<1e-9);
  const f=fixture(),v=run(f);
  check(v.qualified&&v.features.length===35&&v.features.every(Number.isFinite),"35 finite native features");
  check(v.heart.matched===10&&v.heart.meanHR===84.5&&v.heart.deltaHR===9&&v.heart.motionHRCorrelation>0.9,"exact HR correlation");
  check(v.label===null&&v.workoutsPersisted===0,"no model abstains");
  check(near(v.features,run(fixture({rotate:true})).features),"proper axis rotation invariance");
  check(!near(v.features,run(fixture({reverse:true})).features),"ordered phases distinguish reversed envelopes");
  const st=run(fixture({stationary:true}));
  check(st.qualified&&st.features.every(x=>Math.abs(x)<1e-10)&&st.heart.motionHRCorrelation===null,"constant motion has no correlation");
  check(run(fixture({wrap:true})).qualified,"record counter wrap");
  check(!run({...f,records:f.records.slice(1)}).qualified,"missing warm-up");
  let x=fixture();x.records[4].crcVerified=false;check(!run(x).qualified,"CRC assertion missing");
  x=fixture();x.records[4].source="other";check(!run(x).qualified,"mixed source");
  x=fixture();new DataView(x.records[5].bytes.buffer).setUint16(11,124,true);check(run(x).reason==="acquisition_gap","subsecond discontinuity");
  x=fixture();new DataView(x.records[5].bytes.buffer).setUint32(3,15,true);check(run(x).reason==="acquisition_gap","counter gap");
  x=fixture();new DataView(x.records[5].bytes.buffer).setUint16(622,99,true);check(!run(x).qualified,"partial gyro block");
  x=fixture();new DataView(x.records[5].bytes.buffer).setInt16(20,32767,true);check(!run(x).qualified,"saturation");
  x=fixture();new DataView(x.records[0].bytes.buffer).setInt16(420,8192,true);check(run(x).reason==="stationary_initialization","moving warm-up");
  check(run(f,{summaries:f.summaries.slice(1)}).heart.motionHRCorrelation===null,"missing summary");
  const c=run(f,{summaries:[...f.summaries,{...f.summaries[0],hr:99}]}).heart;
  check(c.conflicts===1&&c.matched===9&&c.motionHRCorrelation===null,"conflicting summary");
  check(run(f,{summaries:[...f.summaries,{...f.summaries[0]}]}).heart.matched===10,"identical duplicate");
  check(run(f,{summaries:f.summaries.map(r=>({...r,clock:"unverified"}))}).heart.matched===0,"wrong HR clock");
  check(run(f,{summaries:f.summaries.map(r=>({...r,availableTick:r.availableTick+10*32768}))}).heart.matched===0,"future HR unavailable");
  check(run(f,{summaries:f.summaries.map(r=>({...r,hr:90}))}).heart.motionHRCorrelation===null,"constant HR undefined");
  let g=[0,0,1];for(let i=0;i<100;i++)g=gravityStep(g,[0,0,2],[90,0,0]).g;
  check(Math.abs(g[1]-1)<1e-9&&Math.abs(g[2])<1e-9,"gyro rotation sign convention");
  return passed;
}

module.exports={describeWindow,selftest};
if(require.main===module) console.log(JSON.stringify({syntheticSelfTests:selftest()}));
