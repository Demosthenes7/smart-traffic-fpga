`default_nettype none

// Pure-frontend 1400x1050 @ 60 Hz (101 MHz CVT-RB) video + atomic 133-bit VBLANK CDC subsystem.
// Connects directly to backend live_status[68:0] + live_ext[63:0] across sys_clk -> pixel_clk.
module vga_frontend_1400p (
    input  wire        sys_clk,
    input  wire        pixel_clk,
    input  wire        video_reset,
    input  wire [68:0] live_status,
    input  wire [63:0] live_ext,
    output wire [23:0] dac_rgb,
    output wire        dac_blank_n,
    output wire        hsync,
    output wire        vsync_n
);
    wire [10:0] pixel_x, pixel_y;
    wire [23:0] pixel_rgb;

    // Atomic 133-bit (69-bit status + 64-bit ext) toggle handshake requested at VBLANK (y == 1050).
    // held_snapshot is completely stable before ack crosses two flip-flop synchronizer stages.
    reg         request = 1'b0;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0]   request_sync = 2'b00;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0]   ack_sync = 2'b00;
    reg         ack = 1'b0;
    reg [132:0] held_snapshot  = 133'd0;
    reg [132:0] frame_snapshot = 133'd0;

    always @(posedge sys_clk) begin
        request_sync <= {request_sync[0], request};
        if (request_sync[1] != ack) begin
            held_snapshot <= {live_ext, live_status};
            ack           <= request_sync[1];
        end
    end

    always @(posedge pixel_clk) begin
        ack_sync <= {ack_sync[0], ack};
        if (video_reset) begin
            request        <= 1'b0;
            frame_snapshot <= 133'd0;
        end else begin
            if (pixel_x == 11'd0 && pixel_y == 11'd1050)
                request <= ~request;
            if (ack_sync[1] == request)
                frame_snapshot <= held_snapshot;
        end
    end

    wire [68:0] frame_status = frame_snapshot[68:0];
    wire [63:0] frame_ext    = frame_snapshot[132:69];

    traffic_scene u_scene (
        .clk    (pixel_clk),
        .reset  (video_reset),
        .x      (pixel_x),
        .y      (pixel_y),
        .status (frame_status),
        .ext    (frame_ext),
        .rgb    (pixel_rgb)
    );

    vga_1400x1050_rb #(.PIPE_LATENCY(4)) u_video (
        .pixel_clk   (pixel_clk),
        .reset       (video_reset),
        .pixel_rgb   (pixel_rgb),
        .pixel_x     (pixel_x),
        .pixel_y     (pixel_y),
        .dac_rgb     (dac_rgb),
        .dac_blank_n (dac_blank_n),
        .hsync       (hsync),
        .vsync_n     (vsync_n)
    );
endmodule

module traffic_smart_vga (
    input  wire       CLOCK_50,
    input  wire [3:0] KEY,
    input  wire [9:0] SW,
    output wire [9:0] LEDR,
    output wire [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5,
    output wire [7:0] VGA_R, VGA_G, VGA_B,
    output wire       VGA_CLK, VGA_BLANK_N, VGA_HS, VGA_VS, VGA_SYNC_N
);
    wire [68:0] live_status;
    wire [63:0] live_ext;

    // Pure-logic VGA integration wrapper.
    // Define BACKEND_HAS_VIDEO_EXT once merged with the 1400p backend branch.
    traffic_smart #(.ENABLE_AI(0)) u_traffic (
        .CLOCK_50(CLOCK_50), .KEY(KEY), .SW(SW), .LEDR(LEDR),
        .HEX0(HEX0), .HEX1(HEX1), .HEX2(HEX2),
        .HEX3(HEX3), .HEX4(HEX4), .HEX5(HEX5),
        .video_status(live_status)
`ifdef BACKEND_HAS_VIDEO_EXT
        , .video_ext(live_ext)
`endif
    );

`ifndef BACKEND_HAS_VIDEO_EXT
    // Fallback tie-off prior to backend merge (phase_total=20, valid EW/NS defaults)
    assign live_ext = 64'h0000_0000_0000_0014;
`endif

    wire pixel_clk;
    wire pll_locked;
    reg [7:0] pll_startup_reset = 8'hff;
    always @(posedge CLOCK_50)
        pll_startup_reset <= {pll_startup_reset[6:0], 1'b0};

    // Note: pixel_pll must be configured to 101.000 MHz (1400x1050 CVT-RB) at hardware integration.
    pixel_pll u_pixel_pll (
        .refclk(CLOCK_50), .rst(pll_startup_reset[7]), .outclk_0(pixel_clk),
        .locked(pll_locked)
    );

    // Keep the video timing locked while KEY0 resets the traffic controller.
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] video_reset_sync = 2'b11;
    always @(posedge pixel_clk or negedge pll_locked) begin
        if (!pll_locked)
            video_reset_sync <= 2'b11;
        else
            video_reset_sync <= {video_reset_sync[0], 1'b0};
    end

    vga_frontend_1400p u_fe (
        .sys_clk     (CLOCK_50),
        .pixel_clk   (pixel_clk),
        .video_reset (video_reset_sync[1]),
        .live_status (live_status),
        .live_ext    (live_ext),
        .dac_rgb     ({VGA_R, VGA_G, VGA_B}),
        .dac_blank_n (VGA_BLANK_N),
        .hsync       (VGA_HS),
        .vsync_n     (VGA_VS)
    );

    assign VGA_CLK    = pixel_clk;
    assign VGA_SYNC_N = 1'b0;
endmodule

`default_nettype wire
