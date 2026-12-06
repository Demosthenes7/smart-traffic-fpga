`default_nettype none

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
    // Preserve the independently validated pure-logic VGA variant.
    traffic_smart #(.ENABLE_AI(0)) u_traffic (
        .CLOCK_50(CLOCK_50), .KEY(KEY), .SW(SW), .LEDR(LEDR),
        .HEX0(HEX0), .HEX1(HEX1), .HEX2(HEX2),
        .HEX3(HEX3), .HEX4(HEX4), .HEX5(HEX5), .video_status(live_status)
    );

    wire pixel_clk;
    wire pll_locked;
    reg [7:0] pll_startup_reset = 8'hff;
    always @(posedge CLOCK_50)
        pll_startup_reset <= {pll_startup_reset[6:0], 1'b0};
    pixel_pll u_pixel_pll (
        .refclk(CLOCK_50), .rst(pll_startup_reset[7]), .outclk_0(pixel_clk),
        .locked(pll_locked)
    );

    // Keep the video locked while KEY0 resets the traffic controller.
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] video_reset_sync = 2'b11;
    always @(posedge pixel_clk or negedge pll_locked) begin
        if (!pll_locked)
            video_reset_sync <= 2'b11;
        else
            video_reset_sync <= {video_reset_sync[0], 1'b0};
    end

    wire [9:0] pixel_x, pixel_y;
    wire [23:0] pixel_rgb;
    // Toggle handshake: held_status is stable before ack crosses two stages.
    // A complete controller snapshot is requested in vertical blanking.
    reg request = 0;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] request_sync = 0, ack_sync = 0;
    reg ack = 0;
    reg [68:0] held_status = 0, frame_status = 0;
    always @(posedge CLOCK_50) begin
        request_sync <= {request_sync[0], request};
        if (request_sync[1] != ack) begin
            held_status <= live_status;
            ack <= request_sync[1];
        end
    end
    always @(posedge pixel_clk) begin
        ack_sync <= {ack_sync[0], ack};
        if (video_reset_sync[1]) begin
            request <= 0;
            frame_status <= 0;
        end else begin
            if (pixel_x == 0 && pixel_y == 480) request <= ~request;
            if (ack_sync[1] == request) frame_status <= held_status;
        end
    end
    traffic_scene u_scene (
        .clk(pixel_clk), .reset(video_reset_sync[1]),
        .x(pixel_x), .y(pixel_y), .status(frame_status), .rgb(pixel_rgb)
    );
    vga_640x480 u_video (
        .pixel_clk(pixel_clk), .reset(video_reset_sync[1]), .pixel_rgb(pixel_rgb),
        .pixel_x(pixel_x), .pixel_y(pixel_y), .dac_rgb({VGA_R, VGA_G, VGA_B}),
        .dac_blank_n(VGA_BLANK_N), .hsync_n(VGA_HS), .vsync_n(VGA_VS)
    );

    assign VGA_CLK = pixel_clk;
    assign VGA_SYNC_N = 1'b0;
endmodule

`default_nettype wire
