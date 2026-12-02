`default_nettype none

module vga_640x480 (
    input  wire        pixel_clk,
    input  wire        reset,
    input  wire [23:0] pixel_rgb,
    output reg  [9:0]  pixel_x, pixel_y,
    output reg  [23:0] dac_rgb,
    output reg         dac_blank_n,
    output reg         hsync_n, vsync_n
);
    localparam [9:0] H_ACTIVE = 10'd640, H_SYNC_START = 10'd656,
                     H_SYNC_END = 10'd752, H_TOTAL = 10'd800;
    localparam [9:0] V_ACTIVE = 10'd480, V_SYNC_START = 10'd490,
                     V_SYNC_END = 10'd492, V_TOTAL = 10'd525;

    wire visible = (pixel_x < H_ACTIVE) && (pixel_y < V_ACTIVE);
    wire hsync_raw_n = !((pixel_x >= H_SYNC_START) && (pixel_x < H_SYNC_END));
    wire vsync_raw_n = !((pixel_y >= V_SYNC_START) && (pixel_y < V_SYNC_END));
    reg [1:0] sync_launch_n, sync_sample_n;

    // Give RGB and blanking half a pixel cycle before the DAC samples them.
    always @(negedge pixel_clk) begin
        if (reset) begin
            pixel_x <= 10'd0;
            pixel_y <= 10'd0;
            dac_rgb <= 24'd0;
            dac_blank_n <= 1'b0;
            sync_launch_n <= 2'b11;
        end else begin
            if (pixel_x == H_TOTAL - 1'b1) begin
                pixel_x <= 10'd0;
                if (pixel_y == V_TOTAL - 1'b1)
                    pixel_y <= 10'd0;
                else
                    pixel_y <= pixel_y + 1'b1;
            end else begin
                pixel_x <= pixel_x + 1'b1;
            end

            dac_rgb <= visible ? pixel_rgb : 24'd0;
            dac_blank_n <= visible;
            sync_launch_n <= {hsync_raw_n, vsync_raw_n};
        end
    end

    // The sync pins bypass the DAC, so match its one-cycle pixel pipeline.
    always @(posedge pixel_clk) begin
        if (reset) begin
            sync_sample_n <= 2'b11;
            {hsync_n, vsync_n} <= 2'b11;
        end else begin
            sync_sample_n <= sync_launch_n;
            {hsync_n, vsync_n} <= sync_sample_n;
        end
    end
endmodule

module vga_colorbars (
    input  wire [9:0]  pixel_x, pixel_y,
    output wire [23:0] pixel_rgb
);
    reg [2:0] color;
    always @* begin
        // A thin white outline makes clipped edges and overscan visible.
        if (pixel_x < 10'd2 || pixel_x >= 10'd638 ||
            pixel_y < 10'd2 || pixel_y >= 10'd478)
            color = 3'b111;
        else if (pixel_x < 10'd80)  color = 3'b111;
        else if (pixel_x < 10'd160) color = 3'b110;
        else if (pixel_x < 10'd240) color = 3'b011;
        else if (pixel_x < 10'd320) color = 3'b010;
        else if (pixel_x < 10'd400) color = 3'b101;
        else if (pixel_x < 10'd480) color = 3'b100;
        else if (pixel_x < 10'd560) color = 3'b001;
        else                       color = 3'b000;
    end

    assign pixel_rgb = {{8{color[2]}}, {8{color[1]}}, {8{color[0]}}};
endmodule

`default_nettype wire
