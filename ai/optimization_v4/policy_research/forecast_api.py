"""Causal fixed-rule forecast publication for the V4 validation winner.

One call represents a valid statistics frame AFTER that frame's neural
inference, if any, has finished. No future observation is accepted. Hardware
may publish MA8 early during frames8..127; it must wait for the actual neural
valid pulse from frame128 onward. A lost/overrun publication grants no budget.
"""
from collections import deque


class CausalForecastPublisher:
    def __init__(self, neural_history=128, warmup=8, weights=(4,0,0)):
        if neural_history<8 or warmup not in (8,neural_history):raise ValueError('Unsupported qualification')
        if len(weights)!=3 or sum(weights)!=4 or min(weights)<0:raise ValueError('Q2 expert weights must sum to4')
        self.neural_history=int(neural_history);self.warmup=int(warmup);self.weights=tuple(weights)
        self.reset()

    def reset(self):
        self.count=0;self.history=deque(maxlen=8);self.last=[0]*8;self.last_source=-1

    def step(self, flow_ew, flow_ns, neural_q4, neural_ready, overrun=False):
        flow=(int(flow_ew),int(flow_ns))
        if min(flow)<0 or max(flow)>255:raise ValueError('Flow must be unsigned8bit')
        valid=(max(flow)<=15 and not overrun)
        if not valid:
            self.count=0;self.history.clear()
            return self._out(False,False)
        self.count=min(self.count+1,self.neural_history)
        self.history.append(flow)
        if self.count<self.warmup:return self._out(False,False)
        mean=[sum(v[d] for v in self.history)*2 for d in (0,1)]
        current=[v*16 for v in flow]
        if self.count<self.neural_history:
            self.last=mean*4;self.last_source=2
            return self._out(True,False)
        if not neural_ready:return self._out(False,False)
        nn=[int(v) for v in neural_q4]
        if len(nn)!=8 or min(nn)<0 or max(nn)>255:raise ValueError('Expected8 head-major Q4 neural outputs')
        self.last=[min(255,max(0,(self.weights[0]*nn[i]+self.weights[1]*current[i%2]+self.weights[2]*mean[i%2]+2)//4)) for i in range(8)]
        self.last_source=0 if self.weights==(4,0,0) else 3
        return self._out(True,True)

    def _out(self,ready,neural):
        return {'forecast_q4':list(self.last),'control_ready':bool(ready),'neural_ready':bool(neural),
          'source':self.last_source,'valid_samples':self.count}


def causal_simple_stream(flows, kind):
    """Natural1 current or natural8 MA8, both cleared by either flow>15."""
    if kind not in ('current','ma8'):raise ValueError(kind)
    history=deque(maxlen=8);count=0;last=[0]*8;forecasts=[];ready=[]
    for ew,ns in flows:
        pair=(int(ew),int(ns))
        if max(pair)>15:
            history.clear();count=0;forecasts.append(list(last));ready.append(False);continue
        history.append(pair);count+=1
        values=[x*16 for x in pair] if kind=='current' else [sum(x[d] for x in history)*2 for d in (0,1)]
        last=values*4;forecasts.append(list(last));ready.append(count>=(1 if kind=='current' else 8))
    return forecasts,ready


def protocol_self_check():
    # Future suffix mutations cannot change a published prefix.
    def series(last):
        p=CausalForecastPublisher();out=[]
        for i in range(220):out.append(p.step(1 if i<150 else last,0,[16,0]*4,i>=127))
        return out
    assert series(0)[:150]==series(15)[:150]
    p=CausalForecastPublisher()
    a=[p.step(1,0,[16,0]*4,i>=127) for i in range(130)]
    assert not any(v['control_ready'] for v in a[:7])
    assert all(v['control_ready'] and not v['neural_ready'] and v['source']==2 for v in a[7:127])
    assert a[127]['neural_ready'] and a[127]['source']==0
    assert not p.step(1,0,[16,0]*4,False)['control_ready']
    assert not p.step(16,0,[16,0]*4,False)['control_ready']
    assert p.count==0
    b=[p.step(1,0,[16,0]*4,i>=127) for i in range(130)]
    assert not any(v['control_ready'] for v in b[:7]) and b[7]['source']==2 and b[127]['source']==0
    assert not p.step(1,0,[16,0]*4,False,overrun=True)['control_ready'] and p.count==0
    return {'passed':True,'named_scenarios':7,'neural_history':128,'ma8_warmup':8,
      'future_prefix_unchanged':True,'both_histories_cleared_on_either_ood_or_overrun':True}
