`default_nettype none

module traffic_smart #(
    parameter integer CLK_HZ = 50000000,
    parameter integer ENABLE_AI = 1,
    parameter integer VGA_MODE = 0,
    parameter integer DEMO_PEDESTRIANS = 1,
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
    parameter integer AI_OTHER_FORECAST = 12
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
    output wire [31:0] video_auxiliary,
    input wire clearance_busy,
    input wire [3:0] departed_ew, departed_ns,
    input wire [1:0] ped_served
`endif
);
    // Quartus implements this initial value as the FPGA power-up reset state.
    // KEY0 asserts asynchronously; its release traverses both clocked stages.
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] reset_pipe = 2'b11;
    generate if (VGA_MODE != 0) begin: g_vga_power_reset
        always @(posedge CLOCK_50) reset_pipe <= {reset_pipe[0], 1'b0};
    end else begin: g_legacy_reset
        always @(posedge CLOCK_50 or negedge KEY[0]) begin
            if (!KEY[0]) reset_pipe <= 2'b11;
            else reset_pipe <= {reset_pipe[0], 1'b0};
        end
    end endgenerate
    wire control_reset;
    wire rst = reset_pipe[1] | control_reset;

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

    wire sec_tick;
    smart_timebase #(.CLK_HZ(CLK_HZ)) u_timebase (
        .clk(CLOCK_50), .rst(rst), .sec_tick(sec_tick)
    );

    wire priority_pulse;
    wire ped_pulse;
    wire arrival_pulse;
    wire priority_pressed;
    wire ped_pressed;
    wire arrival_pressed;
    generate if (VGA_MODE == 0) begin: g_legacy_buttons
    assign control_reset=1'b0;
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

    end endgenerate
    wire [3:0] priority_req;
    wire [1:0] ped_req, selected_plan;
    wire selected_adaptive;
    wire [3:0] arrival_ew, arrival_ns;
    wire [2:0] control_group;
    wire [1:0] rate_ew,rate_ns,manual_override;
    reg reset_epoch=0;
    reg [7:0] pedestrian_generation_ew, pedestrian_generation_ns;
    reg [1:0] departure_ack_ew, departure_ack_ns;
    wire [7:0] published_generation_ew=pedestrian_generation_ew+{7'd0,ped_req[0]};
    wire [7:0] published_generation_ns=pedestrian_generation_ns+{7'd0,ped_req[1]};
    reg [3:0] demo_second;
    generate if (VGA_MODE == 0) begin: g_legacy_commands
    assign priority_req = priority_pulse ?
        (sw_sync[4] ? (sw_sync[2] ? 4'b1000 : 4'b0100)
                    : (sw_sync[2] ? 4'b0010 : 4'b0001)) : 4'b0000;
    assign ped_req = ped_pulse ?
        (sw_sync[2] ? 2'b10 : 2'b01) : 2'b00;
    // Auto-arrival tokens are combinationally present on exactly the same
    // sec_tick edge that the statistics block publishes. Do not register these
    // for another clock, which would put them into the wrong counting window.
    assign arrival_ew = (sec_tick ? {2'b00, sw_sync[6:5]} : 4'd0)
                          + ((arrival_pulse && !sw_sync[3]) ? 4'd1 : 4'd0);
    assign arrival_ns = (sec_tick ? {2'b00, sw_sync[8:7]} : 4'd0)
                          + ((arrival_pulse && sw_sync[3]) ? 4'd1 : 4'd0);
    assign selected_plan=sw_sync[1:0];
    assign selected_adaptive=sw_sync[9];
    assign control_group=0; assign rate_ew=0; assign rate_ns=0; assign manual_override=0;
    end else begin: g_vga_commands
        wire [1:0] manual_ped;
        vga_board_control #(.CLK_HZ(CLK_HZ)) controls (
            .clk(CLOCK_50),.power_reset(reset_pipe[1]),.KEY(KEY),.SW(SW),.sec_tick(sec_tick),
            .control_reset(control_reset),.priority_req(priority_req),.ped_req(manual_ped),
            .plan_req(selected_plan),.adaptive(selected_adaptive),
            .arrival_ew(arrival_ew),.arrival_ns(arrival_ns),.group_id(control_group),
            .rate_ew(rate_ew),.rate_ns(rate_ns),.manual_override(manual_override));
        // New V5 demonstration defaults: one arrival/s per axis and one
        // pedestrian request per axis every 12 s, offset by six seconds.
        always @(posedge CLOCK_50) begin
            if (rst) demo_second<=0;
            else if (sec_tick) demo_second<=(demo_second==11)?0:demo_second+1'b1;
            if (control_reset) reset_epoch<=~reset_epoch;
        end
        assign ped_req=manual_ped | ((DEMO_PEDESTRIANS!=0) ?
            {sec_tick && demo_second==11, sec_tick && demo_second==5} : 2'b00);
        always @(posedge CLOCK_50) begin
            if(rst) begin
                pedestrian_generation_ew<=0;pedestrian_generation_ns<=0;
                departure_ack_ew<=0;departure_ack_ns<=0;
            end
            else begin
`ifdef TRAFFIC_VGA
                departure_ack_ew<=departure_ack_ew+departed_ew[1:0];
                departure_ack_ns<=departure_ack_ns+departed_ns[1:0];
`endif
                if(ped_req[0]) pedestrian_generation_ew<=pedestrian_generation_ew+1'b1;
                if(ped_req[1]) pedestrian_generation_ns<=pedestrian_generation_ns+1'b1;
            end
        end
        assign priority_pulse=0; assign ped_pulse=0; assign arrival_pulse=0;
        assign priority_pressed=0; assign ped_pressed=0; assign arrival_pressed=0;
    end endgenerate

    wire [3:0] veh_red;
    wire [3:0] veh_yellow;
    wire [3:0] veh_green;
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
    wire [1:0] ped_admit;
`ifdef TRAFFIC_VGA
    assign video_status={veh_red,veh_yellow,veh_green,ped_green,
        phase_id,stage,countdown,active_plan,service_level,
        pending_priority,pending_ped,queue_ew,queue_ns,flow_ew,flow_ns,selected_adaptive};
    assign video_auxiliary={departure_ack_ns,departure_ack_ew,published_generation_ns,published_generation_ew,
        reset_epoch,manual_override,rate_ns,rate_ew,control_group,ped_admit};
`endif

    generate if (VGA_MODE == 0) begin: g_legacy_stats
    smart_flow_stats u_stats (
        .clk(CLOCK_50), .rst(rst), .sec_tick(sec_tick),
        .arrival_ew(arrival_ew), .arrival_ns(arrival_ns),
        .serve_ew(|veh_green[1:0]), .serve_ns(|veh_green[3:2]),
        .flow_ew(flow_ew), .flow_ns(flow_ns),
        .queue_ew(queue_ew), .queue_ns(queue_ns), .stats_valid(stats_valid)
    );
    end else begin: g_vga_stats
`ifdef TRAFFIC_VGA
        vga_flow_stats u_stats(.clk(CLOCK_50),.rst(rst),.sec_tick(sec_tick),
            .arrival_ew(arrival_ew),.arrival_ns(arrival_ns),
            .departed_ew(departed_ew),.departed_ns(departed_ns),
            .flow_ew(flow_ew),.flow_ns(flow_ns),.queue_ew(queue_ew),.queue_ns(queue_ns),
            .stats_valid(stats_valid));
`endif
    end endgenerate

    wire prediction_valid, prediction_ready, predictor_busy;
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
            .clk(CLOCK_50),.rst(rst),.stats_valid(stats_valid),.flow_ew(flow_ew),.flow_ns(flow_ns),
            .prediction_valid(prediction_valid),.prediction_ready(prediction_ready),
            .predicted_ew(predicted_ew),.predicted_ns(predicted_ns),.busy(predictor_busy),
            .forecast_ew(forecast_ew),.forecast_ns(forecast_ns)
        );
      end else begin: g_v2
        smart_flow_predictor u_predictor (
            .clk(CLOCK_50), .rst(rst), .stats_valid(stats_valid),
            .flow_ew(flow_ew), .flow_ns(flow_ns),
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
            .clk(CLOCK_50),.rst(rst),.stats_valid(stats_valid),.flow_ew(flow_ew),.flow_ns(flow_ns),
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

    generate if(ENABLE_AI!=0 && AI_GENERATION>=3 && AI_MPC_ENABLE!=0) begin: g_mpc
        smart_green_mpc #(.HORIZON(AI_MPC_HORIZON),.TERMINAL_WEIGHT(AI_MPC_TERMINAL_WEIGHT),.LANES(8)) u_planner (
            .clk(CLOCK_50),.rst(rst),.invalidate(stats_valid || !control_prediction_ready),
            .start(control_prediction_valid && control_prediction_ready && stage==0 && phase_id<4 && service_level==0),
            .phase(phase_id[1:0]),.elapsed(elapsed),.queue_ew(queue_ew),.queue_ns(queue_ns),
            .forecast_ew(control_forecast_ew),.forecast_ns(control_forecast_ns),
            .budget_valid(mpc_budget_valid),.budget_ready(mpc_budget_ready),
            .budget(mpc_budget),.budget_phase(mpc_budget_phase),.busy(mpc_busy)
        );
    end else begin: g_no_mpc
        assign mpc_budget_valid=0;assign mpc_budget_ready=0;assign mpc_budget=0;
        assign mpc_budget_phase=0;assign mpc_busy=0;
    end endgenerate

    // V2 model and differential-forecast timing were frozen on independent
    // closed-loop validation; the ordinary safety state machine is shared.
    smart_traffic_core #(.VGA_MODE(VGA_MODE), .PREDICTION_FRAC_BITS(4), .PREDICTION_MODE((ENABLE_AI==0)?0:((AI_GENERATION>=3)?((AI_MPC_ENABLE!=0)?5:4):3)),
        .PRESSURE_BASE_DELTA(AI_BASE_DELTA), .PRESSURE_OWN_QUEUE_Q4(AI_OWN_QUEUE_Q4),
        .PRESSURE_OTHER_QUEUE_Q4(AI_OTHER_QUEUE_Q4), .PRESSURE_OWN_FORECAST(AI_OWN_FORECAST),
        .PRESSURE_OTHER_FORECAST(AI_OTHER_FORECAST),.PREDICTION_OWN_HEAD(AI_OWN_HEAD),
        .PREDICTION_OTHER_EVEN_HEAD(AI_OTHER_EVEN_HEAD),.PREDICTION_OTHER_ODD_HEAD(AI_OTHER_ODD_HEAD)) u_core (
        .clk(CLOCK_50), .rst(rst), .sec_tick(sec_tick),
        .plan_req(selected_plan), .adapt_enable(selected_adaptive),
`ifdef TRAFFIC_VGA
        .clearance_busy(clearance_busy),.ped_served(ped_served),
`else
        .clearance_busy(1'b0),.ped_served(2'b00),
`endif
        .ped_admit(ped_admit),
        .priority_req(priority_req), .ped_req(ped_req),
        .queue_ew(queue_ew), .queue_ns(queue_ns),
        .flow_ew(flow_ew), .flow_ns(flow_ns), .stats_valid(stats_valid),
        .prediction_valid(control_prediction_valid), .prediction_available(control_prediction_ready),
        .predicted_ew(control_forecast_ew[7:0]), .predicted_ns(control_forecast_ns[7:0]),
        .forecast_ew(control_forecast_ew),.forecast_ns(control_forecast_ns),
        .adaptive_budget_valid(mpc_budget_valid),.adaptive_budget_available(mpc_budget_ready),
        .adaptive_budget(mpc_budget),.adaptive_budget_phase(mpc_budget_phase),
        .veh_red(veh_red), .veh_yellow(veh_yellow), .veh_green(veh_green),
        .ped_green(ped_green), .phase_id(phase_id), .stage(stage),
        .countdown(countdown), .active_plan(active_plan),
        .service_level(service_level), .pending_priority(pending_priority),
        .pending_ped(pending_ped), .elapsed(elapsed)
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
    assign LEDR[9] = (ENABLE_AI!=0 && AI_GENERATION>=3 && sw_sync[9] && prediction_ready) ? 1'b1 : heartbeat;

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
    wire debug_forecast=(ENABLE_AI!=0 && AI_GENERATION>=3 && arrival_pressed);
    wire [7:0] debug_rate_q4=sw_sync[3]?forecast_ns[31:24]:forecast_ew[31:24];
    wire [6:0] normal_hex4,normal_hex5,forecast_hex4,forecast_hex5;
    smart_hex7 u_hex4 (.value(display_queue_ew), .segments_n(normal_hex4));
    smart_hex7 u_hex5 (.value(display_queue_ns), .segments_n(normal_hex5));
    smart_hex7 u_forecast_hex4 (.value(debug_rate_q4[3:0]),.segments_n(forecast_hex4));
    smart_hex7 u_forecast_hex5 (.value(debug_rate_q4[7:4]),.segments_n(forecast_hex5));
    assign HEX4=debug_forecast?(prediction_ready?forecast_hex4:7'h3f):normal_hex4;
    assign HEX5=debug_forecast?(prediction_ready?forecast_hex5:7'h3f):normal_hex5;
endmodule

`default_nettype wire
