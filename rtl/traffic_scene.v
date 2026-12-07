`default_nettype none
// Approved 480x370 artwork (RGB332 + semantic lamp masks in M10K ROM) and
// 160x480 Chinese control dashboard ROM. Preserves the 69-bit controller
// snapshot interface while providing stateful 60 Hz vehicle/pedestrian
// animation, illuminated green pedestrian crosswalks, per-signal-group valid
// countdowns, seamless north/south road extensions, and live timing UI.
module traffic_scene (
    input wire clk, reset,
    input wire [9:0] x, y,
    input wire [68:0] status,
    output reg [23:0] rgb
);
    wire [3:0] red, yellow, green, priority_pending;
    wire [1:0] ped, plan, service, ped_pending;
    wire [2:0] phase, stage;
    wire [5:0] countdown;
    wire [7:0] queue_ew, queue_ns, flow_ew, flow_ns;
    wire adaptive;
    assign {red, yellow, green, ped, phase, stage, countdown, plan, service,
        priority_pending, ped_pending, queue_ew, queue_ns, flow_ew, flow_ns,
        adaptive} = status;

    wire map_area   = (x < 10'd480) && (y >= 10'd55) && (y < 10'd425);
    wire ext_north  = (x < 10'd480) && (y >= 10'd24) && (y < 10'd55);
    wire ext_south  = (x < 10'd480) && (y >= 10'd425) && (y < 10'd453);
    wire road_view  = map_area || ext_north || ext_south;
    wire panel_area = (x >= 10'd480) && (x < 10'd640) && (y < 10'd480);

    wire [17:0] map_address   = (y - 10'd55) * 18'd480 + x;
    wire [16:0] panel_address = y * 17'd160 + (x - 10'd480);
    wire [15:0] artwork;
    wire [7:0]  panel_pixel;

`ifdef FPGA_SYNTHESIS
    altsyncram #(.operation_mode("ROM"), .width_a(16), .widthad_a(18),
        .numwords_a(177600), .init_file("assets/intersection.mif"),
        .outdata_reg_a("UNREGISTERED"), .intended_device_family("Cyclone V"),
        .lpm_type("altsyncram")) map_rom (
        .clock0(clk), .clocken0(1'b1), .aclr0(1'b0), .rden_a(1'b1),
        .wren_a(1'b0), .data_a(16'd0),
        .address_a(map_area ? map_address : 18'd0), .q_a(artwork));
    altsyncram #(.operation_mode("ROM"), .width_a(8), .widthad_a(17),
        .numwords_a(76800), .init_file("assets/panel.mif"),
        .outdata_reg_a("UNREGISTERED"), .intended_device_family("Cyclone V"),
        .lpm_type("altsyncram")) panel_rom (
        .clock0(clk), .clocken0(1'b1), .aclr0(1'b0), .rden_a(1'b1),
        .wren_a(1'b0), .data_a(8'd0),
        .address_a(panel_area ? panel_address : 17'd0), .q_a(panel_pixel));
`else
    reg [15:0] scene [0:177599];
    reg [7:0]  panel [0:76799];
    reg [15:0] artwork_sim;
    reg [7:0]  panel_sim;
    assign artwork = artwork_sim;
    assign panel_pixel = panel_sim;
    initial begin
        $readmemh("assets/intersection.hex", scene);
        $readmemh("assets/panel.hex", panel);
    end
    always @(posedge clk) begin
        artwork_sim <= scene[map_area ? map_address : 18'd0];
        panel_sim   <= panel[panel_area ? panel_address : 17'd0];
    end
`endif

    // -------------------------------------------------------------------------
    // Combinational BCD helpers (no runtime dividers on the pixel path)
    // -------------------------------------------------------------------------
    reg [3:0] cd_tens, cd_ones;
    always @* begin
        if      (countdown >= 6'd60) begin cd_tens = 4'd6; cd_ones = countdown - 6'd60; end
        else if (countdown >= 6'd50) begin cd_tens = 4'd5; cd_ones = countdown - 6'd50; end
        else if (countdown >= 6'd40) begin cd_tens = 4'd4; cd_ones = countdown - 6'd40; end
        else if (countdown >= 6'd30) begin cd_tens = 4'd3; cd_ones = countdown - 6'd30; end
        else if (countdown >= 6'd20) begin cd_tens = 4'd2; cd_ones = countdown - 6'd20; end
        else if (countdown >= 6'd10) begin cd_tens = 4'd1; cd_ones = countdown - 6'd10; end
        else                         begin cd_tens = 4'd0; cd_ones = countdown[3:0];    end
    end

    function [11:0] bin8_to_bcd;
        input [7:0] v;
        reg [3:0] h, t, o;
        reg [7:0] rem;
        begin
            if (v >= 8'd200)      begin h = 4'd2; rem = v - 8'd200; end
            else if (v >= 8'd100) begin h = 4'd1; rem = v - 8'd100; end
            else                  begin h = 4'd0; rem = v;          end
            if      (rem >= 8'd90) begin t = 4'd9; o = rem - 8'd90; end
            else if (rem >= 8'd80) begin t = 4'd8; o = rem - 8'd80; end
            else if (rem >= 8'd70) begin t = 4'd7; o = rem - 8'd70; end
            else if (rem >= 8'd60) begin t = 4'd6; o = rem - 8'd60; end
            else if (rem >= 8'd50) begin t = 4'd5; o = rem - 8'd50; end
            else if (rem >= 8'd40) begin t = 4'd4; o = rem - 8'd40; end
            else if (rem >= 8'd30) begin t = 4'd3; o = rem - 8'd30; end
            else if (rem >= 8'd20) begin t = 4'd2; o = rem - 8'd20; end
            else if (rem >= 8'd10) begin t = 4'd1; o = rem - 8'd10; end
            else                   begin t = 4'd0; o = rem[3:0];    end
            bin8_to_bcd = {h, t, o};
        end
    endfunction

    // Precomputed BCD for EW and NS queues (registered once per frame)
    reg [11:0] qew_bcd, qns_bcd;

    // -------------------------------------------------------------------------
    // Stateful 60 Hz vehicle (8 lanes x 4 slots = 32 cars) & pedestrian (8) sim
    // Updated sequentially during top header scanline y == 1 (x = 0..75),
    // keeping hardware tiny (1 shared update ALU & 1 curve LUT) and ensuring
    // both live 60 Hz VGA and single-frame simulation dumps seed cleanly.
    // -------------------------------------------------------------------------
    reg [7:0] frame_cnt;
    reg       seeded;
    reg [1:0] prev_ped;

    reg        car_active [0:31];
    reg        car_brake  [0:31];
    reg signed [10:0] car_d  [0:31]; // signed distance along lane (0 = stop slot 0)
    reg signed [10:0] car_sx [0:31]; // precomputed screen X
    reg signed [10:0] car_sy [0:31]; // precomputed screen Y
    reg [2:0]  car_rot [0:31];       // 0=E 1=W 2=S 3=N 4=NE 5=SW 6=SE 7=NW

    reg        ped_vis [0:7];
    reg        ped_walk[0:7];
    reg [7:0]  ped_pos [0:7];        // 0..126 pixels across crosswalk
    reg [9:0]  ped_sx  [0:7];
    reg [9:0]  ped_sy  [0:7];

    // Helper: left-turn 90-degree circular arc LUT (R = 32, arc length = 50 px)
    function [11:0] arc_lut;
        input [4:0] k; // 0..25, returns {fwd[5:0], side[5:0]}
        begin
            case (k)
                5'd0:  arc_lut = {6'd0,  6'd0};
                5'd1:  arc_lut = {6'd2,  6'd0};
                5'd2:  arc_lut = {6'd4,  6'd0};
                5'd3:  arc_lut = {6'd6,  6'd1};
                5'd4:  arc_lut = {6'd8,  6'd1};
                5'd5:  arc_lut = {6'd10, 6'd2};
                5'd6:  arc_lut = {6'd12, 6'd2};
                5'd7:  arc_lut = {6'd14, 6'd3};
                5'd8:  arc_lut = {6'd15, 6'd4};
                5'd9:  arc_lut = {6'd17, 6'd5};
                5'd10: arc_lut = {6'd19, 6'd6};
                5'd11: arc_lut = {6'd20, 6'd7};
                5'd12: arc_lut = {6'd22, 6'd9};
                5'd13: arc_lut = {6'd23, 6'd10};
                5'd14: arc_lut = {6'd25, 6'd12};
                5'd15: arc_lut = {6'd26, 6'd13};
                5'd16: arc_lut = {6'd27, 6'd15};
                5'd17: arc_lut = {6'd28, 6'd17};
                5'd18: arc_lut = {6'd29, 6'd18};
                5'd19: arc_lut = {6'd30, 6'd20};
                5'd20: arc_lut = {6'd30, 6'd22};
                5'd21: arc_lut = {6'd31, 6'd24};
                5'd22: arc_lut = {6'd31, 6'd26};
                5'd23: arc_lut = {6'd32, 6'd28};
                5'd24: arc_lut = {6'd32, 6'd30};
                default: arc_lut = {6'd32, 6'd32};
            endcase
        end
    endfunction

    // Combinational scratch variables for sequential per-car / per-ped update
    wire [4:0] upd_idx  = x[4:0];
    wire [2:0] upd_lane = upd_idx[4:2];
    wire [1:0] upd_slot = upd_idx[1:0];
    wire [4:0] upd_base = {upd_lane, 2'd0};

    reg [7:0]  u_q;
    reg [1:0]  u_rank;
    reg [2:0]  u_target;
    reg [7:0]  u_qminus;
    reg        u_green, u_night;
    reg [2:0]  u_wait_cnt;
    reg signed [10:0] u_ahead_d, u_min_d, u_rear_d, u_spawn, u_exit, u_max_d, u_next_d;
    reg [1:0]  u_rear_slot;
    integer    u_s;
    reg [4:0]  u_other;

    always @* begin
        u_q = upd_lane[2] ? queue_ns : queue_ew;
        // Balanced distribution across 4 lanes per axis:
        // rank 0: A-straight, rank 1: B-left, rank 2: B-straight, rank 3: A-left.
        // If left turn is active green with q==1, swap rank 0 and rank 1 so a
        // single queued vehicle is dispatched into the active left-turn lane.
        case (upd_lane[1:0])
            2'd0: u_rank = 2'd0;
            2'd3: u_rank = 2'd1;
            2'd2: u_rank = 2'd2;
            default: u_rank = 2'd3;
        endcase
        if ((upd_lane[2] ? green[3] : green[1]) && (u_q == 8'd1)) begin
            if (u_rank == 2'd0) u_rank = 2'd1;
            else if (u_rank == 2'd1) u_rank = 2'd0;
        end
        u_qminus = 8'd0;
        if (u_q > {6'd0, u_rank}) begin
            u_qminus = u_q - 8'd1 - {6'd0, u_rank};
            if (u_qminus >= 8'd12) u_target = 3'd4;
            else u_target = {1'b0, u_qminus[3:2]} + 3'd1;
        end else begin
            u_target = 3'd0;
        end

        u_green = green[{upd_lane[2], upd_lane[0]}];
        // During night yellow-flash, alternate cautious EW/NS crossing and yield to finishing walkers.
        u_night = (stage == 3'd3) &&
                  ((upd_lane[2] == frame_cnt[7]) && !(ped_vis[0] || ped_vis[1] || ped_vis[2] || ped_vis[3] ||
                                                      ped_vis[4] || ped_vis[5] || ped_vis[6] || ped_vis[7]));
        u_spawn = upd_lane[2] ? -11'sd108 : -11'sd134;
        if (upd_lane[0] == 1'b0)
            u_exit = upd_lane[2] ? 11'sd334 : 11'sd360;
        else
            u_exit = upd_lane[2] ? 11'sd386 : 11'sd340;

        u_wait_cnt  = 3'd0;
        u_ahead_d   = 11'sd600;
        u_min_d     = 11'sd600;
        u_rear_d    = 11'sd600;
        u_rear_slot = 2'd0;
        for (u_s = 0; u_s < 4; u_s = u_s + 1) begin
            u_other = {upd_lane, u_s[1:0]};
            if (car_active[u_other]) begin
                if (car_d[u_other] <= 11'sd0) begin
                    u_wait_cnt = u_wait_cnt + 3'd1;
                    if (car_d[u_other] < u_rear_d) begin
                        u_rear_d    = car_d[u_other];
                        u_rear_slot = u_s[1:0];
                    end
                end
                if (car_d[u_other] < u_min_d)
                    u_min_d = car_d[u_other];
                if (u_s[1:0] != upd_slot) begin
                    if ((car_d[u_other] > car_d[upd_idx]) ||
                        (car_d[u_other] == car_d[upd_idx] && u_s[1:0] < upd_slot)) begin
                        if (car_d[u_other] < u_ahead_d)
                            u_ahead_d = car_d[u_other];
                    end
                end
            end
        end

        u_max_d = u_ahead_d - 11'sd22;
        if (car_d[upd_idx] <= 11'sd0 && !u_green && !u_night) begin
            if (u_max_d > 11'sd0) u_max_d = 11'sd0;
        end
        u_next_d = car_d[upd_idx] + (u_night ? 11'sd1 : 11'sd2);
    end

    // Combinational screen projection for car idx = x - 32 (runs at y == 1, x = 32..63)
    wire [4:0] proj_idx  = x[4:0];
    wire [2:0] proj_lane = proj_idx[4:2];
    reg signed [10:0] p_d, p_mx, p_my, p_after;
    reg [5:0]  p_u;
    reg [11:0] p_arc;
    reg signed [10:0] p_fwd, p_side;
    reg [2:0]  p_rot;

    always @* begin
        p_d     = car_d[proj_idx];
        p_mx    = 11'sd0;
        p_my    = 11'sd0;
        p_rot   = 3'd0;
        p_u     = 6'd0;
        p_arc   = 12'd0;
        p_fwd   = 11'sd0;
        p_side  = 11'sd0;
        p_after = 11'sd0;
        if (proj_lane[0] == 1'b0) begin
            // Straight lanes
            case (proj_lane[2:1])
                2'd0: begin p_mx = 11'sd131 + p_d; p_my = 11'sd230;       p_rot = 3'd0; end
                2'd1: begin p_mx = 11'sd349 - p_d; p_my = 11'sd140;       p_rot = 3'd1; end
                2'd2: begin p_mx = 11'sd195;       p_my = 11'sd76  + p_d; p_rot = 3'd2; end
                default: begin p_mx = 11'sd285;    p_my = 11'sd294 - p_d; p_rot = 3'd3; end
            endcase
        end else begin
            // Left-turn lanes with smooth R=32 quarter-circle arc (d in 92..142)
            if (p_d <= 11'sd92) begin
                case (proj_lane[2:1])
                    2'd0: begin p_mx = 11'sd131 + p_d; p_my = 11'sd200;       p_rot = 3'd0; end
                    2'd1: begin p_mx = 11'sd349 - p_d; p_my = 11'sd170;       p_rot = 3'd1; end
                    2'd2: begin p_mx = 11'sd225;       p_my = 11'sd76  + p_d; p_rot = 3'd2; end
                    default: begin p_mx = 11'sd255;    p_my = 11'sd294 - p_d; p_rot = 3'd3; end
                endcase
            end else if (p_d <= 11'sd142) begin
                p_u    = p_d - 11'sd92;
                p_arc  = arc_lut(p_u[5:1]);
                p_fwd  = {5'd0, p_arc[11:6]};
                p_side = {5'd0, p_arc[5:0]};
                case (proj_lane[2:1])
                    2'd0: begin
                        p_mx  = 11'sd223 + p_fwd;
                        p_my  = 11'sd200 - p_side;
                        p_rot = (p_u < 6'd13) ? 3'd0 : (p_u < 6'd37) ? 3'd4 : 3'd3;
                    end
                    2'd1: begin
                        p_mx  = 11'sd257 - p_fwd;
                        p_my  = 11'sd170 + p_side;
                        p_rot = (p_u < 6'd13) ? 3'd1 : (p_u < 6'd37) ? 3'd5 : 3'd2;
                    end
                    2'd2: begin
                        p_mx  = 11'sd225 + p_side;
                        p_my  = 11'sd168 + p_fwd;
                        p_rot = (p_u < 6'd13) ? 3'd2 : (p_u < 6'd37) ? 3'd6 : 3'd0;
                    end
                    default: begin
                        p_mx  = 11'sd255 - p_side;
                        p_my  = 11'sd202 - p_fwd;
                        p_rot = (p_u < 6'd13) ? 3'd3 : (p_u < 6'd37) ? 3'd7 : 3'd1;
                    end
                endcase
            end else begin
                p_after = p_d - 11'sd142;
                case (proj_lane[2:1])
                    2'd0: begin p_mx = 11'sd255;           p_my = 11'sd168 - p_after; p_rot = 3'd3; end
                    2'd1: begin p_mx = 11'sd225;           p_my = 11'sd202 + p_after; p_rot = 3'd2; end
                    2'd2: begin p_mx = 11'sd257 + p_after; p_my = 11'sd200;           p_rot = 3'd0; end
                    default: begin p_mx = 11'sd223 - p_after; p_my = 11'sd170;        p_rot = 3'd1; end
                endcase
            end
        end
    end

    // Sequential update engine (y == 1)
    integer init_k;
    reg [2:0]  ped_i;
    reg        ped_axis, ped_go, ped_wait, ped_rise;
    reg [7:0]  ped_next_pos;
    reg [7:0]  ped_stagger;
    reg [9:0]  ped_mx_n, ped_my_n;
    always @(posedge clk) begin
        if (reset) begin
            frame_cnt <= 8'd0;
            seeded    <= 1'b0;
            prev_ped  <= 2'd0;
            qew_bcd   <= 12'd0;
            qns_bcd   <= 12'd0;
            for (init_k = 0; init_k < 32; init_k = init_k + 1) begin
                car_active[init_k] <= 1'b0;
                car_brake[init_k]  <= 1'b0;
                car_d[init_k]      <= 11'sd0;
                car_sx[init_k]     <= 11'sd0;
                car_sy[init_k]     <= 11'sd0;
                car_rot[init_k]    <= 3'd0;
            end
            for (init_k = 0; init_k < 8; init_k = init_k + 1) begin
                ped_vis[init_k]  <= 1'b0;
                ped_walk[init_k] <= 1'b0;
                ped_pos[init_k]  <= 8'd0;
                ped_sx[init_k]   <= 10'd0;
                ped_sy[init_k]   <= 10'd0;
            end
        end else if (y == 10'd1) begin
            // 1. Update 32 vehicles (1 per clock, x = 0..31)
            if (x < 10'd32) begin
                if (!seeded) begin
                    if ({1'b0, upd_slot} < u_target) begin
                        car_active[upd_idx] <= 1'b1;
                        if (u_green && upd_slot == 2'd0) begin
                            car_d[upd_idx]     <= upd_lane[0] ? 11'sd114 : 11'sd96;
                            car_brake[upd_idx] <= 1'b0;
                        end else begin
                            case (upd_slot)
                                2'd0: car_d[upd_idx] <= 11'sd0;
                                2'd1: car_d[upd_idx] <= -11'sd22;
                                2'd2: car_d[upd_idx] <= -11'sd44;
                                default: car_d[upd_idx] <= -11'sd66;
                            endcase
                            car_brake[upd_idx] <= !u_green;
                        end
                    end else begin
                        car_active[upd_idx] <= 1'b0;
                        car_brake[upd_idx]  <= 1'b0;
                        car_d[upd_idx]      <= 11'sd0;
                    end
                end else begin
                    if (car_active[upd_idx]) begin
                        if (car_d[upd_idx] <= 11'sd0 && !u_green && !u_night &&
                            (u_wait_cnt > u_target) && (upd_slot == u_rear_slot)) begin
                            car_active[upd_idx] <= 1'b0;
                            car_brake[upd_idx]  <= 1'b0;
                        end else if (u_next_d >= u_exit) begin
                            car_active[upd_idx] <= 1'b0;
                            car_brake[upd_idx]  <= 1'b0;
                        end else if (u_next_d >= u_max_d) begin
                            car_d[upd_idx]     <= u_max_d;
                            car_brake[upd_idx] <= 1'b1;
                        end else begin
                            car_d[upd_idx]     <= u_next_d;
                            car_brake[upd_idx] <= 1'b0;
                        end
                    end else begin
                        if ((u_wait_cnt < u_target) && (u_min_d > (u_spawn + 11'sd24))) begin
                            car_active[upd_idx] <= 1'b1;
                            car_d[upd_idx]      <= u_spawn;
                            car_brake[upd_idx]  <= 1'b0;
                        end
                    end
                end
            end
            // 2. Project 32 vehicles to screen coordinates (x = 32..63)
            else if (x >= 10'd32 && x < 10'd64) begin
                car_sx[proj_idx]  <= p_mx;
                car_sy[proj_idx]  <= p_my + 11'sd55;
                car_rot[proj_idx] <= p_rot;
            end
            // 3. Update 8 pedestrians (x = 64..71)
            else if (x >= 10'd64 && x < 10'd72) begin
                ped_i    = x[2:0];
                ped_axis = ped_i[2]; // 0 = EW crosswalks (N/S), 1 = NS crosswalks (W/E)
                ped_go   = ped[ped_axis];
                ped_wait = ped_pending[ped_axis];
                ped_rise = ped_go && !prev_ped[ped_axis];
                case (ped_i[1:0])
                    2'd0: ped_stagger = 8'd6;
                    2'd1: ped_stagger = 8'd18;
                    2'd2: ped_stagger = 8'd10;
                    default: ped_stagger = 8'd22;
                endcase
                if (!seeded) begin
                    if (ped_go) begin
                        ped_vis[ped_i]  <= 1'b1;
                        ped_walk[ped_i] <= 1'b1;
                        if (countdown < 6'd8)
                            ped_next_pos = ({2'd0, (6'd8 - countdown)} << 4) -
                                           ({2'd0, (6'd8 - countdown)} << 1) + ped_stagger;
                        else
                            ped_next_pos = ped_stagger;
                        if (ped_next_pos > 8'd120) ped_next_pos = 8'd120;
                        ped_pos[ped_i] <= ped_next_pos;
                    end else if (ped_wait) begin
                        ped_vis[ped_i]  <= 1'b1;
                        ped_walk[ped_i] <= 1'b0;
                        ped_next_pos    = 8'd0;
                        ped_pos[ped_i]  <= 8'd0;
                    end else begin
                        ped_vis[ped_i]  <= 1'b0;
                        ped_walk[ped_i] <= 1'b0;
                        ped_next_pos    = 8'd0;
                        ped_pos[ped_i]  <= 8'd0;
                    end
                end else if (ped_rise) begin
                    ped_vis[ped_i]  <= 1'b1;
                    ped_walk[ped_i] <= 1'b1;
                    ped_next_pos    = ped_stagger;
                    ped_pos[ped_i]  <= ped_stagger;
                end else if (ped_go) begin
                    ped_vis[ped_i]  <= 1'b1;
                    ped_walk[ped_i] <= 1'b1;
                    // Step 1 px every 3 frames (~20 px/s -> 124 px in 6.2 s < 8 s ped green)
                    if (frame_cnt[1:0] != 2'd3) begin
                        if (ped_pos[ped_i] < 8'd124)
                            ped_next_pos = ped_pos[ped_i] + 8'd1;
                        else
                            ped_next_pos = 8'd124;
                    end else begin
                        ped_next_pos = ped_pos[ped_i];
                    end
                    ped_pos[ped_i] <= ped_next_pos;
                    if (ped_next_pos >= 8'd124) ped_walk[ped_i] <= 1'b0;
                end else if (ped_vis[ped_i] && ped_pos[ped_i] > 8'd0 && ped_pos[ped_i] < 8'd124) begin
                    // Finish stepping off crosswalk if green ended mid-stride
                    ped_walk[ped_i] <= 1'b1;
                    ped_next_pos    = (ped_pos[ped_i] < 8'd122) ? (ped_pos[ped_i] + 8'd2) : 8'd124;
                    ped_pos[ped_i]  <= ped_next_pos;
                    if (ped_next_pos >= 8'd124) begin
                        ped_vis[ped_i]  <= 1'b0;
                        ped_walk[ped_i] <= 1'b0;
                    end
                end else if (ped_wait) begin
                    ped_vis[ped_i]  <= 1'b1;
                    ped_walk[ped_i] <= 1'b0;
                    ped_next_pos    = 8'd0;
                    ped_pos[ped_i]  <= 8'd0;
                end else begin
                    ped_vis[ped_i]  <= 1'b0;
                    ped_walk[ped_i] <= 1'b0;
                    ped_next_pos    = 8'd0;
                    ped_pos[ped_i]  <= 8'd0;
                end

                case (ped_i)
                    3'd0: begin ped_mx_n = 10'd178 + {2'd0, ped_next_pos}; ped_my_n = 10'd99;  end
                    3'd1: begin ped_mx_n = 10'd302 - {2'd0, ped_next_pos}; ped_my_n = 10'd105; end
                    3'd2: begin ped_mx_n = 10'd302 - {2'd0, ped_next_pos}; ped_my_n = 10'd266; end
                    3'd3: begin ped_mx_n = 10'd178 + {2'd0, ped_next_pos}; ped_my_n = 10'd272; end
                    3'd4: begin ped_mx_n = 10'd154; ped_my_n = 10'd123 + {2'd0, ped_next_pos}; end
                    3'd5: begin ped_mx_n = 10'd161; ped_my_n = 10'd247 - {2'd0, ped_next_pos}; end
                    3'd6: begin ped_mx_n = 10'd319; ped_my_n = 10'd247 - {2'd0, ped_next_pos}; end
                    default: begin ped_mx_n = 10'd326; ped_my_n = 10'd123 + {2'd0, ped_next_pos}; end
                endcase
                ped_sx[ped_i] <= ped_mx_n;
                ped_sy[ped_i] <= ped_my_n + 10'd55;
            end
            // 4. Latch per-frame state & queue BCD (x = 72)
            else if (x == 10'd72) begin
                seeded    <= 1'b1;
                prev_ped  <= ped;
                frame_cnt <= frame_cnt + 8'd1;
                qew_bcd   <= bin8_to_bcd(queue_ew);
                qns_bcd   <= bin8_to_bcd(queue_ns);
            end
        end
    end

    // -------------------------------------------------------------------------
    // Pixel-level helper functions
    // -------------------------------------------------------------------------
    function [23:0] expand;
        input [7:0] p;
        begin
            expand = {{p[7:5], p[7:5], p[7:6]},
                      {p[4:2], p[4:2], p[4:3]},
                      {p[1:0], p[1:0], p[1:0], p[1:0]}};
        end
    endfunction

    function [23:0] dim_night;
        input [23:0] c;
        begin
            // Gentle dusk tint for night plan (plan == 2): ~75% R/G, ~87.5% B
            dim_night = {c[23:16] - {2'b00, c[23:18]},
                         c[15:8]  - {2'b00, c[15:10]},
                         c[7:0]   - {3'b000, c[7:3]}};
        end
    endfunction

    function [6:0] seg7;
        input [3:0] n;
        begin
            case (n)
                4'd0: seg7 = 7'b1111110;
                4'd1: seg7 = 7'b0110000;
                4'd2: seg7 = 7'b1101101;
                4'd3: seg7 = 7'b1111001;
                4'd4: seg7 = 7'b0110011;
                4'd5: seg7 = 7'b1011011;
                4'd6: seg7 = 7'b1011111;
                4'd7: seg7 = 7'b1110000;
                4'd8: seg7 = 7'b1111111;
                4'd9: seg7 = 7'b1111011;
                4'd10: seg7 = 7'b0000001; // dash '-'
                default: seg7 = 7'b0000000;
            endcase
        end
    endfunction

    // Compact 7x10 7-segment digit (2 px strokes) for on-map signal countdowns
    function digit7x10;
        input signed [10:0] px, py;
        input [3:0] n;
        reg [6:0] s;
        begin
            s = seg7(n);
            digit7x10 = (px >= 0 && px < 7 && py >= 0 && py < 10) && (
                (s[6] && py < 2 && px >= 1 && px < 6) ||
                (s[5] && px >= 5 && py >= 1 && py < 5) ||
                (s[4] && px >= 5 && py >= 5 && py < 9) ||
                (s[3] && py >= 8 && px >= 1 && px < 6) ||
                (s[2] && px < 2 && py >= 5 && py < 9) ||
                (s[1] && px < 2 && py >= 1 && py < 5) ||
                (s[0] && py >= 4 && py < 6 && px >= 1 && px < 6));
        end
    endfunction

    // Medium 10x16 digit for panel queue readouts
    function digit10x16;
        input signed [10:0] px, py;
        input [3:0] n;
        reg [6:0] s;
        begin
            s = seg7(n);
            digit10x16 = (px >= 0 && px < 10 && py >= 0 && py < 16) && (
                (s[6] && py < 2 && px >= 2 && px < 8) ||
                (s[5] && px >= 8 && py >= 1 && py < 8) ||
                (s[4] && px >= 8 && py >= 8 && py < 15) ||
                (s[3] && py >= 14 && px >= 2 && px < 8) ||
                (s[2] && px < 2 && py >= 8 && py < 15) ||
                (s[1] && px < 2 && py >= 1 && py < 8) ||
                (s[0] && py >= 7 && py < 9 && px >= 2 && px < 8));
        end
    endfunction

    // Large 12x22 digit for panel primary countdown
    function digit12x22;
        input signed [10:0] px, py;
        input [3:0] n;
        reg [6:0] s;
        begin
            s = seg7(n);
            digit12x22 = (px >= 0 && px < 12 && py >= 0 && py < 22) && (
                (s[6] && py < 3 && px >= 2 && px < 10) ||
                (s[5] && px >= 9 && py >= 2 && py < 11) ||
                (s[4] && px >= 9 && py >= 11 && py < 20) ||
                (s[3] && py >= 19 && px >= 2 && px < 10) ||
                (s[2] && px < 3 && py >= 11 && py < 20) ||
                (s[1] && px < 3 && py >= 2 && py < 11) ||
                (s[0] && py >= 9 && py < 12 && px >= 2 && px < 10));
        end
    endfunction

    // -------------------------------------------------------------------------
    // Stage A (negedge -> posedge): Parallel bounding-box hit test for 32 cars
    // using an 8x4 balanced mux tree, latched on posedge clk with M10K ROMs.
    // Stage B (posedge -> negedge): Single winning sprite pixel decoder.
    // -------------------------------------------------------------------------
    reg [31:0] car_bbox_hit;
    reg [7:0]  lane_hit;
    reg [1:0]  lane_slot [0:7];
    reg signed [10:0] lane_sx [0:7];
    reg signed [10:0] lane_sy [0:7];
    reg [2:0]  lane_rot   [0:7];
    reg        lane_brake [0:7];
    reg        car_hit_c;
    reg [2:0]  win_lane_c;
    reg [1:0]  win_slot_c;
    reg signed [10:0] win_sx_c, win_sy_c;
    reg [2:0]  win_rot_c;
    reg        win_brake_c;
    integer    ci, li;
    reg signed [10:0] bdx, bdy;
    wire signed [10:0] sx_cur = {1'b0, x};
    wire signed [10:0] sy_cur = {1'b0, y};

    always @* begin
        car_bbox_hit = 32'd0;
        lane_hit     = 8'd0;
        car_hit_c    = 1'b0;
        win_lane_c   = 3'd0;
        win_slot_c   = 2'd0;
        win_sx_c     = 11'sd0;
        win_sy_c     = 11'sd0;
        win_rot_c    = 3'd0;
        win_brake_c  = 1'b0;
        bdx          = 11'sd0;
        bdy          = 11'sd0;
        for (li = 0; li < 8; li = li + 1) begin
            lane_slot[li]  = 2'd0;
            lane_sx[li]    = 11'sd0;
            lane_sy[li]    = 11'sd0;
            lane_rot[li]   = 3'd0;
            lane_brake[li] = 1'b0;
        end
        if (road_view) begin
            for (ci = 0; ci < 32; ci = ci + 1) begin
                bdx = sx_cur - car_sx[ci];
                bdy = sy_cur - car_sy[ci];
                if (car_active[ci] &&
                    bdx >= -11'sd12 && bdx <= 11'sd12 &&
                    bdy >= -11'sd12 && bdy <= 11'sd12) begin
                    car_bbox_hit[ci] = 1'b1;
                end
            end
            for (li = 0; li < 8; li = li + 1) begin
                if (car_bbox_hit[li*4 + 0]) begin
                    lane_hit[li] = 1'b1; lane_slot[li] = 2'd0;
                    lane_sx[li] = car_sx[li*4+0]; lane_sy[li] = car_sy[li*4+0];
                    lane_rot[li] = car_rot[li*4+0]; lane_brake[li] = car_brake[li*4+0];
                end else if (car_bbox_hit[li*4 + 1]) begin
                    lane_hit[li] = 1'b1; lane_slot[li] = 2'd1;
                    lane_sx[li] = car_sx[li*4+1]; lane_sy[li] = car_sy[li*4+1];
                    lane_rot[li] = car_rot[li*4+1]; lane_brake[li] = car_brake[li*4+1];
                end else if (car_bbox_hit[li*4 + 2]) begin
                    lane_hit[li] = 1'b1; lane_slot[li] = 2'd2;
                    lane_sx[li] = car_sx[li*4+2]; lane_sy[li] = car_sy[li*4+2];
                    lane_rot[li] = car_rot[li*4+2]; lane_brake[li] = car_brake[li*4+2];
                end else if (car_bbox_hit[li*4 + 3]) begin
                    lane_hit[li] = 1'b1; lane_slot[li] = 2'd3;
                    lane_sx[li] = car_sx[li*4+3]; lane_sy[li] = car_sy[li*4+3];
                    lane_rot[li] = car_rot[li*4+3]; lane_brake[li] = car_brake[li*4+3];
                end
            end
            if      (lane_hit[0]) begin car_hit_c = 1'b1; win_lane_c = 3'd0; end
            else if (lane_hit[1]) begin car_hit_c = 1'b1; win_lane_c = 3'd1; end
            else if (lane_hit[2]) begin car_hit_c = 1'b1; win_lane_c = 3'd2; end
            else if (lane_hit[3]) begin car_hit_c = 1'b1; win_lane_c = 3'd3; end
            else if (lane_hit[4]) begin car_hit_c = 1'b1; win_lane_c = 3'd4; end
            else if (lane_hit[5]) begin car_hit_c = 1'b1; win_lane_c = 3'd5; end
            else if (lane_hit[6]) begin car_hit_c = 1'b1; win_lane_c = 3'd6; end
            else if (lane_hit[7]) begin car_hit_c = 1'b1; win_lane_c = 3'd7; end
            win_slot_c  = lane_slot[win_lane_c];
            win_sx_c    = lane_sx[win_lane_c];
            win_sy_c    = lane_sy[win_lane_c];
            win_rot_c   = lane_rot[win_lane_c];
            win_brake_c = lane_brake[win_lane_c];
        end
    end

    // Pipeline winning car selection onto posedge clk (same clock edge as M10K ROMs)
    reg        car_hit_r;
    reg [2:0]  win_lane_r;
    reg [1:0]  win_slot_r;
    reg signed [10:0] win_sx_r, win_sy_r;
    reg [2:0]  win_rot_r;
    reg        win_brake_r;
    always @(posedge clk) begin
        if (reset) begin
            car_hit_r   <= 1'b0;
            win_lane_r  <= 3'd0;
            win_slot_r  <= 2'd0;
            win_sx_r    <= 11'sd0;
            win_sy_r    <= 11'sd0;
            win_rot_r   <= 3'd0;
            win_brake_r <= 1'b0;
        end else begin
            car_hit_r   <= car_hit_c;
            win_lane_r  <= win_lane_c;
            win_slot_r  <= win_slot_c;
            win_sx_r    <= win_sx_c;
            win_sy_r    <= win_sy_c;
            win_rot_r   <= win_rot_c;
            win_brake_r <= win_brake_c;
        end
    end

    // Stage B (posedge -> negedge): Single car sprite renderer for registered winner
    reg        car_px_valid;
    reg [23:0] car_px_rgb;
    reg signed [10:0] cdx, cdy, clx, cly, abs_lx, abs_ly;
    reg [2:0]  c_rot, c_lane;
    reg [1:0]  c_slot;
    reg        c_brake, c_is_prio_lane;
    reg [23:0] c_body;

    always @* begin
        car_px_valid   = 1'b0;
        car_px_rgb     = 24'd0;
        cdx            = sx_cur - win_sx_r;
        cdy            = sy_cur - win_sy_r;
        c_rot          = win_rot_r;
        c_brake        = win_brake_r;
        c_lane         = win_lane_r;
        c_slot         = win_slot_r;
        clx            = 11'sd0;
        cly            = 11'sd0;
        abs_lx         = 11'sd0;
        abs_ly         = 11'sd0;
        c_is_prio_lane = (stage == 3'd0 && service != 2'd0 && c_lane[0] == 1'b0 &&
                          ((phase == 3'd0 && !c_lane[2]) || (phase == 3'd2 && c_lane[2])));

        // Distinct vivid vehicle palette by direction + priority styling
        if (c_is_prio_lane && c_slot == 2'd0) begin
            c_body = (service == 2'd2) ? 24'hf0f6fa : 24'hffd24c;
        end else if (!c_lane[2]) begin
            case (c_slot)
                2'd0: c_body = 24'h5cc4f5;
                2'd1: c_body = 24'h3ca8e8;
                2'd2: c_body = 24'h7ad6fa;
                default: c_body = 24'h4bb4ed;
            endcase
        end else begin
            case (c_slot)
                2'd0: c_body = 24'hf59e54;
                2'd1: c_body = 24'hfaa848;
                2'd2: c_body = 24'hef8452;
                default: c_body = 24'hf7b85e;
            endcase
        end

        if (car_hit_r) begin
            case (c_rot)
                3'd0: begin clx = cdx;        cly = cdy;        end // E
                3'd1: begin clx = -cdx;       cly = -cdy;       end // W
                3'd2: begin clx = cdy;        cly = -cdx;       end // S
                3'd3: begin clx = -cdy;       cly = cdx;        end // N
                3'd4: begin clx = cdx - cdy;  cly = cdx + cdy;  end // NE
                3'd5: begin clx = -cdx + cdy; cly = -cdx - cdy; end // SW
                3'd6: begin clx = cdx + cdy;  cly = cdy - cdx;  end // SE
                default: begin clx = -cdx - cdy; cly = cdx - cdy; end // NW
            endcase
            abs_lx = (clx < 0) ? -clx : clx;
            abs_ly = (cly < 0) ? -cly : cly;

            if (c_rot < 3'd4) begin
                // Cardinal 17x9 car with rounded corners, outline, glass, lights
                if (abs_lx <= 11'sd8 && abs_ly <= 11'sd4 &&
                    !(abs_lx == 11'sd8 && abs_ly == 11'sd4)) begin
                    car_px_valid = 1'b1;
                    if (abs_lx == 11'sd8 || abs_ly == 11'sd4)
                        car_px_rgb = 24'h152129;
                    else if (clx == 11'sd7 && (cly == -11'sd3 || cly == 11'sd3)) begin
                        if (c_lane[0] && cly == -11'sd3 && frame_cnt[4])
                            car_px_rgb = 24'hffae1a; // left-turn blinker
                        else
                            car_px_rgb = 24'hfff9d6; // headlight
                    end else if (clx == -11'sd7 && (cly == -11'sd3 || cly == 11'sd3))
                        car_px_rgb = c_brake ? 24'hff2a38 : 24'h9c343b;
                    else if (c_brake && clx == -11'sd7 && abs_ly <= 11'sd2)
                        car_px_rgb = 24'hff3a46;
                    else if (clx >= 11'sd2 && clx <= 11'sd4 && abs_ly <= 11'sd3)
                        car_px_rgb = (clx == 11'sd3 && cly == -11'sd2) ? 24'ha8def0 : 24'h223644;
                    else if (clx >= -11'sd5 && clx <= -11'sd4 && abs_ly <= 11'sd2)
                        car_px_rgb = 24'h223644;
                    else if (c_is_prio_lane && c_slot == 2'd0 && service == 2'd2 &&
                             clx >= -11'sd1 && clx <= 11'sd0 && abs_ly <= 11'sd2)
                        car_px_rgb = (cly < 0) ? (frame_cnt[3] ? 24'hff2244 : 24'h2288ff)
                                               : (frame_cnt[3] ? 24'h2288ff : 24'hff2244);
                    else
                        car_px_rgb = c_body;
                end else if (plan == 2'd2 && !c_brake &&
                             clx >= 11'sd9 && clx <= 11'sd12 && abs_ly <= 11'sd3) begin
                    // Subtle night headlight beam ahead of moving cars
                    car_px_valid = 1'b1;
                    car_px_rgb   = 24'h8ea89c;
                end
            end else begin
                // 45-degree rotated car during left turn (scaled by sqrt(2))
                if (abs_lx <= 11'sd11 && abs_ly <= 11'sd6 && (abs_lx + abs_ly) <= 11'sd15) begin
                    car_px_valid = 1'b1;
                    if (abs_lx >= 11'sd10 || abs_ly >= 11'sd5 || (abs_lx + abs_ly) == 11'sd15)
                        car_px_rgb = 24'h152129;
                    else if (clx >= 11'sd8 && abs_ly >= 11'sd3) begin
                        if (c_lane[0] && cly <= -11'sd3 && frame_cnt[4])
                            car_px_rgb = 24'hffae1a;
                        else
                            car_px_rgb = 24'hfff9d6;
                    end else if (clx <= -11'sd8 && abs_ly >= 11'sd3)
                        car_px_rgb = c_brake ? 24'hff2a38 : 24'h9c343b;
                    else if (clx >= 11'sd2 && clx <= 11'sd6 && abs_ly <= 11'sd4)
                        car_px_rgb = 24'h223644;
                    else if (clx >= -11'sd7 && clx <= -11'sd5 && abs_ly <= 11'sd3)
                        car_px_rgb = 24'h223644;
                    else
                        car_px_rgb = c_body;
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // Parallel bounding-box hit test for 8 pedestrians + single sprite decoder
    // -------------------------------------------------------------------------
    reg [7:0]  ped_bbox_hit;
    reg        ped_hit;
    reg [2:0]  ped_win_id;
    integer    pi;
    reg signed [10:0] p_dx, p_dy, p_adx, p_ady;
    reg        ped_px_valid;
    reg [23:0] ped_px_rgb;
    reg        p_stride;
    reg [23:0] p_jacket;

    always @* begin
        ped_bbox_hit = 8'd0;
        ped_hit      = 1'b0;
        ped_win_id   = 3'd0;
        p_dx         = 11'sd0;
        p_dy         = 11'sd0;
        if (map_area) begin
            for (pi = 0; pi < 8; pi = pi + 1) begin
                p_dx = sx_cur - {1'b0, ped_sx[pi]};
                p_dy = sy_cur - {1'b0, ped_sy[pi]};
                if (ped_vis[pi] &&
                    p_dx >= -11'sd4 && p_dx <= 11'sd4 &&
                    p_dy >= -11'sd5 && p_dy <= 11'sd5) begin
                    ped_bbox_hit[pi] = 1'b1;
                end
            end
            for (pi = 7; pi >= 0; pi = pi - 1) begin
                if (ped_bbox_hit[pi]) begin
                    ped_hit    = 1'b1;
                    ped_win_id = pi[2:0];
                end
            end
        end

        ped_px_valid = 1'b0;
        ped_px_rgb   = 24'd0;
        p_dx         = sx_cur - {1'b0, ped_sx[ped_win_id]};
        p_dy         = sy_cur - {1'b0, ped_sy[ped_win_id]};
        p_adx        = (p_dx < 0) ? -p_dx : p_dx;
        p_ady        = (p_dy < 0) ? -p_dy : p_dy;
        p_stride     = ped_walk[ped_win_id] && (frame_cnt[3] ^ ped_win_id[0]);
        // Vivid high-contrast jackets that pop cleanly over lit green crosswalks
        p_jacket     = ped_win_id[2] ? (ped_win_id[0] ? 24'hff7890 : 24'hffdf55)
                                     : (ped_win_id[0] ? 24'hffe866 : 24'hff845c);

        if (ped_hit) begin
            // Head (dy in -5..-2, dx in -2..2) with dark outline
            if (p_dy >= -11'sd5 && p_dy <= -11'sd2 && p_adx <= 11'sd2 &&
                !(p_adx == 11'sd2 && (p_dy == -11'sd5 || p_dy == -11'sd2))) begin
                ped_px_valid = 1'b1;
                if (p_dy == -11'sd5 || p_dy == -11'sd2 || p_adx == 11'sd2)
                    ped_px_rgb = 24'h131e26;
                else
                    ped_px_rgb = 24'hffe3c2;
            end
            // Torso / shoulders (dy in -1..2, dx in -4..4) with dark outline
            else if (p_dy >= -11'sd1 && p_dy <= 11'sd2 && p_adx <= 11'sd4 &&
                     !(p_adx == 11'sd4 && p_dy == 11'sd2)) begin
                ped_px_valid = 1'b1;
                if (p_dy == -11'sd1 || p_dy == 11'sd2 || p_adx == 11'sd4)
                    ped_px_rgb = 24'h131e26;
                else
                    ped_px_rgb = p_jacket;
            end
            // Animated walking legs (dy in 3..5)
            else if (p_dy >= 11'sd3 && p_dy <= 11'sd5) begin
                if (p_stride) begin
                    if ((p_dx >= -11'sd3 && p_dx <= -11'sd1) ||
                        (p_dx >= 11'sd1  && p_dx <= 11'sd3 && p_dy <= 11'sd4)) begin
                        ped_px_valid = 1'b1;
                        ped_px_rgb   = 24'h1b2c38;
                    end
                end else begin
                    if ((p_dx >= -11'sd2 && p_dx <= -11'sd1 && p_dy <= 11'sd4) ||
                        (p_dx >= 11'sd1  && p_dx <= 11'sd3)) begin
                        ped_px_valid = 1'b1;
                        ped_px_rgb   = 24'h1b2c38;
                    end
                end
            end
        end
    end

    // Register pedestrian sprite outputs on posedge clk to match M10K ROM edge
    reg        ped_px_valid_r;
    reg [23:0] ped_px_rgb_r;
    always @(posedge clk) begin
        if (reset) begin
            ped_px_valid_r <= 1'b0;
            ped_px_rgb_r   <= 24'd0;
        end else begin
            ped_px_valid_r <= ped_px_valid;
            ped_px_rgb_r   <= ped_px_rgb;
        end
    end

    // -------------------------------------------------------------------------
    // Main pixel synthesis
    // -------------------------------------------------------------------------
    wire ew_cd_green  = (stage == 3'd0) && (phase == 3'd0 || phase == 3'd1);
    wire ew_cd_yellow = (stage == 3'd1) && (|(yellow[1:0]));
    wire ew_cd_valid  = ew_cd_green || ew_cd_yellow;

    wire ns_cd_green  = (stage == 3'd0) && (phase == 3'd2 || phase == 3'd3);
    wire ns_cd_yellow = (stage == 3'd1) && (|(yellow[3:2]));
    wire ns_cd_valid  = ns_cd_green || ns_cd_yellow;

    wire ped_ew_cd_valid = (stage == 3'd0) && ped[0];
    wire ped_ns_cd_valid = (stage == 3'd0) && ped[1];

    wire ped_flash_hi = (countdown > 6'd2) || frame_cnt[4];
    wire [23:0] stage_accent =
        (stage == 3'd0) ? 24'h4ce896 :
        (stage == 3'd1) ? 24'hffcc44 :
        (stage == 3'd2) ? 24'hff5e66 :
                          ((|yellow) ? 24'hffcc44 : 24'h5c6f7a);

    integer tag, head, slot, axis, mask;
    reg active;
    reg signed [10:0] mx, my, bx, by, px_p, py_p;
    reg [7:0]  ext_code;
    reg        ext_dash;
    reg        in_ew_cw, in_ns_cw, is_white_stripe;
    reg        cd_hit, cd_valid, cd_border, cd_digit;
    reg [23:0] cd_color;
    reg [3:0]  cd_d0, cd_d1;
    reg [2:0]  phase_seg;
    reg        pill_hit, pill_active;
    reg [23:0] pill_fill, pill_border;
    reg [7:0]  bar_len_ew, bar_len_ns;
    reg [3:0]  chev_phase;
    reg signed [10:0] ch_x, ch_y;

    always @* begin
        rgb = 24'h111c24;
        tag = 0; head = 0; slot = 0; axis = 0; mask = 0; active = 1'b0;
        mx = sx_cur;
        my = sy_cur - 11'sd55;
        bx = 11'sd0; by = 11'sd0;
        px_p = sx_cur - 11'sd480;
        py_p = sy_cur;
        ext_code = 8'hba;
        ext_dash = 1'b0;
        in_ew_cw = 1'b0; in_ns_cw = 1'b0; is_white_stripe = 1'b0;
        cd_hit = 1'b0; cd_valid = 1'b0; cd_border = 1'b0; cd_digit = 1'b0;
        cd_color = 24'h455862; cd_d0 = 4'd10; cd_d1 = 4'd10;
        phase_seg = 3'd0;
        pill_hit = 1'b0; pill_active = 1'b0;
        pill_fill = 24'h203240; pill_border = 24'h30485a;
        bar_len_ew = (queue_ew >= 8'd17) ? 8'd136 : {queue_ew[4:0], 3'b000};
        bar_len_ns = (queue_ns >= 8'd17) ? 8'd136 : {queue_ns[4:0], 3'b000};
        chev_phase = frame_cnt[5:2];
        ch_x = 11'sd0; ch_y = 11'sd0;

        // =====================================================================
        // 1. TOP STATUS RIBBON (x < 480, y < 24)
        // =====================================================================
        if (x < 10'd480 && y < 10'd24) begin
            rgb = 24'h131f28;
            if (y == 10'd23) begin
                rgb = 24'h2b4152;
            end else begin
                // Left live stage lamp beacon
                if (x >= 10'd10 && x < 10'd22 && y >= 10'd6 && y < 10'd18)
                    rgb = stage_accent;
                // Sleek live countdown progress bar (proportional to countdown, up to 45 s)
                if (y >= 10'd8 && y < 10'd16 && x >= 10'd30 && x < 10'd470) begin
                    if (y == 10'd8 || y == 10'd15 || x == 10'd30 || x == 10'd469) begin
                        rgb = 24'h2b4152;
                    end else if (stage == 3'd3) begin
                        rgb = (|yellow) ? 24'hffcc44 : 24'h1b2b36;
                    end else if ((x - 10'd31) < ({4'd0, countdown} << 3) + {4'd0, countdown}) begin
                        if (stage == 3'd0 && service == 2'd2)
                            rgb = (frame_cnt[3] ^ x[4]) ? 24'hff3b4a : 24'h2c8cff;
                        else if (stage == 3'd0 && service == 2'd1)
                            rgb = 24'hffd24c;
                        else
                            rgb = stage_accent;
                    end else begin
                        rgb = 24'h1a2934;
                    end
                end
            end
        end

        // =====================================================================
        // 2. ROAD VIEW: CONFIRMED 480x370 MAP + SEAMLESS NORTH/SOUTH EXTENSIONS
        // =====================================================================
        else if (road_view) begin
            // Layer 0: Base road / seamless north & south extensions
            if (map_area) begin
                rgb = expand(artwork[7:0]);
                tag = artwork[12:8];
                if (plan == 2'd2 && tag == 0)
                    rgb = dim_night(rgb);
            end else begin
                // Exact RGB332 match to rows 0 and 369 of intersection.hex
                ext_dash = ext_north
                    ? ((y >= 10'd38 && y < 10'd46) || (y < 10'd29))
                    : ((y >= 10'd434 && y < 10'd442) || (y >= 10'd451));
                if (x < 10'd174 || x >= 10'd306)
                    ext_code = 8'hba;
                else if (x < 10'd180 || x >= 10'd300)
                    ext_code = 8'hff;
                else if ((x >= 10'd236 && x < 10'd238) || (x >= 10'd242 && x < 10'd244))
                    ext_code = 8'hb5;
                else if (ext_dash && ((x >= 10'd209 && x < 10'd211) || (x >= 10'd269 && x < 10'd271)))
                    ext_code = 8'h92;
                else
                    ext_code = 8'h29;
                rgb = expand(ext_code);
                if (plan == 2'd2)
                    rgb = dim_night(rgb);
            end

            // Layer 1: Illuminated Pedestrian Crosswalks (putting ped green ON the zebra crossings!)
            if (map_area && tag == 0) begin
                in_ew_cw = (mx >= 11'sd182 && mx <= 11'sd298) &&
                           ((my >= 11'sd93 && my <= 11'sd110) || (my >= 11'sd260 && my <= 11'sd277));
                in_ns_cw = (my >= 11'sd127 && my <= 11'sd243) &&
                           ((mx >= 11'sd149 && mx <= 11'sd166) || (mx >= 11'sd314 && mx <= 11'sd331));
                is_white_stripe = (artwork[7:5] >= 3'd6) && (artwork[4:2] >= 3'd6);

                // EW pedestrian green -> North & South zebra crossings glow bright green!
                if (in_ew_cw) begin
                    if (ped[0]) begin
                        if (my == 11'sd93 || my == 11'sd94 || my == 11'sd109 || my == 11'sd110 ||
                            my == 11'sd260 || my == 11'sd261 || my == 11'sd276 || my == 11'sd277)
                            rgb = ped_flash_hi ? 24'h4ef296 : 24'h2ca868;
                        else if (is_white_stripe)
                            rgb = ped_flash_hi ? 24'h62ffaa : 24'h3ed484;
                        else
                            rgb = 24'h1d4f3d;
                    end else if (ped[1]) begin
                        // Subtle red curb-end stop bar when perpendicular crosswalk is green
                        if (mx <= 11'sd184 || mx >= 11'sd296)
                            rgb = 24'he64c56;
                    end
                end

                // NS pedestrian green -> West & East zebra crossings glow bright green!
                if (in_ns_cw) begin
                    if (ped[1]) begin
                        if (mx == 11'sd149 || mx == 11'sd150 || mx == 11'sd165 || mx == 11'sd166 ||
                            mx == 11'sd314 || mx == 11'sd315 || mx == 11'sd330 || mx == 11'sd331)
                            rgb = ped_flash_hi ? 24'h4ef296 : 24'h2ca868;
                        else if (is_white_stripe)
                            rgb = ped_flash_hi ? 24'h62ffaa : 24'h3ed484;
                        else
                            rgb = 24'h1d4f3d;
                    end else if (ped[0]) begin
                        if (my <= 11'sd129 || my >= 11'sd241)
                            rgb = 24'he64c56;
                    end
                end

                // Pending pedestrian waiting curb strips (immediate KEY2 feedback!)
                if (!ped[0] && ped_pending[0] &&
                    ((mx >= 11'sd176 && mx <= 11'sd179) || (mx >= 11'sd301 && mx <= 11'sd304)) &&
                    ((my >= 11'sd95 && my <= 11'sd108) || (my >= 11'sd262 && my <= 11'sd275))) begin
                    rgb = frame_cnt[4] ? 24'hffcc44 : 24'hb88c28;
                end
                if (!ped[1] && ped_pending[1] &&
                    ((my >= 11'sd121 && my <= 11'sd124) || (my >= 11'sd246 && my <= 11'sd249)) &&
                    ((mx >= 11'sd151 && mx <= 11'sd164) || (mx >= 11'sd316 && mx <= 11'sd329))) begin
                    rgb = frame_cnt[4] ? 24'hffcc44 : 24'hb88c28;
                end

                // Animated directional crossing chevrons beside active green crosswalks
                if (ped[0] && mx >= 11'sd186 && mx <= 11'sd294) begin
                    if (my >= 11'sd115 && my <= 11'sd123) begin
                        // North crosswalk inner edge: marching '>' arrows (West -> East)
                        ch_y = (my >= 11'sd119) ? (my - 11'sd119) : (11'sd119 - my);
                        ch_x = (mx - {7'd0, chev_phase}) & 11'sd15;
                        if (ch_x == (11'sd4 - ch_y) || ch_x == (11'sd5 - ch_y))
                            rgb = 24'h55ee99;
                    end else if (my >= 11'sd247 && my <= 11'sd255) begin
                        // South crosswalk inner edge: marching '<' arrows (East -> West)
                        ch_y = (my >= 11'sd251) ? (my - 11'sd251) : (11'sd251 - my);
                        ch_x = (mx + {7'd0, chev_phase}) & 11'sd15;
                        if (ch_x == (11'sd4 + ch_y) || ch_x == (11'sd5 + ch_y))
                            rgb = 24'h55ee99;
                    end
                end
                if (ped[1] && my >= 11'sd131 && my <= 11'sd239) begin
                    if (mx >= 11'sd170 && mx <= 11'sd178) begin
                        // West crosswalk inner edge: marching 'v' arrows (North -> South)
                        ch_x = (mx >= 11'sd174) ? (mx - 11'sd174) : (11'sd174 - mx);
                        ch_y = (my - {7'd0, chev_phase}) & 11'sd15;
                        if (ch_y == (11'sd4 - ch_x) || ch_y == (11'sd5 - ch_x))
                            rgb = 24'h55ee99;
                    end else if (mx >= 11'sd302 && mx <= 11'sd310) begin
                        // East crosswalk inner edge: marching '^' arrows (South -> North)
                        ch_x = (mx >= 11'sd306) ? (mx - 11'sd306) : (11'sd306 - mx);
                        ch_y = (my + {7'd0, chev_phase}) & 11'sd15;
                        if (ch_y == (11'sd4 + ch_x) || ch_y == (11'sd5 + ch_x))
                            rgb = 24'h55ee99;
                    end
                end
            end

            // Layer 2: Stateful 32 Vehicles (Stage B sprite decode after posedge winner reg)
            if (car_px_valid)
                rgb = car_px_rgb;

            // Layer 3: Stateful 8 Walking/Waiting Pedestrians (registered on posedge clk with ROM)
            if (ped_px_valid_r)
                rgb = ped_px_rgb_r;

            // Layer 4: Overhead Signal Lamps (always on top of cars, exact TB-verified pixels!)
            if (map_area && tag != 0) begin
                if (tag >= 1 && tag <= 16) begin
                    head = (tag - 1) / 4;
                    slot = (tag - 1) % 4;
                    axis = (head < 2) ? 2 : 0;
                    mask = 3 << axis;
                    case (slot)
                        0: active = |(red & mask) && !(|(green & mask)) && !(|(yellow & mask));
                        1: active = |(yellow & mask);
                        2: active = green[axis];
                        3: active = |(green & mask);
                    endcase
                    rgb = active ? (slot == 0 ? 24'hff6666 :
                                    slot == 1 ? 24'hffcc44 : 24'h55ee99)
                                 : 24'h35464e;
                end else if (tag >= 21 && tag <= 24) begin
                    axis = (tag < 23) ? 2 : 0;
                    rgb = green[axis + 1] ? 24'h55ee99 : 24'h35464e;
                end else if (tag >= 17 && tag <= 20) begin
                    axis = (tag >= 19) ? 1 : 0;
                    active = tag[0] ? !ped[axis] : ped[axis];
                    rgb = active ? (tag[0] ? 24'hff6666 : 24'h55ee99) : 24'h35464e;
                end
            end

            // Layer 5: Per-Signal-Group Valid Countdown Badges (only provable times!)
            if (map_area) begin
                // Head 0 (North side, NS traffic): mx 294..315, my 66..81
                if (mx >= 11'sd294 && mx <= 11'sd315 && my >= 11'sd66 && my <= 11'sd81) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd294;
                    by       = my - 11'sd66;
                    cd_valid = ns_cd_valid;
                    cd_color = ns_cd_green ? 24'h55ee99 : (ns_cd_yellow ? 24'hffcc44 : 24'h4c606b);
                end
                // Head 1 (South side, NS traffic): mx 161..182, my 285..300
                else if (mx >= 11'sd161 && mx <= 11'sd182 && my >= 11'sd285 && my <= 11'sd300) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd161;
                    by       = my - 11'sd285;
                    cd_valid = ns_cd_valid;
                    cd_color = ns_cd_green ? 24'h55ee99 : (ns_cd_yellow ? 24'hffcc44 : 24'h4c606b);
                end
                // Head 2 (West side, EW traffic): mx 124..145, my 178..193
                else if (mx >= 11'sd124 && mx <= 11'sd145 && my >= 11'sd178 && my <= 11'sd193) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd124;
                    by       = my - 11'sd178;
                    cd_valid = ew_cd_valid;
                    cd_color = ew_cd_green ? 24'h55ee99 : (ew_cd_yellow ? 24'hffcc44 : 24'h4c606b);
                end
                // Head 3 (East side, EW traffic): mx 332..353, my 174..189
                else if (mx >= 11'sd332 && mx <= 11'sd353 && my >= 11'sd174 && my <= 11'sd189) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd332;
                    by       = my - 11'sd174;
                    cd_valid = ew_cd_valid;
                    cd_color = ew_cd_green ? 24'h55ee99 : (ew_cd_yellow ? 24'hffcc44 : 24'h4c606b);
                end
                // Active EW pedestrian crosswalk countdowns (North & South crosswalks)
                else if (ped_ew_cd_valid && mx >= 11'sd229 && mx <= 11'sd250 &&
                         my >= 11'sd113 && my <= 11'sd128) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd229;
                    by       = my - 11'sd113;
                    cd_valid = 1'b1;
                    cd_color = 24'h55ee99;
                end else if (ped_ew_cd_valid && mx >= 11'sd229 && mx <= 11'sd250 &&
                             my >= 11'sd242 && my <= 11'sd257) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd229;
                    by       = my - 11'sd242;
                    cd_valid = 1'b1;
                    cd_color = 24'h55ee99;
                end
                // Active NS pedestrian crosswalk countdowns (West & East crosswalks)
                else if (ped_ns_cd_valid && mx >= 11'sd170 && mx <= 11'sd191 &&
                         my >= 11'sd177 && my <= 11'sd192) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd170;
                    by       = my - 11'sd177;
                    cd_valid = 1'b1;
                    cd_color = 24'h55ee99;
                end else if (ped_ns_cd_valid && mx >= 11'sd289 && mx <= 11'sd310 &&
                             my >= 11'sd177 && my <= 11'sd192) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd289;
                    by       = my - 11'sd177;
                    cd_valid = 1'b1;
                    cd_color = 24'h55ee99;
                end
                // All-Red clearance center countdown badge (1s clearance)
                else if (stage == 3'd2 && mx >= 11'sd229 && mx <= 11'sd250 &&
                         my >= 11'sd177 && my <= 11'sd192) begin
                    cd_hit   = 1'b1;
                    bx       = mx - 11'sd229;
                    by       = my - 11'sd177;
                    cd_valid = 1'b1;
                    cd_color = 24'hff6666;
                end

                if (cd_hit) begin
                    cd_border = (bx == 11'sd0 || bx == 11'sd21 || by == 11'sd0 || by == 11'sd15);
                    cd_d0     = cd_valid ? cd_tens : 4'd10;
                    cd_d1     = cd_valid ? cd_ones : 4'd10;
                    cd_digit  = digit7x10(bx - 11'sd3,  by - 11'sd3, cd_d0) ||
                                digit7x10(bx - 11'sd12, by - 11'sd3, cd_d1);
                    if (cd_border)
                        rgb = cd_valid ? cd_color : 24'h334652;
                    else if (cd_digit)
                        rgb = cd_color;
                    else
                        rgb = 24'h0f1920;
                end
            end
        end

        // =====================================================================
        // 3. BOTTOM 6-PHASE PROGRESS STRIP (x < 480, y >= 453)
        // =====================================================================
        else if (x < 10'd480 && y >= 10'd453) begin
            rgb = 24'h111c24;
            if (y == 10'd453) begin
                rgb = 24'h2b4152;
            end else if (y >= 10'd459 && y < 10'd473) begin
                if      (x < 10'd80)  phase_seg = 3'd0;
                else if (x < 10'd160) phase_seg = 3'd1;
                else if (x < 10'd240) phase_seg = 3'd2;
                else if (x < 10'd320) phase_seg = 3'd3;
                else if (x < 10'd400) phase_seg = 3'd4;
                else                  phase_seg = 3'd5;

                // Subtle 3 px gap between phase segments
                if ((x == 10'd0) || (x == 10'd79) || (x == 10'd80) ||
                    (x == 10'd159) || (x == 10'd160) || (x == 10'd239) ||
                    (x == 10'd240) || (x == 10'd319) || (x == 10'd320) ||
                    (x == 10'd399) || (x == 10'd400) || (x == 10'd479)) begin
                    rgb = 24'h111c24;
                end else if (stage == 3'd3) begin
                    rgb = (|yellow) ? 24'hffcc44 : 24'h253642;
                end else if (phase_seg == phase) begin
                    rgb = stage_accent;
                end else begin
                    rgb = 24'h223340;
                end
            end
        end

        // =====================================================================
        // 4. RIGHT-SIDE CHINESE CONTROL DASHBOARD (x >= 480, 160x480)
        // =====================================================================
        else if (panel_area) begin
            // Check interactive status pills for dynamic highlighting
            // Card 1: 6 Phase pills
            if (py_p >= 11'sd52 && py_p <= 11'sd69) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd54) begin
                    pill_hit = 1'b1; pill_active = (stage != 3'd3) && (phase == 3'd0);
                    pill_fill = 24'h1b5c48; pill_border = stage_accent;
                end else if (px_p >= 11'sd57 && px_p <= 11'sd102) begin
                    pill_hit = 1'b1; pill_active = (stage != 3'd3) && (phase == 3'd1);
                    pill_fill = 24'h1b5c48; pill_border = stage_accent;
                end else if (px_p >= 11'sd105 && px_p <= 11'sd150) begin
                    pill_hit = 1'b1; pill_active = (stage != 3'd3) && (phase == 3'd4);
                    pill_fill = 24'h186442; pill_border = 24'h55ee99;
                end
            end else if (py_p >= 11'sd72 && py_p <= 11'sd89) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd54) begin
                    pill_hit = 1'b1; pill_active = (stage != 3'd3) && (phase == 3'd2);
                    pill_fill = 24'h6e4422; pill_border = stage_accent;
                end else if (px_p >= 11'sd57 && px_p <= 11'sd102) begin
                    pill_hit = 1'b1; pill_active = (stage != 3'd3) && (phase == 3'd3);
                    pill_fill = 24'h6e4422; pill_border = stage_accent;
                end else if (px_p >= 11'sd105 && px_p <= 11'sd150) begin
                    pill_hit = 1'b1; pill_active = (stage != 3'd3) && (phase == 3'd5);
                    pill_fill = 24'h186442; pill_border = 24'h55ee99;
                end
            end
            // Card 1: 4 Stage pills
            else if (py_p >= 11'sd94 && py_p <= 11'sd111) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd46) begin
                    pill_hit = 1'b1; pill_active = (stage == 3'd0);
                    pill_fill = 24'h176341; pill_border = 24'h55ee99;
                end else if (px_p >= 11'sd49 && px_p <= 11'sd86) begin
                    pill_hit = 1'b1; pill_active = (stage == 3'd1);
                    pill_fill = 24'h6e5418; pill_border = 24'hffcc44;
                end
            end else if (py_p >= 11'sd113 && py_p <= 11'sd130) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd46) begin
                    pill_hit = 1'b1; pill_active = (stage == 3'd2);
                    pill_fill = 24'h70242c; pill_border = 24'hff6666;
                end else if (px_p >= 11'sd49 && px_p <= 11'sd86) begin
                    pill_hit = 1'b1; pill_active = (stage == 3'd3);
                    pill_fill = 24'h634c18; pill_border = 24'hffcc44;
                end
            end
            // Card 2: Plan pills (Peak / Off-Peak / Night)
            else if (py_p >= 11'sd159 && py_p <= 11'sd177) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd54) begin
                    pill_hit = 1'b1; pill_active = (plan == 2'd0);
                    pill_fill = 24'h733824; pill_border = 24'hff8855;
                end else if (px_p >= 11'sd57 && px_p <= 11'sd102) begin
                    pill_hit = 1'b1; pill_active = (plan == 2'd1);
                    pill_fill = 24'h195e4c; pill_border = 24'h4ce896;
                end else if (px_p >= 11'sd105 && px_p <= 11'sd150) begin
                    pill_hit = 1'b1; pill_active = (plan == 2'd2);
                    pill_fill = 24'h5c4a1c; pill_border = 24'hffcc44;
                end
            end
            // Card 2: Adaptive vs Fixed pills
            else if (py_p >= 11'sd181 && py_p <= 11'sd199) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd78) begin
                    pill_hit = 1'b1; pill_active = !adaptive;
                    pill_fill = 24'h2c485e; pill_border = 24'h8ab4cc;
                end else if (px_p >= 11'sd81 && px_p <= 11'sd150) begin
                    pill_hit = 1'b1; pill_active = adaptive;
                    pill_fill = 24'h15547a; pill_border = 24'h55ccff;
                end
            end
            // Card 2: Service level pills (Normal / General / Urgent)
            else if (py_p >= 11'sd203 && py_p <= 11'sd221) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd54) begin
                    pill_hit = 1'b1; pill_active = (service == 2'd0);
                    pill_fill = 24'h2a4454; pill_border = 24'h86a8bc;
                end else if (px_p >= 11'sd57 && px_p <= 11'sd102) begin
                    pill_hit = 1'b1; pill_active = (service == 2'd1);
                    pill_fill = 24'h6e5418; pill_border = 24'hffd24c;
                end else if (px_p >= 11'sd105 && px_p <= 11'sd150) begin
                    pill_hit = 1'b1; pill_active = (service == 2'd2);
                    pill_fill = 24'h7a202c; pill_border = 24'hff5566;
                end
            end
            // Card 4: 6 Pending request pills
            else if (py_p >= 11'sd353 && py_p <= 11'sd370) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd54) begin
                    pill_hit = 1'b1; pill_active = priority_pending[0];
                    pill_fill = 24'h6b5218; pill_border = 24'hffd24c;
                end else if (px_p >= 11'sd57 && px_p <= 11'sd102) begin
                    pill_hit = 1'b1; pill_active = priority_pending[1];
                    pill_fill = 24'h6b5218; pill_border = 24'hffd24c;
                end else if (px_p >= 11'sd105 && px_p <= 11'sd150) begin
                    pill_hit = 1'b1; pill_active = ped_pending[0];
                    pill_fill = 24'h185c48; pill_border = 24'h55ee99;
                end
            end else if (py_p >= 11'sd374 && py_p <= 11'sd391) begin
                if (px_p >= 11'sd9 && px_p <= 11'sd54) begin
                    pill_hit = 1'b1; pill_active = priority_pending[2];
                    pill_fill = 24'h7a222e; pill_border = 24'hff5566;
                end else if (px_p >= 11'sd57 && px_p <= 11'sd102) begin
                    pill_hit = 1'b1; pill_active = priority_pending[3];
                    pill_fill = 24'h7a222e; pill_border = 24'hff5566;
                end else if (px_p >= 11'sd105 && px_p <= 11'sd150) begin
                    pill_hit = 1'b1; pill_active = ped_pending[1];
                    pill_fill = 24'h185c48; pill_border = 24'h55ee99;
                end
            end

            // Decode structural codes & anti-aliased text from panel ROM
            case (panel_pixel)
                8'h00: rgb = 24'h111c24;
                8'h01: rgb = 24'h192935;
                8'h02: rgb = 24'h2b4152;
                8'h03: rgb = (pill_hit && pill_active) ? pill_fill   : 24'h1e2f3d;
                8'h04: rgb = (pill_hit && pill_active) ? pill_border : 24'h2f4658;
                default: begin
                    if (pill_hit) begin
                        if (pill_active)
                            rgb = (panel_pixel[7:5] >= 3'd4) ? 24'hf5fafc : 24'hb8d4e0;
                        else
                            rgb = (panel_pixel[7:5] >= 3'd4) ? 24'h6d8594 : 24'h445966;
                    end else begin
                        rgb = expand(panel_pixel);
                    end
                end
            endcase

            // Left cyan accent bar on dashboard title
            if (py_p >= 11'sd5 && py_p <= 11'sd21 && px_p >= 11'sd6 && px_p <= 11'sd8)
                rgb = 24'h4cc3f0;

            // Card 1: Big 2-digit countdown inside recessed well (px 91..150, py 94..130)
            if (py_p >= 11'sd101 && py_p < 11'sd123 && px_p >= 11'sd96 && px_p < 11'sd130) begin
                if (digit12x22(px_p - 11'sd97,  py_p - 11'sd101, (stage == 3'd3) ? 4'd10 : cd_tens) ||
                    digit12x22(px_p - 11'sd113, py_p - 11'sd101, (stage == 3'd3) ? 4'd10 : cd_ones))
                    rgb = stage_accent;
            end

            // Card 3: Direction color dots + 3-digit live queues + live progress bars
            if (px_p >= 11'sd12 && px_p <= 11'sd18 && py_p >= 11'sd257 && py_p <= 11'sd263)
                rgb = 24'h63bbeb;
            if (px_p >= 11'sd12 && px_p <= 11'sd18 && py_p >= 11'sd294 && py_p <= 11'sd300)
                rgb = 24'hf5a264;

            if (py_p >= 11'sd253 && py_p < 11'sd269 && px_p >= 11'sd102 && px_p < 11'sd146) begin
                if ((qew_bcd[11:8] != 4'd0 && digit10x16(px_p - 11'sd104, py_p - 11'sd253, qew_bcd[11:8])) ||
                    ((qew_bcd[11:4] != 8'd0) && digit10x16(px_p - 11'sd118, py_p - 11'sd253, qew_bcd[7:4])) ||
                    digit10x16(px_p - 11'sd132, py_p - 11'sd253, qew_bcd[3:0]))
                    rgb = 24'h7ad4fa;
            end
            if (py_p >= 11'sd290 && py_p < 11'sd306 && px_p >= 11'sd102 && px_p < 11'sd146) begin
                if ((qns_bcd[11:8] != 4'd0 && digit10x16(px_p - 11'sd104, py_p - 11'sd290, qns_bcd[11:8])) ||
                    ((qns_bcd[11:4] != 8'd0) && digit10x16(px_p - 11'sd118, py_p - 11'sd290, qns_bcd[7:4])) ||
                    digit10x16(px_p - 11'sd132, py_p - 11'sd290, qns_bcd[3:0]))
                    rgb = 24'hffae6b;
            end

            // Live EW queue bar
            if (py_p >= 11'sd277 && py_p <= 11'sd281 && px_p >= 11'sd12 && px_p < 11'sd148) begin
                if ((px_p - 11'sd12) < {3'd0, bar_len_ew})
                    rgb = 24'h5cc2f2;
            end
            // Live NS queue bar
            if (py_p >= 11'sd314 && py_p <= 11'sd318 && px_p >= 11'sd12 && px_p < 11'sd148) begin
                if ((px_p - 11'sd12) < {3'd0, bar_len_ns})
                    rgb = 24'hf59d56;
            end
        end
    end
endmodule
`default_nettype wire
