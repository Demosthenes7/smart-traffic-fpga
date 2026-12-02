`timescale 1ns/1ps

module vga_video_tb;
    reg pixel_clk = 1'b0;
    always #19.841 pixel_clk = ~pixel_clk;

    reg reset = 1'b1;
    wire [9:0] pixel_x, pixel_y;
    wire [23:0] pixel_rgb, dac_rgb;
    wire dac_blank_n, hsync_n, vsync_n;

    vga_colorbars pattern (.*);
    vga_640x480 video (.*);

    // Model the ADV7123 sample edge and its one-cycle output latency.
    reg [24:0] sample = 25'd0;
    reg [24:0] analog_pixel = 25'd0;
    always @(posedge pixel_clk) begin
        sample <= {dac_blank_n, dac_rgb};
        analog_pixel <= sample;
    end

    function automatic [23:0] expected_color(input integer x, y);
        if (x < 2 || x > 637 || y < 2 || y > 477)
            return 24'hffffff;
        case (x / 80)
            0: return 24'hffffff;
            1: return 24'hffff00;
            2: return 24'h00ffff;
            3: return 24'h00ff00;
            4: return 24'hff00ff;
            5: return 24'hff0000;
            6: return 24'h0000ff;
            default: return 24'h000000;
        endcase
    endfunction

    integer index, x, y;
    reg active, expected_hs, expected_vs;
    reg [23:0] rgb;
    initial begin
        repeat (4) @(posedge pixel_clk);
        #2;
        if ({hsync_n, vsync_n, dac_blank_n, dac_rgb} !== {2'b11, 25'd0})
            $fatal(1, "Output did not blank during reset");
        reset = 1'b0;

        // Skip the sample edge before the first pixel reaches analog output.
        @(posedge pixel_clk);
        for (index = 0; index < 2 * 800 * 525; index = index + 1) begin
            @(posedge pixel_clk);
            #1;
            x = index % 800;
            y = (index / 800) % 525;
            active = (x < 640 && y < 480);
            expected_hs = (x < 656 || x >= 752);
            expected_vs = (y < 490 || y >= 492);
            rgb = active ? expected_color(x, y) : 24'd0;
            if ({hsync_n, vsync_n, analog_pixel} !== {expected_hs, expected_vs, active, rgb})
                $fatal(1, "Unexpected output at sample %0d (%0d,%0d): H=%b V=%b DAC=%h",
                       index, x, y, hsync_n, vsync_n, analog_pixel);
        end

        reset = 1'b1;
        repeat (3) @(posedge pixel_clk);
        #1;
        if ({hsync_n, vsync_n, analog_pixel} !== {2'b11, 25'd0})
            $fatal(1, "Output did not blank after a running reset");

        $display("VGA_VIDEO_PASS frames=2 samples=%0d", index);
        $finish;
    end
endmodule
