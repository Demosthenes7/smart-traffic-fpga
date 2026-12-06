"""Integer causal gate reference API; no training, GPU or future inputs.

This is a research reference, not a declaration that a tree was deployed.
The caller supplies the current raw neural output buses and readiness.
"""
from __future__ import annotations
from pathlib import Path
import json
import numpy as np
import train_gate as g

class GateStream:
    def __init__(self,tree_path:Path|str,startup='warm8',without_nn=False):
        self.export=json.loads(Path(tree_path).read_text(encoding='utf-8'))
        self.tree=self.export['tree'];self.startup=startup;self.without_nn=without_nn
        if startup not in ('common128','warm8'):raise ValueError('Unknown startup')
        self.reset()

    def reset(self):
        self.history=[];self.current=np.zeros(2,dtype=np.int64);self.ma8=np.zeros(2,dtype=np.int64)
        self.packet=np.zeros(32,dtype=np.int64);self.ready=False;self.neural_ready=False

    def observe(self,flow_ew:int,flow_ns:int,neural_q4,neural_ready:bool):
        raw_flow=np.asarray([flow_ew,flow_ns])
        if not np.isfinite(raw_flow).all() or np.any(raw_flow!=np.floor(raw_flow)):raise ValueError('Expected integer arrivals')
        flow=raw_flow.astype(np.int64)
        neural=np.asarray(neural_q4)
        if neural.shape!=(2,4) or np.any(neural<0) or np.any(neural>255) or np.any(neural!=np.floor(neural)):
            raise ValueError('Expected two-direction four-head uint8 Q4 neural values')
        if np.any(flow<0) or np.any(flow>255):raise ValueError('Expected uint8 arrivals')
        extra=np.zeros(8,dtype=np.int64)
        if np.any(flow>15):self.history=[]
        else:
            self.history.append(flow.copy());self.history=self.history[-128:]
            values=np.asarray(self.history,dtype=np.int64)
            self.current=flow*16;self.ma8=values[-8:].sum(0)*2
            for i,width in enumerate((16,32,64,128)):
                window=values[-width:];extra[2*i:2*i+2]=(window.sum(0)*16+len(window)//2)//len(window)
        self.packet=np.r_[np.tile(self.current,4),np.tile(self.ma8,4),neural.T.reshape(8),extra].astype(np.int64)
        self.neural_ready=bool(neural_ready) and len(self.history)>=128
        self.ready=len(self.history)>=8 if self.startup=='warm8' else self.neural_ready
        if self.without_nn:self.ready=len(self.history)>=8 if self.startup=='warm8' else len(self.history)>=128
        return {'control_ready':self.ready,'neural_ready':self.neural_ready,'packet':self.packet.copy()}

    def choose(self,phase:int,elapsed:int,queue_ew:int,queue_ns:int):
        if not self.ready:return {'expert':None,'forecast_ew':None,'forecast_ns':None,'ready':False}
        if self.startup=='warm8' and not self.neural_ready and not self.without_nn:expert=1
        else:
            x=g.ref.events.BudgetContext(1,int(phase),True,(int(queue_ew),int(queue_ns)),(0,0),tuple(self.packet),True,int(elapsed),0)
            expert=g.choose_tree(self.tree,g.features(x))
        if self.without_nn and expert==2:raise AssertionError('No-NN tree selected the neural expert')
        selected=self.packet[8*expert:8*(expert+1)].reshape(4,2)
        return {'expert':expert,'forecast_ew':selected[:,0].copy(),'forecast_ns':selected[:,1].copy(),'ready':True}

def parity_check():
    """New streaming implementation versus the existing batch protocol."""
    rng=np.random.default_rng(6208003);rows=np.zeros((900,4),dtype=np.int64)
    rows[:,:2]=rng.integers(0,4,(900,2));rows[[20,330],0]=16
    nn=rng.integers(0,256,(900,2,4),dtype=np.int64)
    expected,ready=g.make_packets(rows,nn)
    path=g.HERE/'results/v4_asym15/three_d4_l64.json';stream=GateStream(path)
    for i,row in enumerate(rows):
        result=stream.observe(*row[:2],nn[i],bool(ready['common'][i]))
        assert np.array_equal(result['packet'],expected[i]),f'Packet mismatch at{i}'
        assert result['control_ready']==bool(ready['native_ma8'][i])
        assert result['neural_ready']==bool(ready['common'][i])
        chosen=stream.choose(i%4,i%44,int(i%256),int((i*3)%256))
        if chosen['ready']:
            x=g.ref.events.BudgetContext(1,i%4,True,(i%256,(i*3)%256),(0,0),tuple(expected[i]),True,i%44,0)
            expert=g.choose_tree(stream.tree,g.features(x)) if ready['common'][i] else 1
            assert chosen['expert']==expert
    return {'passed':True,'samples':900,'packet_integer_comparisons':900*32,'reset_events':2,'protocol':'batch versus causal streaming; raw neural buses are caller inputs'}

if __name__=='__main__':
    result=parity_check()
    (g.HERE/'results/stream_gate_verification.json').write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(result))
