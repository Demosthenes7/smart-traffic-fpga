`default_nettype none
// VGA-only four-movement queue/accounting backend. All state is CLOCK_50;
// sec_tick and half_tick are clock enables, never generated clocks.
module vga_queue_stats #(
    parameter integer LOW_PERIOD_SEC = 6,
    parameter integer MID_PERIOD_SEC = 3,
    parameter integer HIGH_PERIOD_SEC = 2,
    parameter integer QUEUE_MAX = 63,
    parameter integer VGA_MANUAL_BURST = 1
)(
    input wire clk,rst,sec_tick,half_tick,
    input wire [2:0] stage,
    input wire [1:0] active_plan,
    input wire [1:0] arr_rate_ew,arr_rate_ns,
    input wire manual_pulse,manual_dir,
    input wire [3:0] veh_green,
    output reg [5:0] q_ew_str,q_ew_lft,q_ns_str,q_ns_lft,
    output wire [7:0] queue_ew,queue_ns,
    output wire [7:0] flow_ew,flow_ns,
    output reg stats_valid,
    output reg [3:0] depart_toggle,
    output reg [1:0] manual_lane_is_left,manual_arrival_toggle
);
    function integer width_for;
        input integer n;
        integer v;
        begin
            v=n-1;width_for=0;
            while(v>0)begin width_for=width_for+1;v=v>>1;end
            if(width_for<1)width_for=1;
        end
    endfunction
    localparam integer LOW_PERIOD=(LOW_PERIOD_SEC<1)?1:LOW_PERIOD_SEC;
    localparam integer MID_PERIOD=(MID_PERIOD_SEC<1)?1:MID_PERIOD_SEC;
    localparam integer HIGH_PERIOD=(HIGH_PERIOD_SEC<1)?1:HIGH_PERIOD_SEC;
    localparam integer MAX_LM=(LOW_PERIOD>MID_PERIOD)?LOW_PERIOD:MID_PERIOD;
    localparam integer MAX_PERIOD=(MAX_LM>HIGH_PERIOD)?MAX_LM:HIGH_PERIOD;
    localparam integer COUNTER_BITS=width_for(MAX_PERIOD);
    localparam integer QMAX=(QUEUE_MAX<1)?1:((QUEUE_MAX>63)?63:QUEUE_MAX);
    // Parameter-only division is elaborated to constants. A batch consumes
    // complete S,S,L triplets plus at most two entries of the shared rotor.
    localparam integer MANUAL_BURST=(VGA_MANUAL_BURST<1)?1:VGA_MANUAL_BURST;
    localparam integer BURST_TRIPLETS=MANUAL_BURST/3;
    localparam integer BURST_REMAINDER=MANUAL_BURST%3;
    function integer batch_left;
        input [1:0] rr;
        begin
            batch_left=BURST_TRIPLETS;
            if((BURST_REMAINDER==1 && rr==2) ||
               (BURST_REMAINDER==2 && rr!=0))batch_left=batch_left+1;
        end
    endfunction
    function [1:0] batch_next;
        input [1:0] rr;
        reg [2:0] advanced;
        begin
            advanced={1'b0,rr}+BURST_REMAINDER;
            batch_next=(advanced>=3)?advanced-3:advanced;
        end
    endfunction
    function integer period_for;
        input [1:0] rate;
        begin case(rate)
            1:period_for=LOW_PERIOD;
            2:period_for=MID_PERIOD;
            3:period_for=HIGH_PERIOD;
            default:period_for=0;
        endcase end
    endfunction
    function [1:0] rr_next;
        input [1:0] rr;
        begin rr_next=(rr==2)?2'd0:rr+1'b1;end
    endfunction
    reg [COUNTER_BITS-1:0] elapsed_ew,elapsed_ns;
    reg [COUNTER_BITS-1:0] elapsed_ew_n,elapsed_ns_n;
    reg [1:0] saved_rate_ew,saved_rate_ns;
    reg [1:0] route_rr_ew,route_rr_ns,rr_ew_n,rr_ns_n;
    reg [7:0] window_ew,window_ns;
    reg [7:0] published_flow_ew,published_flow_ns;
    wire night=(stage==3'd3);
    // Temporary priority/pedestrian service keeps its actual lamp permits;
    // the latched night plan only inhibits fresh automatic arrivals.
    wire auto_blocked=night || (active_plan==2'd2);
    // The stage is clocked by the safety FSM. Masking here makes flow zero
    // on the exact edge that enters night, even if the preceding non-night
    // publication contained arrivals. Stored history is cleared on night clocks.
    assign flow_ew=night?8'd0:published_flow_ew;
    assign flow_ns=night?8'd0:published_flow_ns;
    // Diagnostic state is internal: saturation is explicit, never wrap-around.
    reg [3:0] overflow_flags,overflow_flags_n;
    reg [15:0] overflow_count;
    integer overflow_n;
    reg auto_ew,auto_ns;
    reg [3:0] departed;
    reg [3:0] depart_n;
    reg [1:0] manual_lane_n,manual_toggle_n;
    integer ew_str_n,ew_lft_n,ns_str_n,ns_lft_n;
    integer arrivals_ew,arrivals_ns,window_ew_n,window_ns_n;
    integer period_ew,period_ns,manual_left_count,manual_str_count;
    assign queue_ew={2'd0,q_ew_str}+{2'd0,q_ew_lft};
    assign queue_ns={2'd0,q_ns_str}+{2'd0,q_ns_lft};

    always @* begin
        period_ew=period_for(arr_rate_ew);period_ns=period_for(arr_rate_ns);
        elapsed_ew_n=elapsed_ew;elapsed_ns_n=elapsed_ns;
        auto_ew=0;auto_ns=0;
        // A rate change clears that axis's divider. A coincident sec_tick is
        // not counted toward the new rate: its first full interval starts now.
        if(auto_blocked || arr_rate_ew!=saved_rate_ew)elapsed_ew_n=0;
        else if(sec_tick)begin
            if(period_ew==0)elapsed_ew_n=0;
            else if(elapsed_ew>=period_ew-1)begin auto_ew=1;elapsed_ew_n=0;end
            else elapsed_ew_n=elapsed_ew+1'b1;
        end
        if(auto_blocked || arr_rate_ns!=saved_rate_ns)elapsed_ns_n=0;
        else if(sec_tick)begin
            if(period_ns==0)elapsed_ns_n=0;
            else if(elapsed_ns>=period_ns-1)begin auto_ns=1;elapsed_ns_n=0;end
            else elapsed_ns_n=elapsed_ns+1'b1;
        end
        // Service existing residents first. Empty queues cannot generate a
        // departure; a simultaneous new arrival waits for the next service slot.
        // OR prevents two flips/cancelled metadata if both enables coincide.
        departed[0]=(night?sec_tick:((sec_tick||half_tick)&&veh_green[0]))&&(q_ew_str!=0);
        departed[1]=(night?sec_tick:((sec_tick||half_tick)&&veh_green[1]))&&(q_ew_lft!=0);
        departed[2]=(night?sec_tick:((sec_tick||half_tick)&&veh_green[2]))&&(q_ns_str!=0);
        departed[3]=(night?sec_tick:((sec_tick||half_tick)&&veh_green[3]))&&(q_ns_lft!=0);
        ew_str_n=q_ew_str-departed[0];ew_lft_n=q_ew_lft-departed[1];
        ns_str_n=q_ns_str-departed[2];ns_lft_n=q_ns_lft-departed[3];
        depart_n=depart_toggle^departed;
        rr_ew_n=route_rr_ew;rr_ns_n=route_rr_ns;
        manual_lane_n=manual_lane_is_left;manual_toggle_n=manual_arrival_toggle;
        arrivals_ew=0;arrivals_ns=0;manual_left_count=0;manual_str_count=0;
        overflow_flags_n=overflow_flags;overflow_n=overflow_count;
        // Automatic and manual events share one 2 straight : 1 left rotor per
        // axis. A coincident automatic event is assigned before the manual one.
        if(auto_ew)begin
            arrivals_ew=arrivals_ew+1;
            if(rr_ew_n==2)begin
                if(ew_lft_n<QMAX)ew_lft_n=ew_lft_n+1;
                else begin overflow_flags_n[1]=1;overflow_n=overflow_n+1;end
            end else begin
                if(ew_str_n<QMAX)ew_str_n=ew_str_n+1;
                else begin overflow_flags_n[0]=1;overflow_n=overflow_n+1;end
            end
            rr_ew_n=rr_next(rr_ew_n);
        end
        if(auto_ns)begin
            arrivals_ns=arrivals_ns+1;
            if(rr_ns_n==2)begin
                if(ns_lft_n<QMAX)ns_lft_n=ns_lft_n+1;
                else begin overflow_flags_n[3]=1;overflow_n=overflow_n+1;end
            end else begin
                if(ns_str_n<QMAX)ns_str_n=ns_str_n+1;
                else begin overflow_flags_n[2]=1;overflow_n=overflow_n+1;end
            end
            rr_ns_n=rr_next(rr_ns_n);
        end
        if(manual_pulse)begin
            // Metadata denotes one button event and its first route. The
            // frontend reconstructs all new residents from real queue deltas.
            manual_toggle_n[manual_dir]=~manual_arrival_toggle[manual_dir];
            if(!manual_dir)begin
                arrivals_ew=arrivals_ew+MANUAL_BURST;
                manual_lane_n[0]=(rr_ew_n==2);
                manual_left_count=batch_left(rr_ew_n);
                manual_str_count=MANUAL_BURST-manual_left_count;
                ew_str_n=ew_str_n+manual_str_count;
                ew_lft_n=ew_lft_n+manual_left_count;
                if(ew_str_n>QMAX)begin
                    overflow_flags_n[0]=1;overflow_n=overflow_n+ew_str_n-QMAX;ew_str_n=QMAX;
                end
                if(ew_lft_n>QMAX)begin
                    overflow_flags_n[1]=1;overflow_n=overflow_n+ew_lft_n-QMAX;ew_lft_n=QMAX;
                end
                rr_ew_n=batch_next(rr_ew_n);
            end else begin
                arrivals_ns=arrivals_ns+MANUAL_BURST;
                manual_lane_n[1]=(rr_ns_n==2);
                manual_left_count=batch_left(rr_ns_n);
                manual_str_count=MANUAL_BURST-manual_left_count;
                ns_str_n=ns_str_n+manual_str_count;
                ns_lft_n=ns_lft_n+manual_left_count;
                if(ns_str_n>QMAX)begin
                    overflow_flags_n[2]=1;overflow_n=overflow_n+ns_str_n-QMAX;ns_str_n=QMAX;
                end
                if(ns_lft_n>QMAX)begin
                    overflow_flags_n[3]=1;overflow_n=overflow_n+ns_lft_n-QMAX;ns_lft_n=QMAX;
                end
                rr_ns_n=batch_next(rr_ns_n);
            end
        end
        window_ew_n=window_ew+arrivals_ew;window_ns_n=window_ns+arrivals_ns;
        if(window_ew_n>255)window_ew_n=255;
        if(window_ns_n>255)window_ns_n=255;
        if(overflow_n>65535)overflow_n=65535;
    end
    always @(posedge clk)begin
        if(rst)begin
            q_ew_str<=0;q_ew_lft<=0;q_ns_str<=0;q_ns_lft<=0;
            published_flow_ew<=0;published_flow_ns<=0;window_ew<=0;window_ns<=0;stats_valid<=0;
            elapsed_ew<=0;elapsed_ns<=0;saved_rate_ew<=arr_rate_ew;saved_rate_ns<=arr_rate_ns;
            route_rr_ew<=0;route_rr_ns<=0;depart_toggle<=0;
            manual_lane_is_left<=0;manual_arrival_toggle<=0;
            overflow_count<=0;overflow_flags<=0;
        end else begin
            q_ew_str<=ew_str_n[5:0];q_ew_lft<=ew_lft_n[5:0];
            q_ns_str<=ns_str_n[5:0];q_ns_lft<=ns_lft_n[5:0];
            elapsed_ew<=elapsed_ew_n;elapsed_ns<=elapsed_ns_n;
            saved_rate_ew<=arr_rate_ew;saved_rate_ns<=arr_rate_ns;
            route_rr_ew<=rr_ew_n;route_rr_ns<=rr_ns_n;
            depart_toggle<=depart_n;
            manual_lane_is_left<=manual_lane_n;manual_arrival_toggle<=manual_toggle_n;
            overflow_flags<=overflow_flags_n;overflow_count<=overflow_n[15:0];
            stats_valid<=sec_tick;
            if(night)begin
                published_flow_ew<=0;published_flow_ns<=0;window_ew<=0;window_ns<=0;
            end else if(sec_tick)begin
                published_flow_ew<=window_ew_n[7:0];published_flow_ns<=window_ns_n[7:0];
                window_ew<=0;window_ns<=0;
            end else begin window_ew<=window_ew_n[7:0];window_ns<=window_ns_n[7:0];end
        end
    end
endmodule
`default_nettype wire
