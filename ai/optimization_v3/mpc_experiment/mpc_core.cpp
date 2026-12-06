#include <algorithm>
#include <cstdint>

// Offline strategy experiment only. Existing external FSM owns hard safety.
// pred layout: [8sEW,8sNS,16sEW,16sNS,32sEW,32sNS,64sEW,64sNS], Q4.
extern "C" int mpc_choose(int phase,int elapsed,int qe,int qn,const int* pred,
                           int horizon,int eta,std::int64_t* all_costs) {
    int rates[4][2];
    for(int d=0;d<2;++d){
        rates[0][d]=pred[d];
        rates[1][d]=std::max(0,2*pred[2+d]-pred[d]);
        rates[2][d]=std::max(0,2*pred[4+d]-pred[2+d]);
        rates[3][d]=std::max(0,2*pred[6+d]-pred[4+d]);
    }
    std::int64_t best=INT64_MAX;int best_length=15;
    for(int candidate=0;candidate<16;++candidate){
        const int length=15+2*candidate;
        int p=phase,stage=0,remaining=std::max(1,length-elapsed);
        int ew=qe*16,ns=qn*16;
        std::int64_t cost=0;
        for(int t=0;t<horizon;++t){
            const int bucket=t<8?0:(t<16?1:(t<32?2:3));
            ew=std::max(0,ew+rates[bucket][0]-((stage==0&&p<2)?32:0));
            ns=std::max(0,ns+rates[bucket][1]-((stage==0&&p>=2)?32:0));
            cost+=ew+ns;
            if(--remaining==0){
                if(stage==0){stage=1;remaining=3;}
                else if(stage==1){stage=2;remaining=1;}
                else {stage=0;p=(p+1)&3;remaining=15;}
            }
        }
        cost+=static_cast<std::int64_t>(eta)*std::max(ew,ns);
        if(all_costs)all_costs[candidate]=cost;
        // Strict comparison deliberately retains the shorter absolute budget.
        if(cost<best){best=cost;best_length=length;}
    }
    return best_length;
}
