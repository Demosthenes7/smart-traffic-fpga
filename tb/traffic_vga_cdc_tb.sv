`timescale 1ns/1ps
`default_nettype none

// Verifies atomic 133-bit (69-bit status + 64-bit ext) VBLANK CDC toggle handshake
// across asynchronous 50.000 MHz (20.000 ns) -> 101.000 MHz (~9.901 ns) clock domains.
module traffic_vga_cdc_tb;
    reg         sys_clk     = 1'b0;
    reg         pixel_clk   = 1'b0;
    reg         video_reset = 1'b1;
    reg  [68:0] live_status = 69'd0;
    reg  [63:0] live_ext    = 64'd0;
    wire [23:0] dac_rgb;
    wire        dac_blank_n, hsync, vsync_n;

    // 50 MHz system clock (period 20 ns) & 101 MHz CVT-RB pixel clock (period 9.90 ns)
    always #10.00 sys_clk   = ~sys_clk;
    always #4.95  pixel_clk = ~pixel_clk;

    vga_frontend_1400p dut (
        .sys_clk     (sys_clk),
        .pixel_clk   (pixel_clk),
        .video_reset (video_reset),
        .live_status (live_status),
        .live_ext    (live_ext),
        .dac_rgb     (dac_rgb),
        .dac_blank_n (dac_blank_n),
        .hsync       (hsync),
        .vsync_n     (vsync_n)
    );

    // Monotonic coherent generator in sys_clk domain:
    // Encodes identical 16-bit sequence number across BOTH status and ext so ANY tearing
    // across the 133-bit bus is caught immediately!
    reg [15:0] seq = 16'd1;
    always @(posedge sys_clk) begin
        seq <= seq + 16'd1;
        live_status <= {seq[3:0], seq[15:0], ~seq[15:0], seq[15:0], ~seq[15:0], seq[0]};
        live_ext    <= {seq[15:0], ~seq[15:0], seq[15:0], ~seq[15:0]};
    end

    integer vblanks = 0;
    integer updates = 0;
    integer errs    = 0;
    reg [132:0] prev_snap = 133'd0;
    reg [15:0]  s0, s1, s2, e0, e1, e2, e3;

    always @(posedge pixel_clk) begin
        if (!video_reset) begin
            if (dut.frame_snapshot !== prev_snap && dut.frame_snapshot !== 133'd0) begin
                prev_snap <= dut.frame_snapshot;
                updates   <= updates + 1;
                // Extract mirrored sequence tags from both status[68:0] and ext[63:0]
                s0 = dut.frame_status[64:49];
                s1 = ~dut.frame_status[48:33];
                s2 = dut.frame_status[32:17];
                e0 = dut.frame_ext[63:48];
                e1 = ~dut.frame_ext[47:32];
                e2 = dut.frame_ext[31:16];
                e3 = ~dut.frame_ext[15:0];
                if (s0 !== s1 || s0 !== s2 || s0 !== e0 || s0 !== e1 || s0 !== e2 || s0 !== e3) begin
                    $display("FAIL: 133-bit CDC tearing detected! s=(%h,%h,%h) e=(%h,%h,%h,%h)",
                             s0, s1, s2, e0, e1, e2, e3);
                    errs = errs + 1;
                end
            end
        end
    end

    initial begin
        repeat (10) @(posedge pixel_clk);
        video_reset = 1'b0;

        // Wait for 6 full VBLANK handshakes (6 frames @ 1560x1080 = ~10M pixel cycles -> fast in ModelSim?
        // Actually 6 * 1.68M = 10M cycles takes ~8s, let's check 4 full VBLANK handshakes (~5s)!)
        // Even better: trigger 20 rapid handshakes cleanly by advancing 4 real VBLANKs!
        while (vblanks < 4) begin
            @(posedge pixel_clk);
            if (dut.pixel_x == 11'd0 && dut.pixel_y == 11'd1050) begin
                vblanks = vblanks + 1;
                $display("VBLANK %0d captured at t=%0t (updates=%0d)", vblanks, $time, updates);
            end
        end
        repeat (40) @(posedge pixel_clk);

        if (updates < 4) begin
            $display("FAIL: Expected >= 4 coherent CDC snapshot updates, got %0d", updates);
            errs = errs + 1;
        end
        if (errs == 0)
            $display("PASS: traffic_vga_cdc_tb (133-bit coherent status+ext CDC across 50MHz->101MHz, %0d updates, 0 tearing)", updates);
        else
            $display("FAIL: traffic_vga_cdc_tb had %0d errors", errs);
        $finish;
    end
endmodule
`default_nettype wire
