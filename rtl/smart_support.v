`default_nettype none

// All slower timing uses clock enables on the board clock, never a new clock.
module smart_timebase #(
    parameter integer CLK_HZ = 50000000
) (
    input  wire clk,
    input  wire rst,
    output reg  sec_tick
);
    function integer count_width;
        input integer n;
        integer v;
        begin
            v = n - 1;
            count_width = 0;
            while (v > 0) begin
                count_width = count_width + 1;
                v = v >> 1;
            end
            if (count_width < 1) count_width = 1;
        end
    endfunction
    localparam integer DIVISOR = (CLK_HZ < 1) ? 1 : CLK_HZ;
    localparam integer WIDTH = count_width(DIVISOR);
    reg [WIDTH-1:0] counter;

    always @(posedge clk) begin
        if (rst) begin
            counter <= {WIDTH{1'b0}};
            sec_tick <= 1'b0;
        end else begin
            sec_tick <= 1'b0;
            if (counter == DIVISOR - 1) begin
                counter <= {WIDTH{1'b0}};
                sec_tick <= 1'b1;
            end else begin
                counter <= counter + 1'b1;
            end
        end
    end
endmodule

// KEY inputs are low while pressed. Both pressing and releasing must remain
// stable for the debounce interval. A held key produces one pulse, not repeats.
module smart_button #(
    parameter integer CLK_HZ = 50000000,
    parameter integer DEBOUNCE_MS = 20
) (
    input  wire clk,
    input  wire rst,
    input  wire button_n,
    output reg  pulse,
    output wire pressed
);
    function integer count_width;
        input integer n;
        integer v;
        begin
            v = n - 1;
            count_width = 0;
            while (v > 0) begin
                count_width = count_width + 1;
                v = v >> 1;
            end
            if (count_width < 1) count_width = 1;
        end
    endfunction
    // Split the product so common board frequencies cannot overflow an integer.
    localparam integer RAW_CYCLES = (CLK_HZ / 1000) * DEBOUNCE_MS
                                  + ((CLK_HZ % 1000) * DEBOUNCE_MS + 999) / 1000;
    localparam integer DEBOUNCE_CYCLES = (RAW_CYCLES < 1) ? 1 : RAW_CYCLES;
    localparam integer WIDTH = count_width(DEBOUNCE_CYCLES);
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] button_sync;
    reg stable_n;
    reg [WIDTH-1:0] counter;
    assign pressed = ~stable_n;

    always @(posedge clk) begin
        if (rst) begin
            button_sync <= 2'b11;
            stable_n <= 1'b1;
            counter <= {WIDTH{1'b0}};
            pulse <= 1'b0;
        end else begin
            button_sync <= {button_sync[0], button_n};
            pulse <= 1'b0;
            if (button_sync[1] == stable_n) begin
                counter <= {WIDTH{1'b0}};
            end else if (counter == DEBOUNCE_CYCLES - 1) begin
                counter <= {WIDTH{1'b0}};
                stable_n <= button_sync[1];
                if (!button_sync[1]) pulse <= 1'b1;
            end else begin
                counter <= counter + 1'b1;
            end
        end
    end
endmodule

// Token inputs are the NUMBER of newly arriving vehicles in the current clock.
// Inputs on a publication edge are included in that publication. Internal queue
// accounting is updated each clock; published outputs only change on sec_tick.
module smart_flow_stats #(
    parameter integer QUEUE_BITS = 8,
    parameter integer SERVICE_RATE = 2
) (
    input  wire clk,
    input  wire rst,
    input  wire sec_tick,
    input  wire [3:0] arrival_ew,
    input  wire [3:0] arrival_ns,
    input  wire serve_ew,
    input  wire serve_ns,
    output reg  [7:0] flow_ew,
    output reg  [7:0] flow_ns,
    output reg  [7:0] queue_ew,
    output reg  [7:0] queue_ns,
    output reg  stats_valid
);
    // Interface is eight bits; QUEUE_BITS permits smaller queues in tests.
    localparam integer Q_BITS = (QUEUE_BITS < 1) ? 1 :
                               ((QUEUE_BITS > 8) ? 8 : QUEUE_BITS);
    localparam integer QUEUE_MAX = (1 << Q_BITS) - 1;
    reg [7:0] window_ew;
    reg [7:0] window_ns;
    reg [Q_BITS-1:0] queued_ew;
    reg [Q_BITS-1:0] queued_ns;
    integer sum_flow_ew;
    integer sum_flow_ns;
    integer sum_queue_ew;
    integer sum_queue_ns;

    always @* begin
        sum_flow_ew = window_ew + {1'b0, arrival_ew};
        sum_flow_ns = window_ns + {1'b0, arrival_ns};
        if (sum_flow_ew > 255) sum_flow_ew = 255;
        if (sum_flow_ns > 255) sum_flow_ns = 255;
        sum_queue_ew = queued_ew + {1'b0, arrival_ew};
        sum_queue_ns = queued_ns + {1'b0, arrival_ns};
        if (sec_tick && serve_ew) sum_queue_ew = sum_queue_ew - SERVICE_RATE;
        if (sec_tick && serve_ns) sum_queue_ns = sum_queue_ns - SERVICE_RATE;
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
            stats_valid <= 1'b0;
            queued_ew <= sum_queue_ew[Q_BITS-1:0];
            queued_ns <= sum_queue_ns[Q_BITS-1:0];
            if (sec_tick) begin
                flow_ew <= sum_flow_ew[7:0];
                flow_ns <= sum_flow_ns[7:0];
                queue_ew <= sum_queue_ew[7:0];
                queue_ns <= sum_queue_ns[7:0];
                stats_valid <= 1'b1;
                window_ew <= 8'd0;
                window_ns <= 8'd0;
            end else begin
                window_ew <= sum_flow_ew[7:0];
                window_ns <= sum_flow_ns[7:0];
            end
        end
    end
endmodule

// DE1-SoC HEX[6:0] = {g,f,e,d,c,b,a}, segments active low.
module smart_hex7 (
    input  wire [3:0] value,
    output reg  [6:0] segments_n
);
    always @* begin
        case (value)
            4'h0: segments_n = 7'b1000000;
            4'h1: segments_n = 7'b1111001;
            4'h2: segments_n = 7'b0100100;
            4'h3: segments_n = 7'b0110000;
            4'h4: segments_n = 7'b0011001;
            4'h5: segments_n = 7'b0010010;
            4'h6: segments_n = 7'b0000010;
            4'h7: segments_n = 7'b1111000;
            4'h8: segments_n = 7'b0000000;
            4'h9: segments_n = 7'b0010000;
            4'ha: segments_n = 7'b0001000;
            4'hb: segments_n = 7'b0000011;
            4'hc: segments_n = 7'b1000110;
            4'hd: segments_n = 7'b0100001;
            4'he: segments_n = 7'b0000110;
            4'hf: segments_n = 7'b0001110;
            default: segments_n = 7'b1111111;
        endcase
    end
endmodule

`default_nettype wire
