`default_nettype none

module traffic_smart #(
    parameter integer CLK_HZ = 50000000,
    parameter integer ENABLE_AI = 1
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

    wire [3:0] priority_req = priority_pulse ?
        (sw_sync[4] ? (sw_sync[2] ? 4'b1000 : 4'b0100)
                    : (sw_sync[2] ? 4'b0010 : 4'b0001)) : 4'b0000;
    wire [1:0] ped_req = ped_pulse ?
        (sw_sync[2] ? 2'b10 : 2'b01) : 2'b00;
    // Auto-arrival tokens are combinationally present on exactly the same
    // sec_tick edge that the statistics block publishes. Do not register these
    // for another clock, which would put them into the wrong counting window.
    wire [3:0] arrival_ew = (sec_tick ? {2'b00, sw_sync[6:5]} : 4'd0)
                          + ((arrival_pulse && !sw_sync[3]) ? 4'd1 : 4'd0);
    wire [3:0] arrival_ns = (sec_tick ? {2'b00, sw_sync[8:7]} : 4'd0)
                          + ((arrival_pulse && sw_sync[3]) ? 4'd1 : 4'd0);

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

    smart_flow_stats u_stats (
        .clk(CLOCK_50), .rst(rst), .sec_tick(sec_tick),
        .arrival_ew(arrival_ew), .arrival_ns(arrival_ns),
        .serve_ew(|veh_green[1:0]), .serve_ns(|veh_green[3:2]),
        .flow_ew(flow_ew), .flow_ns(flow_ns),
        .queue_ew(queue_ew), .queue_ns(queue_ns), .stats_valid(stats_valid)
    );

    wire prediction_valid, prediction_ready, predictor_busy;
    wire [7:0] predicted_ew, predicted_ns;
    generate if(ENABLE_AI != 0) begin: g_ai
        smart_flow_predictor u_predictor (
            .clk(CLOCK_50), .rst(rst), .stats_valid(stats_valid),
            .flow_ew(flow_ew), .flow_ns(flow_ns),
            .prediction_valid(prediction_valid), .prediction_ready(prediction_ready),
            .predicted_ew(predicted_ew), .predicted_ns(predicted_ns), .busy(predictor_busy)
        );
    end else begin: g_no_ai
        assign prediction_valid=1'b0;
        assign prediction_ready=1'b0;
        assign predicted_ew=8'd0;
        assign predicted_ns=8'd0;
        assign predictor_busy=1'b0;
    end endgenerate

    // V2 model and differential-forecast timing were frozen on independent
    // closed-loop validation; the ordinary safety state machine is shared.
    smart_traffic_core #(.PREDICTION_FRAC_BITS(4), .PREDICTION_MODE(3),
        .PRESSURE_BASE_DELTA(-8), .PRESSURE_OWN_QUEUE_Q4(8),
        .PRESSURE_OTHER_QUEUE_Q4(0), .PRESSURE_OWN_FORECAST(16),
        .PRESSURE_OTHER_FORECAST(12)) u_core (
        .clk(CLOCK_50), .rst(rst), .sec_tick(sec_tick),
        .plan_req(sw_sync[1:0]), .adapt_enable(sw_sync[9]),
        .priority_req(priority_req), .ped_req(ped_req),
        .queue_ew(queue_ew), .queue_ns(queue_ns),
        .flow_ew(flow_ew), .flow_ns(flow_ns), .stats_valid(stats_valid),
        .prediction_valid(prediction_valid), .prediction_available(prediction_ready),
        .predicted_ew(predicted_ew), .predicted_ns(predicted_ns),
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
    assign LEDR[9] = heartbeat;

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
    smart_hex7 u_hex4 (.value(display_queue_ew), .segments_n(HEX4));
    smart_hex7 u_hex5 (.value(display_queue_ns), .segments_n(HEX5));
endmodule

`default_nettype wire
