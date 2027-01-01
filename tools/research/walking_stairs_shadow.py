"""Read-only walking/stairs research; no app caller or label publication."""
import math
import struct
import numpy as np

from tools.research.wad_raw_overlap_v51 import qualify
from whoop.records import decode_v21

DSADS_SHA256 = "f42ad7744ecf14151c9fa3a86dfb5b24de9d7cb7ffe956ef5de242983459c77e"

def shape(x):
    a=x[:,:3];g=x[:,3:];dc=a.mean(0)
    a=a-dc;g=g-g.mean(0)
    e=np.mean(np.sum(a*a,axis=1));eps=1e-12
    feats=[e/max(e+dc@dc,eps)]
    if np.linalg.norm(dc)>eps:
        v=a@(dc/np.linalg.norm(dc))
        feats.extend([float(np.mean(v*v))/max(e,eps),float(np.mean(v**3))/max(float(np.mean(v*v))**1.5,eps)])
        for lag in (5,9,13,19,25,35):
            feats.append(float(np.mean(v[lag:]*v[:-lag]))/max(float(np.mean(v*v)),eps))
    else: feats.extend([0.]*8)
    for u in (a,g):
        power=np.abs(np.fft.rfft(u,axis=0))**2
        s=power.sum(1);hz=np.fft.rfftfreq(len(u),.04)
        for lo,hi in ((.15,.50),(.50,.9),(.9,1.35),(1.35,1.65),(1.65,2.05),(2.05,2.55),(2.55,3.25),(3.25,4.25),(4.25,6.5)):
            feats.append(s[(hz>=lo)&(hz<hi)].sum()/max(s.sum(),eps))
        args=s.copy();args[(hz<.5)|(hz>4)]=0;feats.append(float(hz[np.argmax(args)]))
        sv=np.linalg.svd(u,compute_uv=False)**2
        feats.extend((sv[:2]/max(sv.sum(),eps)).tolist())
    return feats
def qualified_runs(frames, limit=30000):
    by_tick={}
    for i,b in enumerate(frames):
        if i>=limit: raise ValueError("bounded capture")
        if len(b)!=1232 or b[:2] not in (b'\x2b\x15',b'\x2f\x15'):continue
        seq,sec,sub=struct.unpack_from('<IIH',b,3)
        if sub>=32768:continue
        key=sec*32768+sub
        by_tick.setdefault(key,{})[b[1:]]=(seq,b)
    out=[]; prev=None; buf=[]; start=None
    for key, candidates in sorted(by_tick.items()):
        choice=next(iter(candidates.values())) if len(candidates)==1 else None
        if choice is None or not qualify(choice[1]):
            if buf:out.append((start,tuple(buf)));buf=[]
            prev=None
            continue
        seq,b=choice
        if prev!=(key-32768,(seq-1)&0xffffffff):
            if buf:out.append((start,tuple(buf)));buf=[]
            start=key
        buf.append(b);prev=(key,seq)
    if buf:out.append((start,tuple(buf)))
    return out

def parse_model(data):
    if (data.get('schema')!='strap-research-walking-veto-v1'
            or data.get('validated_for_production') is not False
            or data.get('source_archive_sha256')!=DSADS_SHA256):
        raise ValueError('not the published research model domain')
    c,scale,w=(np.asarray(data[k],float) for k in ('center','scale','weights'))
    if any(a.shape!=(33,) or not np.isfinite(a).all() for a in (c,scale,w)) or np.any(scale<=0):
        raise ValueError('invalid weights')
    cutoff=float(data['cutoff']);bias=float(data['bias'])
    if not math.isfinite(bias) or not 0<cutoff<1:
        raise ValueError('invalid thresholds')
    return c,scale,w,bias,cutoff

def probability(data, axis):
    c,s,w,b,_=parse_model(data)
    z=(np.asarray(shape(axis))-c)/s
    logit=float(z@w+b)
    return 1/(1+math.exp(-max(-700,min(700,logit))))

def shadow(proposed_kind, qualified_inner_frames, model, *, crc_provenance=False):
    """Caller attests input frames were wire-CRC checked. Never writes activities."""
    if proposed_kind!='walking':return []
    if not crc_provenance:return []
    _,_,_,_,cutoff=parse_model(model)
    result=[]
    for run in qualified_runs(qualified_inner_frames):
        for i in range(0,len(run[1])-9,10):
            decoded=[decode_v21(v) for v in run[1][i:i+10]]
            accel=[a for row in decoded for a in row.accel_g]
            gyro=[a for row in decoded for a in row.gyro_dps]
            if len(accel)!=1000 or len(gyro)!=1000:continue
            axes=np.hstack([accel,gyro]).reshape(250,4,6).mean(1)
            p=probability(model, axes)
            result.append({'clock_q15':run[0]+i*32768, 'would_withhold_walking_label':p<cutoff,
                           'diagnostic_only':True})
    return result
