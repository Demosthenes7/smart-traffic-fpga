`default_nettype none

module traffic_smart #(
    parameter integer CLK_HZ = 50000000,
    parameter integer ENABLE_AI = 1,
    parameter integer AI_GENERATION = 4,
    parameter integer AI_INPUTS = 128,
    parameter integer AI_HIDDEN = 256,
    parameter integer AI_LANES = 128,
    parameter integer AI_MPC_ENABLE = 1,
    parameter integer AI_MPC_HORIZON = 32,
    parameter integer AI_MPC_TERMINAL_WEIGHT = 8,
    parameter integer AI_OWN_HEAD = 0,
    parameter integer AI_OTHER_EVEN_HEAD = 2,
    parameter integer AI_OTHER_ODD_HEAD = 0,
    parameter integer AI_BASE_DELTA = -8,
    parameter integer AI_OWN_QUEUE_Q4 = 8,
    parameter integer AI_OTHER_QUEUE_Q4 = 0,
    parameter integer AI_OWN_FORECAST = 16,
    parameter integer AI_OTHER_FORECAST = 12,
    // Append VGA parameters so original positional AI parameter order is intact.
    parameter integer VGA_MODE = 0,
    parameter integer VGA_LOW_PERIOD_SEC = 6,
    parameter integer VGA_MEDIUM_PERIOD_SEC = 3,
    parameter integer VGA_HIGH_PERIOD_SEC = 2,
    parameter integer VGA_MANUAL_BURST = 1
) (
    input  wire CLOCK_50,
    input  wire [3:0] KEY,
    input  wire [9:0] SW,
    output wire [9:0] LEDR,
    output wire [6:0] HEX0,
    output wire [6:0] HEX1,
    output wire [6:0] HEX2,
    output wire [6:0] HEX3,
    output wire [6:0] HEX4,
    output wire [6:0] HEX5
`ifdef TRAFFIC_VGA
    ,output wire [68:0] video_status,
    output wire [63:0] video_ext
`endif
);
    // Quartus implements this initial value as the FPGA power-up reset state.
    // KEY0 asserts asynchronously; its release traverses both clocked stages.
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] reset_pipe = 2'b11;
    always @(posedge CLOCK_50 or negedge KEY[0]) begin
        if (!KEY[0]) reset_pipe <= 2'b11;
        else reset_pipe <= {reset_pipe[0], 1'b0};
    end
    wire rst = reset_pipe[1];

    // Initial power-up reset does not change the epoch. Each subsequent
    // sampled rst assertion flips it once, independent of how long KEY0 is held.
    // The two-stage reset pipe makes even a brief KEY0 assertion observable.
    reg ctrl_reset_epoch = 1'b0;
    reg reset_was_asserted = 1'b1;
    reg reset_initialization_complete = 1'b0;
    always @(posedge CLOCK_50) begin
        if (!rst) reset_initialization_complete <= 1'b1;
        if (VGA_MODE != 0 && reset_initialization_complete && rst && !reset_was_asserted)
            ctrl_reset_epoch <= ~ctrl_reset_epoch;
        reset_was_asserted <= rst;
    end

    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [9:0] sw_meta;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [9:0] sw_sync;
    always @(posedge CLOCK_50) begin
        if (rst) begin
            sw_meta <= 10'd0;
            sw_sync <= 10'd0;
        end else begin
            sw_meta <= SW;
            sw_sync <= sw_meta;
        end
    end

    wire base_sec_tick,base_half_tick,base_quarter_tick;
    wire fast_2x=(VGA_MODE!=0) && (sw_sync[1:0]==2'b11);
    wire sec_tick=fast_2x?(base_sec_tick|base_half_tick):base_sec_tick;
    wire half_tick=fast_2x?base_quarter_tick:base_half_tick;
    smart_timebase #(.CLK_HZ(CLK_HZ)) u_timebase (
        .clk(CLOCK_50), .rst(rst), .sec_tick(base_sec_tick)
    );

    // Same reset and same divisor as u_timebase: halfway and one-second
    // enables are registered on their respective counter boundaries. Neither
    // enable creates a clock; odd divisors use floor(CLK_HZ/2) for halfway.
    vga_half_second_enable #(.CLK_HZ(CLK_HZ)) u_half_timebase (
        .clk(CLOCK_50),.rst(rst),.half_tick(base_half_tick),.quarter_tick(base_quarter_tick)
    );

    wire priority_pulse;
    wire ped_pulse;
    wire arrival_pulse;
    wire priority_pressed;
    wire ped_pressed;
    wire arrival_pressed;
    smart_button #(.CLK_HZ(CLK_HZ), .DEBOUNCE_MS(20)) u_priority (
        .clk(CLOCK_50), .rst(rst), .button_n(KEY[1]),
        .pulse(priority_pulse), .pressed(priority_pressed)
    );
    smart_button #(.CLK_HZ(CLK_HZ), .DEBOUNCE_MS(20)) u_ped (
        .clk(CLOCK_50), .rst(rst), .button_n(KEY[2]),
        .pulse(ped_pulse), .pressed(ped_pressed)
    );
    smart_button #(.CLK_HZ(CLK_HZ), .DEBOUNCE_MS(20)) u_arrival (
        .clk(CLOCK_50), .rst(rst), .button_n(KEY[3]),
        .pulse(arrival_pulse), .pressed(arrival_pressed)
    );

    // VGA event attributes occupy SW3:2; frozen legacy urgency stays on SW4.
    wire prio_urgent_sel = (VGA_MODE != 0) ? sw_sync[3] : sw_sync[4];
    wire [3:0] priority_req = priority_pulse ?
        (prio_urgent_sel ? (sw_sync[2] ? 4'b1000 : 4'b0100)
                    : (sw_sync[2] ? 4'b0010 : 4'b0001)) : 4'b0000;
    wire [1:0] ped_req = ped_pulse ?
        (sw_sync[2] ? 2'b10 : 2'b01) : 2'b00;
    // Auto-arrival tokens are combinationally present on exactly the same
    // sec_tick edge that the statistics block publishes. Do not register these
    // for another clock, which would put them into the wrong counting window.
    // VGA SW9:8 select the control layer; SW8 enables runtime AI. Manual arrivals and selected
    // HEX5:4 diagnostics share SW2; the frozen legacy mapping remains SW3.
    wire ai_runtime_en=(ENABLE_AI!=0) && ((VGA_MODE==0)?1'b1:sw_sync[8]);
    wire manual_direction=(VGA_MODE!=0)?sw_sync[2]:sw_sync[3];
    wire [3:0] arrival_ew = (sec_tick ? {2'b00, sw_sync[6:5]} : 4'd0)
                          + ((arrival_pulse && !manual_direction) ? 4'd1 : 4'd0);
    wire [3:0] arrival_ns = (sec_tick ? {2'b00, sw_sync[8:7]} : 4'd0)
                          + ((arrival_pulse && manual_direction) ? 4'd1 : 4'd0);

    wire [3:0] veh_red;
    wire [3:0] veh_yellow;
    wire [3:0] veh_green;
    wire [3:0] vga_service_green;
`ifndef TRAFFIC_VGA
    assign vga_service_green=veh_green;
`endif
    wire [1:0] ped_green;
    wire [2:0] phase_id;
    wire [2:0] stage;
    wire [5:0] countdown;
    wire [1:0] active_plan;
    wire [1:0] service_level;
    wire [3:0] pending_priority;
    wire [1:0] pending_ped;
    wire [5:0] elapsed;
    wire [7:0] queue_ew;
    wire [7:0] queue_ns;
    wire [7:0] flow_ew;
    wire [7:0] flow_ns;
    wire stats_valid;
    wire prediction_valid, prediction_ready, predictor_busy;
    wire [5:0] q_ew_str,q_ew_lft,q_ns_str,q_ns_lft;
    wire [3:0] depart_toggle;
    wire [1:0] manual_lane_is_left,manual_arrival_toggle;
    // Contiguous VGA traffic band: SW7:6 north-south, SW5:4 east-west.
    wire [1:0] arr_rate_ew=(VGA_MODE!=0)?sw_sync[5:4]:sw_sync[6:5];
    wire [1:0] arr_rate_ns=(VGA_MODE!=0)?sw_sync[7:6]:sw_sync[8:7];
`ifdef TRAFFIC_VGA
    wire [5:0] phase_total,ped_countdown;
    wire [1:0] veh_cd_valid,ped_flash;
    wire ped_cd_valid;
    assign video_status={veh_red,veh_yellow,veh_green,ped_green,
        phase_id,stage,countdown,active_plan,service_level,
        pending_priority,pending_ped,queue_ew,queue_ns,flow_ew,flow_ns,sw_sync[9]};
    // Frozen 64-bit backend/frontend contract, MSB to LSB. Legacy mode
    // publishes no extension state; its original 69-bit status is unchanged.
    assign video_ext=(VGA_MODE==0) ? 64'd0 :
        {7'd0,fast_2x,(ai_runtime_en && sw_sync[9] && prediction_ready),(ai_runtime_en && sw_sync[9]),depart_toggle,manual_lane_is_left,
         q_ns_lft,q_ns_str,q_ew_lft,q_ew_str,ctrl_reset_epoch,
         arr_rate_ns,arr_rate_ew,manual_arrival_toggle,
         veh_cd_valid,ped_cd_valid,ped_flash,ped_countdown,phase_total};
`endif

    // Preserve the original u_stats hierarchy and implementation for frozen
    // AI/board regressions. Its outputs are selected only in legacy mode.
    wire [7:0] legacy_flow_ew,legacy_flow_ns,legacy_queue_ew,legacy_queue_ns;
    wire legacy_stats_valid;
    smart_flow_stats u_stats (
        .clk(CLOCK_50), .rst(rst), .sec_tick(sec_tick),
        .arrival_ew(arrival_ew), .arrival_ns(arrival_ns),
        .serve_ew(|veh_green[1:0]), .serve_ns(|veh_green[3:2]),
        .flow_ew(legacy_flow_ew), .flow_ns(legacy_flow_ns),
        .queue_ew(legacy_queue_ew), .queue_ns(legacy_queue_ns), .stats_valid(legacy_stats_valid)
    );
    generate if (VGA_MODE==0) begin: g_legacy_statistics
        assign flow_ew=legacy_flow_ew;assign flow_ns=legacy_flow_ns;
        assign queue_ew=legacy_queue_ew;assign queue_ns=legacy_queue_ns;
        assign stats_valid=legacy_stats_valid;
        assign q_ew_str=0;assign q_ew_lft=0;assign q_ns_str=0;assign q_ns_lft=0;
        assign depart_toggle=0;assign manual_lane_is_left=0;assign manual_arrival_toggle=0;
    end else begin: g_vga_statistics
        vga_queue_stats #(.LOW_PERIOD_SEC(VGA_LOW_PERIOD_SEC),
            .MID_PERIOD_SEC(VGA_MEDIUM_PERIOD_SEC),.HIGH_PERIOD_SEC(VGA_HIGH_PERIOD_SEC),
            .VGA_MANUAL_BURST(VGA_MANUAL_BURST)) u_vga_stats (
            .clk(CLOCK_50),.rst(rst),.sec_tick(sec_tick),.half_tick(half_tick),
            .arr_rate_ew(arr_rate_ew),.arr_rate_ns(arr_rate_ns),
            .manual_pulse(arrival_pulse),.manual_dir(manual_direction),.veh_green(vga_service_green),.stage(stage),.active_plan(active_plan),
            .q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft),.q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),
            .queue_ew(queue_ew),.queue_ns(queue_ns),.flow_ew(flow_ew),.flow_ns(flow_ns),
            .stats_valid(stats_valid),.depart_toggle(depart_toggle),
            .manual_lane_is_left(manual_lane_is_left),.manual_arrival_toggle(manual_arrival_toggle)
        );
    end endgenerate

    // The display/accounting flows remain exact. Only model inputs are bounded
    // to its trained 0..15 domain so manual bursts cannot invalidate history.
    wire [7:0] ai_flow_ew=(VGA_MODE!=0 && flow_ew>8'd15)?8'd15:flow_ew;
    wire [7:0] ai_flow_ns=(VGA_MODE!=0 && flow_ns>8'd15)?8'd15:flow_ns;
    wire [7:0] predicted_ew, predicted_ns;
    wire [31:0] forecast_ew, forecast_ns;
    wire control_prediction_valid,control_prediction_ready;
    wire [31:0] control_forecast_ew,control_forecast_ns;
    wire [1:0] control_forecast_source;
    wire [7:0] control_valid_samples;
    wire mpc_budget_valid,mpc_budget_ready,mpc_busy;
    wire [5:0] mpc_budget;
    wire [1:0] mpc_budget_phase;
    generate if(ENABLE_AI != 0) begin: g_ai
      if(AI_GENERATION >= 3) begin: g_v3
        smart_flow_predictor_v3 #(.INPUTS(AI_INPUTS),.HIDDEN(AI_HIDDEN),.LANES(AI_LANES),
          .WEIGHTS_FILE((AI_GENERATION>=4)?"ai/model/weights_v4.hex":"ai/model/weights_v3.hex")) u_predictor (
            .clk(CLOCK_50),.rst(rst),.stats_valid(stats_valid),.flow_ew(ai_flow_ew),.flow_ns(ai_flow_ns),
            .prediction_valid(prediction_valid),.prediction_ready(prediction_ready),
            .predicted_ew(predicted_ew),.predicted_ns(predicted_ns),.busy(predictor_busy),
            .forecast_ew(forecast_ew),.forecast_ns(forecast_ns)
        );
      end else begin: g_v2
        smart_flow_predictor u_predictor (
            .clk(CLOCK_50), .rst(rst), .stats_valid(stats_valid),
            .flow_ew(ai_flow_ew), .flow_ns(ai_flow_ns),
            .prediction_valid(prediction_valid), .prediction_ready(prediction_ready),
            .predicted_ew(predicted_ew), .predicted_ns(predicted_ns), .busy(predictor_busy)
        );
        assign forecast_ew={4{predicted_ew}};
        assign forecast_ns={4{predicted_ns}};
      end
    end else begin: g_no_ai
        assign prediction_valid=1'b0;
        assign prediction_ready=1'b0;
        assign predicted_ew=8'd0;
        assign predicted_ns=8'd0;
        assign predictor_busy=1'b0;
        assign forecast_ew=32'd0;
        assign forecast_ns=32'd0;
    end endgenerate

    generate if(ENABLE_AI!=0 && AI_GENERATION>=4) begin: g_bootstrap_v4
        smart_forecast_bootstrap_v4 publisher (
            .clk(CLOCK_50),.rst(rst),.stats_valid(stats_valid),.flow_ew(ai_flow_ew),.flow_ns(ai_flow_ns),
            .neural_busy(predictor_busy),.neural_valid(prediction_valid),.neural_ready(prediction_ready),
            .neural_forecast_ew(forecast_ew),.neural_forecast_ns(forecast_ns),
            .forecast_valid(control_prediction_valid),.forecast_ready(control_prediction_ready),
            .forecast_ew(control_forecast_ew),.forecast_ns(control_forecast_ns),
            .forecast_source(control_forecast_source),.valid_samples(control_valid_samples)
        );
    end else begin: g_no_bootstrap_v4
        assign control_prediction_valid=prediction_valid;assign control_prediction_ready=prediction_ready;
        assign control_forecast_ew=forecast_ew;assign control_forecast_ns=forecast_ns;
        assign control_forecast_source=0;assign control_valid_samples=0;
    end endgenerate

    // VGA green demand is movement-specific; the opposing red axis keeps
    // its full backlog. Frozen legacy MPC retains the aggregate-axis inputs.
    wire [7:0] mpc_queue_ew = (VGA_MODE == 0) ? queue_ew :
        (phase_id == 3'd0) ? {2'd0, q_ew_str} :
        (phase_id == 3'd1) ? {2'd0, q_ew_lft} : queue_ew;
    wire [7:0] mpc_queue_ns = (VGA_MODE == 0) ? queue_ns :
        (phase_id == 3'd2) ? {2'd0, q_ns_str} :
        (phase_id == 3'd3) ? {2'd0, q_ns_lft} : queue_ns;

    generate if(ENABLE_AI!=0 && AI_GENERATION>=3 && AI_MPC_ENABLE!=0) begin: g_mpc
        smart_green_mpc #(.HORIZON(AI_MPC_HORIZON),.TERMINAL_WEIGHT(AI_MPC_TERMINAL_WEIGHT),.LANES(8),
            .LEFT_MIN_GREEN((VGA_MODE!=0)?5:15)) u_planner (
            .clk(CLOCK_50),.rst(rst),.invalidate(stats_valid || !control_prediction_ready || !ai_runtime_en),
            .start(ai_runtime_en && control_prediction_valid && control_prediction_ready && stage==0 && phase_id<4 && service_level==0),
            .phase(phase_id[1:0]),.elapsed(elapsed),.queue_ew(mpc_queue_ew),.queue_ns(mpc_queue_ns),
            .forecast_ew(control_forecast_ew),.forecast_ns(control_forecast_ns),
            .budget_valid(mpc_budget_valid),.budget_ready(mpc_budget_ready),
            .budget(mpc_budget),.budget_phase(mpc_budget_phase),.busy(mpc_busy)
        );
    end else begin: g_no_mpc
        assign mpc_budget_valid=0;assign mpc_budget_ready=0;assign mpc_budget=0;
        assign mpc_budget_phase=0;assign mpc_busy=0;
    end endgenerate

    // Runtime-off cancels pending MPC work and prevents both fresh and held
    // planner qualifications from reaching the VGA core. The NN publisher
    // continues warming its real history in all three operator layers.
    wire core_mpc_budget_valid=mpc_budget_valid && ai_runtime_en;
    wire core_mpc_budget_available=mpc_budget_ready && ai_runtime_en;

    // V2 model and differential-forecast timing were frozen on independent
    // closed-loop validation; the ordinary safety state machine is shared.
    smart_traffic_core #(.VGA_MODE(VGA_MODE),.VGA_LOW_PERIOD_SEC(VGA_LOW_PERIOD_SEC),
        .VGA_MEDIUM_PERIOD_SEC(VGA_MEDIUM_PERIOD_SEC),.VGA_HIGH_PERIOD_SEC(VGA_HIGH_PERIOD_SEC),
        .PREDICTION_FRAC_BITS(4), .PREDICTION_MODE((ENABLE_AI==0)?0:((AI_GENERATION>=3)?((AI_MPC_ENABLE!=0)?5:4):3)),
        .PRESSURE_BASE_DELTA(AI_BASE_DELTA), .PRESSURE_OWN_QUEUE_Q4(AI_OWN_QUEUE_Q4),
        .PRESSURE_OTHER_QUEUE_Q4(AI_OTHER_QUEUE_Q4), .PRESSURE_OWN_FORECAST(AI_OWN_FORECAST),
        .PRESSURE_OTHER_FORECAST(AI_OTHER_FORECAST),.PREDICTION_OWN_HEAD(AI_OWN_HEAD),
        .PREDICTION_OTHER_EVEN_HEAD(AI_OTHER_EVEN_HEAD),.PREDICTION_OTHER_ODD_HEAD(AI_OTHER_ODD_HEAD)) u_core (
        .clk(CLOCK_50), .rst(rst), .sec_tick(sec_tick),
        .plan_req(sw_sync[1:0]), .adapt_enable(sw_sync[9]),
        .priority_req(priority_req), .ped_req(ped_req),
        .queue_ew(queue_ew), .queue_ns(queue_ns),
        .flow_ew(flow_ew), .flow_ns(flow_ns), .stats_valid(stats_valid),
        .prediction_valid(control_prediction_valid), .prediction_available(control_prediction_ready),
        .predicted_ew(control_forecast_ew[7:0]), .predicted_ns(control_forecast_ns[7:0]),
        .forecast_ew(control_forecast_ew),.forecast_ns(control_forecast_ns),
        .adaptive_budget_valid(core_mpc_budget_valid),.adaptive_budget_available(core_mpc_budget_available),
        .adaptive_budget(mpc_budget),.adaptive_budget_phase(mpc_budget_phase),
        .veh_red(veh_red), .veh_yellow(veh_yellow), .veh_green(veh_green),
        .ped_green(ped_green), .phase_id(phase_id), .stage(stage),
        .countdown(countdown), .active_plan(active_plan),
        .service_level(service_level), .pending_priority(pending_priority),
        .pending_ped(pending_ped), .elapsed(elapsed)
`ifdef TRAFFIC_VGA
        ,.q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft),.q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),
        .arr_rate_ew(arr_rate_ew),.arr_rate_ns(arr_rate_ns),
        .phase_total(phase_total),.veh_cd_valid(veh_cd_valid),.ped_cd_valid(ped_cd_valid),
        .ped_flash(ped_flash),.ped_countdown(ped_countdown),.vga_service_green(vga_service_green)
`endif
    );

    reg heartbeat;
    always @(posedge CLOCK_50) begin
        if (rst) heartbeat <= 1'b0;
        else if (sec_tick) heartbeat <= ~heartbeat;
    end
    assign LEDR[3:0] = veh_green;
    assign LEDR[4] = |veh_yellow;
    assign LEDR[5] = ped_green[0];
    assign LEDR[6] = ped_green[1];
    assign LEDR[7] = (stage == 3'd0) && (service_level != 2'd0);
    assign LEDR[8] = (stage == 3'd3);
    assign LEDR[9] = (ai_runtime_en && AI_GENERATION>=3 && sw_sync[9] && prediction_ready) ? 1'b1 : heartbeat;

    wire [5:0] countdown_tens_full = countdown / 6'd10;
    wire [5:0] countdown_units_full = countdown % 6'd10;
    wire [3:0] countdown_tens = countdown_tens_full[3:0];
    wire [3:0] countdown_units = countdown_units_full[3:0];
    wire [3:0] display_queue_ew = (queue_ew > 8'd15) ? 4'hf : queue_ew[3:0];
    wire [3:0] display_queue_ns = (queue_ns > 8'd15) ? 4'hf : queue_ns[3:0];
    smart_hex7 u_hex0 (.value(countdown_units), .segments_n(HEX0));
    smart_hex7 u_hex1 (.value(countdown_tens), .segments_n(HEX1));
    smart_hex7 u_hex2 (.value({1'b0,phase_id}), .segments_n(HEX2));
    smart_hex7 u_hex3 (.value({2'b00,active_plan}), .segments_n(HEX3));
    wire debug_forecast=(VGA_MODE!=0)?(ai_runtime_en && arrival_pressed):
        (ENABLE_AI!=0 && AI_GENERATION>=3 && arrival_pressed);
    wire [7:0] debug_rate_q4=manual_direction?forecast_ns[31:24]:forecast_ew[31:24];
    wire [6:0] normal_hex4,normal_hex5,forecast_hex4,forecast_hex5;
    smart_hex7 u_hex4 (.value(display_queue_ew), .segments_n(normal_hex4));
    smart_hex7 u_hex5 (.value(display_queue_ns), .segments_n(normal_hex5));
    smart_hex7 u_forecast_hex4 (.value(debug_rate_q4[3:0]),.segments_n(forecast_hex4));
    smart_hex7 u_forecast_hex5 (.value(debug_rate_q4[7:4]),.segments_n(forecast_hex5));
    // VGA uses HEX5:4 as one complete hexadecimal queue byte. SW2 selects
    // EW=0 / NS=1, matching the manual-arrival selector. With runtime AI on,
    // held KEY3 shows the real NN forecast byte (or dashes before readiness).
    // Legacy AI retains
    // one capped queue nibble per axis and its held-KEY3 forecast diagnostic.
    wire [7:0] vga_display_queue=sw_sync[2]?queue_ns:queue_ew;
    wire [6:0] vga_queue_hex4,vga_queue_hex5;
    smart_hex7 u_vga_queue_hex4(.value(vga_display_queue[3:0]),.segments_n(vga_queue_hex4));
    smart_hex7 u_vga_queue_hex5(.value(vga_display_queue[7:4]),.segments_n(vga_queue_hex5));
    assign HEX4=(VGA_MODE!=0)?(debug_forecast?(prediction_ready?forecast_hex4:7'h3f):vga_queue_hex4):
        (debug_forecast?(prediction_ready?forecast_hex4:7'h3f):normal_hex4);
    assign HEX5=(VGA_MODE!=0)?(debug_forecast?(prediction_ready?forecast_hex5:7'h3f):vga_queue_hex5):
        (debug_forecast?(prediction_ready?forecast_hex5:7'h3f):normal_hex5);
endmodule

// Dedicated enable generator preserves the legacy smart_timebase interface.
// Its counter is phase-aligned with u_timebase by construction: both count
// 0..CLK_HZ-1 from the same synchronous reset. The sec pulse is not fed back,
// which would introduce one cycle of rephasing after a registered sec_tick.
module vga_half_second_enable #(
    parameter integer CLK_HZ=50000000
)(
    input wire clk,rst,
    output reg half_tick,
    output reg quarter_tick
);
    function integer count_width;
        input integer n;
        integer value;
        begin
            value=n-1;count_width=0;
            while(value>0)begin count_width=count_width+1;value=value>>1;end
            if(count_width<1)count_width=1;
        end
    endfunction
    localparam integer DIVISOR=(CLK_HZ<1)?1:CLK_HZ;
    localparam integer HALF_POINT=(DIVISOR>1)?DIVISOR/2:1;
    localparam integer QUARTER_POINT=(DIVISOR>=4)?DIVISOR/4:1;
    localparam integer THREE_QUARTER_POINT=(DIVISOR>=4)?(3*DIVISOR)/4:1;
    localparam integer WIDTH=count_width(DIVISOR);
    reg [WIDTH-1:0] counter;
    always @(posedge clk)begin
        if(rst)begin counter<=0;half_tick<=0;quarter_tick<=0;end
        else begin
            half_tick<=(DIVISOR>1 && counter==HALF_POINT-1);
            quarter_tick<=(DIVISOR>=4 &&
                (counter==QUARTER_POINT-1 || counter==THREE_QUARTER_POINT-1));
            if(counter==DIVISOR-1)counter<=0;
            else counter<=counter+1'b1;
        end
    end
endmodule

`default_nettype wire
