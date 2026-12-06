#include <algorithm>
#include <cstdint>
#include <vector>

// Scores are Q4 forecast absolute errors with4 extra fractional bits.
// Layout experts/scores[t,expert,head,direction], heads8/16/32/64.
// At time t only the forecast issued at t-h is scored against arrivals
// t-h+1..t. Warm/invalid qualification resets online calibration state.
static int downshift(int value,int shift){
    return value>=0?(value>>shift):-(((-value)+(1<<shift)-1)>>shift);
}
extern "C" void causal_errors(int count,const int* flows,const std::uint8_t* experts,
                               const std::uint8_t* ready,int shift,
                               std::uint16_t* scores,std::int16_t* biases){
    const int horizons[4]={8,16,32,64};
    std::vector<int> sums((count+1)*2,0);
    for(int t=0;t<count;++t)for(int d=0;d<2;++d)sums[(t+1)*2+d]=sums[t*2+d]+flows[t*2+d];
    int state[24]={0},bias[8]={0},qualified_run=0;
    for(int t=0;t<count;++t){
        if(!ready[t]){std::fill(state,state+24,0);std::fill(bias,bias+8,0);qualified_run=0;}
        else {++qualified_run;for(int h=0;h<4;++h){
            const int horizon=horizons[h],origin=t-horizon;
            if(origin<0||!ready[origin]||qualified_run<=horizon)continue;
            for(int d=0;d<2;++d){
                const int total=sums[(t+1)*2+d]-sums[(origin+1)*2+d];
                for(int e=0;e<3;++e){
                    const int index=e*8+h*2+d;
                    const int residual=16*total-horizon*experts[origin*24+index];
                    const int loss=std::abs(residual)*16/horizon;
                    state[index]+=downshift(loss-state[index],shift);
                    if(e==0){const int signed_residual=residual*16/horizon;
                        bias[h*2+d]+=downshift(signed_residual-bias[h*2+d],shift);}
                }
            }
        }}
        for(int i=0;i<24;++i)scores[t*24+i]=static_cast<std::uint16_t>(state[i]);
        for(int i=0;i<8;++i)biases[t*8+i]=static_cast<std::int16_t>(bias[i]);
    }
}
