`default_nettype none
// One CLOCK domain. sec_tick is an enable, never a generated clock.
// Arbitration matrix at the end of clearance (row is active service):
//                   urgent pending  general pending  pedestrian pending
// normal vehicle    after min green after min green after min green
// general priority  after min green finish bus hold finish bus hold
// urgent priority   finish 15s       finish 15s      finish 15s
// pedestrian        finish ped hold finish ped hold finish ped hold
// The next target is chosen only after yellow + all-red have completed.
// Same-rank direction ties rotate. A pedestrian is followed by a vehicle
// service in daytime; at night a flash interval permits the next pedestrian.
module smart_traffic_core #(
    parameter integer MIN_GREEN_SEC = 15,
    parameter integer MAX_GREEN_SEC = 45,
    parameter integer YELLOW_SEC = 3,
    parameter integer ALL_RED_SEC = 1,
    parameter integer PED_GREEN_SEC = 8,
    parameter integer EMERGENCY_GREEN_SEC = 15,
    parameter integer BUS_GREEN_SEC = 30,
    parameter integer PREDICTION_FRAC_BITS = 0,
    parameter integer PREDICTION_MODE = 0,
    parameter integer PRESSURE_BASE_DELTA = -8,
    parameter integer PRESSURE_OWN_QUEUE_Q4 = 8,
    parameter integer PRESSURE_OTHER_QUEUE_Q4 = 0,
    parameter integer PRESSURE_OWN_FORECAST = 16,
    parameter integer PRESSURE_OTHER_FORECAST = 12,
    parameter integer PREDICTION_OWN_HEAD = 0,
    parameter integer PREDICTION_OTHER_EVEN_HEAD = 2,
    parameter integer PREDICTION_OTHER_ODD_HEAD = 0,
    // The legacy/AI controller is unchanged unless explicitly enabled.
    parameter integer VGA_MODE = 0,
    parameter integer VGA_PEAK_STRAIGHT_SEC = 20,
    parameter integer VGA_PEAK_LEFT_SEC = 15,
    parameter integer VGA_OFFPEAK_STRAIGHT_SEC = 15,
    parameter integer VGA_OFFPEAK_LEFT_SEC = 15,
    parameter integer VGA_LOW_PERIOD_SEC = 6,
    parameter integer VGA_MEDIUM_PERIOD_SEC = 3,
    parameter integer VGA_HIGH_PERIOD_SEC = 2,
    parameter integer VGA_LOGIC_LEFT_MIN_SEC = 10,
    parameter integer VGA_AI_LEFT_MIN_SEC = 5
)(
    input wire clk,
    input wire rst,
    input wire sec_tick,
    input wire [1:0] plan_req,
    input wire adapt_enable,
    input wire [3:0] priority_req,
    input wire [1:0] ped_req,
    input wire [7:0] queue_ew, queue_ns,
    input wire [7:0] flow_ew, flow_ns,
    input wire stats_valid,
    input wire prediction_valid,
    input wire prediction_available,
    input wire [7:0] predicted_ew, predicted_ns,
    input wire [31:0] forecast_ew, forecast_ns,
    input wire adaptive_budget_valid,
    input wire adaptive_budget_available,
    input wire [5:0] adaptive_budget,
    input wire [1:0] adaptive_budget_phase,
    output reg [3:0] veh_red, veh_yellow, veh_green,
    output reg [1:0] ped_green,
    output reg [2:0] phase_id,
    output reg [2:0] stage,
    output reg [5:0] countdown,
    output reg [1:0] active_plan,
    output reg [1:0] service_level,
    output reg [3:0] pending_priority,
    output reg [1:0] pending_ped,
    output reg [5:0] elapsed
`ifdef TRAFFIC_VGA
    ,input wire [5:0] q_ew_str, q_ew_lft, q_ns_str, q_ns_lft,
    input wire [1:0] arr_rate_ew, arr_rate_ns,
    output reg [5:0] phase_total,
    output reg [1:0] veh_cd_valid,
    output reg ped_cd_valid,
    output reg [1:0] ped_flash,
    output reg [5:0] ped_countdown,
    output reg [3:0] vga_service_green
`endif
);
    localparam [2:0] GREEN=3'd0, YELLOW=3'd1, ALL_RED=3'd2,
                     NIGHT_FLASH=3'd3;
    localparam [1:0] NORMAL=2'd0, GENERAL=2'd1, URGENT=2'd2;

    reg [2:0] phase_n, stage_n;
    reg [1:0] plan_n, level_n;
    reg [3:0] prio_n;
    reg [1:0] ped_n;
    reg [5:0] elapsed_n;
    reg [1:0] normal_next, normal_next_n;
    reg rr_urgent, rr_urgent_n, rr_general, rr_general_n;
    reg rr_ped, rr_ped_n, ped_block, ped_block_n;
    reg yellow_all, yellow_all_n, flash_on, flash_on_n;
    reg [5:0] green_budget, budget_n;
    reg [7:0] saved_queue_ew, saved_queue_ns, saved_flow_ew, saved_flow_ns;
    reg [7:0] saved_prediction_ew, saved_prediction_ns;
    reg [31:0] saved_forecast_ew, saved_forecast_ns;
    reg [31:0] use_forecast_ew, use_forecast_ns;
    reg prediction_seen, saved_adapt;
    reg [1:0] prediction_age;
    reg [5:0] saved_adaptive_budget;
    reg [1:0] saved_adaptive_phase, adaptive_budget_age;
    reg adaptive_budget_seen, use_adaptive_budget;
    reg [5:0] use_budget_value;
    reg [1:0] use_budget_phase;
    reg [7:0] use_queue_ew, use_queue_ns, use_flow_ew, use_flow_ns;
    reg [7:0] use_prediction_ew, use_prediction_ns;
    reg use_prediction, use_adapt;
    reg chosen_dir;
    reg [1:0] requested_plan;
    reg finish_green;
    integer remaining;
    wire [5:0] cur_phase_min_green =
        (VGA_MODE!=0 && phase_id<3'd4 && phase_id[0]) ?
        VGA_AI_LEFT_MIN_SEC[5:0] : MIN_GREEN_SEC[5:0];
    wire accepting_mpc_now=(VGA_MODE!=0 && PREDICTION_MODE==5 &&
        stage==GREEN && phase_id<3'd4 && service_level==NORMAL && use_adapt &&
        use_adaptive_budget && use_budget_phase==phase_id[1:0]);
`ifdef TRAFFIC_VGA
    localparam integer VGA_MPC_MAX_STEP = 4;

    reg [5:0] vga_active_mvt_q;
    always @* begin
        case(phase_id[1:0])
            2'd0: vga_active_mvt_q=q_ew_str;
            2'd1: vga_active_mvt_q=q_ew_lft;
            2'd2: vga_active_mvt_q=q_ns_str;
            default: vga_active_mvt_q=q_ns_lft;
        endcase
    end

    reg mpc_phase_active;
    reg mpc_proposal_applied;
    wire vga_mpc_fresh_valid=adaptive_budget_valid && adaptive_budget_available &&
        !stats_valid && (adaptive_budget_phase==phase_id[1:0]);
    wire vga_apply_mpc_now=accepting_mpc_now &&
        (vga_mpc_fresh_valid || !mpc_proposal_applied);
    // A proposal changes the active VGA budget. Keep its admission contract
    // until this green actually ends, even if runtime/adaptive is switched off.
    // The planner valid pulse publishes one proposal; its held cache must not
    // repeat the four-second step on every 50 MHz clock.
    always @(posedge clk) begin
        if(rst || VGA_MODE==0 || stage!=GREEN || phase_id>=3'd4 ||
           stage_n!=GREEN || phase_n!=phase_id) begin
            mpc_phase_active<=1'b0;
            mpc_proposal_applied<=1'b0;
        end else begin
            if(accepting_mpc_now) mpc_phase_active<=1'b1;
            if(stats_valid || !adaptive_budget_available)
                mpc_proposal_applied<=1'b0;
            else if(vga_mpc_fresh_valid)
                mpc_proposal_applied<=vga_apply_mpc_now;
            else if(vga_apply_mpc_now)
                mpc_proposal_applied<=1'b1;
        end
    end
`endif

    function [1:0] normalize_plan;
        input [1:0] value;
        begin
            if(value == 2'd3) normalize_plan=(VGA_MODE!=0) ? 2'd0 : 2'd1;
            else normalize_plan=value;
        end
    endfunction

    function [5:0] bounded_vehicle_time;
        input integer value;
        integer clipped;
        begin
            clipped=value;
            if(clipped < MIN_GREEN_SEC) clipped=MIN_GREEN_SEC;
            if(clipped > MAX_GREEN_SEC) clipped=MAX_GREEN_SEC;
            bounded_vehicle_time=clipped[5:0];
        end
    endfunction

    function [7:0] forecast_head;
        input [31:0] values;
        input integer head;
        begin
            case(head)
                0: forecast_head=values[7:0];
                1: forecast_head=values[15:8];
                2: forecast_head=values[23:16];
                default: forecast_head=values[31:24];
            endcase
        end
    endfunction

    // Pure-logic demand: one second per two queued vehicles, two seconds
    // per arrival in the last one-second window. Mode0 accepts a larger
    // forecast; mode1 replaces the estimate, mode2 averages both. Board mode
    // is frozen by a separate validation set; safety timing is shared.
    function [5:0] normal_budget;
        input [1:0] plan;
        input [1:0] phase;
        input adaptive;
        input [7:0] queue_count;
        input [7:0] arrival_count;
        input have_prediction;
        input [7:0] prediction;
        input [7:0] other_queue;
        input [7:0] other_prediction;
        input [31:0] own_forecasts;
        input [31:0] other_forecasts;
        integer base;
        integer estimate;
        integer length;
        integer pressure_term;
        integer pressure_own, pressure_other;
        begin
            pressure_term=0;
            pressure_own=prediction;
            pressure_other=other_prediction;
            if(PREDICTION_MODE == 4) begin
                pressure_own=forecast_head(own_forecasts,PREDICTION_OWN_HEAD);
                if(phase[0]) pressure_other=forecast_head(other_forecasts,PREDICTION_OTHER_ODD_HEAD);
                else pressure_other=forecast_head(other_forecasts,PREDICTION_OTHER_EVEN_HEAD);
            end
            case(plan)
                2'd0: case(phase)
                    2'd0: base=30;
                    2'd1: base=20;
                    2'd2: base=20;
                    default: base=15;
                endcase
                default: begin
                    if(phase == 2'd0 || phase == 2'd2) base=20;
                    else base=15;
                end
            endcase
            estimate=arrival_count << PREDICTION_FRAC_BITS;
            if(have_prediction && PREDICTION_MODE != 5) begin
                if(PREDICTION_MODE == 1) estimate=prediction;
                else if(PREDICTION_MODE == 2) estimate=(estimate+prediction+1) >> 1;
                else if(prediction > estimate) estimate=prediction;
            end
            length=base;
            if(adaptive) begin
                if(PREDICTION_FRAC_BITS == 0)
                    length=base+(queue_count >> 1)+(estimate << 1);
                else
                    length=base+(queue_count >> 1)+
                        (((estimate << 1)+(1 << (PREDICTION_FRAC_BITS-1))) >> PREDICTION_FRAC_BITS);
                // Mode3 is fitted to closed-loop queue area. Opposing demand
                // is an explicit cost of extending this ordinary vehicle green.
                // Forecast inputs in this mode are Q4 vehicles/second.
                if((PREDICTION_MODE == 3 || PREDICTION_MODE == 4) && have_prediction) begin
                    pressure_term = PRESSURE_OWN_QUEUE_Q4 * queue_count
                        - PRESSURE_OTHER_QUEUE_Q4 * other_queue
                        + PRESSURE_OWN_FORECAST * pressure_own
                        - PRESSURE_OTHER_FORECAST * pressure_other;
                    length=base+PRESSURE_BASE_DELTA+((pressure_term+8) >>> 4);
                end
            end
            normal_budget=bounded_vehicle_time(length);
        end
    endfunction

`ifdef TRAFFIC_VGA
    // Preserve the final six straight / three left seconds, avoid extending
    // an empty movement, and bound each newly published proposal once.
    function [5:0] vga_guarded_mpc_budget;
        input [5:0] cur_budget;
        input [5:0] cur_elapsed;
        input [5:0] raw_proposed;
        input [5:0] active_q;
        input is_left;
        integer cur_b, elap, prop, floor_b, ceil_b, tgt, lo, hi, min_b, lock_s;
        begin
            cur_b=cur_budget;
            elap=cur_elapsed;
            min_b=is_left ? VGA_AI_LEFT_MIN_SEC : MIN_GREEN_SEC;
            lock_s=is_left ? 3 : 6;
            if(cur_b <= elap+lock_s) begin
                vga_guarded_mpc_budget=cur_budget;
            end else begin
                prop=raw_proposed;
                if(prop < min_b) prop=min_b;
                if(prop > MAX_GREEN_SEC) prop=MAX_GREEN_SEC;

                floor_b=elap+lock_s;
                if(floor_b < min_b) floor_b=min_b;
                if(floor_b > MAX_GREEN_SEC) floor_b=MAX_GREEN_SEC;

                ceil_b=(active_q==6'd0) ? cur_b : MAX_GREEN_SEC;
                tgt=prop;
                if(tgt < floor_b) tgt=floor_b;
                if(tgt > ceil_b) tgt=ceil_b;

                lo=cur_b-VGA_MPC_MAX_STEP;
                hi=cur_b+VGA_MPC_MAX_STEP;
                if(tgt < lo) tgt=lo;
                if(tgt > hi) tgt=hi;

                if(tgt < floor_b) tgt=floor_b;
                if(tgt < min_b) tgt=min_b;
                if(tgt > MAX_GREEN_SEC) tgt=MAX_GREEN_SEC;
                vga_guarded_mpc_budget=tgt[5:0];
            end
        end
    endfunction

    // Compile-time constant-folded 64-entry clearance LUT: zero runtime dividers,
    // Both movements use the requested conservative two-per-second clearance
    // table; is_left remains in the interface for the normal-budget caller.
    function [5:0] vga_clear_lut;
        input [5:0] q;
        input [1:0] r;
        input       is_left;
        integer i, num, den, res;
        begin
            vga_clear_lut = 6'd0;
            for (i = 0; i < 64; i = i + 1) begin
                if (q == i[5:0]) begin
                    case (r)
                        2'd1: begin
                            num = i*(3*VGA_LOW_PERIOD_SEC)+(6*VGA_LOW_PERIOD_SEC-3);
                            den = 6*VGA_LOW_PERIOD_SEC-2;
                            res = num / den;
                        end
                        2'd2: begin
                            num = i*(3*VGA_MEDIUM_PERIOD_SEC)+(6*VGA_MEDIUM_PERIOD_SEC-3);
                            den = 6*VGA_MEDIUM_PERIOD_SEC-2;
                            res = num / den;
                        end
                        2'd3: begin
                            num = i*(3*VGA_HIGH_PERIOD_SEC)+(6*VGA_HIGH_PERIOD_SEC-3);
                            den = 6*VGA_HIGH_PERIOD_SEC-2;
                            res = num / den;
                        end
                        default: res = (i + 1) >> 1;
                    endcase
                    vga_clear_lut = (res > 63) ? 6'd63 : res[5:0];
                end
            end
        end
    endfunction

    // VGA keeps movement-specific net clearance. Straight phases retain
    // 15/17/20-second low/medium/high floors; left phases
    // stay compact. All adaptive budgets remain bounded independently of AI.
    function [5:0] vga_normal_budget;
        input [1:0] plan;
        input [1:0] phase;
        input adaptive;
        input [5:0] queued;
        input [1:0] rate;
        integer value;
        integer straight_floor;
        begin
            if(plan==0)
                value=phase[0] ? VGA_PEAK_LEFT_SEC : VGA_PEAK_STRAIGHT_SEC;
            else
                value=phase[0] ? VGA_OFFPEAK_LEFT_SEC : VGA_OFFPEAK_STRAIGHT_SEC;
            if(adaptive) begin
                value = vga_clear_lut(queued, rate, phase[0]);
                if(!phase[0]) begin
                    straight_floor=MIN_GREEN_SEC+((rate==3)?5:((rate==2)?2:0));
                    if(value<straight_floor) value=straight_floor;
                end else if(value<VGA_LOGIC_LEFT_MIN_SEC) value=VGA_LOGIC_LEFT_MIN_SEC;
                if(value>MAX_GREEN_SEC) value=MAX_GREEN_SEC;
            end
            if(adaptive && phase[0]) vga_normal_budget=value[5:0];
            else vga_normal_budget=bounded_vehicle_time(value);
        end
    endfunction
`endif

    // Data-valid interfaces publish complete snapshots. Raw switch changes
    // and unqualified statistics cannot change an active phase budget.
    always @(posedge clk) begin
        if(rst) begin
            saved_queue_ew<=0; saved_queue_ns<=0;
            saved_flow_ew<=0; saved_flow_ns<=0;
            saved_prediction_ew<=0; saved_prediction_ns<=0;
            saved_forecast_ew<=0; saved_forecast_ns<=0;
            prediction_seen<=0; saved_adapt<=0;
            prediction_age<=2;
            saved_adaptive_budget<=20; saved_adaptive_phase<=0;
            adaptive_budget_age<=2; adaptive_budget_seen<=0;
        end else begin
            if(stats_valid || !adaptive_budget_available) begin
                adaptive_budget_seen<=0;
                adaptive_budget_age<=2;
            end else if(adaptive_budget_valid && adaptive_budget_available &&
                        stage==GREEN && phase_id<4 && service_level==NORMAL &&
                        adaptive_budget_phase==phase_id[1:0]) begin
                saved_adaptive_budget<=adaptive_budget;
                saved_adaptive_phase<=adaptive_budget_phase;
                adaptive_budget_seen<=1;
                adaptive_budget_age<=0;
            end else if(sec_tick && adaptive_budget_age<2) begin
                adaptive_budget_age<=adaptive_budget_age+1'b1;
            end
            if(stats_valid) begin
                saved_queue_ew<=queue_ew; saved_queue_ns<=queue_ns;
                saved_flow_ew<=flow_ew; saved_flow_ns<=flow_ns;
                saved_adapt<=adapt_enable;
            end
            if(prediction_valid && prediction_available) begin
                saved_prediction_ew<=predicted_ew;
                saved_prediction_ns<=predicted_ns;
                saved_forecast_ew<=forecast_ew;
                saved_forecast_ns<=forecast_ns;
                prediction_seen<=1'b1;
                prediction_age<=0;
            end else if(sec_tick && prediction_age < 2) begin
                prediction_age<=prediction_age+1'b1;
            end
        end
    end

    always @* begin
        use_queue_ew=saved_queue_ew; use_queue_ns=saved_queue_ns;
        use_flow_ew=saved_flow_ew; use_flow_ns=saved_flow_ns;
        use_prediction_ew=saved_prediction_ew;
        use_prediction_ns=saved_prediction_ns;
        use_forecast_ew=saved_forecast_ew;
        use_forecast_ns=saved_forecast_ns;
        use_prediction=prediction_seen && prediction_available && (prediction_age < 2)
            && !(sec_tick && prediction_age >= 1) && !stats_valid;
        use_adapt=saved_adapt;
        use_budget_value=saved_adaptive_budget;
        use_budget_phase=saved_adaptive_phase;
        use_adaptive_budget=adaptive_budget_seen && adaptive_budget_available &&
            (adaptive_budget_age<2) && !(sec_tick && adaptive_budget_age>=1) && !stats_valid;
        if(adaptive_budget_valid && adaptive_budget_available && !stats_valid &&
           adaptive_budget_phase==phase_id[1:0]) begin
            use_budget_value=adaptive_budget;
            use_budget_phase=adaptive_budget_phase;
            use_adaptive_budget=1;
        end
        if(stats_valid) begin
            use_queue_ew=queue_ew; use_queue_ns=queue_ns;
            use_flow_ew=flow_ew; use_flow_ns=flow_ns;
            use_adapt=adapt_enable;
        end
        if(prediction_valid && prediction_available) begin
            use_prediction_ew=predicted_ew; use_prediction_ns=predicted_ns;
            use_forecast_ew=forecast_ew; use_forecast_ns=forecast_ns;
            use_prediction=prediction_available;
        end

        phase_n=phase_id; stage_n=stage; plan_n=active_plan;
        level_n=service_level; elapsed_n=elapsed;
        // OR new events before arbitration. A request arriving on the very
        // clearance-expiry clock is eligible, not delayed by another cycle.
        prio_n=pending_priority | priority_req;
        ped_n=pending_ped | ped_req;
        if(VGA_MODE==0) begin
            if(stage==GREEN && phase_id==3'd4) ped_n[0]=1'b0;
            if(stage==GREEN && phase_id==3'd5) ped_n[1]=1'b0;
        end else if(stage==GREEN) begin
            // Direction names follow walking direction in the frozen 1400p
            // contract: EW pedestrians use the north/south horizontal pair.
            // Only a steady (not flashing/closing) admission serves a new key.
            if(phase_id==3'd0 && green_budget>elapsed+5) ped_n[0]=0;
            if(phase_id==3'd2 && green_budget>elapsed+5) ped_n[1]=0;
            if(phase_id==3'd4 && PED_GREEN_SEC>elapsed+3) ped_n[0]=0;
            if(phase_id==3'd5 && PED_GREEN_SEC>elapsed+3) ped_n[1]=0;
        end
        normal_next_n=normal_next;
        rr_urgent_n=rr_urgent; rr_general_n=rr_general; rr_ped_n=rr_ped;
        ped_block_n=ped_block;
        yellow_all_n=yellow_all; flash_on_n=flash_on;
        budget_n=green_budget;
        chosen_dir=1'b0;
        requested_plan=normalize_plan(plan_req);
        finish_green=1'b0;

        if(VGA_MODE==0 && stage==GREEN && phase_id < 3'd4 && service_level==NORMAL &&
           (stats_valid || prediction_valid || !use_prediction || PREDICTION_MODE==5)) begin
            if(phase_id < 3'd2)
                budget_n=normal_budget(active_plan,phase_id[1:0],use_adapt,
                    use_queue_ew,use_flow_ew,use_prediction,use_prediction_ew,
                    use_queue_ns,use_prediction_ns,use_forecast_ew,use_forecast_ns);
            else
                budget_n=normal_budget(active_plan,phase_id[1:0],use_adapt,
                    use_queue_ns,use_flow_ns,use_prediction,use_prediction_ns,
                    use_queue_ew,use_prediction_ew,use_forecast_ns,use_forecast_ew);
            // The planner proposes only a bounded ordinary-vehicle budget.
            // Color clearance, priority and pedestrian service stay in the FSM.
            if(PREDICTION_MODE==5 && use_adapt) begin
                if(use_adaptive_budget && use_budget_phase==phase_id[1:0])
                    budget_n=bounded_vehicle_time(use_budget_value);
                // At both queue-estimator high watermarks, retain useful
                // service and reduce clearance losses; priority still preempts.
                if(use_queue_ew>=224 && use_queue_ns>=224)
                    budget_n=bounded_vehicle_time(MAX_GREEN_SEC);
            end
        end

        // Only the runtime-qualified MODE5 planner can revise a VGA normal
        // green. Pure-logic VGA keeps its entry latch and the legacy branch
        // above retains its original policy. green_budget's existing register
        // drives phase_total combinationally in the output block below.
`ifdef TRAFFIC_VGA
        if(vga_apply_mpc_now)
            budget_n=vga_guarded_mpc_budget(green_budget,elapsed,use_budget_value,vga_active_mvt_q,phase_id[0]);
`else
        if(accepting_mpc_now)
            budget_n=bounded_vehicle_time(use_budget_value);
`endif

        if(sec_tick) begin
            case(stage)
                GREEN: begin
                    if(phase_id >= 3'd4) begin
                        if(elapsed+1 >= PED_GREEN_SEC) begin
                            stage_n=ALL_RED; elapsed_n=0;
                            level_n=NORMAL; yellow_all_n=0;
                        end else elapsed_n=elapsed+1'b1;
                    end else begin
                        finish_green=(elapsed+1 >= budget_n);
                        if(service_level==NORMAL && elapsed+1 >= cur_phase_min_green &&
                           ((prio_n != 0) || ((ped_n != 0) && !ped_block)))
                            finish_green=1'b1;
                        if(service_level==GENERAL && elapsed+1 >= MIN_GREEN_SEC &&
                           (prio_n[3:2] != 0)) finish_green=1'b1;
                        if(elapsed+1 >= MAX_GREEN_SEC) finish_green=1'b1;
                        // Even a shrunken adaptive target cannot violate minimum.
                        if(finish_green && elapsed+1 >= ((service_level==GENERAL) ? MIN_GREEN_SEC : cur_phase_min_green)) begin
                            stage_n=YELLOW; elapsed_n=0; yellow_all_n=0;
                        end else elapsed_n=elapsed+1'b1;
                    end
                end
                YELLOW: begin
                    if(elapsed+1 >= YELLOW_SEC) begin
                        stage_n=ALL_RED; elapsed_n=0;
                    end else elapsed_n=elapsed+1'b1;
                end
                ALL_RED: begin
                    if(elapsed+1 >= ALL_RED_SEC) begin
                        elapsed_n=0;
                        plan_n=requested_plan;
                        yellow_all_n=0;
                        if(prio_n[3:2] != 0) begin
                            if(prio_n[3:2]==2'b11) chosen_dir=rr_urgent;
                            else chosen_dir=prio_n[3];
                            if(chosen_dir) begin phase_n=3'd2; prio_n[3]=0; end
                            else begin phase_n=3'd0; prio_n[2]=0; end
                            rr_urgent_n=~chosen_dir;
                            level_n=URGENT; stage_n=GREEN;
                            budget_n=bounded_vehicle_time(EMERGENCY_GREEN_SEC);
                            ped_block_n=0;
                        end else if(prio_n[1:0] != 0) begin
                            if(prio_n[1:0]==2'b11) chosen_dir=rr_general;
                            else chosen_dir=prio_n[1];
                            if(chosen_dir) begin phase_n=3'd2; prio_n[1]=0; end
                            else begin phase_n=3'd0; prio_n[0]=0; end
                            rr_general_n=~chosen_dir;
                            level_n=GENERAL; stage_n=GREEN;
                            budget_n=bounded_vehicle_time(BUS_GREEN_SEC);
                            ped_block_n=0;
                        end else if(ped_n != 0 && !ped_block) begin
                            if(ped_n==2'b11) chosen_dir=rr_ped;
                            else chosen_dir=ped_n[1];
                            if(VGA_MODE==0 || requested_plan==2'd2) begin
                                // Night crossings own a full independent 8s
                                // pedestrian green; there is no parallel car.
                                if(chosen_dir) begin phase_n=3'd5; ped_n[1]=0; end
                                else begin phase_n=3'd4; ped_n[0]=0; end
                            end else begin
                                // In daytime serve a queued pedestrian with
                                // its parallel straight movement, never a left.
                                if(chosen_dir) begin
                                    phase_n=3'd2; ped_n[1]=0;
`ifdef TRAFFIC_VGA
                                    budget_n=vga_normal_budget(requested_plan,2'd2,
                                        adapt_enable,q_ns_str,arr_rate_ns);
`else
                                    budget_n=normal_budget(requested_plan,2'd2,
                                        adapt_enable,use_queue_ns,use_flow_ns,
                                        use_prediction,use_prediction_ns,
                                        use_queue_ew,use_prediction_ew,use_forecast_ns,use_forecast_ew);
`endif
                                end else begin
                                    phase_n=3'd0; ped_n[0]=0;
`ifdef TRAFFIC_VGA
                                    budget_n=vga_normal_budget(requested_plan,2'd0,
                                        adapt_enable,q_ew_str,arr_rate_ew);
`else
                                    budget_n=normal_budget(requested_plan,2'd0,
                                        adapt_enable,use_queue_ew,use_flow_ew,
                                        use_prediction,use_prediction_ew,
                                        use_queue_ns,use_prediction_ns,use_forecast_ew,use_forecast_ns);
`endif
                                end
                            end
                            rr_ped_n=~chosen_dir;
                            level_n=NORMAL; stage_n=GREEN;
                            // One ordinary sequence slot follows this request
                            // service, so repeated keys cannot freeze the ring.
                            ped_block_n=1;
                        end else if(requested_plan==2'd2) begin
                            phase_n=3'd0; stage_n=NIGHT_FLASH; level_n=NORMAL;
                            flash_on_n=1;
                        end else begin
                            phase_n={1'b0,normal_next};
                            normal_next_n=normal_next+1'b1;
                            level_n=NORMAL; stage_n=GREEN; ped_block_n=0;
`ifdef TRAFFIC_VGA
                            if(VGA_MODE!=0) begin
                                case(normal_next)
                                    2'd0: budget_n=vga_normal_budget(requested_plan,normal_next,adapt_enable,q_ew_str,arr_rate_ew);
                                    2'd1: budget_n=vga_normal_budget(requested_plan,normal_next,adapt_enable,q_ew_lft,arr_rate_ew);
                                    2'd2: budget_n=vga_normal_budget(requested_plan,normal_next,adapt_enable,q_ns_str,arr_rate_ns);
                                    default: budget_n=vga_normal_budget(requested_plan,normal_next,adapt_enable,q_ns_lft,arr_rate_ns);
                                endcase
                            end else begin
`endif
                            if(normal_next < 2'd2)
                                budget_n=normal_budget(requested_plan,normal_next,
                                    use_adapt,use_queue_ew,use_flow_ew,
                                    use_prediction,use_prediction_ew,
                                    use_queue_ns,use_prediction_ns,use_forecast_ew,use_forecast_ns);
                            else
                                budget_n=normal_budget(requested_plan,normal_next,
                                    use_adapt,use_queue_ns,use_flow_ns,
                                    use_prediction,use_prediction_ns,
                                    use_queue_ew,use_prediction_ew,use_forecast_ns,use_forecast_ew);
`ifdef TRAFFIC_VGA
                            end
`endif
                        end
                    end else elapsed_n=elapsed+1'b1;
                end
                NIGHT_FLASH: begin
                    elapsed_n=0; flash_on_n=~flash_on;
                    // One night-flash interval acts as a crossing cooldown;
                    // there is no ordinary vehicle green in a night plan.
                    ped_block_n=0;
                    if(requested_plan != 2'd2 || prio_n != 0 || ped_n != 0) begin
                        stage_n=YELLOW; yellow_all_n=1;
                    end
                end
                default: begin
                    stage_n=ALL_RED; elapsed_n=0; level_n=NORMAL;
                    phase_n=0; yellow_all_n=0;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            phase_id<=0; stage<=ALL_RED; active_plan<=2'd1;
            service_level<=NORMAL; pending_priority<=0; pending_ped<=0;
            elapsed<=0; normal_next<=0;
            rr_urgent<=0; rr_general<=0; rr_ped<=0; ped_block<=0;
            yellow_all<=0; flash_on<=1;
            green_budget<=bounded_vehicle_time(20);
        end else begin
            phase_id<=phase_n; stage<=stage_n; active_plan<=plan_n;
            service_level<=level_n; pending_priority<=prio_n; pending_ped<=ped_n;
            elapsed<=elapsed_n; normal_next<=normal_next_n;
            rr_urgent<=rr_urgent_n; rr_general<=rr_general_n; rr_ped<=rr_ped_n;
            ped_block<=ped_block_n; yellow_all<=yellow_all_n;
            flash_on<=flash_on_n; green_budget<=budget_n;
        end
    end

    always @* begin
        veh_red=4'b1111; veh_yellow=0; veh_green=0; ped_green=0;
        remaining=0;
        case(stage)
            GREEN: begin
                if(phase_id < 3'd4) begin
                    veh_red[phase_id]=0; veh_green[phase_id]=1;
                    remaining=green_budget-elapsed;
                end else begin
                    if(phase_id==3'd4) ped_green=2'b01;
                    if(phase_id==3'd5) ped_green=2'b10;
                    remaining=PED_GREEN_SEC-elapsed;
                end
            end
            YELLOW: begin
                if(yellow_all) begin veh_red=0; veh_yellow=4'b1111; end
                else if(phase_id < 3'd4) begin
                    veh_red[phase_id]=0; veh_yellow[phase_id]=1;
                end
                remaining=YELLOW_SEC-elapsed;
            end
            ALL_RED: remaining=ALL_RED_SEC-elapsed;
            NIGHT_FLASH: begin
                veh_red=0; veh_yellow={4{flash_on}}; remaining=1;
            end
            default: remaining=ALL_RED_SEC;
        endcase
        if(VGA_MODE!=0 && stage==GREEN && (phase_id==0 || phase_id==2)) begin
            // Parallel pedestrians stop entering two seconds before yellow.
            // 5/4/3s vehicle remaining = flashing 3/2/1s pedestrian remaining.
            if(remaining>2) ped_green=phase_id[1] ? 2'b10 : 2'b01;
        end
        if(remaining < 0) countdown=0;
        else if(remaining > 63) countdown=63;
        else countdown=remaining[5:0];
`ifdef TRAFFIC_VGA
        // Never issue a new VGA queue-service departure token on the exact closing
        // edge that leaves GREEN (into YELLOW/NIGHT), keeping 1:1 stop-line animation
        // conservation exact across Fixed, Pure-Logic, and AI+MPC modes.
        vga_service_green=veh_green;
        if(VGA_MODE!=0 && stage==GREEN && !(stage_n==GREEN && phase_n==phase_id))
            vga_service_green=0;
        phase_total=1; veh_cd_valid=0; ped_cd_valid=0;
        ped_flash=0; ped_countdown=0;
        case(stage)
            GREEN: begin
                if(phase_id<4) begin
                    phase_total=green_budget;
                    veh_cd_valid=phase_id[1] ? 2'b10 : 2'b01;
                    if(VGA_MODE!=0 && (phase_id==0 || phase_id==2) && remaining>2) begin
                        ped_cd_valid=1;
                        ped_countdown=remaining-2;
                        if(remaining<=5) ped_flash=ped_green;
                    end
                end else begin
                    phase_total=(PED_GREEN_SEC>63) ? 6'd63 : PED_GREEN_SEC;
                    if(|ped_green) begin
                        ped_cd_valid=1;ped_countdown=countdown;
                        if(VGA_MODE!=0 && remaining<=3) ped_flash=ped_green;
                    end
                end
            end
            YELLOW: begin
                phase_total=(YELLOW_SEC>63) ? 6'd63 : YELLOW_SEC;
                if(yellow_all) veh_cd_valid=2'b11;
                else if(phase_id<4) veh_cd_valid=phase_id[1] ? 2'b10 : 2'b01;
            end
            ALL_RED: phase_total=(ALL_RED_SEC>63) ? 6'd63 : ALL_RED_SEC;
            default: phase_total=1;
        endcase
        if(phase_total<1) phase_total=1;
        if(phase_total<countdown) phase_total=countdown;
`endif
    end
endmodule
`default_nettype wire
