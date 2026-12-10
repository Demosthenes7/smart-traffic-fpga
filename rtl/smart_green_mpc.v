`default_nettype none

// Eight candidate lanes, two groups,16 absolute green budgets. The default
// preserves15,17,...45; VGA left turns may use a shorter candidate family.
// The external safety FSM retains ownership of minimum/maximum green,
// priority, pedestrian, yellow and clearance timing.
module smart_green_mpc #(
    parameter integer HORIZON=32,
    parameter integer TERMINAL_WEIGHT=8,
    parameter integer LANES=8,
    parameter integer LEFT_MIN_GREEN=15
) (
    input wire clk,
    input wire rst,
    input wire invalidate,
    input wire start,
    input wire [1:0] phase,
    input wire [5:0] elapsed,
    input wire [7:0] queue_ew,
    input wire [7:0] queue_ns,
    input wire [31:0] forecast_ew,
    input wire [31:0] forecast_ns,
    output reg budget_valid,
    output reg budget_ready,
    output reg [5:0] budget,
    output reg [1:0] budget_phase,
    output reg busy
);
    localparam [2:0] IDLE=0,SETUP=1,RUN=2,REDUCE=3,PUBLISH=4;
    reg [2:0] state;
    reg group_index;
    reg [6:0] step_index;
    reg [2:0] reduce_index;
    reg [1:0] saved_phase;
    reg [5:0] saved_elapsed;
    reg [7:0] saved_queue_ew,saved_queue_ns;
    reg [9:0] rate_ew[0:3],rate_ns[0:3];
    reg [1:0] lane_phase[0:LANES-1],lane_stage[0:LANES-1];
    reg [6:0] lane_remaining[0:LANES-1];
    reg [5:0] lane_budget[0:LANES-1];
    reg [15:0] lane_qew[0:LANES-1],lane_qns[0:LANES-1];
    reg [31:0] lane_cost[0:LANES-1];
    reg [15:0] next_qew[0:LANES-1],next_qns[0:LANES-1];
    reg [31:0] next_cost[0:LANES-1];
    reg [31:0] best_cost;
    reg [5:0] best_budget;
    // Simulation-visible audit records. They are not external design outputs;
    // The tool may prune these duplicate cost registers when unused.
    // synthesis translate_off
    reg [31:0] candidate_costs[0:15];
    // synthesis translate_on
    reg [1:0] rate_bucket;
    // synthesis translate_off
    wire [3:0] reduced_candidate={group_index,reduce_index};
    // synthesis translate_on
    integer i,j,absolute_length,remaining_length;

    function [9:0] derived_rate;
        input [7:0] longer_average,shorter_average;
        reg [8:0] twice;
        begin
            twice={longer_average,1'b0};
            if(twice>={1'b0,shorter_average})derived_rate={1'b0,(twice-{1'b0,shorter_average})};
            else derived_rate=10'd0;
        end
    endfunction

    function [15:0] queue_after;
        input [15:0] previous;
        input [9:0] arriving_rate;
        input serving;
        reg [16:0] available;
        reg [16:0] remainder;
        begin
            remainder=0;
            available={1'b0,previous}+{7'd0,arriving_rate};
            if(serving)begin
                if(available<=17'd32)queue_after=16'd0;
                else begin remainder=available-17'd32;queue_after=remainder[15:0];end
            end else queue_after=available[15:0];
        end
    endfunction

    always @*begin
        if(step_index<8)rate_bucket=0;
        else if(step_index<16)rate_bucket=1;
        else if(step_index<32)rate_bucket=2;
        else rate_bucket=3;
        for(j=0;j<LANES;j=j+1)begin
            next_qew[j]=queue_after(lane_qew[j],rate_ew[rate_bucket],lane_stage[j]==0&&lane_phase[j]<2);
            next_qns[j]=queue_after(lane_qns[j],rate_ns[rate_bucket],lane_stage[j]==0&&lane_phase[j]>=2);
            next_cost[j]=lane_cost[j]+{16'd0,next_qew[j]}+{16'd0,next_qns[j]};
            if(step_index==HORIZON-1)begin
                if(next_qew[j]>next_qns[j])next_cost[j]=next_cost[j]+TERMINAL_WEIGHT*next_qew[j];
                else next_cost[j]=next_cost[j]+TERMINAL_WEIGHT*next_qns[j];
            end
        end
    end

    always @(posedge clk)begin
        if(rst)begin
            state<=IDLE;busy<=0;budget_valid<=0;budget_ready<=0;budget<=15;budget_phase<=0;
            group_index<=0;step_index<=0;reduce_index<=0;saved_phase<=0;saved_elapsed<=0;
            saved_queue_ew<=0;saved_queue_ns<=0;best_cost<=32'hffffffff;best_budget<=15;
            for(i=0;i<4;i=i+1)begin rate_ew[i]<=0;rate_ns[i]<=0;end
            for(i=0;i<LANES;i=i+1)begin
                lane_phase[i]<=0;lane_stage[i]<=0;lane_remaining[i]<=0;lane_budget[i]<=15;
                lane_qew[i]<=0;lane_qns[i]<=0;lane_cost[i]<=0;
            end
            // synthesis translate_off
            for(i=0;i<16;i=i+1)candidate_costs[i]<=0;
            // synthesis translate_on
        end else begin
            budget_valid<=0;
            // New statistics or withdrawn forecast qualification cancels even
            // a result scheduled to publish on this exact clock.
            if(invalidate)begin
                budget_ready<=0;busy<=0;state<=IDLE;
            end else if(start)begin
                budget_ready<=0;
                if(busy)begin
                    // Protocol overrun: reject the new start and stale work.
                    // A subsequent fresh start is required to become ready.
                    busy<=0;state<=IDLE;
                end else begin
                    saved_phase<=phase;saved_elapsed<=elapsed;
                    saved_queue_ew<=queue_ew;saved_queue_ns<=queue_ns;
                    rate_ew[0]<={2'd0,forecast_ew[7:0]};rate_ns[0]<={2'd0,forecast_ns[7:0]};
                    rate_ew[1]<=derived_rate(forecast_ew[15:8],forecast_ew[7:0]);
                    rate_ns[1]<=derived_rate(forecast_ns[15:8],forecast_ns[7:0]);
                    rate_ew[2]<=derived_rate(forecast_ew[23:16],forecast_ew[15:8]);
                    rate_ns[2]<=derived_rate(forecast_ns[23:16],forecast_ns[15:8]);
                    rate_ew[3]<=derived_rate(forecast_ew[31:24],forecast_ew[23:16]);
                    rate_ns[3]<=derived_rate(forecast_ns[31:24],forecast_ns[23:16]);
                    best_cost<=32'hffffffff;best_budget<=15;group_index<=0;step_index<=0;reduce_index<=0;
                    // synthesis translate_off
                    for(i=0;i<16;i=i+1)candidate_costs[i]<=0;
                    // synthesis translate_on
                    state<=SETUP;busy<=1;
                end
            end else begin
                case(state)
                    SETUP:begin
                        for(i=0;i<LANES;i=i+1)begin
                            absolute_length=15+2*(group_index*LANES+i);
                            if(saved_phase[0] && LEFT_MIN_GREEN<15) begin
                                if(group_index*LANES+i==15) absolute_length=45;
                                else absolute_length=LEFT_MIN_GREEN+2*(group_index*LANES+i);
                            end
                            lane_budget[i]<=absolute_length[5:0];
                            lane_phase[i]<=saved_phase;lane_stage[i]<=0;
                            remaining_length=absolute_length-saved_elapsed;
                            if(absolute_length>saved_elapsed)lane_remaining[i]<=remaining_length[6:0];
                            else lane_remaining[i]<=1;
                            lane_qew[i]<={saved_queue_ew,4'b0000};
                            lane_qns[i]<={saved_queue_ns,4'b0000};
                            lane_cost[i]<=0;
                        end
                        step_index<=0;state<=RUN;
                    end
                    RUN:begin
                        for(i=0;i<LANES;i=i+1)begin
                            lane_qew[i]<=next_qew[i];lane_qns[i]<=next_qns[i];lane_cost[i]<=next_cost[i];
                            if(lane_remaining[i]>1)lane_remaining[i]<=lane_remaining[i]-1'b1;
                            else if(lane_stage[i]==0)begin lane_stage[i]<=1;lane_remaining[i]<=3;end
                            else if(lane_stage[i]==1)begin lane_stage[i]<=2;lane_remaining[i]<=1;end
                            else begin
                                lane_stage[i]<=0;
                                // The next phase is left precisely when the
                                // current phase is straight;3->0 enters straight.
                                lane_remaining[i]<=lane_phase[i][0] ? 15 : LEFT_MIN_GREEN;
                                lane_phase[i]<=lane_phase[i]+1'b1;
                            end
                        end
                        if(step_index==HORIZON-1)begin reduce_index<=0;state<=REDUCE;end
                        else step_index<=step_index+1'b1;
                    end
                    REDUCE:begin
                        // synthesis translate_off
                        candidate_costs[reduced_candidate]<=lane_cost[reduce_index];
                        // synthesis translate_on
                        if(lane_cost[reduce_index]<best_cost||
                           (lane_cost[reduce_index]==best_cost&&lane_budget[reduce_index]<best_budget))begin
                            best_cost<=lane_cost[reduce_index];best_budget<=lane_budget[reduce_index];
                        end
                        if(reduce_index==LANES-1)begin
                            if(group_index==0)begin group_index<=1;state<=SETUP;end
                            else state<=PUBLISH;
                        end else reduce_index<=reduce_index+1'b1;
                    end
                    PUBLISH:begin
                        budget<=best_budget;budget_phase<=saved_phase;
                        budget_valid<=1;budget_ready<=1;busy<=0;state<=IDLE;
                    end
                    default:state<=IDLE;
                endcase
            end
        end
    end
endmodule

`default_nettype wire
