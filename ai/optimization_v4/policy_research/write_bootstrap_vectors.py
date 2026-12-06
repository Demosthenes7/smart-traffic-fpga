"""Deterministic frame vectors from the independent Python stream API."""
from pathlib import Path
import json,random
from forecast_api import CausalForecastPublisher
HERE=Path(__file__).resolve().parent;PROJECT=HERE.parents[2]

def main():
    rng=random.Random(20261206941);publisher=CausalForecastPublisher();rows=[];neural=warm=invalid=0
    for i in range(1024):
        ew,ns=rng.randrange(16),rng.randrange(16);overrun=0
        if i>=200:
            if i%197==0:ew=16
            elif i%223==0:ns=255
            elif i%251==0:overrun=1
        nr=int(max(ew,ns)<=15 and not overrun and publisher.count+1>=128)
        q=[rng.randrange(256) for _ in range(8)]
        value=publisher.step(ew,ns,q,bool(nr),bool(overrun))
        pack=lambda values,d:sum(int(values[2*h+d])<<(8*h) for h in range(4))
        source=value['source'] if value['source']>=0 else 3
        rows.append([ew,ns,overrun,nr,pack(q,0),pack(q,1),value['valid_samples'],int(value['control_ready']),source,
          pack(value['forecast_q4'],0),pack(value['forecast_q4'],1)])
        neural+=int(value['neural_ready']);warm+=int(value['control_ready'] and not value['neural_ready']);invalid+=int(max(ew,ns)>15 or overrun)
    dest=PROJECT/'ai/data/bootstrap_v4_vectors.txt'
    dest.write_text(''.join(' '.join(map(str,row))+'\n' for row in rows),encoding='ascii')
    manifest={'generator':'write_bootstrap_vectors.py','reference':'forecast_api.py:CausalForecastPublisher',
      'seed':20261206941,'frames':len(rows),'neural_frames':neural,'warm_ma8_frames':warm,'invalid_frames':invalid,
      'columns':['flow_ew','flow_ns','neural_busy_at_stats','actual_neural_publication','neural_ew_packed','neural_ns_packed',
                 'expected_valid_samples','expected_ready','expected_source','expected_ew_packed','expected_ns_packed']}
    (HERE/'bootstrap_vectors_manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps(manifest))

if __name__=='__main__':main()
