`default_nettype none

// 1400x1050 @ 60 Hz VESA CVT Reduced Blanking (101.000 MHz -> 59.948 Hz).
// Pure posedge pixel_clk design with configurable pipeline alignment
// (default PIPE_LATENCY = 4) matching the 4-stage traffic_scene renderer.
module vga_1400x1050_rb #(
    parameter integer PIPE_LATENCY = 4
) (
    input  wire        pixel_clk,
    input  wire        reset,
    input  wire [23:0] pixel_rgb,
    output reg  [10:0] pixel_x,
    output reg  [10:0] pixel_y,
    output reg  [23:0] dac_rgb,
    output reg         dac_blank_n,
    output reg         hsync,     // +HSYNC (positive polarity per CVT-RB)
    output reg         vsync_n    // -VSYNC (negative polarity per CVT-RB)
);
    localparam [10:0] H_ACTIVE     = 11'd1400,
                      H_SYNC_START = 11'd1448, // 1400 + 48 FP
                      H_SYNC_END   = 11'd1480, // 1448 + 32 SYNC
                      H_TOTAL      = 11'd1560; // 1480 + 80 BP
    localparam [10:0] V_ACTIVE     = 11'd1050,
                      V_SYNC_START = 11'd1053, // 1050 + 3 FP
                      V_SYNC_END   = 11'd1057, // 1053 + 4 SYNC
                      V_TOTAL      = 11'd1080; // 1057 + 23 BP

    wire raw_active = (pixel_x < H_ACTIVE) && (pixel_y < V_ACTIVE);
    wire raw_hsync  = (pixel_x >= H_SYNC_START) && (pixel_x < H_SYNC_END);
    wire raw_vsync_n = !((pixel_y >= V_SYNC_START) && (pixel_y < V_SYNC_END));

    reg [PIPE_LATENCY-1:0] active_pipe;
    reg [PIPE_LATENCY-1:0] hsync_pipe;
    reg [PIPE_LATENCY-1:0] vsync_n_pipe;

    always @(posedge pixel_clk) begin
        if (reset) begin
            pixel_x      <= 11'd0;
            pixel_y      <= 11'd0;
            active_pipe  <= {PIPE_LATENCY{1'b0}};
            hsync_pipe   <= {PIPE_LATENCY{1'b0}};
            vsync_n_pipe <= {PIPE_LATENCY{1'b1}};
            dac_rgb      <= 24'd0;
            dac_blank_n  <= 1'b0;
            hsync        <= 1'b0;
            vsync_n      <= 1'b1;
        end else begin
            if (pixel_x == H_TOTAL - 11'd1) begin
                pixel_x <= 11'd0;
                if (pixel_y == V_TOTAL - 11'd1)
                    pixel_y <= 11'd0;
                else
                    pixel_y <= pixel_y + 11'd1;
            end else begin
                pixel_x <= pixel_x + 11'd1;
            end

            active_pipe  <= {active_pipe[PIPE_LATENCY-2:0],  raw_active};
            hsync_pipe   <= {hsync_pipe[PIPE_LATENCY-2:0],   raw_hsync};
            vsync_n_pipe <= {vsync_n_pipe[PIPE_LATENCY-2:0], raw_vsync_n};

            // Output registers aligned with PIPE_LATENCY-delayed scene pixel_rgb
            dac_blank_n <= active_pipe[PIPE_LATENCY-1];
            dac_rgb     <= active_pipe[PIPE_LATENCY-1] ? pixel_rgb : 24'd0;
            hsync       <= hsync_pipe[PIPE_LATENCY-1];
            vsync_n     <= vsync_n_pipe[PIPE_LATENCY-1];
        end
    end
endmodule

// 4-cycle pipelined 1400x1050 test pattern matching vga_1400x1050_rb latency.
module vga_colorbars_1400p (
    input  wire        pixel_clk,
    input  wire        reset,
    input  wire [10:0] pixel_x,
    input  wire [10:0] pixel_y,
    output reg  [23:0] pixel_rgb
);
    reg [2:0] c0, c1, c2;
    reg [2:0] color_comb;
    always @* begin
        if (pixel_x < 11'd2 || pixel_x >= 11'd1398 ||
            pixel_y < 11'd2 || pixel_y >= 11'd1048)
            color_comb = 3'b111;
        else if (pixel_x < 11'd175)  color_comb = 3'b111;
        else if (pixel_x < 11'd350)  color_comb = 3'b110;
        else if (pixel_x < 11'd525)  color_comb = 3'b011;
        else if (pixel_x < 11'd700)  color_comb = 3'b010;
        else if (pixel_x < 11'd875)  color_comb = 3'b101;
        else if (pixel_x < 11'd1050) color_comb = 3'b100;
        else if (pixel_x < 11'd1225) color_comb = 3'b001;
        else                         color_comb = 3'b000;
    end

    always @(posedge pixel_clk) begin
        if (reset) begin
            c0 <= 3'd0; c1 <= 3'd0; c2 <= 3'd0;
            pixel_rgb <= 24'd0;
        end else begin
            c0 <= color_comb;
            c1 <= c0;
            c2 <= c1;
            pixel_rgb <= {{8{c2[2]}}, {8{c2[1]}}, {8{c2[0]}}};
        end
    end
endmodule

`default_nettype wire
