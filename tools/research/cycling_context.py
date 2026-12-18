"""Local shadow cycling evidence. No BLE operations, SDK calls, GPS reads, or writes."""
from dataclasses import dataclass
import struct

@dataclass(frozen=True)
class Crank:
    revolutions: int
    event_tick: int

def decode_csc(payload: bytes):
    """Bluetooth SIG CSCS 1.0.1 measurement value; wheel-only yields no cadence."""
    if not payload or payload[0] not in (1,2,3):
        raise ValueError('invalid CSC flags')
    wheel=bool(payload[0]&1); crank=bool(payload[0]&2)
    offset=1+6*wheel
    if len(payload)!=offset+4*crank:
        raise ValueError('invalid CSC width')
    return Crank(*struct.unpack_from('<HH',payload,offset)) if crank else None

@dataclass(frozen=True)
class Cadence:
    source: str
    start: int
    end: int
    rpm: float

class CrankEvidence:
    """One user-selected sensor and clock. Call reset() on reconnect or disconnect.

    Receipt times are only a conservative freshness/overlap gate. RPM uses
    sensor ticks, and change in a wheel counter never counts as pedalling.
    """
    def __init__(self, selected_source: str):
        if not selected_source:raise ValueError('missing consented sensor identity')
        self.source=selected_source
        self.reset()

    def reset(self):
        self.prev=None
        self.latest_receipt=None

    def feed(self, source: str, received_ms: int, payload: bytes):
        if source!=self.source:return None
        if type(received_ms) is not int or received_ms<0:
            raise ValueError('requires monotonic integer capture time')
        if self.latest_receipt is not None and received_ms<=self.latest_receipt:
            self.prev=None
            return None
        self.latest_receipt=received_ms
        try:c=decode_csc(payload)
        except ValueError:
            self.prev=None
            return None
        if c is None:
            self.prev=None
            return None
        last=self.prev
        # A coasting/repeated counter must not move the earlier crank event
        # anchor forward (or manufacture active seconds).
        if last and last[1]==c:return None
        self.prev=(received_ms,c)
        if last is None:return None
        t,p=last
        elapsed=received_ms-t
        ticks=(c.event_tick-p.event_tick)&0xffff
        revs=(c.revolutions-p.revolutions)&0xffff
        if not (0<elapsed<=5000 and 0<ticks<=5120 and revs>0):
            return None
        if abs(elapsed-ticks*1000/1024)>1500:
            return None
        rpm=60*1024*revs/ticks
        # Prototype plausibility guard, not a calibrated field threshold.
        if not 10<=rpm<=220:return None
        return Cadence(source,t,received_ms,rpm)

@dataclass(frozen=True)
class ExternalRide:
    source: str
    external_id: str
    activity: str
    start: int
    end: int
    from_strap: bool=False

def cycling_shadow(*, proposed, start, end, now, worn, clock_verified,
                   manual_label=False, cadence=(), allowed_cadence_source=None,
                   watch_ride=None, allowed_watch_source=None,
                   gps_speed_kph=None):
    """Do not activate or replace user labels. GPS speed is deliberately not a vote."""
    def nobody(reason):
        return {'would_support_cycling':False,'reason':reason,'diagnostic_only':True}
    if manual_label or proposed not in ('workout','cycling','indoor_cycling','outdoor_cycling'):
        return nobody('preserve_existing_label')
    if (not worn or not clock_verified or any(type(x) is not int for x in (start,end,now))
            or not 0<=start<end<=now):
        return nobody('unverified_window')
    if (allowed_watch_source and watch_ride is not None and watch_ride.source==allowed_watch_source
            and bool(watch_ride.external_id) and not watch_ride.from_strap
            and watch_ride.activity=='cycling' and 0<=watch_ride.start<=start<end<=watch_ride.end<=now):
        return {'would_support_cycling':True,'reason':'separately_recorded_watch_workout','diagnostic_only':True}
    intervals=sorted({(c.start,c.end) for c in cadence
                      if allowed_cadence_source and c.source==allowed_cadence_source
                      and start<=c.start<c.end<=end and 0<c.end-c.start<=5000 and 10<=c.rpm<=220})
    distinct=0;covered=0;last=-1
    for a,b in intervals:
        if a<last:continue
        distinct+=1;covered+=b-a;last=b
    # Minimum evidence for this shadow prototype, not an activity release rule.
    if distinct>=2 and covered>=8000:
        return {'would_support_cycling':True,'reason':'aligned_pedal_revolutions','diagnostic_only':True}
    return nobody('insufficient_independent_context')
