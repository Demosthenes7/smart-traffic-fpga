`timescale 1ns/1ps
`default_nettype none

module vga_video_1400p_tb;
    reg         clk = 1'b0;
    reg         reset = 1'b1;
    wire [10:0] pixel_x, pixel_y;
    wire [23:0] bar_rgb, dac_rgb;
    wire        dac_blank_n, hsync, vsync_n;

    always #5 clk = ~clk;

    vga_colorbars_1400p u_bars (
        .pixel_clk (clk),
        .reset     (reset),
        .pixel_x   (pixel_x),
        .pixel_y   (pixel_y),
        .pixel_rgb (bar_rgb)
    );

    vga_1400x1050_rb #(.PIPE_LATENCY(4)) u_vga (
        .pixel_clk   (clk),
        .reset       (reset),
        .pixel_rgb   (bar_rgb),
        .pixel_x     (pixel_x),
        .pixel_y     (pixel_y),
        .dac_rgb     (dac_rgb),
        .dac_blank_n (dac_blank_n),
        .hsync       (hsync),
        .vsync_n     (vsync_n)
    );

    integer cyc, active_cnt, hsync_cnt, vsync_low_cnt;
    integer total_frame_cyc = 1560 * 1080;
    integer errs = 0;

    // Track 5-cycle delayed coordinates to verify exact pixel-to-blank alignment
    reg [10:0] px_d [0:4];
    reg [10:0] py_d [0:4];
    integer d;

    always @(posedge clk) begin
        if (reset) begin
            for (d = 0; d < 5; d = d + 1) begin
                px_d[d] <= 11'd0;
                py_d[d] <= 11'd0;
            end
        end else begin
            px_d[0] <= pixel_x;
            py_d[0] <= pixel_y;
            for (d = 1; d < 5; d = d + 1) begin
                px_d[d] <= px_d[d-1];
                py_d[d] <= py_d[d-1];
            end
        end
    end

    initial begin
        // Check reset blanking
        repeat (5) @(posedge clk);
        #1;
        if (dac_blank_n !== 1'b0 || dac_rgb !== 24'd0 || hsync !== 1'b0 || vsync_n !== 1'b1) begin
            $display("FAIL: Reset outputs wrong: blank_n=%b rgb=%h hsync=%b vsync_n=%b",
                     dac_blank_n, dac_rgb, hsync, vsync_n);
            errs = errs + 1;
        end

        reset = 1'b0;

        // Skip pipeline fill (5 clocks), then measure 2 full frames
        repeat (5) @(posedge clk);

        for (integer f = 0; f < 2; f = f + 1) begin
            active_cnt    = 0;
            hsync_cnt     = 0;
            vsync_low_cnt = 0;
            for (cyc = 0; cyc < total_frame_cyc; cyc = cyc + 1) begin
                @(posedge clk);
                #1;
                if (dac_blank_n) begin
                    active_cnt = active_cnt + 1;
                    // Verify white border on first/last active pixel -> exact alignment!
                    if ((px_d[4] < 11'd2 || px_d[4] >= 11'd1398 ||
                         py_d[4] < 11'd2 || py_d[4] >= 11'd1048) && dac_rgb !== 24'hffffff) begin
                        $display("FAIL: Border misalignment at (%0d,%0d): rgb=%h", px_d[4], py_d[4], dac_rgb);
                        errs = errs + 1;
                    end
                    // Verify yellow bar at x=200, y=500 -> 24'hffff00
                    if (px_d[4] == 11'd200 && py_d[4] == 11'd500 && dac_rgb !== 24'hffff00) begin
                        $display("FAIL: Bar color mismatch at (200,500): rgb=%h", dac_rgb);
                        errs = errs + 1;
                    end
                end else begin
                    if (dac_rgb !== 24'd0) begin
                        $display("FAIL: Non-zero RGB during blanking: %h", dac_rgb);
                        errs = errs + 1;
                    end
                end
                if (hsync)    hsync_cnt     = hsync_cnt + 1;
                if (!vsync_n) vsync_low_cnt = vsync_low_cnt + 1;
            end

            if (active_cnt !== 1400 * 1050) begin
                $display("FAIL: Frame %0d active pixels = %0d (expected %0d)", f, active_cnt, 1400*1050);
                errs = errs + 1;
            end
            if (hsync_cnt !== 32 * 1080) begin
                $display("FAIL: Frame %0d +HSYNC pulses = %0d (expected %0d)", f, hsync_cnt, 32*1080);
                errs = errs + 1;
            end
            if (vsync_low_cnt !== 4 * 1560) begin
                $display("FAIL: Frame %0d -VSYNC cycles = %0d (expected %0d)", f, vsync_low_cnt, 4*1560);
                errs = errs + 1;
            end
            $display("Frame %0d OK: active=%0d +HSYNC=%0d -VSYNC=%0d",
                     f, active_cnt, hsync_cnt, vsync_low_cnt);
        end

        if (errs == 0)
            $display("PASS: vga_video_1400p_tb (1400x1050 RB timing & 4-cycle pipeline alignment)");
        else
            $display("FAIL: vga_video_1400p_tb had %0d errors", errs);
        $finish;
    end
endmodule
`default_nettype wire
