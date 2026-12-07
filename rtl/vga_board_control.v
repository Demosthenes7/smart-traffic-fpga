`default_nettype none

// VGA-only operator interface. The frozen V4 top-level keeps its own controls.
// SW0..3 choose a command group; SW4 selects a manual arrival direction and
// SW9 independently selects adaptive timing. SW5..8 have no function.
module vga_board_control #(
    parameter integer CLK_HZ = 50000000,
    parameter integer DEFAULT_RATE_EW = 1,
    parameter integer DEFAULT_RATE_NS = 1
) (
    input  wire clk,
    input  wire power_reset,
    input  wire [3:0] KEY,
    input  wire [9:0] SW,
    input  wire sec_tick,
    output reg  control_reset,
    output reg  [3:0] priority_req,
    output reg  [1:0] ped_req,
    output reg  [1:0] plan_req,
    output wire adaptive,
    output wire [3:0] arrival_ew,
    output wire [3:0] arrival_ns,
    output wire [2:0] group_id,
    output reg  [1:0] rate_ew,
    output reg  [1:0] rate_ns,
    output reg  [1:0] manual_override
);
    function integer count_width;
        input integer n;
        integer v;
        begin
            v = n - 1;
            count_width = 0;
            while (v > 0) begin count_width = count_width + 1; v = v >> 1; end
            if (count_width < 1) count_width = 1;
        end
    endfunction
    function [2:0] decode_group;
        input [3:0] selection;
        begin
            case (selection)
                4'b0000: decode_group = 3'd0;
                4'b0001: decode_group = 3'd1;
                4'b0010: decode_group = 3'd2;
                4'b0100: decode_group = 3'd3;
                4'b1000: decode_group = 3'd4;
                default: decode_group = 3'd5;
            endcase
        end
    endfunction
    localparam integer RAW_STABLE_CYCLES = (CLK_HZ / 1000) * 20
                                            + ((CLK_HZ % 1000) * 20 + 999) / 1000;
    localparam integer STABLE_CYCLES = (RAW_STABLE_CYCLES < 1) ? 1 : RAW_STABLE_CYCLES;
    localparam integer COUNTER_WIDTH = count_width(STABLE_CYCLES);
    localparam [1:0] INITIAL_EW = (DEFAULT_RATE_EW < 0) ? 2'd0 :
                                 ((DEFAULT_RATE_EW > 3) ? 2'd3 : DEFAULT_RATE_EW);
    localparam [1:0] INITIAL_NS = (DEFAULT_RATE_NS < 0) ? 2'd0 :
                                 ((DEFAULT_RATE_NS > 3) ? 2'd3 : DEFAULT_RATE_NS);

    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [9:0] sw_meta, sw_sync;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [3:0] key_meta, key_sync;
    always @(posedge clk) begin
        if (power_reset) begin
            sw_meta <= 10'd0;
            sw_sync <= 10'd0;
            key_meta <= 4'b1111;
            key_sync <= 4'b1111;
        end else begin
            sw_meta <= SW;
            sw_sync <= sw_meta;
            key_meta <= KEY;
            key_sync <= key_meta;
        end
    end

    wire [3:0] button_pulse, button_pressed;
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : buttons
        // A traffic reset must never reset a held key's debounce history.
        smart_button #(.CLK_HZ(CLK_HZ), .DEBOUNCE_MS(20)) u_button (
            .clk(clk), .rst(power_reset), .button_n(KEY[g]),
            .pulse(button_pulse[g]), .pressed(button_pressed[g])
        );
    end endgenerate

    reg [3:0] selected_mask;
    reg [COUNTER_WIDTH-1:0] group_stable_count;
    reg group_ready;
    reg [3:0] key_armed;
    reg [COUNTER_WIDTH-1:0] release_count [0:3];
    reg [3:0] release_stable;
    reg reset_release_lock;
    reg manual_arrival_ew, manual_arrival_ns;

    assign group_id = decode_group(sw_sync[3:0]);
    assign adaptive = sw_sync[9];
    wire selection_changed = (sw_sync[3:0] != selected_mask);
    // Comparing the synchronized mask directly closes the old-group command
    // path on the very first clock that sees a switch change.
    wire command_ready = group_ready && !selection_changed &&
                         !reset_release_lock && (group_id != 3'd5);
    wire [3:0] command = button_pulse & key_armed & {4{command_ready}};
    wire reset_command = (group_id == 3'd0) && command[0];

    // Automatic arrival rates continue in every group, including illegal
    // multi-selection. Explicitly setting a direction to zero stops that axis.
    assign arrival_ew = (power_reset || control_reset) ? 4'd0 :
                       (sec_tick ? {2'b00, rate_ew} : 4'd0) +
                       {3'd0, manual_arrival_ew};
    assign arrival_ns = (power_reset || control_reset) ? 4'd0 :
                       (sec_tick ? {2'b00, rate_ns} : 4'd0) +
                       {3'd0, manual_arrival_ns};

    integer k;
    always @(posedge clk) begin
        if (power_reset) begin
            selected_mask <= 4'd0;
            group_stable_count <= {COUNTER_WIDTH{1'b0}};
            group_ready <= 1'b0;
            key_armed <= 4'd0;
            release_stable <= 4'd0;
            reset_release_lock <= 1'b1;
            for (k = 0; k < 4; k = k + 1)
                release_count[k] <= {COUNTER_WIDTH{1'b0}};
            control_reset <= 1'b0;
            priority_req <= 4'd0;
            ped_req <= 2'd0;
            plan_req <= 2'd0;
            rate_ew <= INITIAL_EW;
            rate_ns <= INITIAL_NS;
            manual_override <= 2'd0;
            manual_arrival_ew <= 1'b0;
            manual_arrival_ns <= 1'b0;
        end else begin
            control_reset <= 1'b0;
            priority_req <= 4'd0;
            ped_req <= 2'd0;
            manual_arrival_ew <= 1'b0;
            manual_arrival_ns <= 1'b0;

            if (selection_changed) begin
                selected_mask <= sw_sync[3:0];
                group_stable_count <= {COUNTER_WIDTH{1'b0}};
                group_ready <= 1'b0;
                key_armed <= 4'd0;
                release_stable <= 4'd0;
                for (k = 0; k < 4; k = k + 1)
                    release_count[k] <= {COUNTER_WIDTH{1'b0}};
            end else begin
                if (!group_ready) begin
                    if (group_stable_count == STABLE_CYCLES - 1)
                        group_ready <= 1'b1;
                    else group_stable_count <= group_stable_count + 1'b1;
                end
                for (k = 0; k < 4; k = k + 1) begin
                    if (!key_sync[k]) begin
                        release_count[k] <= {COUNTER_WIDTH{1'b0}};
                        release_stable[k] <= 1'b0;
                    end else if (!release_stable[k]) begin
                        if (release_count[k] == STABLE_CYCLES - 1)
                            release_stable[k] <= 1'b1;
                        else release_count[k] <= release_count[k] + 1'b1;
                    end
                    if (button_pulse[k]) key_armed[k] <= 1'b0;
                    else if (group_ready && release_stable[k] &&
                             key_sync[k] && !button_pressed[k])
                        key_armed[k] <= 1'b1;
                end
            end
            if ((&release_stable) && (&key_sync) && !(|button_pressed))
                reset_release_lock <= 1'b0;

            if (reset_command) begin
                control_reset <= 1'b1;
                plan_req <= 2'd0;
                rate_ew <= INITIAL_EW;
                rate_ns <= INITIAL_NS;
                manual_override <= 2'd0;
                key_armed <= 4'd0;
                release_stable <= 4'd0;
                reset_release_lock <= 1'b1;
                for (k = 0; k < 4; k = k + 1)
                    release_count[k] <= {COUNTER_WIDTH{1'b0}};
            end else begin
                case (group_id)
                    3'd0: if (command[3]) begin
                        if (sw_sync[4]) manual_arrival_ns <= 1'b1;
                        else manual_arrival_ew <= 1'b1;
                    end
                    3'd1: priority_req <= command;
                    3'd2: ped_req <= {command[2], command[1]};
                    3'd3: begin
                        // Simultaneous plan keys choose the safest night mode.
                        if (command[3]) plan_req <= 2'd2;
                        else if (command[2]) plan_req <= 2'd1;
                        else if (command[1]) plan_req <= 2'd0;
                    end
                    3'd4: begin
                        if (|command[1:0]) manual_override[0] <= 1'b1;
                        if (|command[3:2]) manual_override[1] <= 1'b1;
                        // Opposite adjustments pressed together leave the rate.
                        case (command[1:0])
                            2'b01: if (rate_ew != 0) rate_ew <= rate_ew - 1'b1;
                            2'b10: if (rate_ew != 3) rate_ew <= rate_ew + 1'b1;
                            default: ;
                        endcase
                        case (command[3:2])
                            2'b01: if (rate_ns != 0) rate_ns <= rate_ns - 1'b1;
                            2'b10: if (rate_ns != 3) rate_ns <= rate_ns + 1'b1;
                            default: ;
                        endcase
                    end
                    default: ;
                endcase
            end
        end
    end
endmodule

// VGA-only statistics: a departure token means an object actually crossed its
// stop line. Signal colour alone never removes a vehicle from the queue.
// Queue outputs change each clock so frame snapshots cannot launch against a
// stale one-second queue. Flow windows and stats_valid still publish each second.
module vga_flow_stats #(
    parameter integer QUEUE_BITS = 8
) (
    input  wire clk,
    input  wire rst,
    input  wire sec_tick,
    input  wire [3:0] arrival_ew,
    input  wire [3:0] arrival_ns,
    input  wire [3:0] departed_ew,
    input  wire [3:0] departed_ns,
    output reg  [7:0] flow_ew,
    output reg  [7:0] flow_ns,
    output reg  [7:0] queue_ew,
    output reg  [7:0] queue_ns,
    output reg  stats_valid
);
    localparam integer Q_BITS = (QUEUE_BITS < 1) ? 1 :
                               ((QUEUE_BITS > 8) ? 8 : QUEUE_BITS);
    localparam integer QUEUE_MAX = (1 << Q_BITS) - 1;
    reg [7:0] window_ew, window_ns;
    reg [Q_BITS-1:0] queued_ew, queued_ns;
    integer sum_flow_ew, sum_flow_ns, sum_queue_ew, sum_queue_ns;
    always @* begin
        sum_flow_ew = window_ew + {1'b0, arrival_ew};
        sum_flow_ns = window_ns + {1'b0, arrival_ns};
        if (sum_flow_ew > 255) sum_flow_ew = 255;
        if (sum_flow_ns > 255) sum_flow_ns = 255;
        sum_queue_ew = queued_ew + {1'b0, arrival_ew} - {1'b0, departed_ew};
        sum_queue_ns = queued_ns + {1'b0, arrival_ns} - {1'b0, departed_ns};
        if (sum_queue_ew < 0) sum_queue_ew = 0;
        if (sum_queue_ns < 0) sum_queue_ns = 0;
        if (sum_queue_ew > QUEUE_MAX) sum_queue_ew = QUEUE_MAX;
        if (sum_queue_ns > QUEUE_MAX) sum_queue_ns = QUEUE_MAX;
    end
    always @(posedge clk) begin
        if (rst) begin
            window_ew <= 8'd0;
            window_ns <= 8'd0;
            queued_ew <= {Q_BITS{1'b0}};
            queued_ns <= {Q_BITS{1'b0}};
            flow_ew <= 8'd0;
            flow_ns <= 8'd0;
            queue_ew <= 8'd0;
            queue_ns <= 8'd0;
            stats_valid <= 1'b0;
        end else begin
            stats_valid <= sec_tick;
            queued_ew <= sum_queue_ew[Q_BITS-1:0];
            queued_ns <= sum_queue_ns[Q_BITS-1:0];
            queue_ew <= sum_queue_ew[7:0];
            queue_ns <= sum_queue_ns[7:0];
            if (sec_tick) begin
                flow_ew <= sum_flow_ew[7:0];
                flow_ns <= sum_flow_ns[7:0];
                window_ew <= 8'd0;
                window_ns <= 8'd0;
            end else begin
                window_ew <= sum_flow_ew[7:0];
                window_ns <= sum_flow_ns[7:0];
            end
        end
    end
endmodule

`default_nettype wire
