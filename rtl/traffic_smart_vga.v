`default_nettype none
// VGA V5 pure-logic top. The forward and return buses use the same
// vertical-blank request/ack handshake; bundled data are held for a frame.
module traffic_smart_vga #(
    parameter integer CLK_HZ = 50000000,
    parameter integer DEMO_PEDESTRIANS = 1
)(
    input wire CLOCK_50,
    input wire [3:0] KEY,
    input wire [9:0] SW,
    output wire [9:0] LEDR,
    output wire [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5,
    output wire [7:0] VGA_R, VGA_G, VGA_B,
    output wire VGA_CLK, VGA_BLANK_N, VGA_HS, VGA_VS, VGA_SYNC_N
);
    wire [68:0] live_status;
    wire [31:0] live_auxiliary;
    reg clearance_busy_50=1;
    reg [3:0] departed_ew_50=0,departed_ns_50=0;
    reg [1:0] ped_served_50=0;
    traffic_smart #(.CLK_HZ(CLK_HZ),.ENABLE_AI(0),.VGA_MODE(1),
        .DEMO_PEDESTRIANS(DEMO_PEDESTRIANS)) u_traffic (
        .CLOCK_50(CLOCK_50),.KEY(KEY),.SW(SW),.LEDR(LEDR),
        .HEX0(HEX0),.HEX1(HEX1),.HEX2(HEX2),.HEX3(HEX3),.HEX4(HEX4),.HEX5(HEX5),
        .video_status(live_status),.video_auxiliary(live_auxiliary),
        .clearance_busy(clearance_busy_50),.departed_ew(departed_ew_50),
        .departed_ns(departed_ns_50),.ped_served(ped_served_50));

    wire pixel_clk,pll_locked;
    reg [7:0] pll_startup_reset=8'hff;
    always @(posedge CLOCK_50) pll_startup_reset<={pll_startup_reset[6:0],1'b0};
    pixel_pll u_pixel_pll(.refclk(CLOCK_50),.rst(pll_startup_reset[7]),
        .outclk_0(pixel_clk),.locked(pll_locked));
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] video_reset_sync=2'b11;
    always @(posedge pixel_clk or negedge pll_locked) begin
        if(!pll_locked) video_reset_sync<=2'b11;
        else video_reset_sync<={video_reset_sync[0],1'b0};
    end

    wire [9:0] pixel_x,pixel_y;
    wire [23:0] pixel_rgb;
    wire scene_busy;
    wire [7:0] scene_departed_ew,scene_departed_ns;
    wire [1:0] scene_ped_toggle;
    wire [15:0] scene_ped_generation;
    reg request=0,ack=0;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    reg [1:0] request_sync=0,ack_sync=0;
    reg [68:0] held_status=0,frame_status=0;
    reg [31:0] held_auxiliary=0,frame_auxiliary=0;
    // epoch, occupancy, pedestrian service toggles, EW and NS departure counts
    reg [35:0] feedback_held=0;
    reg [7:0] previous_ew=0,previous_ns=0;
    reg [1:0] previous_ped=0;
    reg feedback_epoch=0,feedback_valid=0;
    wire [7:0] delta_ew=feedback_held[15:8]-previous_ew;
    wire [7:0] delta_ns=feedback_held[7:0]-previous_ns;
    reg scene_epoch=0;
    wire scene_reset=video_reset_sync[1] || (scene_epoch!=frame_auxiliary[11]);
    always @(posedge CLOCK_50) begin
        request_sync<={request_sync[0],request};
        departed_ew_50<=0;departed_ns_50<=0;ped_served_50<=0;
        if(request_sync[1]!=ack) begin
            held_status<=live_status;
            held_auxiliary<=live_auxiliary;
            ack<=request_sync[1];
            if(feedback_held[35]==live_auxiliary[11]) begin
                clearance_busy_50<=feedback_held[34];
                if(feedback_valid && feedback_epoch==feedback_held[35]) begin
                    departed_ew_50<=(delta_ew>15)?4'd15:delta_ew[3:0];
                    departed_ns_50<=(delta_ns>15)?4'd15:delta_ns[3:0];
                    // Echo the exact request generation that launched. A new
                    // command after launch must remain pending for another batch.
                    ped_served_50[0]<=(feedback_held[32]^previous_ped[0]) &&
                        feedback_held[23:16]==live_auxiliary[19:12];
                    ped_served_50[1]<=(feedback_held[33]^previous_ped[1]) &&
                        feedback_held[31:24]==live_auxiliary[27:20];
                end
                previous_ew<=feedback_held[15:8];
                previous_ns<=feedback_held[7:0];
                previous_ped<=feedback_held[33:32];
                feedback_epoch<=feedback_held[35];feedback_valid<=1;
            end else begin
                clearance_busy_50<=1;
                feedback_valid<=0;
            end
        end
    end
    always @(posedge pixel_clk) begin
        ack_sync<={ack_sync[0],ack};
        if(video_reset_sync[1]) begin
            request<=0;frame_status<=0;frame_auxiliary<=0;
            scene_epoch<=0;feedback_held<=0;
        end else begin
            scene_epoch<=frame_auxiliary[11];
            if(pixel_x==0 && pixel_y==480) begin
                feedback_held<={scene_epoch,scene_busy,scene_ped_toggle,scene_ped_generation,
                    scene_departed_ew,scene_departed_ns};
                request<=~request;
            end
            if(ack_sync[1]==request) begin
                frame_status<=held_status;
                frame_auxiliary<=held_auxiliary;
            end
        end
    end
    traffic_scene u_scene(.clk(pixel_clk),.reset(scene_reset),.x(pixel_x),.y(pixel_y),
        .status(frame_status),.auxiliary(frame_auxiliary),.rgb(pixel_rgb),
        .clearance_busy(scene_busy),.departed_ew(scene_departed_ew),
        .departed_ns(scene_departed_ns),.ped_service_toggle(scene_ped_toggle),
        .ped_service_generation(scene_ped_generation));
    vga_640x480 u_video(.pixel_clk(pixel_clk),.reset(video_reset_sync[1]),
        .pixel_rgb(pixel_rgb),.pixel_x(pixel_x),.pixel_y(pixel_y),
        .dac_rgb({VGA_R,VGA_G,VGA_B}),.dac_blank_n(VGA_BLANK_N),
        .hsync_n(VGA_HS),.vsync_n(VGA_VS));
    assign VGA_CLK=pixel_clk;
    assign VGA_SYNC_N=0;
endmodule
`default_nettype wire
