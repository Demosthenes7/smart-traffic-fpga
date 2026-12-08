`default_nettype none
// 1400x1050 @ 60 Hz (101 MHz CVT-RB) Clean-Slate Procedural Vector Renderer.
// - 4-stage pure posedge pixel_clk pipeline (PIPE_LATENCY = 4)
// - Bidirectional 6-lane intersection (2 straight + 1 left incoming per arm)
// - 72 stateful vehicles (12 incoming lanes x 6 slots) mapped 1:1 to 4 movement queues
// - 32 articulated pedestrians with pure-frontend sidewalk gathering & bidirectional crossing
// - 6-step infinite Night Mode lone-entity showcase loop (strictly <= 1 active entity)
// - Right-anchored shrinking top countdown bar (starts at far right 100%)
// - 350x1050 2-bit anti-aliased Chinese dashboard ROM (~18% M10K)
module traffic_scene (
    input  wire        clk,
    input  wire        reset,
    input  wire [10:0] x,
    input  wire [10:0] y,
    input  wire [68:0] status,
    input  wire [63:0] ext,
    output reg  [23:0] rgb
);
    // -------------------------------------------------------------------------
    // Unpack frozen 69-bit status + 64-bit ext backend contract
    // -------------------------------------------------------------------------
    wire [3:0] veh_red, veh_yellow, veh_green, pending_priority;
    wire [1:0] ped_green, active_plan, service_level, pending_ped;
    wire [2:0] phase_id, stage;
    wire [5:0] countdown;
    wire [7:0] queue_ew, queue_ns, flow_ew, flow_ns;
    wire       adaptive;
    assign {veh_red, veh_yellow, veh_green, ped_green, phase_id, stage,
            countdown, active_plan, service_level, pending_priority, pending_ped,
            queue_ew, queue_ns, flow_ew, flow_ns, adaptive} = status;

    wire [5:0] phase_total          = ext[5:0];
    wire [5:0] ped_countdown        = ext[11:6];
    wire [1:0] ped_flash            = ext[13:12];
    wire       ped_cd_valid         = ext[14];
    wire [1:0] veh_cd_valid         = ext[16:15];
    wire [1:0] manual_arr_toggle    = ext[18:17];
    wire [1:0] arr_rate_ew          = ext[20:19];
    wire [1:0] arr_rate_ns          = ext[22:21];
    wire       ctrl_reset_epoch     = ext[23];
    wire [5:0] q_ew_str             = ext[29:24];
    wire [5:0] q_ew_lft             = ext[35:30];
    wire [5:0] q_ns_str             = ext[41:36];
    wire [5:0] q_ns_lft             = ext[47:42];
    wire [1:0] manual_lane_is_left  = ext[49:48];
    wire [3:0] depart_toggle        = ext[53:50];
    wire       ai_active            = ext[54]; // SW[9] && SW[3] && ENABLE_AI
    wire       ai_nn_ready          = ext[55]; // AI NN 128s ready (LEDR[9])

    wire night_mode = (active_plan == 2'd2) || (stage == 3'd3);

    // -------------------------------------------------------------------------
    // 350x1050 2-bit anti-aliased Chinese dashboard alpha ROM (~72 M10K)
    // -------------------------------------------------------------------------
    wire panel_en = (x >= 11'd1050) && (x < 11'd1400) && (y < 11'd1050);
    wire [18:0] y19 = {8'd0, y};
    wire [18:0] panel_addr = (y19 << 8) + (y19 << 6) + (y19 << 5) - (y19 << 1) + {8'd0, (x - 11'd1050)};
    wire [1:0]  panel_alpha_s1;

`ifdef FPGA_SYNTHESIS
    altsyncram #(
        .operation_mode("ROM"),
        .width_a(2),
        .widthad_a(19),
        .numwords_a(367500),
        .init_file("assets/panel_1400p.mif"),
        .outdata_reg_a("UNREGISTERED"),
        .intended_device_family("Cyclone V"),
        .lpm_type("altsyncram")
    ) panel_rom (
        .clock0(clk), .clocken0(1'b1), .aclr0(1'b0), .rden_a(1'b1),
        .wren_a(1'b0), .data_a(2'd0),
        .address_a(panel_en ? panel_addr : 19'd0),
        .q_a(panel_alpha_s1)
    );
`else
    reg [1:0] panel_mem [0:367499];
    reg [1:0] panel_sim_q;
    assign panel_alpha_s1 = panel_sim_q;
    initial begin
        $readmemh("assets/panel_1400p.hex", panel_mem);
    end
    always @(posedge clk) begin
        panel_sim_q <= panel_mem[panel_en ? panel_addr : 19'd0];
    end
`endif

    // -------------------------------------------------------------------------
    // Precomputed per-frame BCD values & right-anchored bar width (0..1000)
    // -------------------------------------------------------------------------
    function [7:0] bin6_to_bcd;
        input [5:0] v;
        reg [3:0] t, o;
        begin
            if      (v >= 6'd60) begin t = 4'd6; o = v - 6'd60; end
            else if (v >= 6'd50) begin t = 4'd5; o = v - 6'd50; end
            else if (v >= 6'd40) begin t = 4'd4; o = v - 6'd40; end
            else if (v >= 6'd30) begin t = 4'd3; o = v - 6'd30; end
            else if (v >= 6'd20) begin t = 4'd2; o = v - 6'd20; end
            else if (v >= 6'd10) begin t = 4'd1; o = v - 6'd10; end
            else                 begin t = 4'd0; o = v[3:0];    end
            bin6_to_bcd = {t, o};
        end
    endfunction

    function [11:0] bin8_to_bcd;
        input [7:0] v;
        reg [3:0] h, t, o;
        reg [7:0] rem;
        begin
            if      (v >= 8'd200) begin h = 4'd2; rem = v - 8'd200; end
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

    // 23-entry R=56 left-turn quarter-circle arc LUT {fwd[6:0], side[6:0]}
    function [13:0] arc56_lut;
        input [4:0] k;
        begin
            case (k)
                5'd0:  arc56_lut = {7'd0,  7'd0};
                5'd1:  arc56_lut = {7'd4,  7'd0};
                5'd2:  arc56_lut = {7'd8,  7'd1};
                5'd3:  arc56_lut = {7'd12, 7'd1};
                5'd4:  arc56_lut = {7'd16, 7'd2};
                5'd5:  arc56_lut = {7'd20, 7'd4};
                5'd6:  arc56_lut = {7'd23, 7'd5};
                5'd7:  arc56_lut = {7'd27, 7'd7};
                5'd8:  arc56_lut = {7'd30, 7'd9};
                5'd9:  arc56_lut = {7'd34, 7'd11};
                5'd10: arc56_lut = {7'd37, 7'd14};
                5'd11: arc56_lut = {7'd40, 7'd16};
                5'd12: arc56_lut = {7'd42, 7'd19};
                5'd13: arc56_lut = {7'd45, 7'd22};
                5'd14: arc56_lut = {7'd47, 7'd26};
                5'd15: arc56_lut = {7'd49, 7'd29};
                5'd16: arc56_lut = {7'd51, 7'd33};
                5'd17: arc56_lut = {7'd52, 7'd36};
                5'd18: arc56_lut = {7'd54, 7'd40};
                5'd19: arc56_lut = {7'd55, 7'd44};
                5'd20: arc56_lut = {7'd55, 7'd48};
                5'd21: arc56_lut = {7'd56, 7'd52};
                default: arc56_lut = {7'd56, 7'd56};
            endcase
        end
    endfunction

    reg [9:0]  bar_fill_w;
    reg [16:0] div_rem;
    reg [9:0]  div_quot;
    reg [5:0]  div_den;
    reg [7:0]  cd_bcd, ped_cd_bcd, qew_str_bcd, qew_lft_bcd, qns_str_bcd, qns_lft_bcd;
    reg [11:0] qew_bcd, qns_bcd;

    // -------------------------------------------------------------------------
    // Stateful 72-vehicle (12 lanes x 6 slots) + 32-pedestrian + Night Loop
    // Updated sequentially during top scanline y == 1 (x = 0..210)
    // -------------------------------------------------------------------------
    reg [7:0]  frame_cnt;
    reg        seeded;
    reg        prev_rst_epoch;
    reg [1:0]  prev_manual_tog;
    reg [1:0]  manual_pending;
    reg [1:0]  manual_is_left_lat;
    reg [1:0]  manual_ew_str_rr, manual_ns_str_rr;
    reg        manual_ew_lft_rr, manual_ns_lft_rr;
    reg [3:0]  prev_depart_tog;
    reg [2:0]  dep_credit [0:3];
    reg [3:0]  dep_granted;
    reg [1:0]  dep_rr_ew_str, dep_rr_ns_str;
    reg        dep_rr_ew_lft, dep_rr_ns_lft;

    // 72 vehicles: index = lane * 6 + slot (lane 0..11, slot 0..5)
    reg        car_active [0:71];
    reg        car_brake  [0:71];
    reg        car_in_box [0:71];
    reg signed [11:0] car_d  [0:71];
    reg signed [11:0] car_sx [0:71];
    reg signed [11:0] car_sy [0:71];
    reg [2:0]  car_rot    [0:71]; // 0=E 1=W 2=S 3=N 4=NE 5=SW 6=SE 7=NW

    // Compact table of up to 16 currently in-intersection vehicles for fast Stage 1 hit test
    reg [4:0]  inbox_cnt;
    reg [6:0]  inbox_id   [0:15];
    reg        inbox_v    [0:15];

    // 32 pedestrians: 4 crosswalks (0=N, 1=S, 2=W, 3=E) x 2 ends x 4 slots
    // index = {cw[1:0], side[0], slot[1:0]}
    reg [1:0]  ped_state [0:31]; // 0=IDLE 1=APPROACH 2=WAIT 3=CROSS
    reg signed [10:0] ped_prog [0:31]; // signed progress: -64..0 approach, 0..324 cross+exit
    reg [10:0] ped_sx    [0:31];
    reg [10:0] ped_sy    [0:31];
    reg [7:0]  ped_spawn_tmr;

    // 6-step Night Mode Lone-Entity Showcase Loop (strictly <= 1 entity on map!)
    reg        night_active;
    reg [2:0]  night_step;   // 0=E_str, 1=S_lft, 2=N_ped, 3=W_str, 4=N_str, 5=E_ped
    reg [7:0]  night_pause;  // 90-frame quiet pause between entities
    reg signed [11:0] night_d;
    reg        night_is_ped;
    reg signed [11:0] night_sx, night_sy;
    reg [2:0]  night_rot;
    reg        day_clear_now;

    // Combinational car physics scratch (x = 16..87 -> car_idx 0..71)
    reg [6:0]  u_idx;
    reg [3:0]  u_lane;
    reg [2:0]  u_slot;
    reg [6:0]  u_base;
    reg [5:0]  u_q;
    reg [1:0]  u_rank;
    reg [2:0]  u_target;
    reg [5:0]  u_qminus;
    reg [1:0]  u_mvt;
    reg        u_green, u_is_left, u_manual_here, u_is_dep_lane, u_release_now;
    reg [2:0]  u_wait_cnt;
    reg signed [11:0] u_ahead_d, u_min_d, u_rear_d, u_spawn, u_max_d, u_next_d;
    reg [2:0]  u_rear_slot;
    integer    u_s;
    reg [6:0]  u_other;

    always @* begin
        u_idx = (x >= 11'd16 && x < 11'd88) ? (x - 11'd16) : 7'd0;
        // Fast divide by 6 (0..71 -> lane 0..11, slot 0..5)
        if      (u_idx < 7'd6)  begin u_lane = 4'd0;  u_slot = u_idx - 7'd0;  u_base = 7'd0;  end
        else if (u_idx < 7'd12) begin u_lane = 4'd1;  u_slot = u_idx - 7'd6;  u_base = 7'd6;  end
        else if (u_idx < 7'd18) begin u_lane = 4'd2;  u_slot = u_idx - 7'd12; u_base = 7'd12; end
        else if (u_idx < 7'd24) begin u_lane = 4'd3;  u_slot = u_idx - 7'd18; u_base = 7'd18; end
        else if (u_idx < 7'd30) begin u_lane = 4'd4;  u_slot = u_idx - 7'd24; u_base = 7'd24; end
        else if (u_idx < 7'd36) begin u_lane = 4'd5;  u_slot = u_idx - 7'd30; u_base = 7'd30; end
        else if (u_idx < 7'd42) begin u_lane = 4'd6;  u_slot = u_idx - 7'd36; u_base = 7'd36; end
        else if (u_idx < 7'd48) begin u_lane = 4'd7;  u_slot = u_idx - 7'd42; u_base = 7'd42; end
        else if (u_idx < 7'd54) begin u_lane = 4'd8;  u_slot = u_idx - 7'd48; u_base = 7'd48; end
        else if (u_idx < 7'd60) begin u_lane = 4'd9;  u_slot = u_idx - 7'd54; u_base = 7'd54; end
        else if (u_idx < 7'd66) begin u_lane = 4'd10; u_slot = u_idx - 7'd60; u_base = 7'd60; end
        else                    begin u_lane = 4'd11; u_slot = u_idx - 7'd66; u_base = 7'd66; end

        // Map lane to exact movement queue, round-robin rank, green bit, movement index
        u_is_left = (u_lane == 4'd0 || u_lane == 4'd3 || u_lane == 4'd6 || u_lane == 4'd9);
        case (u_lane)
            4'd0:  begin u_q = q_ew_lft; u_rank = 2'd0; u_green = veh_green[1]; u_mvt = 2'd1; end
            4'd1:  begin u_q = q_ew_str; u_rank = 2'd0; u_green = veh_green[0]; u_mvt = 2'd0; end
            4'd2:  begin u_q = q_ew_str; u_rank = 2'd2; u_green = veh_green[0]; u_mvt = 2'd0; end
            4'd3:  begin u_q = q_ew_lft; u_rank = 2'd1; u_green = veh_green[1]; u_mvt = 2'd1; end
            4'd4:  begin u_q = q_ew_str; u_rank = 2'd1; u_green = veh_green[0]; u_mvt = 2'd0; end
            4'd5:  begin u_q = q_ew_str; u_rank = 2'd3; u_green = veh_green[0]; u_mvt = 2'd0; end
            4'd6:  begin u_q = q_ns_lft; u_rank = 2'd0; u_green = veh_green[3]; u_mvt = 2'd3; end
            4'd7:  begin u_q = q_ns_str; u_rank = 2'd0; u_green = veh_green[2]; u_mvt = 2'd2; end
            4'd8:  begin u_q = q_ns_str; u_rank = 2'd2; u_green = veh_green[2]; u_mvt = 2'd2; end
            4'd9:  begin u_q = q_ns_lft; u_rank = 2'd1; u_green = veh_green[3]; u_mvt = 2'd3; end
            4'd10: begin u_q = q_ns_str; u_rank = 2'd1; u_green = veh_green[2]; u_mvt = 2'd2; end
            default: begin u_q = q_ns_str; u_rank = 2'd3; u_green = veh_green[2]; u_mvt = 2'd2; end
        endcase

        u_qminus = 6'd0;
        if (stage == 3'd3) begin
            u_target = 3'd0; // Pause daytime queue spawning during night showcase
        end else if (u_q > {4'd0, u_rank}) begin
            u_qminus = u_q - 6'd1 - {4'd0, u_rank};
            if (u_is_left) begin
                if (u_qminus >= 6'd10) u_target = 3'd6;
                else u_target = {1'b0, u_qminus[3:1]} + 3'd1;
            end else begin
                if (u_qminus >= 6'd20) u_target = 3'd6;
                else u_target = {1'b0, u_qminus[4:2]} + 3'd1;
            end
        end else begin
            u_target = 3'd0;
        end

        // Check if a KEY3 instant arrival targets this lane
        u_manual_here = 1'b0;
        if (stage != 3'd3) begin
            if (manual_pending[0]) begin
                if (manual_is_left_lat[0]) begin
                    if ((manual_ew_lft_rr == 1'b0 && u_lane == 4'd0) ||
                        (manual_ew_lft_rr == 1'b1 && u_lane == 4'd3)) u_manual_here = 1'b1;
                end else begin
                    if ((manual_ew_str_rr == 2'd0 && u_lane == 4'd1) ||
                        (manual_ew_str_rr == 2'd1 && u_lane == 4'd4) ||
                        (manual_ew_str_rr == 2'd2 && u_lane == 4'd2) ||
                        (manual_ew_str_rr == 2'd3 && u_lane == 4'd5)) u_manual_here = 1'b1;
                end
            end
            if (manual_pending[1]) begin
                if (manual_is_left_lat[1]) begin
                    if ((manual_ns_lft_rr == 1'b0 && u_lane == 4'd6) ||
                        (manual_ns_lft_rr == 1'b1 && u_lane == 4'd9)) u_manual_here = 1'b1;
                end else begin
                    if ((manual_ns_str_rr == 2'd0 && u_lane == 4'd7) ||
                        (manual_ns_str_rr == 2'd1 && u_lane == 4'd10) ||
                        (manual_ns_str_rr == 2'd2 && u_lane == 4'd8) ||
                        (manual_ns_str_rr == 2'd3 && u_lane == 4'd11)) u_manual_here = 1'b1;
                end
            end
        end

        u_spawn = (u_lane < 4'd6) ? -12'sd332 : -12'sd318;
        u_wait_cnt  = 3'd0;
        u_ahead_d   = 12'sd1200;
        u_min_d     = 12'sd1200;
        u_rear_d    = 12'sd1200;
        u_rear_slot = 3'd0;
        for (u_s = 0; u_s < 6; u_s = u_s + 1) begin
            u_other = u_base + u_s[6:0];
            if (car_active[u_other]) begin
                if (car_d[u_other] <= 12'sd0) begin
                    u_wait_cnt = u_wait_cnt + 3'd1;
                    if (car_d[u_other] < u_rear_d) begin
                        u_rear_d    = car_d[u_other];
                        u_rear_slot = u_s[2:0];
                    end
                end
                if (car_d[u_other] < u_min_d)
                    u_min_d = car_d[u_other];
                if (u_s[2:0] != u_slot) begin
                    if ((car_d[u_other] > car_d[u_idx]) ||
                        (car_d[u_other] == car_d[u_idx] && u_s[2:0] < u_slot)) begin
                        if (car_d[u_other] < u_ahead_d)
                            u_ahead_d = car_d[u_other];
                    end
                end
            end
        end

        // Exact 1:1 backend depart_toggle release gating:
        // Prefer the lane whose queue target just decremented (u_wait_cnt > u_target),
        // or the round-robin lane when mock/static queues match u_target.
        case (u_mvt)
            2'd0: u_is_dep_lane = (u_wait_cnt > u_target) || (u_rank == dep_rr_ew_str);
            2'd1: u_is_dep_lane = (u_wait_cnt > u_target) || (u_rank[0] == dep_rr_ew_lft);
            2'd2: u_is_dep_lane = (u_wait_cnt > u_target) || (u_rank == dep_rr_ns_str);
            default: u_is_dep_lane = (u_wait_cnt > u_target) || (u_rank[0] == dep_rr_ns_lft);
        endcase
        // Strict crossing invariant: only consume credit when car_d in [-3..0] and u_ahead_d > 50,
        // guaranteeing u_next_d in [+1..+4] < u_max_d (strictly crosses stop line d > 0!).
        u_release_now = u_green && (stage != 3'd3) && (dep_credit[u_mvt] != 3'd0) && !dep_granted[u_mvt] &&
                        u_is_dep_lane && (car_d[u_idx] <= 12'sd0) && (car_d[u_idx] > -12'sd4) && (u_ahead_d > 12'sd50);

        u_max_d = u_ahead_d - 12'sd46;
        if (car_d[u_idx] <= 12'sd0 && !u_release_now) begin
            if (u_max_d > 12'sd0) u_max_d = 12'sd0;
        end
        u_next_d = car_d[u_idx] + 12'sd4;
    end

    // Combinational projection (x = 96..167 -> car 0..71) + night vehicle projection
    reg [6:0]  p_idx;
    reg [3:0]  p_lane;
    reg signed [11:0] p_d, p_dx, p_dy, p_after;
    reg [6:0]  p_u;
    reg [13:0] p_arc;
    reg signed [11:0] p_fwd, p_side;
    reg [2:0]  p_rot;
    reg        p_inbox;

    always @* begin
        if (x >= 11'd96 && x < 11'd168) begin
            p_idx = x - 11'd96;
            if      (p_idx < 7'd6)  p_lane = 4'd0;
            else if (p_idx < 7'd12) p_lane = 4'd1;
            else if (p_idx < 7'd18) p_lane = 4'd2;
            else if (p_idx < 7'd24) p_lane = 4'd3;
            else if (p_idx < 7'd30) p_lane = 4'd4;
            else if (p_idx < 7'd36) p_lane = 4'd5;
            else if (p_idx < 7'd42) p_lane = 4'd6;
            else if (p_idx < 7'd48) p_lane = 4'd7;
            else if (p_idx < 7'd54) p_lane = 4'd8;
            else if (p_idx < 7'd60) p_lane = 4'd9;
            else if (p_idx < 7'd66) p_lane = 4'd10;
            else                    p_lane = 4'd11;
            p_d = car_d[p_idx];
        end else begin
            // Share projection LUT for Night Showcase vehicle at x == 208
            p_idx = 7'd0;
            case (night_step)
                3'd0: p_lane = 4'd1;  // Eastbound straight
                3'd1: p_lane = 4'd6;  // Southbound left -> East
                3'd3: p_lane = 4'd4;  // Westbound straight
                default: p_lane = 4'd10; // Northbound straight
            endcase
            p_d = night_d;
        end

        p_dx = 12'sd0; p_dy = 12'sd0; p_rot = 3'd0;
        p_u = 7'd0; p_arc = 14'd0; p_fwd = 12'sd0; p_side = 12'sd0; p_after = 12'sd0;

        case (p_lane)
            // Straight lanes (1,2: E; 4,5: W; 7,8: S; 10,11: N)
            4'd1:  begin p_dx = -12'sd218 + p_d; p_dy =  12'sd69;        p_rot = 3'd0; end
            4'd2:  begin p_dx = -12'sd218 + p_d; p_dy =  12'sd111;       p_rot = 3'd0; end
            4'd4:  begin p_dx =  12'sd218 - p_d; p_dy = -12'sd69;        p_rot = 3'd1; end
            4'd5:  begin p_dx =  12'sd218 - p_d; p_dy = -12'sd111;       p_rot = 3'd1; end
            4'd7:  begin p_dx = -12'sd69;        p_dy = -12'sd218 + p_d; p_rot = 3'd2; end
            4'd8:  begin p_dx = -12'sd111;       p_dy = -12'sd218 + p_d; p_rot = 3'd2; end
            4'd10: begin p_dx =  12'sd69;        p_dy =  12'sd218 - p_d; p_rot = 3'd3; end
            4'd11: begin p_dx =  12'sd111;       p_dy =  12'sd218 - p_d; p_rot = 3'd3; end
            // 4 Left-turn lanes with exact R=56 smooth arc (d in 189..277)
            default: begin
                if (p_d <= 12'sd189) begin
                    case (p_lane)
                        4'd0: begin p_dx = -12'sd218 + p_d; p_dy =  12'sd27;        p_rot = 3'd0; end
                        4'd3: begin p_dx =  12'sd218 - p_d; p_dy = -12'sd27;        p_rot = 3'd1; end
                        4'd6: begin p_dx = -12'sd27;        p_dy = -12'sd218 + p_d; p_rot = 3'd2; end
                        default: begin p_dx = 12'sd27;      p_dy =  12'sd218 - p_d; p_rot = 3'd3; end
                    endcase
                end else if (p_d <= 12'sd277) begin
                    p_u    = p_d - 12'sd189;
                    p_arc  = arc56_lut(p_u[6:2]);
                    p_fwd  = {5'd0, p_arc[13:7]};
                    p_side = {5'd0, p_arc[6:0]};
                    case (p_lane)
                        4'd0: begin
                            p_dx  = -12'sd29 + p_fwd;
                            p_dy  =  12'sd27 - p_side;
                            p_rot = (p_u < 7'd22) ? 3'd0 : (p_u < 7'd66) ? 3'd4 : 3'd3;
                        end
                        4'd3: begin
                            p_dx  =  12'sd29 - p_fwd;
                            p_dy  = -12'sd27 + p_side;
                            p_rot = (p_u < 7'd22) ? 3'd1 : (p_u < 7'd66) ? 3'd5 : 3'd2;
                        end
                        4'd6: begin
                            p_dx  = -12'sd27 + p_side;
                            p_dy  = -12'sd29 + p_fwd;
                            p_rot = (p_u < 7'd22) ? 3'd2 : (p_u < 7'd66) ? 3'd6 : 3'd0;
                        end
                        default: begin
                            p_dx  =  12'sd27 - p_side;
                            p_dy  =  12'sd29 - p_fwd;
                            p_rot = (p_u < 7'd22) ? 3'd3 : (p_u < 7'd66) ? 3'd7 : 3'd1;
                        end
                    endcase
                end else begin
                    p_after = p_d - 12'sd277;
                    case (p_lane)
                        4'd0: begin p_dx =  12'sd27;           p_dy = -12'sd29 - p_after; p_rot = 3'd3; end
                        4'd3: begin p_dx = -12'sd27;           p_dy =  12'sd29 + p_after; p_rot = 3'd2; end
                        4'd6: begin p_dx =  12'sd29 + p_after; p_dy =  12'sd27;           p_rot = 3'd0; end
                        default: begin p_dx = -12'sd29 - p_after; p_dy = -12'sd27;        p_rot = 3'd1; end
                    endcase
                end
            end
        endcase
        p_inbox = (p_dx >= -12'sd200 && p_dx <= 12'sd200 && p_dy >= -12'sd200 && p_dy <= 12'sd200);
    end

    // Sequential frame physics update (runs once per frame at y == 1, x = 0..209)
    integer k_init;
    reg [4:0]  pi_u;
    reg [1:0]  pcw, psl;
    reg        pside, paxis, pgo, pflt, pwait_req;
    reg signed [10:0] p_prog_n, p_dx_n, p_dy_n, p_stagger_x, p_stagger_y;

    always @(posedge clk) begin
        if (reset || (seeded && (ctrl_reset_epoch != prev_rst_epoch))) begin
            frame_cnt         <= 8'd0;
            seeded            <= 1'b0;
            prev_rst_epoch    <= ctrl_reset_epoch;
            prev_manual_tog   <= manual_arr_toggle;
            manual_pending    <= 2'd0;
            manual_is_left_lat<= 2'd0;
            manual_ew_str_rr  <= 2'd0;
            manual_ns_str_rr  <= 2'd0;
            manual_ew_lft_rr  <= 1'b0;
            manual_ns_lft_rr  <= 1'b0;
            prev_depart_tog   <= depart_toggle;
            dep_credit[0]     <= 3'd0;
            dep_credit[1]     <= 3'd0;
            dep_credit[2]     <= 3'd0;
            dep_credit[3]     <= 3'd0;
            dep_granted       <= 4'd0;
            dep_rr_ew_str     <= 2'd0;
            dep_rr_ns_str     <= 2'd0;
            dep_rr_ew_lft     <= 1'b0;
            dep_rr_ns_lft     <= 1'b0;
            bar_fill_w        <= 10'd1000;
            div_rem           <= 17'd0;
            div_quot          <= 10'd0;
            div_den           <= 6'd1;
            cd_bcd            <= 8'd0;
            ped_cd_bcd        <= 8'd0;
            qew_str_bcd       <= 8'd0;
            qew_lft_bcd       <= 8'd0;
            qns_str_bcd       <= 8'd0;
            qns_lft_bcd       <= 8'd0;
            qew_bcd           <= 12'd0;
            qns_bcd           <= 12'd0;
            inbox_cnt         <= 5'd0;
            ped_spawn_tmr     <= 8'd0;
            night_active      <= 1'b0;
            night_step        <= 3'd0;
            night_pause       <= 8'd20;
            night_d           <= -12'sd330;
            night_is_ped      <= 1'b0;
            night_sx          <= 12'sd0;
            night_sy          <= 12'sd0;
            night_rot         <= 3'd0;
            day_clear_now     <= 1'b1;
            for (k_init = 0; k_init < 72; k_init = k_init + 1) begin
                car_active[k_init] <= 1'b0;
                car_brake[k_init]  <= 1'b0;
                car_in_box[k_init] <= 1'b0;
                car_d[k_init]      <= 12'sd0;
                car_sx[k_init]     <= 12'sd0;
                car_sy[k_init]     <= 12'sd0;
                car_rot[k_init]    <= 3'd0;
            end
            for (k_init = 0; k_init < 16; k_init = k_init + 1) begin
                inbox_id[k_init] <= 7'd0;
                inbox_v[k_init]  <= 1'b0;
            end
            for (k_init = 0; k_init < 32; k_init = k_init + 1) begin
                ped_state[k_init] <= 2'd0;
                ped_prog[k_init]  <= 11'sd0;
                ped_sx[k_init]    <= 11'd0;
                ped_sy[k_init]    <= 11'd0;
            end
        end else if (y == 11'd1) begin
            // -----------------------------------------------------------------
            // 1. Precompute top bar fill width (1000 * countdown / phase_total)
            //    and BCD readouts (x = 0..12)
            // -----------------------------------------------------------------
            if (x == 11'd0) begin
                // Detect KEY3 instant arrival edge & backend 1:1 depart_toggle credits
                if (stage == 3'd3) begin
                    manual_pending <= 2'd0;
                    dep_credit[0]  <= 3'd0;
                    dep_credit[1]  <= 3'd0;
                    dep_credit[2]  <= 3'd0;
                    dep_credit[3]  <= 3'd0;
                end else if (seeded) begin
                    if (manual_arr_toggle[0] != prev_manual_tog[0]) begin
                        manual_pending[0]     <= 1'b1;
                        manual_is_left_lat[0] <= manual_lane_is_left[0];
                    end
                    if (manual_arr_toggle[1] != prev_manual_tog[1]) begin
                        manual_pending[1]     <= 1'b1;
                        manual_is_left_lat[1] <= manual_lane_is_left[1];
                    end
                    // Accumulate 1:1 departure credits from backend depart_toggle[3:0]
                    if (!veh_green[0]) dep_credit[0] <= 3'd0;
                    else if (depart_toggle[0] != prev_depart_tog[0] && dep_credit[0] < 3'd7)
                        dep_credit[0] <= dep_credit[0] + 3'd1;
                    if (!veh_green[1]) dep_credit[1] <= 3'd0;
                    else if (depart_toggle[1] != prev_depart_tog[1] && dep_credit[1] < 3'd7)
                        dep_credit[1] <= dep_credit[1] + 3'd1;
                    if (!veh_green[2]) dep_credit[2] <= 3'd0;
                    else if (depart_toggle[2] != prev_depart_tog[2] && dep_credit[2] < 3'd7)
                        dep_credit[2] <= dep_credit[2] + 3'd1;
                    if (!veh_green[3]) dep_credit[3] <= 3'd0;
                    else if (depart_toggle[3] != prev_depart_tog[3] && dep_credit[3] < 3'd7)
                        dep_credit[3] <= dep_credit[3] + 3'd1;
                end
                prev_manual_tog <= manual_arr_toggle;
                prev_depart_tog <= depart_toggle;
                dep_granted     <= 4'd0;

                // Setup 10-step restoring divider for (1000 * countdown) / phase_total
                // 1000 * countdown = (countdown << 10) - (countdown << 4) - (countdown << 3)
                div_den  <= (phase_total == 6'd0) ? 6'd1 : phase_total;
                div_rem  <= ({11'd0, countdown} << 10) - ({11'd0, countdown} << 4) - ({11'd0, countdown} << 3);
                div_quot <= 10'd0;

                // Latch BCDs
                cd_bcd      <= bin6_to_bcd(countdown);
                ped_cd_bcd  <= bin6_to_bcd(ped_countdown);
                qew_str_bcd <= bin6_to_bcd(q_ew_str);
                qew_lft_bcd <= bin6_to_bcd(q_ew_lft);
                qns_str_bcd <= bin6_to_bcd(q_ns_str);
                qns_lft_bcd <= bin6_to_bcd(q_ns_lft);
                qew_bcd     <= bin8_to_bcd(queue_ew);
                qns_bcd     <= bin8_to_bcd(queue_ns);
                day_clear_now <= 1'b1;
            end else if (x >= 11'd1 && x <= 11'd10) begin
                // 10-bit restoring division: bit (10 - x)
                case (x[3:0])
                    4'd1:  if (div_rem >= {1'b0, div_den, 9'd0}) begin div_rem <= div_rem - {1'b0, div_den, 9'd0}; div_quot[9] <= 1'b1; end
                    4'd2:  if (div_rem >= {2'b0, div_den, 8'd0}) begin div_rem <= div_rem - {2'b0, div_den, 8'd0}; div_quot[8] <= 1'b1; end
                    4'd3:  if (div_rem >= {3'b0, div_den, 7'd0}) begin div_rem <= div_rem - {3'b0, div_den, 7'd0}; div_quot[7] <= 1'b1; end
                    4'd4:  if (div_rem >= {4'b0, div_den, 6'd0}) begin div_rem <= div_rem - {4'b0, div_den, 6'd0}; div_quot[6] <= 1'b1; end
                    4'd5:  if (div_rem >= {5'b0, div_den, 5'd0}) begin div_rem <= div_rem - {5'b0, div_den, 5'd0}; div_quot[5] <= 1'b1; end
                    4'd6:  if (div_rem >= {6'b0, div_den, 4'd0}) begin div_rem <= div_rem - {6'b0, div_den, 4'd0}; div_quot[4] <= 1'b1; end
                    4'd7:  if (div_rem >= {7'b0, div_den, 3'd0}) begin div_rem <= div_rem - {7'b0, div_den, 3'd0}; div_quot[3] <= 1'b1; end
                    4'd8:  if (div_rem >= {8'b0, div_den, 2'd0}) begin div_rem <= div_rem - {8'b0, div_den, 2'd0}; div_quot[2] <= 1'b1; end
                    4'd9:  if (div_rem >= {9'b0, div_den, 1'd0}) begin div_rem <= div_rem - {9'b0, div_den, 1'd0}; div_quot[1] <= 1'b1; end
                    default: if (div_rem >= {10'b0, div_den})    begin div_rem <= div_rem - {10'b0, div_den};       div_quot[0] <= 1'b1; end
                endcase
            end else if (x == 11'd11) begin
                if (div_quot > 10'd1000) bar_fill_w <= 10'd1000;
                else if (countdown >= div_den) bar_fill_w <= 10'd1000;
                else bar_fill_w <= div_quot;
            end
            // -----------------------------------------------------------------
            // 2. Update 72 vehicles (x = 16..87)
            // -----------------------------------------------------------------
            else if (x >= 11'd16 && x < 11'd88) begin
                if (!seeded) begin
                    if (u_slot < u_target) begin
                        car_active[u_idx] <= 1'b1;
                        if (u_green && u_slot == 3'd0) begin
                            car_d[u_idx]     <= u_is_left ? 12'sd220 : 12'sd170;
                            car_brake[u_idx] <= 1'b0;
                        end else begin
                            case (u_slot)
                                3'd0: car_d[u_idx] <= 12'sd0;
                                3'd1: car_d[u_idx] <= -12'sd46;
                                3'd2: car_d[u_idx] <= -12'sd92;
                                3'd3: car_d[u_idx] <= -12'sd138;
                                3'd4: car_d[u_idx] <= -12'sd184;
                                default: car_d[u_idx] <= -12'sd230;
                            endcase
                            car_brake[u_idx] <= !u_green;
                        end
                    end else begin
                        car_active[u_idx] <= 1'b0;
                        car_brake[u_idx]  <= 1'b0;
                        car_d[u_idx]      <= 12'sd0;
                    end
                end else begin
                    if (car_active[u_idx]) begin
                        if (stage == 3'd3 && car_d[u_idx] <= 12'sd0) begin
                            // Clear stationary waiting cars when entering night showcase
                            car_active[u_idx] <= 1'b0;
                            car_brake[u_idx]  <= 1'b0;
                        end else if (car_d[u_idx] <= 12'sd0 && !u_green &&
                                     (u_wait_cnt > u_target) && (u_slot == u_rear_slot)) begin
                            car_active[u_idx] <= 1'b0;
                            car_brake[u_idx]  <= 1'b0;
                        end else if (u_next_d >= 12'sd760) begin
                            car_active[u_idx] <= 1'b0;
                            car_brake[u_idx]  <= 1'b0;
                        end else if (u_next_d >= u_max_d) begin
                            car_d[u_idx]     <= u_max_d;
                            car_brake[u_idx] <= !u_green;
                        end else begin
                            car_d[u_idx]     <= u_next_d;
                            car_brake[u_idx] <= 1'b0;
                            if (u_release_now) begin
                                dep_credit[u_mvt]  <= dep_credit[u_mvt] - 3'd1;
                                dep_granted[u_mvt] <= 1'b1;
                                case (u_mvt)
                                    2'd0: dep_rr_ew_str <= dep_rr_ew_str + 2'd1;
                                    2'd1: dep_rr_ew_lft <= ~dep_rr_ew_lft;
                                    2'd2: dep_rr_ns_str <= dep_rr_ns_str + 2'd1;
                                    default: dep_rr_ns_lft <= ~dep_rr_ns_lft;
                                endcase
                            end
                        end
                        if (car_d[u_idx] > 12'sd0 && u_next_d < 12'sd760)
                            day_clear_now <= 1'b0;
                    end else begin
                        if ((u_manual_here || (u_wait_cnt < u_target)) &&
                            (u_min_d > (u_spawn + 12'sd48))) begin
                            car_active[u_idx] <= 1'b1;
                            car_d[u_idx]      <= u_spawn;
                            car_brake[u_idx]  <= 1'b0;
                            if (u_manual_here) begin
                                if (u_lane < 4'd6) begin
                                    manual_pending[0] <= 1'b0;
                                    if (u_is_left) manual_ew_lft_rr <= ~manual_ew_lft_rr;
                                    else           manual_ew_str_rr <= manual_ew_str_rr + 2'd1;
                                end else begin
                                    manual_pending[1] <= 1'b0;
                                    if (u_is_left) manual_ns_lft_rr <= ~manual_ns_lft_rr;
                                    else           manual_ns_str_rr <= manual_ns_str_rr + 2'd1;
                                end
                            end
                        end
                    end
                end
            end
            // Rotate round-robin departure selector if a credit was not served on an empty lane
            else if (x == 11'd88) begin
                if (dep_credit[0] != 3'd0 && !dep_granted[0]) dep_rr_ew_str <= dep_rr_ew_str + 2'd1;
                if (dep_credit[1] != 3'd0 && !dep_granted[1]) dep_rr_ew_lft <= ~dep_rr_ew_lft;
                if (dep_credit[2] != 3'd0 && !dep_granted[2]) dep_rr_ns_str <= dep_rr_ns_str + 2'd1;
                if (dep_credit[3] != 3'd0 && !dep_granted[3]) dep_rr_ns_lft <= ~dep_rr_ns_lft;
            end
            // -----------------------------------------------------------------
            // 3. Reset inbox index table (x = 95) & Project 72 cars (x = 96..167)
            // -----------------------------------------------------------------
            else if (x == 11'd95) begin
                inbox_cnt <= 5'd0;
                for (k_init = 0; k_init < 16; k_init = k_init + 1)
                    inbox_v[k_init] <= 1'b0;
            end else if (x >= 11'd96 && x < 11'd168) begin
                car_sx[p_idx]     <= 12'sd525 + p_dx;
                car_sy[p_idx]     <= 12'sd539 + p_dy;
                car_rot[p_idx]    <= p_rot;
                car_in_box[p_idx] <= car_active[p_idx] && p_inbox;
                if (car_active[p_idx] && p_inbox && inbox_cnt < 5'd16) begin
                    inbox_id[inbox_cnt[3:0]] <= p_idx;
                    inbox_v[inbox_cnt[3:0]]  <= 1'b1;
                    inbox_cnt                <= inbox_cnt + 5'd1;
                end
            end
            // -----------------------------------------------------------------
            // 4. Update 32 pedestrians with pure-frontend gathering (x = 176..207)
            // -----------------------------------------------------------------
            else if (x >= 11'd176 && x < 11'd208) begin
                pi_u      = x - 11'd176;
                pcw       = pi_u[4:3]; // 0=North, 1=South, 2=West, 3=East
                pside     = pi_u[2];   // 0=start end A, 1=start end B
                psl       = pi_u[1:0]; // 0..3 per end
                paxis     = pcw[1];    // 0=EW ped (N/S crosswalks), 1=NS ped (W/E crosswalks)
                pgo       = ped_green[paxis];
                pflt      = ped_flash[paxis];
                pwait_req = pending_ped[paxis];
                p_prog_n  = ped_prog[pi_u];

                if (!seeded) begin
                    if (stage == 3'd3) begin
                        ped_state[pi_u] <= 2'd0;
                        p_prog_n = 11'sd0;
                    end else if (pgo) begin
                        // Seed pedestrians mid-crossing on initial frame if already green
                        ped_state[pi_u] <= 2'd3;
                        p_prog_n = 11'sd35 + ({9'd0, psl} << 5) + ({10'd0, pside} << 4);
                    end else if (psl < (pwait_req ? 2'd3 : 2'd2)) begin
                        // Natural initial sidewalk crowd waiting on red
                        ped_state[pi_u] <= 2'd2;
                        p_prog_n = 11'sd0;
                    end else begin
                        ped_state[pi_u] <= 2'd0;
                        p_prog_n = -11'sd64;
                    end
                end else if (stage == 3'd3) begin
                    // Night mode: let mid-crosswalk walkers finish, clear idle/waiting
                    if (ped_state[pi_u] == 2'd3) begin
                        day_clear_now <= 1'b0;
                        if (ped_prog[pi_u] < 11'sd324)
                            p_prog_n = ped_prog[pi_u] + 11'sd3;
                        else begin
                            ped_state[pi_u] <= 2'd0;
                            p_prog_n = -11'sd64;
                        end
                    end else begin
                        ped_state[pi_u] <= 2'd0;
                        p_prog_n = -11'sd64;
                    end
                end else begin
                    case (ped_state[pi_u])
                        2'd0: begin // IDLE -> gradually walk up to sidewalk curb on red
                            if (!pgo) begin
                                if ((pwait_req && ped_spawn_tmr[4:0] == pi_u) ||
                                    (!pwait_req && ped_spawn_tmr == {pi_u, 3'b000})) begin
                                    ped_state[pi_u] <= 2'd1;
                                    p_prog_n = -11'sd64;
                                end
                            end
                        end
                        2'd1: begin // APPROACH_CURB
                            if (ped_prog[pi_u] < 11'sd0)
                                p_prog_n = ped_prog[pi_u] + 11'sd1;
                            else begin
                                ped_state[pi_u] <= 2'd2;
                                p_prog_n = 11'sd0;
                            end
                        end
                        2'd2: begin // WAITING at curb cluster
                            p_prog_n = 11'sd0;
                            // Launch across only on steady green (never launch during ped_flash!)
                            if (pgo && !pflt && (frame_cnt[3:2] == psl)) begin
                                ped_state[pi_u] <= 2'd3;
                                p_prog_n = 11'sd2;
                            end
                        end
                        default: begin // CROSSING + DISPERSE on opposite sidewalk
                            if (ped_prog[pi_u] < (pcw < 2'd2 ? 11'sd372 : 11'sd324))
                                p_prog_n = ped_prog[pi_u] + ((pflt || !pgo) ? 11'sd3 : 11'sd2);
                            else begin
                                ped_state[pi_u] <= 2'd0;
                                p_prog_n = -11'sd64;
                            end
                        end
                    endcase
                end
                ped_prog[pi_u] <= p_prog_n;

                // Compute exact screen position (staggered 2x2 natural cluster, separated N/S vs W/E on corners!)
                p_stagger_x = psl[0] ? 11'sd18 : 11'sd0;
                p_stagger_y = psl[1] ? 11'sd9  : -11'sd9;
                case (pcw)
                    2'd0: begin // North crosswalk (dy ~ -156, horizontal; waits at |dx|=172..190)
                        p_dx_n = pside ? (11'sd172 - p_prog_n + p_stagger_x)
                                       : (-11'sd172 + p_prog_n - p_stagger_x);
                        p_dy_n = -11'sd156 + p_stagger_y;
                    end
                    2'd1: begin // South crosswalk (dy ~ +156, horizontal; waits at |dx|=172..190)
                        p_dx_n = pside ? (-11'sd172 + p_prog_n - p_stagger_x)
                                       : (11'sd172 - p_prog_n + p_stagger_x);
                        p_dy_n = 11'sd156 + p_stagger_y;
                    end
                    2'd2: begin // West crosswalk (dx ~ -156, vertical; waits at |dy|=144..162)
                        p_dx_n = -11'sd156 + p_stagger_y;
                        p_dy_n = pside ? (11'sd144 - p_prog_n + p_stagger_x)
                                       : (-11'sd144 + p_prog_n - p_stagger_x);
                    end
                    default: begin // East crosswalk (dx ~ +156, vertical; waits at |dy|=144..162)
                        p_dx_n = 11'sd156 + p_stagger_y;
                        p_dy_n = pside ? (-11'sd144 + p_prog_n - p_stagger_x)
                                       : (11'sd144 - p_prog_n + p_stagger_x);
                    end
                endcase
                ped_sx[pi_u] <= 11'd525 + p_dx_n;
                ped_sy[pi_u] <= 11'd539 + p_dy_n;
            end
            // -----------------------------------------------------------------
            // 5. Update 6-step Night Mode Lone-Entity Infinite Showcase (x = 208)
            // -----------------------------------------------------------------
            else if (x == 11'd208) begin
                if (stage == 3'd3) begin
                    if (!night_active) begin
                        if (day_clear_now) begin
                            if (night_pause > 8'd0)
                                night_pause <= night_pause - 8'd1;
                            else begin
                                night_active <= 1'b1;
                                night_is_ped <= (night_step == 3'd2 || night_step == 3'd5);
                                night_d      <= (night_step == 3'd2 || night_step == 3'd5) ? -12'sd195 : -12'sd330;
                                night_sx     <= -12'sd100;
                                night_sy     <= -12'sd100;
                            end
                        end
                    end else begin
                        if (night_is_ped) begin
                            if (night_d < 12'sd195) begin
                                night_d <= night_d + 12'sd2;
                                if (night_step == 3'd2) begin
                                    night_sx <= 12'sd525 + night_d;
                                    night_sy <= 12'sd539 - 12'sd156;
                                end else begin
                                    night_sx <= 12'sd525 + 12'sd156;
                                    night_sy <= 12'sd539 - night_d;
                                end
                            end else begin
                                night_active <= 1'b0;
                                night_pause  <= 8'd90;
                                night_step   <= (night_step == 3'd5) ? 3'd0 : (night_step + 3'd1);
                            end
                        end else begin
                            if (night_d < 12'sd760) begin
                                night_d   <= night_d + 12'sd3;
                                night_sx  <= 12'sd525 + p_dx;
                                night_sy  <= 12'sd539 + p_dy;
                                night_rot <= p_rot;
                            end else begin
                                night_active <= 1'b0;
                                night_pause  <= 8'd90;
                                night_step   <= (night_step == 3'd5) ? 3'd0 : (night_step + 3'd1);
                            end
                        end
                    end
                end else begin
                    // Exiting night mode: finish current lone entity quickly or reset
                    night_active <= 1'b0;
                    night_pause  <= 8'd20;
                    night_step   <= 3'd0;
                end
            end
            // -----------------------------------------------------------------
            // 6. Advance frame counters (x = 209)
            // -----------------------------------------------------------------
            else if (x == 11'd209) begin
                seeded        <= 1'b1;
                frame_cnt     <= frame_cnt + 8'd1;
                ped_spawn_tmr <= ped_spawn_tmr + 8'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 7-segment digit helpers (3 sizes: 14x22, 12x20, 26x46)
    // -------------------------------------------------------------------------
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
                4'd10: seg7 = 7'b0000001; // '-'
                default: seg7 = 7'b0000000;
            endcase
        end
    endfunction

    // 14x22 digit (3px strokes) for on-map signal/ped countdowns & dashboard queue totals
    function digit14x22;
        input signed [11:0] px, py;
        input [3:0] n;
        reg [6:0] s;
        begin
            s = seg7(n);
            digit14x22 = (px >= 0 && px < 14 && py >= 0 && py < 22) && (
                (s[6] && py < 3  && px >= 2 && px < 12) ||
                (s[5] && px >= 11 && py >= 2 && py < 11) ||
                (s[4] && px >= 11 && py >= 11 && py < 20) ||
                (s[3] && py >= 19 && px >= 2 && px < 12) ||
                (s[2] && px < 3  && py >= 11 && py < 20) ||
                (s[1] && px < 3  && py >= 2 && py < 11) ||
                (s[0] && py >= 9 && py < 13 && px >= 2 && px < 12));
        end
    endfunction

    // 18x30 bold hero digit (4px strokes) for dashboard primary EW/NS queue totals
    function digit18x30;
        input signed [11:0] px, py;
        input [3:0] n;
        reg [6:0] s;
        begin
            s = seg7(n);
            digit18x30 = (px >= 0 && px < 18 && py >= 0 && py < 30) && (
                (s[6] && py < 4  && px >= 3 && px < 15) ||
                (s[5] && px >= 14 && py >= 3 && py < 15) ||
                (s[4] && px >= 14 && py >= 15 && py < 27) ||
                (s[3] && py >= 26 && px >= 3 && px < 15) ||
                (s[2] && px < 4  && py >= 15 && py < 27) ||
                (s[1] && px < 4  && py >= 3 && py < 15) ||
                (s[0] && py >= 13 && py < 17 && px >= 3 && px < 15));
        end
    endfunction

    // 10x14 compact subtle digit (2px strokes) for secondary straight/left sub-queues
    function digit10x14;
        input signed [11:0] px, py;
        input [3:0] n;
        reg [6:0] s;
        begin
            s = seg7(n);
            digit10x14 = (px >= 0 && px < 10 && py >= 0 && py < 14) && (
                (s[6] && py < 2  && px >= 2 && px < 8) ||
                (s[5] && px >= 8 && py >= 1 && py < 7) ||
                (s[4] && px >= 8 && py >= 7 && py < 13) ||
                (s[3] && py >= 12 && px >= 2 && px < 8) ||
                (s[2] && px < 2  && py >= 7 && py < 13) ||
                (s[1] && px < 2  && py >= 1 && py < 7) ||
                (s[0] && py >= 6 && py < 8 && px >= 2 && px < 8));
        end
    endfunction

    // 26x46 bold digit (5px strokes) for dashboard primary countdown well
    function digit26x46;
        input signed [11:0] px, py;
        input [3:0] n;
        reg [6:0] s;
        begin
            s = seg7(n);
            digit26x46 = (px >= 0 && px < 26 && py >= 0 && py < 46) && (
                (s[6] && py < 5  && px >= 4 && px < 22) ||
                (s[5] && px >= 21 && py >= 4 && py < 22) ||
                (s[4] && px >= 21 && py >= 24 && py < 42) ||
                (s[3] && py >= 41 && px >= 4 && px < 22) ||
                (s[2] && px < 5  && py >= 24 && py < 42) ||
                (s[1] && px < 5  && py >= 4 && py < 22) ||
                (s[0] && py >= 20 && py < 26 && px >= 4 && px < 22));
        end
    endfunction

    // 2-bit alpha blend helper (0=bg, 1=25% fg, 2=75% fg, 3=fg)
    function [23:0] blend2;
        input [23:0] bg, fg;
        input [1:0]  a;
        begin
            case (a)
                2'd0: blend2 = bg;
                2'd1: begin
                    blend2 = {bg[23:16] - {2'b0, bg[23:18]} + {2'b0, fg[23:18]},
                              bg[15:8]  - {2'b0, bg[15:10]} + {2'b0, fg[15:10]},
                              bg[7:0]   - {2'b0, bg[7:2]}   + {2'b0, fg[7:2]}};
                end
                2'd2: begin
                    blend2 = {fg[23:16] - {2'b0, fg[23:18]} + {2'b0, bg[23:18]},
                              fg[15:8]  - {2'b0, fg[15:10]} + {2'b0, bg[15:10]},
                              fg[7:0]   - {2'b0, fg[7:2]}   + {2'b0, bg[7:2]}};
                end
                default: blend2 = fg;
            endcase
        end
    endfunction

    // =========================================================================
    // PIPELINE STAGE 1 (posedge clk): Coords, Fast Lane/Inbox Car & Ped Hit Test
    // =========================================================================
    wire signed [11:0] sx_w = {1'b0, x};
    wire signed [11:0] sy_w = {1'b0, y};
    wire signed [11:0] dx_w = sx_w - 12'sd525;
    wire signed [11:0] dy_w = sy_w - 12'sd539;
    wire signed [11:0] adx_w = (dx_w < 0) ? -dx_w : dx_w;
    wire signed [11:0] ady_w = (dy_w < 0) ? -dy_w : dy_w;

    // Fast O(1) lane lookup outside intersection box
    reg        in_any_lane_w;
    reg [3:0]  cur_lane_w;
    reg        in_box_zone_w;
    always @* begin
        in_box_zone_w = (adx_w <= 12'sd175 && ady_w <= 12'sd175);
        in_any_lane_w = 1'b0;
        cur_lane_w    = 4'd0;
        if (!in_box_zone_w && x < 11'd1050 && y >= 11'd28) begin
            if (ady_w <= 12'sd132) begin
                // EW arm (both incoming and outgoing cars travel along exact lane y!)
                in_any_lane_w = 1'b1;
                if      (dy_w >=  12'sd6  && dy_w <  12'sd48) cur_lane_w = (dx_w > 0) ? 4'd6 : 4'd0; // +27: E-left incoming / S-left exit!
                else if (dy_w >=  12'sd48 && dy_w <  12'sd90) cur_lane_w = 4'd1;
                else if (dy_w >=  12'sd90)                    cur_lane_w = 4'd2;
                else if (dy_w <= -12'sd6  && dy_w > -12'sd48) cur_lane_w = (dx_w < 0) ? 4'd9 : 4'd3; // -27: W-left incoming / N-left exit!
                else if (dy_w <= -12'sd48 && dy_w > -12'sd90) cur_lane_w = 4'd4;
                else if (dy_w <= -12'sd90)                    cur_lane_w = 4'd5;
                else in_any_lane_w = 1'b0;
            end else if (adx_w <= 12'sd132) begin
                // NS arm
                in_any_lane_w = 1'b1;
                if      (dx_w <= -12'sd6  && dx_w > -12'sd48) cur_lane_w = (dy_w > 0) ? 4'd3 : 4'd6; // -27: S-left incoming / W-left exit!
                else if (dx_w <= -12'sd48 && dx_w > -12'sd90) cur_lane_w = 4'd7;
                else if (dx_w <= -12'sd90)                    cur_lane_w = 4'd8;
                else if (dx_w >=  12'sd6  && dx_w <  12'sd48) cur_lane_w = (dy_w < 0) ? 4'd0 : 4'd9; // +27: N-left incoming / E-left exit!
                else if (dx_w >=  12'sd48 && dx_w <  12'sd90) cur_lane_w = 4'd10;
                else if (dx_w >=  12'sd90)                    cur_lane_w = 4'd11;
                else in_any_lane_w = 1'b0;
            end
        end
    end

    // Tight per-orientation vehicle bounding-box helper (zero cross-lane/slot stealing!)
    function car_bbox_hit;
        input signed [11:0] bdx, bdy;
        input [2:0]         brot;
        input               bnight;
        begin
            if (bnight) begin
                case (brot)
                    3'd0: car_bbox_hit = (bdx >= -12'sd18 && bdx <= 12'sd46 && bdy >= -12'sd16 && bdy <= 12'sd16);
                    3'd1: car_bbox_hit = (bdx >= -12'sd46 && bdx <= 12'sd18 && bdy >= -12'sd16 && bdy <= 12'sd16);
                    3'd2: car_bbox_hit = (bdx >= -12'sd16 && bdx <= 12'sd16 && bdy >= -12'sd18 && bdy <= 12'sd46);
                    3'd3: car_bbox_hit = (bdx >= -12'sd16 && bdx <= 12'sd16 && bdy >= -12'sd46 && bdy <= 12'sd18);
                    default: car_bbox_hit = (bdx >= -12'sd22 && bdx <= 12'sd22 && bdy >= -12'sd22 && bdy <= 12'sd22);
                endcase
            end else begin
                case (brot)
                    3'd0, 3'd1: car_bbox_hit = (bdx >= -12'sd18 && bdx <= 12'sd18 && bdy >= -12'sd11 && bdy <= 12'sd11);
                    3'd2, 3'd3: car_bbox_hit = (bdx >= -12'sd11 && bdx <= 12'sd11 && bdy >= -12'sd18 && bdy <= 12'sd18);
                    default:    car_bbox_hit = (bdx >= -12'sd19 && bdx <= 12'sd19 && bdy >= -12'sd19 && bdy <= 12'sd19);
                endcase
            end
        end
    endfunction

    // Fast car hit-test (only 6 slots outside box, <=16 slots inside box, + 1 night car!)
    reg        c_hit_w;
    reg signed [11:0] c_sx_w, c_sy_w, tdx, tdy;
    reg [2:0]  c_rot_w;
    reg        c_brk_w;
    reg [3:0]  c_lane_w;
    reg [2:0]  c_slot_w;
    reg [6:0]  c_base_w, c_id_w;
    integer    hi;

    always @* begin
        c_hit_w  = 1'b0;
        c_sx_w   = 12'sd0;
        c_sy_w   = 12'sd0;
        c_rot_w  = 3'd0;
        c_brk_w  = 1'b0;
        c_lane_w = 4'd0;
        c_slot_w = 3'd0;
        c_base_w = 7'd0;
        c_id_w   = 7'd0;
        tdx      = 12'sd0;
        tdy      = 12'sd0;

        if (x < 11'd1050 && y >= 11'd28) begin
            // 1. Night lone showcase car
            if (stage == 3'd3 && night_active && !night_is_ped) begin
                tdx = sx_w - night_sx;
                tdy = sy_w - night_sy;
                if (car_bbox_hit(tdx, tdy, night_rot, 1'b1)) begin
                    c_hit_w  = 1'b1;
                    c_sx_w   = night_sx;
                    c_sy_w   = night_sy;
                    c_rot_w  = night_rot;
                    c_brk_w  = 1'b0;
                    c_lane_w = (night_step == 3'd0) ? 4'd1 : (night_step == 3'd1) ? 4'd6 :
                               (night_step == 3'd3) ? 4'd4 : 4'd10;
                    c_slot_w = 3'd0;
                end
            end
            // 2. Daytime vehicles (fast lane-scoped outside box, compact inbox table inside)
            else if (in_box_zone_w) begin
                for (hi = 0; hi < 16; hi = hi + 1) begin
                    if (inbox_v[hi] && !c_hit_w) begin
                        c_id_w = inbox_id[hi];
                        tdx = sx_w - car_sx[c_id_w];
                        tdy = sy_w - car_sy[c_id_w];
                        if (car_bbox_hit(tdx, tdy, car_rot[c_id_w], 1'b0)) begin
                            c_hit_w  = 1'b1;
                            c_sx_w   = car_sx[c_id_w];
                            c_sy_w   = car_sy[c_id_w];
                            c_rot_w  = car_rot[c_id_w];
                            c_brk_w  = car_brake[c_id_w];
                            // Decode lane/slot
                            if      (c_id_w < 7'd6)  begin c_lane_w = 4'd0;  c_slot_w = c_id_w - 7'd0;  end
                            else if (c_id_w < 7'd12) begin c_lane_w = 4'd1;  c_slot_w = c_id_w - 7'd6;  end
                            else if (c_id_w < 7'd18) begin c_lane_w = 4'd2;  c_slot_w = c_id_w - 7'd12; end
                            else if (c_id_w < 7'd24) begin c_lane_w = 4'd3;  c_slot_w = c_id_w - 7'd18; end
                            else if (c_id_w < 7'd30) begin c_lane_w = 4'd4;  c_slot_w = c_id_w - 7'd24; end
                            else if (c_id_w < 7'd36) begin c_lane_w = 4'd5;  c_slot_w = c_id_w - 7'd30; end
                            else if (c_id_w < 7'd42) begin c_lane_w = 4'd6;  c_slot_w = c_id_w - 7'd36; end
                            else if (c_id_w < 7'd48) begin c_lane_w = 4'd7;  c_slot_w = c_id_w - 7'd42; end
                            else if (c_id_w < 7'd54) begin c_lane_w = 4'd8;  c_slot_w = c_id_w - 7'd48; end
                            else if (c_id_w < 7'd60) begin c_lane_w = 4'd9;  c_slot_w = c_id_w - 7'd54; end
                            else if (c_id_w < 7'd66) begin c_lane_w = 4'd10; c_slot_w = c_id_w - 7'd60; end
                            else                     begin c_lane_w = 4'd11; c_slot_w = c_id_w - 7'd66; end
                        end
                    end
                end
            end else if (in_any_lane_w) begin
                c_base_w = {cur_lane_w, 2'b00} + {1'b0, cur_lane_w, 1'b0}; // lane * 6
                for (hi = 0; hi < 6; hi = hi + 1) begin
                    c_id_w = c_base_w + hi[6:0];
                    if (car_active[c_id_w] && !c_hit_w) begin
                        tdx = sx_w - car_sx[c_id_w];
                        tdy = sy_w - car_sy[c_id_w];
                        if (car_bbox_hit(tdx, tdy, car_rot[c_id_w], 1'b0)) begin
                            c_hit_w  = 1'b1;
                            c_sx_w   = car_sx[c_id_w];
                            c_sy_w   = car_sy[c_id_w];
                            c_rot_w  = car_rot[c_id_w];
                            c_brk_w  = car_brake[c_id_w];
                            c_lane_w = cur_lane_w;
                            c_slot_w = hi[2:0];
                        end
                    end
                end
            end
        end
    end

    // Fast pedestrian hit-test (only 8 slots of the active crosswalk zone + 1 night ped!)
    reg        p_hit_w;
    reg [10:0] p_sx_w, p_sy_w;
    reg        p_walk_w;
    reg [1:0]  p_col_w;
    reg [4:0]  p_base_w, p_id_w;
    reg        in_ped_zone_w;
    reg signed [11:0] pdx_t, pdy_t;
    integer    pj;

    always @* begin
        p_hit_w       = 1'b0;
        p_sx_w        = 11'd0;
        p_sy_w        = 11'd0;
        p_walk_w      = 1'b0;
        p_col_w       = 2'd0;
        p_base_w      = 5'd0;
        p_id_w        = 5'd0;
        in_ped_zone_w = 1'b0;
        pdx_t         = 12'sd0;
        pdy_t         = 12'sd0;

        if (x < 11'd1050 && y >= 11'd28) begin
            if (stage == 3'd3 && night_active && night_is_ped) begin
                pdx_t = sx_w - night_sx;
                pdy_t = sy_w - night_sy;
                if (pdx_t >= -12'sd12 && pdx_t <= 12'sd12 && pdy_t >= -12'sd15 && pdy_t <= 12'sd15) begin
                    p_hit_w  = 1'b1;
                    p_sx_w   = night_sx[10:0];
                    p_sy_w   = night_sy[10:0];
                    p_walk_w = 1'b1;
                    p_col_w  = 2'd0;
                end
            end else begin
                // Check North/South crosswalks (independent of West/East so corner clusters never hide!)
                if (dy_w >= -12'sd186 && dy_w <= -12'sd126 && adx_w <= 12'sd280) begin
                    in_ped_zone_w = 1'b1; p_base_w = 5'd0;
                end else if (dy_w >= 12'sd126 && dy_w <= 12'sd186 && adx_w <= 12'sd280) begin
                    in_ped_zone_w = 1'b1; p_base_w = 5'd8;
                end
                if (in_ped_zone_w) begin
                    for (pj = 0; pj < 8; pj = pj + 1) begin
                        p_id_w = p_base_w + pj[4:0];
                        if (ped_state[p_id_w] != 2'd0 && !p_hit_w) begin
                            pdx_t = sx_w - {1'b0, ped_sx[p_id_w]};
                            pdy_t = sy_w - {1'b0, ped_sy[p_id_w]};
                            if (pdx_t >= -12'sd12 && pdx_t <= 12'sd12 && pdy_t >= -12'sd15 && pdy_t <= 12'sd15) begin
                                p_hit_w  = 1'b1;
                                p_sx_w   = ped_sx[p_id_w];
                                p_sy_w   = ped_sy[p_id_w];
                                p_walk_w = (ped_state[p_id_w] == 2'd1 || ped_state[p_id_w] == 2'd3);
                                p_col_w  = p_id_w[1:0];
                            end
                        end
                    end
                end
                // Check West/East crosswalks independently if no N/S ped hit
                if (!p_hit_w) begin
                    in_ped_zone_w = 1'b0;
                    if (dx_w >= -12'sd186 && dx_w <= -12'sd126 && ady_w <= 12'sd280) begin
                        in_ped_zone_w = 1'b1; p_base_w = 5'd16;
                    end else if (dx_w >= 12'sd126 && dx_w <= 12'sd186 && ady_w <= 12'sd280) begin
                        in_ped_zone_w = 1'b1; p_base_w = 5'd24;
                    end
                    if (in_ped_zone_w) begin
                        for (pj = 0; pj < 8; pj = pj + 1) begin
                            p_id_w = p_base_w + pj[4:0];
                            if (ped_state[p_id_w] != 2'd0 && !p_hit_w) begin
                                pdx_t = sx_w - {1'b0, ped_sx[p_id_w]};
                                pdy_t = sy_w - {1'b0, ped_sy[p_id_w]};
                                if (pdx_t >= -12'sd12 && pdx_t <= 12'sd12 && pdy_t >= -12'sd15 && pdy_t <= 12'sd15) begin
                                    p_hit_w  = 1'b1;
                                    p_sx_w   = ped_sx[p_id_w];
                                    p_sy_w   = ped_sy[p_id_w];
                                    p_walk_w = (ped_state[p_id_w] == 2'd1 || ped_state[p_id_w] == 2'd3);
                                    p_col_w  = p_id_w[1:0];
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    // Stage 1 registers
    reg [10:0] x_s1, y_s1;
    reg signed [11:0] dx_s1, dy_s1, px_s1;
    reg        car_hit_s1, car_brk_s1;
    reg signed [11:0] car_sx_s1, car_sy_s1;
    reg [2:0]  car_rot_s1, car_slot_s1;
    reg [3:0]  car_lane_s1;
    reg        ped_hit_s1, ped_walk_s1;
    reg [10:0] ped_sx_s1, ped_sy_s1;
    reg [1:0]  ped_col_s1;

    always @(posedge clk) begin
        if (reset) begin
            x_s1 <= 11'd0; y_s1 <= 11'd0;
            dx_s1 <= 12'sd0; dy_s1 <= 12'sd0; px_s1 <= 12'sd0;
            car_hit_s1 <= 1'b0; car_brk_s1 <= 1'b0;
            car_sx_s1 <= 12'sd0; car_sy_s1 <= 12'sd0;
            car_rot_s1 <= 3'd0; car_slot_s1 <= 3'd0; car_lane_s1 <= 4'd0;
            ped_hit_s1 <= 1'b0; ped_walk_s1 <= 1'b0;
            ped_sx_s1 <= 11'd0; ped_sy_s1 <= 11'd0; ped_col_s1 <= 2'd0;
        end else begin
            x_s1 <= x; y_s1 <= y;
            dx_s1 <= dx_w; dy_s1 <= dy_w; px_s1 <= sx_w - 12'sd1050;
            car_hit_s1 <= c_hit_w; car_brk_s1 <= c_brk_w;
            car_sx_s1 <= c_sx_w; car_sy_s1 <= c_sy_w;
            car_rot_s1 <= c_rot_w; car_slot_s1 <= c_slot_w; car_lane_s1 <= c_lane_w;
            ped_hit_s1 <= p_hit_w; ped_walk_s1 <= p_walk_w;
            ped_sx_s1 <= p_sx_w; ped_sy_s1 <= p_sy_w; ped_col_s1 <= p_col_w;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 2 (posedge clk): Full 24-bit Procedural Map & Road Markings
    // =========================================================================
    wire [23:0] col_grass      = night_mode ? 24'h1d2d36 : 24'haecba8;
    wire [23:0] col_lawn       = night_mode ? 24'h172630 : 24'h9ebda0;
    wire [23:0] col_tree_sh    = night_mode ? 24'h122229 : 24'h345440;
    wire [23:0] col_tree       = night_mode ? 24'h27464b : 24'h4b7b58;
    wire [23:0] col_tree_lit   = night_mode ? 24'h396162 : 24'h6da072;
    wire [23:0] col_sidewalk   = night_mode ? 24'h394c57 : 24'hd8d5c6;
    wire [23:0] col_curb       = night_mode ? 24'h566f7c : 24'hefece0;
    wire [23:0] col_roof       = night_mode ? 24'h405161 : 24'he8dac8;
    wire [23:0] col_roof_sh    = night_mode ? 24'h283644 : 24'hb08b78;
    wire [23:0] col_window     = night_mode ? 24'he5be72 : 24'h6f939a;
    wire [23:0] col_road       = night_mode ? 24'h202c36 : 24'h36444d;
    wire [23:0] col_center     = night_mode ? 24'h283642 : 24'h3f4f59;
    wire [23:0] col_median     = night_mode ? 24'hb89448 : 24'he6be5a;
    wire [23:0] col_mark       = night_mode ? 24'hbccad0 : 24'hf2f6f2;

    wire ped_ew_bright = ped_green[0] && (!ped_flash[0] || frame_cnt[3]);
    wire ped_ns_bright = ped_green[1] && (!ped_flash[1] || frame_cnt[3]);

    // Unsigned six-bit square: combinational LUT, no arithmetic multiplier.
    function [11:0] sq6;
        input [5:0] v;
        begin
            case (v)
                6'd0: sq6 = 12'd0;
                6'd1: sq6 = 12'd1;
                6'd2: sq6 = 12'd4;
                6'd3: sq6 = 12'd9;
                6'd4: sq6 = 12'd16;
                6'd5: sq6 = 12'd25;
                6'd6: sq6 = 12'd36;
                6'd7: sq6 = 12'd49;
                6'd8: sq6 = 12'd64;
                6'd9: sq6 = 12'd81;
                6'd10: sq6 = 12'd100;
                6'd11: sq6 = 12'd121;
                6'd12: sq6 = 12'd144;
                6'd13: sq6 = 12'd169;
                6'd14: sq6 = 12'd196;
                6'd15: sq6 = 12'd225;
                6'd16: sq6 = 12'd256;
                6'd17: sq6 = 12'd289;
                6'd18: sq6 = 12'd324;
                6'd19: sq6 = 12'd361;
                6'd20: sq6 = 12'd400;
                6'd21: sq6 = 12'd441;
                6'd22: sq6 = 12'd484;
                6'd23: sq6 = 12'd529;
                6'd24: sq6 = 12'd576;
                6'd25: sq6 = 12'd625;
                6'd26: sq6 = 12'd676;
                6'd27: sq6 = 12'd729;
                6'd28: sq6 = 12'd784;
                6'd29: sq6 = 12'd841;
                6'd30: sq6 = 12'd900;
                6'd31: sq6 = 12'd961;
                6'd32: sq6 = 12'd1024;
                6'd33: sq6 = 12'd1089;
                6'd34: sq6 = 12'd1156;
                6'd35: sq6 = 12'd1225;
                6'd36: sq6 = 12'd1296;
                6'd37: sq6 = 12'd1369;
                6'd38: sq6 = 12'd1444;
                6'd39: sq6 = 12'd1521;
                6'd40: sq6 = 12'd1600;
                6'd41: sq6 = 12'd1681;
                6'd42: sq6 = 12'd1764;
                6'd43: sq6 = 12'd1849;
                6'd44: sq6 = 12'd1936;
                6'd45: sq6 = 12'd2025;
                6'd46: sq6 = 12'd2116;
                6'd47: sq6 = 12'd2209;
                6'd48: sq6 = 12'd2304;
                6'd49: sq6 = 12'd2401;
                6'd50: sq6 = 12'd2500;
                6'd51: sq6 = 12'd2601;
                6'd52: sq6 = 12'd2704;
                6'd53: sq6 = 12'd2809;
                6'd54: sq6 = 12'd2916;
                6'd55: sq6 = 12'd3025;
                6'd56: sq6 = 12'd3136;
                6'd57: sq6 = 12'd3249;
                6'd58: sq6 = 12'd3364;
                6'd59: sq6 = 12'd3481;
                6'd60: sq6 = 12'd3600;
                6'd61: sq6 = 12'd3721;
                6'd62: sq6 = 12'd3844;
                6'd63: sq6 = 12'd3969;
                default: sq6 = 12'd0;
            endcase
        end
    endfunction

    // Tree helper (pure integer distance squared)
    function [1:0] tree_px; // 0=none, 1=shadow, 2=canopy, 3=lit
        input signed [11:0] px, py, tx, ty;
        input [5:0] r;
        reg signed [11:0] ux, uy, lx, ly, sx_t, sy_t;
        reg signed [11:0] aux, auy, alx, aly, asx_t, asy_t;
        reg [23:0] d2, r2, l2, r2_lit, s2;
        begin
            ux = px - tx; uy = py - ty;
            lx = ux + 12'sd6; ly = uy + 12'sd6;
            sx_t = ux - 12'sd5; sy_t = uy - 12'sd6;
            aux = (ux < 0) ? -ux : ux; auy = (uy < 0) ? -uy : uy;
            alx = (lx < 0) ? -lx : lx; aly = (ly < 0) ? -ly : ly;
            asx_t = (sx_t < 0) ? -sx_t : sx_t;
            asy_t = (sy_t < 0) ? -sy_t : sy_t;
            if (aux > 12'sd36 || auy > 12'sd36)
                tree_px = 2'd0;
            else begin
                d2 = {12'd0, sq6(aux[5:0])} + {12'd0, sq6(auy[5:0])};
                r2 = {12'd0, sq6(r)};
                l2 = {12'd0, sq6(alx[5:0])} + {12'd0, sq6(aly[5:0])};
                r2_lit = r2 >> 1;
                s2 = {12'd0, sq6(asx_t[5:0])} + {12'd0, sq6(asy_t[5:0])};
                if (d2 <= r2)
                    tree_px = (l2 <= r2_lit) ? 2'd3 : 2'd2;
                else if (s2 <= r2)
                    tree_px = 2'd1;
                else
                    tree_px = 2'd0;
            end
        end
    endfunction

    // Procedural white road arrow helper (local coords: ax = forward +26..-26, ay = left -11..+11)
    function road_arrow_px;
        input signed [11:0] ax, ay;
        input is_left;
        reg signed [11:0] aay;
        begin
            aay = (ay < 0) ? -ay : ay;
            if (!is_left) begin
                // Straight arrow: shaft (-26..+8, |ay|<=3) + head (+8..+26)
                road_arrow_px =
                    (ax >= -12'sd26 && ax <= 12'sd8 && aay <= 12'sd3) ||
                    (ax > 12'sd8 && ax <= 12'sd26 && ((aay <<< 1) <= (12'sd26 - ax) + 12'sd2));
            end else begin
                // Left-turn arrow: shaft (-26..+10, ay in +1..+7) + left bend (+4..+10, ay in -6..+4) + head pointing -ay
                road_arrow_px =
                    (ax >= -12'sd26 && ax <= 12'sd10 && ay >= 12'sd1 && ay <= 12'sd7) ||
                    (ax >= 12'sd4 && ax <= 12'sd10 && ay >= -12'sd5 && ay <= 12'sd4) ||
                    (ay >= -12'sd15 && ay < -12'sd4 &&
                     ((ax >= 12'sd7 ? (ax - 12'sd7) : (12'sd7 - ax)) <= (ay + 12'sd15)));
            end
        end
    endfunction

    reg [23:0] base_rgb_w;
    reg signed [11:0] adx1, ady1, cr_dx, cr_dy, arr_ax, arr_ay;
    reg [23:0] cr_d2;
    reg [1:0]  t_res;
    reg        in_road_w, in_sw_w, is_cw_stripe;
    reg [4:0]  cw_mod;
    reg signed [11:0] ch_a, ch_b;
    wire [3:0] chev_anim = frame_cnt[5:2];

    always @* begin
        base_rgb_w = col_grass;
        adx1 = (dx_s1 < 0) ? -dx_s1 : dx_s1;
        ady1 = (dy_s1 < 0) ? -dy_s1 : dy_s1;
        cr_dx = 12'sd0; cr_dy = 12'sd0; cr_d2 = 24'd0;
        arr_ax = 12'sd0; arr_ay = 12'sd0;
        t_res = 2'd0;
        in_road_w = 1'b0; in_sw_w = 1'b0; is_cw_stripe = 1'b0;
        cw_mod = 5'd0;
        ch_a = 12'sd0; ch_b = 12'sd0;

        if (x_s1 < 11'd1050 && y_s1 >= 11'd28) begin
            // 1. Park lawns in 4 corners
            if (adx1 >= 12'sd172 && adx1 <= 12'sd505 && ady1 >= 12'sd172 && ady1 <= 12'sd490)
                base_rgb_w = col_lawn;

            // 2. Corner architectural roofs & plazas (ZERO floating direction text!)
            // NW building
            if (dx_s1 >= -12'sd435 && dx_s1 <= -12'sd265 && dy_s1 >= -12'sd400 && dy_s1 <= -12'sd300) begin
                if (dx_s1 >= -12'sd429 && dy_s1 >= -12'sd394) base_rgb_w = col_roof_sh;
            end
            if (dx_s1 >= -12'sd441 && dx_s1 <= -12'sd271 && dy_s1 >= -12'sd406 && dy_s1 <= -12'sd306) begin
                base_rgb_w = col_roof;
                if (dy_s1 >= -12'sd388 && dy_s1 <= -12'sd378 && dx_s1 >= -12'sd400 && dx_s1 <= -12'sd312)
                    base_rgb_w = col_roof_sh;
                if (dy_s1 >= -12'sd346 && dy_s1 <= -12'sd326 &&
                    ((dx_s1 >= -12'sd420 && dx_s1 <= -12'sd402) ||
                     (dx_s1 >= -12'sd390 && dx_s1 <= -12'sd372) ||
                     (dx_s1 >= -12'sd360 && dx_s1 <= -12'sd342) ||
                     (dx_s1 >= -12'sd330 && dx_s1 <= -12'sd312) ||
                     (dx_s1 >= -12'sd300 && dx_s1 <= -12'sd284)))
                    base_rgb_w = col_window;
            end
            // SE building
            if (dx_s1 >= 12'sd271 && dx_s1 <= 12'sd441 && dy_s1 >= 12'sd306 && dy_s1 <= 12'sd406)
                base_rgb_w = col_roof_sh;
            if (dx_s1 >= 12'sd265 && dx_s1 <= 12'sd435 && dy_s1 >= 12'sd300 && dy_s1 <= 12'sd400) begin
                base_rgb_w = col_roof;
                if (dy_s1 >= 12'sd330 && dy_s1 <= 12'sd364 &&
                    ((dx_s1 >= 12'sd284 && dx_s1 <= 12'sd302) ||
                     (dx_s1 >= 12'sd314 && dx_s1 <= 12'sd332) ||
                     (dx_s1 >= 12'sd344 && dx_s1 <= 12'sd362) ||
                     (dx_s1 >= 12'sd374 && dx_s1 <= 12'sd392) ||
                     (dx_s1 >= 12'sd404 && dx_s1 <= 12'sd420)))
                    base_rgb_w = col_window;
            end
            // NE landscaped plaza ring
            if (dx_s1 >= 12'sd290 && dx_s1 <= 12'sd420 && dy_s1 >= -12'sd410 && dy_s1 <= -12'sd280) begin
                if (dx_s1 >= 12'sd312 && dx_s1 <= 12'sd398 && dy_s1 >= -12'sd388 && dy_s1 <= -12'sd302)
                    base_rgb_w = col_grass;
                else
                    base_rgb_w = col_sidewalk;
            end
            // SW landscaped bench plaza
            if (dx_s1 >= -12'sd420 && dx_s1 <= -12'sd270 && dy_s1 >= 12'sd320 && dy_s1 <= 12'sd390) begin
                if (dx_s1 >= -12'sd396 && dx_s1 <= -12'sd294 && dy_s1 >= 12'sd344 && dy_s1 <= 12'sd366)
                    base_rgb_w = col_roof_sh;
                else
                    base_rgb_w = col_sidewalk;
            end

            // 3. 12 crisp shaded trees in 4 park corners
            if (adx1 > 12'sd190 && ady1 > 12'sd190) begin
                if (dx_s1 < 0 && dy_s1 < 0) begin
                    t_res = tree_px(dx_s1, dy_s1, -12'sd470, -12'sd445, 6'd26);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1, -12'sd230, -12'sd440, 6'd24);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1, -12'sd460, -12'sd240, 6'd22);
                end else if (dx_s1 > 0 && dy_s1 < 0) begin
                    t_res = tree_px(dx_s1, dy_s1,  12'sd465, -12'sd440, 6'd28);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1,  12'sd235, -12'sd435, 6'd23);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1,  12'sd455, -12'sd235, 6'd21);
                end else if (dx_s1 < 0 && dy_s1 > 0) begin
                    t_res = tree_px(dx_s1, dy_s1, -12'sd465,  12'sd440, 6'd26);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1, -12'sd235,  12'sd430, 6'd24);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1, -12'sd455,  12'sd235, 6'd22);
                end else begin
                    t_res = tree_px(dx_s1, dy_s1,  12'sd465,  12'sd440, 6'd28);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1,  12'sd230,  12'sd435, 6'd22);
                    if (t_res == 0) t_res = tree_px(dx_s1, dy_s1,  12'sd465,  12'sd245, 6'd23);
                end
                if      (t_res == 2'd3) base_rgb_w = col_tree_lit;
                else if (t_res == 2'd2) base_rgb_w = col_tree;
                else if (t_res == 2'd1) base_rgb_w = col_tree_sh;
            end

            // 4. Sidewalks, corner pedestrian waiting plazas & rounded curbs
            in_road_w = (adx1 <= 12'sd132) || (ady1 <= 12'sd132);
            // Smooth 24px corner rounding on road boundary (132..156)
            if (adx1 > 12'sd132 && adx1 <= 12'sd156 && ady1 > 12'sd132 && ady1 <= 12'sd156) begin
                cr_dx = 12'sd156 - adx1;
                cr_dy = 12'sd156 - ady1;
                cr_d2 = {12'd0, sq6(cr_dx[5:0])} + {12'd0, sq6(cr_dy[5:0])};
                if (cr_d2 > 24'd576) in_road_w = 1'b1; // 24^2 = 576
            end
            in_sw_w = !in_road_w && ((adx1 <= 12'sd156) || (ady1 <= 12'sd156) ||
                                     (adx1 <= 12'sd216 && ady1 <= 12'sd216));

            if (in_sw_w) begin
                base_rgb_w = col_sidewalk;
                if (adx1 <= 12'sd135 || ady1 <= 12'sd135 ||
                    (adx1 <= 12'sd156 && ady1 <= 12'sd156 && cr_d2 > 24'd441))
                    base_rgb_w = col_curb;
            end else if (in_road_w) begin
                base_rgb_w = (adx1 <= 12'sd132 && ady1 <= 12'sd132) ? col_center : col_road;

                // Double yellow median outside stop lines
                if ((ady1 >= 12'sd186 && (adx1 >= 12'sd3 && adx1 <= 12'sd5)) ||
                    (adx1 >= 12'sd186 && (ady1 >= 12'sd3 && ady1 <= 12'sd5)))
                    base_rgb_w = col_median;

                // Lane dividers (solid 186..290, dashed > 290)
                if (adx1 >= 12'sd186 && ((ady1 >= 12'sd47 && ady1 <= 12'sd49) ||
                                         (ady1 >= 12'sd89 && ady1 <= 12'sd91))) begin
                    if (adx1 <= 12'sd290 || (adx1[5:0] < 6'd20))
                        base_rgb_w = col_mark;
                end
                if (ady1 >= 12'sd186 && ((adx1 >= 12'sd47 && adx1 <= 12'sd49) ||
                                         (adx1 >= 12'sd89 && adx1 <= 12'sd91))) begin
                    if (ady1 <= 12'sd290 || (ady1[5:0] < 6'd20))
                        base_rgb_w = col_mark;
                end

                // 4 Incoming stop lines (6px solid white)
                if ((dx_s1 >= -12'sd191 && dx_s1 <= -12'sd186 && dy_s1 >=  12'sd6 && dy_s1 <=  12'sd130) ||
                    (dx_s1 >=  12'sd186 && dx_s1 <=  12'sd191 && dy_s1 >= -12'sd130 && dy_s1 <= -12'sd6) ||
                    (dy_s1 >= -12'sd191 && dy_s1 <= -12'sd186 && dx_s1 >= -12'sd130 && dx_s1 <= -12'sd6) ||
                    (dy_s1 >=  12'sd186 && dy_s1 <=  12'sd191 && dx_s1 >=  12'sd6 && dx_s1 <=  12'sd130))
                    base_rgb_w = col_mark;

                // 12 Procedural white road arrows at s = 258
                if (dx_s1 >= -12'sd286 && dx_s1 <= -12'sd230 && dy_s1 > 12'sd6) begin
                    // Eastbound incoming (+x forward, -y left)
                    arr_ax = dx_s1 + 12'sd258;
                    if      (dy_s1 < 12'sd48) begin arr_ay = dy_s1 - 12'sd27;  if (road_arrow_px(arr_ax, arr_ay, 1'b1)) base_rgb_w = col_mark; end
                    else if (dy_s1 < 12'sd90) begin arr_ay = dy_s1 - 12'sd69;  if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                    else                      begin arr_ay = dy_s1 - 12'sd111; if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                end else if (dx_s1 >= 12'sd230 && dx_s1 <= 12'sd286 && dy_s1 < -12'sd6) begin
                    // Westbound incoming (-x forward, +y left)
                    arr_ax = 12'sd258 - dx_s1;
                    if      (dy_s1 > -12'sd48) begin arr_ay = -12'sd27 - dy_s1;  if (road_arrow_px(arr_ax, arr_ay, 1'b1)) base_rgb_w = col_mark; end
                    else if (dy_s1 > -12'sd90) begin arr_ay = -12'sd69 - dy_s1;  if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                    else                       begin arr_ay = -12'sd111 - dy_s1; if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                end else if (dy_s1 >= -12'sd286 && dy_s1 <= -12'sd230 && dx_s1 < -12'sd6) begin
                    // Southbound incoming (+y forward, +x left)
                    arr_ax = dy_s1 + 12'sd258;
                    if      (dx_s1 > -12'sd48) begin arr_ay = -12'sd27 - dx_s1;  if (road_arrow_px(arr_ax, arr_ay, 1'b1)) base_rgb_w = col_mark; end
                    else if (dx_s1 > -12'sd90) begin arr_ay = -12'sd69 - dx_s1;  if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                    else                       begin arr_ay = -12'sd111 - dx_s1; if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                end else if (dy_s1 >= 12'sd230 && dy_s1 <= 12'sd286 && dx_s1 > 12'sd6) begin
                    // Northbound incoming (-y forward, -x left)
                    arr_ax = 12'sd258 - dy_s1;
                    if      (dx_s1 < 12'sd48) begin arr_ay = dx_s1 - 12'sd27;  if (road_arrow_px(arr_ax, arr_ay, 1'b1)) base_rgb_w = col_mark; end
                    else if (dx_s1 < 12'sd90) begin arr_ay = dx_s1 - 12'sd69;  if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                    else                      begin arr_ay = dx_s1 - 12'sd111; if (road_arrow_px(arr_ax, arr_ay, 1'b0)) base_rgb_w = col_mark; end
                end

                // 5. Four wide Zebra Crosswalks + Bright Green Illumination + Marching Arrows!
                // North & South crosswalks (EW pedestrian: ped_green[0])
                if (adx1 <= 12'sd126 && ady1 >= 12'sd137 && ady1 <= 12'sd175) begin
                    cw_mod = (dx_s1 + 12'sd126) % 20;
                    is_cw_stripe = (ady1 >= 12'sd140 && ady1 <= 12'sd172 && cw_mod < 5'd12);
                    if (ped_green[0]) begin
                        if (ady1 <= 12'sd139 || ady1 >= 12'sd173)
                            base_rgb_w = ped_ew_bright ? 24'h46eb94 : 24'h289660;
                        else if (is_cw_stripe)
                            base_rgb_w = ped_ew_bright ? 24'h5effa8 : 24'h2ea86a;
                        else
                            base_rgb_w = 24'h1b4d3b;
                    end else if (is_cw_stripe) begin
                        base_rgb_w = col_mark;
                    end
                end
                // West & East crosswalks (NS pedestrian: ped_green[1])
                if (ady1 <= 12'sd126 && adx1 >= 12'sd137 && adx1 <= 12'sd175) begin
                    cw_mod = (dy_s1 + 12'sd126) % 20;
                    is_cw_stripe = (adx1 >= 12'sd140 && adx1 <= 12'sd172 && cw_mod < 5'd12);
                    if (ped_green[1]) begin
                        if (adx1 <= 12'sd139 || adx1 >= 12'sd173)
                            base_rgb_w = ped_ns_bright ? 24'h46eb94 : 24'h289660;
                        else if (is_cw_stripe)
                            base_rgb_w = ped_ns_bright ? 24'h5effa8 : 24'h2ea86a;
                        else
                            base_rgb_w = 24'h1b4d3b;
                    end else if (is_cw_stripe) begin
                        base_rgb_w = col_mark;
                    end
                end

                // Marching green directional chevrons along inner edge of lit crosswalks
                if (ped_green[0] && adx1 <= 12'sd118) begin
                    if (dy_s1 >= -12'sd134 && dy_s1 <= -12'sd124) begin
                        ch_b = (dy_s1 >= -12'sd129) ? (dy_s1 + 12'sd129) : (-12'sd129 - dy_s1);
                        ch_a = (dx_s1 - {8'd0, chev_anim}) & 12'sd31;
                        if (ch_a == (12'sd6 - ch_b) || ch_a == (12'sd7 - ch_b) || ch_a == (12'sd8 - ch_b))
                            base_rgb_w = 24'h5effa8;
                    end else if (dy_s1 >= 12'sd124 && dy_s1 <= 12'sd134) begin
                        ch_b = (dy_s1 >= 12'sd129) ? (dy_s1 - 12'sd129) : (12'sd129 - dy_s1);
                        ch_a = (dx_s1 + {8'd0, chev_anim}) & 12'sd31;
                        if (ch_a == (12'sd6 + ch_b) || ch_a == (12'sd7 + ch_b) || ch_a == (12'sd8 + ch_b))
                            base_rgb_w = 24'h5effa8;
                    end
                end
                if (ped_green[1] && ady1 <= 12'sd118) begin
                    if (dx_s1 >= -12'sd134 && dx_s1 <= -12'sd124) begin
                        ch_b = (dx_s1 >= -12'sd129) ? (dx_s1 + 12'sd129) : (-12'sd129 - dx_s1);
                        ch_a = (dy_s1 - {8'd0, chev_anim}) & 12'sd31;
                        if (ch_a == (12'sd6 - ch_b) || ch_a == (12'sd7 - ch_b) || ch_a == (12'sd8 - ch_b))
                            base_rgb_w = 24'h5effa8;
                    end else if (dx_s1 >= 12'sd124 && dx_s1 <= 12'sd134) begin
                        ch_b = (dx_s1 >= 12'sd129) ? (dx_s1 - 12'sd129) : (12'sd129 - dx_s1);
                        ch_a = (dy_s1 + {8'd0, chev_anim}) & 12'sd31;
                        if (ch_a == (12'sd6 + ch_b) || ch_a == (12'sd7 + ch_b) || ch_a == (12'sd8 + ch_b))
                            base_rgb_w = 24'h5effa8;
                    end
                end
            end

            // Pending pedestrian amber waiting strips on curb ends
            if (!ped_green[0] && pending_ped[0] &&
                adx1 >= 12'sd133 && adx1 <= 12'sd138 && ady1 >= 12'sd140 && ady1 <= 12'sd172)
                base_rgb_w = frame_cnt[3] ? 24'hffbf3c : 24'ha87c24;
            if (!ped_green[1] && pending_ped[1] &&
                ady1 >= 12'sd133 && ady1 <= 12'sd138 && adx1 >= 12'sd140 && adx1 <= 12'sd172)
                base_rgb_w = frame_cnt[3] ? 24'hffbf3c : 24'ha87c24;
        end
    end

    // Stage 2 registers
    reg [10:0] x_s2, y_s2;
    reg signed [11:0] dx_s2, dy_s2, px_s2;
    reg [23:0] base_rgb_s2;
    reg [1:0]  panel_alpha_s2;
    reg        car_hit_s2, car_brk_s2;
    reg signed [11:0] car_sx_s2, car_sy_s2;
    reg [2:0]  car_rot_s2, car_slot_s2;
    reg [3:0]  car_lane_s2;
    reg        ped_hit_s2, ped_walk_s2;
    reg [10:0] ped_sx_s2, ped_sy_s2;
    reg [1:0]  ped_col_s2;

    always @(posedge clk) begin
        if (reset) begin
            x_s2 <= 11'd0; y_s2 <= 11'd0;
            dx_s2 <= 12'sd0; dy_s2 <= 12'sd0; px_s2 <= 12'sd0;
            base_rgb_s2 <= 24'd0; panel_alpha_s2 <= 2'd0;
            car_hit_s2 <= 1'b0; car_brk_s2 <= 1'b0;
            car_sx_s2 <= 12'sd0; car_sy_s2 <= 12'sd0;
            car_rot_s2 <= 3'd0; car_slot_s2 <= 3'd0; car_lane_s2 <= 4'd0;
            ped_hit_s2 <= 1'b0; ped_walk_s2 <= 1'b0;
            ped_sx_s2 <= 11'd0; ped_sy_s2 <= 11'd0; ped_col_s2 <= 2'd0;
        end else begin
            x_s2 <= x_s1; y_s2 <= y_s1;
            dx_s2 <= dx_s1; dy_s2 <= dy_s1; px_s2 <= px_s1;
            base_rgb_s2 <= base_rgb_w;
            panel_alpha_s2 <= panel_alpha_s1;
            car_hit_s2 <= car_hit_s1; car_brk_s2 <= car_brk_s1;
            car_sx_s2 <= car_sx_s1; car_sy_s2 <= car_sy_s1;
            car_rot_s2 <= car_rot_s1; car_slot_s2 <= car_slot_s1; car_lane_s2 <= car_lane_s1;
            ped_hit_s2 <= ped_hit_s1; ped_walk_s2 <= ped_walk_s1;
            ped_sx_s2 <= ped_sx_s1; ped_sy_s2 <= ped_sy_s1; ped_col_s2 <= ped_col_s1;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 3 (posedge clk): Sprites, Gantries, Countdowns, Top Bar, Dashboard
    // =========================================================================
    // 3A. Single 34x20 Vehicle Sprite Decoder
    reg        car_v_w;
    reg [23:0] car_rgb_w;
    reg signed [11:0] cdx2, cdy2, clx2, cly2, alx2, aly2;
    reg        c_is_left2, c_prio2;
    reg [23:0] c_body2;

    always @* begin
        car_v_w   = 1'b0;
        car_rgb_w = 24'd0;
        cdx2      = {1'b0, x_s2} - car_sx_s2;
        cdy2      = {1'b0, y_s2} - car_sy_s2;
        clx2      = 12'sd0; cly2 = 12'sd0; alx2 = 12'sd0; aly2 = 12'sd0;
        c_is_left2 = (car_lane_s2 == 4'd0 || car_lane_s2 == 4'd3 || car_lane_s2 == 4'd6 || car_lane_s2 == 4'd9);
        c_prio2   = (stage == 3'd0 && service_level != 2'd0 && !c_is_left2 && car_slot_s2 == 3'd0 &&
                     ((phase_id == 3'd0 && car_lane_s2 < 4'd6) || (phase_id == 3'd2 && car_lane_s2 >= 4'd6)));

        if (c_prio2)
            c_body2 = (service_level == 2'd2) ? 24'hf2f7fa : 24'hffd24c;
        else if (car_lane_s2 < 4'd6) begin
            case (car_slot_s2[1:0])
                2'd0: c_body2 = 24'h57c0f5;
                2'd1: c_body2 = 24'h3ba3e3;
                2'd2: c_body2 = 24'h78d4fa;
                default: c_body2 = 24'h4bb2eb;
            endcase
        end else begin
            case (car_slot_s2[1:0])
                2'd0: c_body2 = 24'hf59b52;
                2'd1: c_body2 = 24'hfca844;
                2'd2: c_body2 = 24'he87d4c;
                default: c_body2 = 24'hf7b95c;
            endcase
        end

        if (car_hit_s2) begin
            case (car_rot_s2)
                3'd0: begin clx2 = cdx2;        cly2 = cdy2;        end
                3'd1: begin clx2 = -cdx2;       cly2 = -cdy2;       end
                3'd2: begin clx2 = cdy2;        cly2 = -cdx2;       end
                3'd3: begin clx2 = -cdy2;       cly2 = cdx2;        end
                3'd4: begin clx2 = cdx2 - cdy2; cly2 = cdx2 + cdy2; end
                3'd5: begin clx2 = -cdx2 + cdy2; cly2 = -cdx2 - cdy2; end
                3'd6: begin clx2 = cdx2 + cdy2; cly2 = cdy2 - cdx2; end
                default: begin clx2 = -cdx2 - cdy2; cly2 = cdx2 - cdy2; end
            endcase
            alx2 = (clx2 < 0) ? -clx2 : clx2;
            aly2 = (cly2 < 0) ? -cly2 : cly2;

            if (car_rot_s2 < 3'd4) begin
                // Cardinal 34x20 high-res car + night headlight beam cone
                if (alx2 <= 12'sd17 && aly2 <= 12'sd10 && (alx2 + aly2) <= 12'sd25) begin
                    car_v_w = 1'b1;
                    if (alx2 >= 12'sd16 || aly2 >= 12'sd9 || (alx2 + aly2) == 12'sd25)
                        car_rgb_w = 24'h131e26;
                    else if (clx2 >= 12'sd14 && clx2 <= 12'sd15 && (aly2 >= 12'sd5 && aly2 <= 12'sd8)) begin
                        if (c_is_left2 && cly2 < 0 && frame_cnt[4])
                            car_rgb_w = 24'hffa812; // left-turn amber blinker
                        else
                            car_rgb_w = 24'hfff9d4; // bright headlight
                    end else if (clx2 >= -12'sd15 && clx2 <= -12'sd14 && aly2 <= 12'sd8) begin
                        if (car_brk_s2)
                            car_rgb_w = 24'hff2838; // bright full-width brake light
                        else if (aly2 >= 12'sd5)
                            car_rgb_w = 24'h9e323b;
                        else
                            car_rgb_w = c_body2;
                    end else if (clx2 >= 12'sd4 && clx2 <= 12'sd9 && aly2 <= 12'sd7) begin
                        car_rgb_w = (clx2 >= 12'sd6 && clx2 <= 12'sd7 && cly2 >= -12'sd5 && cly2 <= -12'sd3)
                                    ? 24'h9cdbf0 : 24'h223644;
                    end else if (clx2 >= -12'sd11 && clx2 <= -12'sd8 && aly2 <= 12'sd6) begin
                        car_rgb_w = 24'h223644;
                    end else if (c_prio2 && service_level == 2'd2 &&
                                 clx2 >= -12'sd2 && clx2 <= 12'sd2 && aly2 <= 12'sd5) begin
                        car_rgb_w = (cly2 < 0) ? (frame_cnt[3] ? 24'hff2244 : 24'h2288ff)
                                               : (frame_cnt[3] ? 24'h2288ff : 24'hff2244);
                    end else begin
                        car_rgb_w = c_body2;
                    end
                end else if (night_mode && !car_brk_s2 &&
                             clx2 >= 12'sd18 && clx2 <= 12'sd45 &&
                             aly2 <= (12'sd6 + ((clx2 - 12'sd16) >> 2))) begin
                    // Soft widening trapezoidal night headlight glow cone
                    car_v_w   = 1'b1;
                    car_rgb_w = (clx2 < 12'sd26) ? 24'hc4d0a0 :
                                (clx2 < 12'sd36) ? 24'h748874 : 24'h42545a;
                end
            end else begin
                // 45-degree rotated 34x20 car (scaled by sqrt(2))
                if (alx2 <= 12'sd24 && aly2 <= 12'sd14 && (alx2 + aly2) <= 12'sd35) begin
                    car_v_w = 1'b1;
                    if (alx2 >= 12'sd22 || aly2 >= 12'sd12 || (alx2 + aly2) >= 12'sd34)
                        car_rgb_w = 24'h131e26;
                    else if (clx2 >= 12'sd18 && aly2 >= 12'sd6)
                        car_rgb_w = (c_is_left2 && cly2 < 0 && frame_cnt[4]) ? 24'hffa812 : 24'hfff9d4;
                    else if (clx2 <= -12'sd18 && aly2 >= 12'sd6)
                        car_rgb_w = car_brk_s2 ? 24'hff2838 : 24'h9e323b;
                    else if (clx2 >= 12'sd5 && clx2 <= 12'sd12 && aly2 <= 12'sd10)
                        car_rgb_w = 24'h223644;
                    else if (clx2 <= -12'sd11 && clx2 >= -12'sd16 && aly2 <= 12'sd8)
                        car_rgb_w = 24'h223644;
                    else
                        car_rgb_w = c_body2;
                end
            end
        end
    end

    // 3B. Single 22x28 High-Contrast Articulated Pedestrian Sprite Decoder
    reg        ped_v_w;
    reg [23:0] ped_rgb_w;
    reg signed [11:0] pdx2, pdy2, apdx2, apdy2, apdy_h;
    reg        p_step2;
    reg [23:0] p_coat2;
    reg [23:0] head_d2;

    always @* begin
        ped_v_w   = 1'b0;
        ped_rgb_w = 24'd0;
        pdx2      = {1'b0, x_s2} - {1'b0, ped_sx_s2};
        pdy2      = {1'b0, y_s2} - {1'b0, ped_sy_s2};
        apdx2     = (pdx2 < 0) ? -pdx2 : pdx2;
        apdy2     = (pdy2 < 0) ? -pdy2 : pdy2;
        p_step2   = ped_walk_s2 && (frame_cnt[3] ^ ped_col_s2[0]);
        apdy_h    = (pdy2 + 12'sd8 < 0) ? -(pdy2 + 12'sd8) : (pdy2 + 12'sd8);
        if (apdx2 <= 12'sd12 && apdy_h <= 12'sd12)
            head_d2 = {12'd0, sq6(apdx2[5:0])} + {12'd0, sq6(apdy_h[5:0])};
        else
            head_d2 = 24'd999;
        case (ped_col_s2)
            2'd0: p_coat2 = 24'hffe45e;
            2'd1: p_coat2 = 24'hff6f88;
            2'd2: p_coat2 = 24'h5ee8ff;
            default: p_coat2 = 24'hff9a52;
        endcase

        if (ped_hit_s2) begin
            // Head circle (radius 5, centered at pdy=-8)
            if (head_d2 <= 24'd30) begin
                ped_v_w   = 1'b1;
                ped_rgb_w = (head_d2 >= 24'd20) ? 24'h121c24 :
                            (pdy2 <= -12'sd10) ? 24'h2c2420 : 24'hffe2c0;
            end
            // Shoulders & bright jacket (pdy in -3..+6, |pdx|<=9)
            else if (pdy2 >= -12'sd3 && pdy2 <= 12'sd6 && apdx2 <= 12'sd9 && (apdx2 + apdy2) <= 12'sd14) begin
                ped_v_w   = 1'b1;
                ped_rgb_w = (pdy2 == -12'sd3 || pdy2 == 12'sd6 || apdx2 == 12'sd9 || (apdx2 + apdy2) == 12'sd14)
                            ? 24'h121c24 : p_coat2;
            end
            // Articulated walking legs (pdy in +7..+13)
            else if (pdy2 >= 12'sd7 && pdy2 <= 12'sd13) begin
                if (p_step2) begin
                    if ((pdx2 >= -12'sd6 && pdx2 <= -12'sd1) ||
                        (pdx2 >=  12'sd2 && pdx2 <=  12'sd7 && pdy2 <= 12'sd10)) begin
                        ped_v_w   = 1'b1;
                        ped_rgb_w = (pdy2 >= 12'sd12 || apdx2 >= 12'sd6) ? 24'h121c24 : 24'h263848;
                    end
                end else begin
                    if ((pdx2 >= -12'sd6 && pdx2 <= -12'sd1 && pdy2 <= 12'sd10) ||
                        (pdx2 >=  12'sd2 && pdx2 <=  12'sd7)) begin
                        ped_v_w   = 1'b1;
                        ped_rgb_w = (pdy2 >= 12'sd12 || apdx2 >= 12'sd6) ? 24'h121c24 : 24'h263848;
                    end
                end
            end
        end
    end

    // 3C. Overhead Gantry Signal Heads (4 lamps each) + Valid-Only Local Countdowns
    // Lamp arrow helper for left-turn green lens (local lx, ly in -8..+8, pointing -lx)
    function lens_left_arrow;
        input signed [11:0] lx, ly;
        reg signed [11:0] aly;
        begin
            aly = (ly < 0) ? -ly : ly;
            lens_left_arrow =
                (lx >= -12'sd1 && lx <= 12'sd6 && aly <= 12'sd2) ||
                (lx >= -12'sd6 && lx < 12'sd0 && aly <= (lx + 12'sd6));
        end
    endfunction

    reg        ovl_v_w;
    reg [23:0] ovl_rgb_w;
    reg        sig_hit, sig_vert, sig_is_ew;
    reg signed [11:0] slx, sly, lcx, lcy, alcx, alcy, adx2, ady2;
    reg [1:0]  sig_slot, sig_head_id;
    reg [23:0] lamp_d2;
    reg        lamp_on;
    reg        cd_hit, cd_en;
    reg signed [11:0] cbx, cby;
    reg [23:0] cd_col;
    reg [3:0]  cd_t, cd_o;

    always @* begin
        ovl_v_w     = 1'b0;
        ovl_rgb_w   = 24'd0;
        adx2        = (dx_s2 < 0) ? -dx_s2 : dx_s2;
        ady2        = (dy_s2 < 0) ? -dy_s2 : dy_s2;
        sig_hit     = 1'b0; sig_vert = 1'b0; sig_is_ew = 1'b0;
        slx = 12'sd0; sly = 12'sd0; lcx = 12'sd0; lcy = 12'sd0;
        alcx = 12'sd0; alcy = 12'sd0;
        sig_slot = 2'd0; sig_head_id = 2'd0;
        lamp_d2 = 24'd0; lamp_on = 1'b0;
        cd_hit = 1'b0; cd_en = 1'b0; cbx = 12'sd0; cby = 12'sd0;
        cd_col = 24'h4c6270; cd_t = 4'd10; cd_o = 4'd10;

        if (x_s2 < 11'd1050 && y_s2 >= 11'd28) begin
            // 4 Overhead gantry arms
            if ((adx2 <= 12'sd156 && ady2 >= 12'sd199 && ady2 <= 12'sd203) ||
                (ady2 <= 12'sd156 && adx2 >= 12'sd199 && adx2 <= 12'sd203)) begin
                ovl_v_w   = 1'b1;
                ovl_rgb_w = (ady2 == 12'sd201 || adx2 == 12'sd201) ? 24'h627785 : 24'h263540;
            end

            // 4 Vehicle Signal Heads (96x26 horizontal NS, 26x96 vertical EW)
            if (dx_s2 >= 12'sd18 && dx_s2 < 12'sd114 && dy_s2 >= -12'sd214 && dy_s2 < -12'sd188) begin
                sig_hit = 1'b1; sig_vert = 1'b0; sig_is_ew = 1'b0; sig_head_id = 2'd0;
                slx = dx_s2 - 12'sd18; sly = dy_s2 + 12'sd214;
            end else if (dx_s2 >= -12'sd114 && dx_s2 < -12'sd18 && dy_s2 >= 12'sd188 && dy_s2 < 12'sd214) begin
                sig_hit = 1'b1; sig_vert = 1'b0; sig_is_ew = 1'b0; sig_head_id = 2'd1;
                slx = dx_s2 + 12'sd114; sly = dy_s2 - 12'sd188;
            end else if (dx_s2 >= -12'sd214 && dx_s2 < -12'sd188 && dy_s2 >= -12'sd114 && dy_s2 < -12'sd18) begin
                sig_hit = 1'b1; sig_vert = 1'b1; sig_is_ew = 1'b1; sig_head_id = 2'd2;
                slx = dy_s2 + 12'sd114; sly = dx_s2 + 12'sd214;
            end else if (dx_s2 >= 12'sd188 && dx_s2 < 12'sd214 && dy_s2 >= 12'sd18 && dy_s2 < 12'sd114) begin
                sig_hit = 1'b1; sig_vert = 1'b1; sig_is_ew = 1'b1; sig_head_id = 2'd3;
                slx = dy_s2 - 12'sd18; sly = dx_s2 - 12'sd188;
            end

            if (sig_hit) begin
                ovl_v_w   = 1'b1;
                ovl_rgb_w = (slx == 0 || slx == 95 || sly == 0 || sly == 25) ? 24'h3e5260 : 24'h1b2730;
                if      (slx < 12'sd26) begin sig_slot = 2'd0; lcx = slx - 12'sd15; end
                else if (slx < 12'sd48) begin sig_slot = 2'd1; lcx = slx - 12'sd37; end
                else if (slx < 12'sd70) begin sig_slot = 2'd2; lcx = slx - 12'sd59; end
                else                    begin sig_slot = 2'd3; lcx = slx - 12'sd81; end
                lcy = sly - 12'sd13;
                alcx = (lcx < 0) ? -lcx : lcx;
                alcy = (lcy < 0) ? -lcy : lcy;
                if (alcx <= 12'sd12 && alcy <= 12'sd12)
                    lamp_d2 = {12'd0, sq6(alcx[5:0])} + {12'd0, sq6(alcy[5:0])};
                else
                    lamp_d2 = 24'd999;
                if (lamp_d2 <= 24'd64) begin // radius 8
                    case (sig_slot)
                        2'd0: lamp_on = sig_is_ew ? ((|veh_red[1:0]) && !(|veh_green[1:0]) && !(|veh_yellow[1:0]))
                                                  : ((|veh_red[3:2]) && !(|veh_green[3:2]) && !(|veh_yellow[3:2]));
                        2'd1: lamp_on = sig_is_ew ? (|veh_yellow[1:0]) : (|veh_yellow[3:2]);
                        2'd2: lamp_on = sig_is_ew ? veh_green[0] : veh_green[2];
                        default: lamp_on = sig_is_ew ? veh_green[1] : veh_green[3];
                    endcase
                    if (sig_slot == 2'd3) begin
                        // Left-turn green arrow lens oriented cleanly per signal head
                        ovl_rgb_w = 24'h26353e;
                        case (sig_head_id)
                            2'd0: if (lens_left_arrow(lcx, lcy))   ovl_rgb_w = lamp_on ? 24'h46eb94 : 24'h344854;
                            2'd1: if (lens_left_arrow(-lcx, -lcy)) ovl_rgb_w = lamp_on ? 24'h46eb94 : 24'h344854;
                            2'd2: if (lens_left_arrow(-lcx, lcy))  ovl_rgb_w = lamp_on ? 24'h46eb94 : 24'h344854; // down
                            default: if (lens_left_arrow(lcx, -lcy)) ovl_rgb_w = lamp_on ? 24'h46eb94 : 24'h344854; // up
                        endcase
                    end else begin
                        if (!lamp_on) ovl_rgb_w = 24'h2c3b44;
                        else if (sig_slot == 2'd0) ovl_rgb_w = 24'hff5a60;
                        else if (sig_slot == 2'd1) ovl_rgb_w = 24'hffcc44;
                        else                       ovl_rgb_w = 24'h46eb94;
                    end
                end
            end

            // 4 Vehicle Local Countdown Boxes (46x30, two 14x22 digits, valid-only!)
            // Head 0 (North, NS)
            if (dx_s2 >= 12'sd120 && dx_s2 < 12'sd166 && dy_s2 >= -12'sd216 && dy_s2 < -12'sd186) begin
                cd_hit = 1'b1; cbx = dx_s2 - 12'sd120; cby = dy_s2 + 12'sd216;
                cd_en  = veh_cd_valid[1];
                cd_col = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t   = cd_bcd[7:4]; cd_o = cd_bcd[3:0];
            end
            // Head 1 (South, NS)
            else if (dx_s2 >= -12'sd166 && dx_s2 < -12'sd120 && dy_s2 >= 12'sd186 && dy_s2 < 12'sd216) begin
                cd_hit = 1'b1; cbx = dx_s2 + 12'sd166; cby = dy_s2 - 12'sd186;
                cd_en  = veh_cd_valid[1];
                cd_col = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t   = cd_bcd[7:4]; cd_o = cd_bcd[3:0];
            end
            // Head 2 (West, EW)
            else if (dx_s2 >= -12'sd224 && dx_s2 < -12'sd178 && dy_s2 >= -12'sd15 && dy_s2 < 12'sd15) begin
                cd_hit = 1'b1; cbx = dx_s2 + 12'sd224; cby = dy_s2 + 12'sd15;
                cd_en  = veh_cd_valid[0];
                cd_col = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t   = cd_bcd[7:4]; cd_o = cd_bcd[3:0];
            end
            // Head 3 (East, EW)
            else if (dx_s2 >= 12'sd178 && dx_s2 < 12'sd224 && dy_s2 >= -12'sd15 && dy_s2 < 12'sd15) begin
                cd_hit = 1'b1; cbx = dx_s2 - 12'sd178; cby = dy_s2 + 12'sd15;
                cd_en  = veh_cd_valid[0];
                cd_col = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t   = cd_bcd[7:4]; cd_o = cd_bcd[3:0];
            end
            // 4 Corner-Sidewalk Pedestrian Countdown Boxes (46x30, ZERO car & crowd overlap!)
            else if (ped_cd_valid && ped_green[0] &&
                     dx_s2 >= 12'sd208 && dx_s2 < 12'sd254 && dy_s2 >= -12'sd172 && dy_s2 < -12'sd142) begin
                cd_hit = 1'b1; cbx = dx_s2 - 12'sd208; cby = dy_s2 + 12'sd172;
                cd_en  = 1'b1; cd_col = ped_ew_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t   = ped_cd_bcd[7:4]; cd_o = ped_cd_bcd[3:0];
            end else if (ped_cd_valid && ped_green[0] &&
                         dx_s2 >= -12'sd254 && dx_s2 < -12'sd208 && dy_s2 >= 12'sd142 && dy_s2 < 12'sd172) begin
                cd_hit = 1'b1; cbx = dx_s2 + 12'sd254; cby = dy_s2 - 12'sd142;
                cd_en  = 1'b1; cd_col = ped_ew_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t   = ped_cd_bcd[7:4]; cd_o = ped_cd_bcd[3:0];
            end else if (ped_cd_valid && ped_green[1] &&
                         dx_s2 >= -12'sd180 && dx_s2 < -12'sd134 && dy_s2 >= -12'sd226 && dy_s2 < -12'sd196) begin
                cd_hit = 1'b1; cbx = dx_s2 + 12'sd180; cby = dy_s2 + 12'sd226;
                cd_en  = 1'b1; cd_col = ped_ns_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t   = ped_cd_bcd[7:4]; cd_o = ped_cd_bcd[3:0];
            end else if (ped_cd_valid && ped_green[1] &&
                         dx_s2 >= 12'sd134 && dx_s2 < 12'sd180 && dy_s2 >= 12'sd196 && dy_s2 < 12'sd226) begin
                cd_hit = 1'b1; cbx = dx_s2 - 12'sd134; cby = dy_s2 - 12'sd196;
                cd_en  = 1'b1; cd_col = ped_ns_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t   = ped_cd_bcd[7:4]; cd_o = ped_cd_bcd[3:0];
            end
            // All-Red center clearance badge (stage == 2)
            else if (stage == 3'd2 && dx_s2 >= -12'sd23 && dx_s2 < 12'sd23 && dy_s2 >= -12'sd15 && dy_s2 < 12'sd15) begin
                cd_hit = 1'b1; cbx = dx_s2 + 12'sd23; cby = dy_s2 + 12'sd15;
                cd_en  = 1'b1; cd_col = 24'hff5a60;
                cd_t   = cd_bcd[7:4]; cd_o = cd_bcd[3:0];
            end

            if (cd_hit) begin
                ovl_v_w = 1'b1;
                if (cbx == 0 || cbx == 45 || cby == 0 || cby == 29)
                    ovl_rgb_w = cd_en ? cd_col : 24'h344856;
                else if (digit14x22(cbx - 12'sd7,  cby - 12'sd4, cd_en ? cd_t : 4'd10) ||
                         digit14x22(cbx - 12'sd25, cby - 12'sd4, cd_en ? cd_o : 4'd10))
                    ovl_rgb_w = cd_en ? cd_col : 24'h4c6270;
                else
                    ovl_rgb_w = 24'h0d161d;
            end
        end
    end

    // 3D. Top Right-Anchored Countdown Progress Bar & Right 350x1050 Dashboard
    wire [23:0] stg_col =
        (stage == 3'd0) ? 24'h46eb94 :
        (stage == 3'd1) ? 24'hffcc44 :
        (stage == 3'd2) ? 24'hff5a60 :
                          ((|veh_yellow) ? 24'hffcc44 : 24'h4e616e);

    reg        ui_v_w;
    reg [23:0] ui_rgb_w, p_bg, p_fg, p_fill, p_bdr;
    reg        p_in_pill, p_act, p_is_bdr;
    reg [10:0] bar_ew_px, bar_ns_px;

    always @* begin
        ui_v_w    = 1'b0;
        ui_rgb_w  = 24'h0f1922;
        p_bg      = 24'h0f1922;
        p_fg      = 24'heef6fa;
        p_fill    = 24'h1d2e3c;
        p_bdr     = 24'h2f475b;
        p_in_pill = 1'b0;
        p_act     = 1'b0;
        p_is_bdr  = 1'b0;
        // 304px full at 36 vehicles -> ~8 px/vehicle (clamped at 304)
        bar_ew_px = (queue_ew >= 8'd36) ? 11'd304 : ({3'd0, queue_ew} << 3) + ({6'd0, queue_ew[7:3]});
        bar_ns_px = (queue_ns >= 8'd36) ? 11'd304 : ({3'd0, queue_ns} << 3) + ({6'd0, queue_ns[7:3]});
        if (bar_ew_px > 11'd304) bar_ew_px = 11'd304;
        if (bar_ns_px > 11'd304) bar_ns_px = 11'd304;

        // Top Countdown Bar (x < 1050, y < 28) — starts at FAR RIGHT (x=1029) & shrinks left!
        if (x_s2 < 11'd1050 && y_s2 < 11'd28) begin
            ui_v_w   = 1'b1;
            ui_rgb_w = night_mode ? 24'h0b131a : 24'h0f1922;
            if (y_s2 == 11'd27)
                ui_rgb_w = 24'h283d4f;
            else if (x_s2 >= 11'd8 && x_s2 <= 11'd21 && y_s2 >= 11'd7 && y_s2 <= 11'd20)
                ui_rgb_w = stg_col;
            else if (x_s2 >= 11'd28 && x_s2 <= 11'd1031 && y_s2 >= 11'd6 && y_s2 <= 11'd21) begin
                if (x_s2 <= 11'd29 || x_s2 >= 11'd1030 || y_s2 <= 11'd7 || y_s2 >= 11'd20)
                    ui_rgb_w = 24'h283d4f;
                else if (stage == 3'd3)
                    ui_rgb_w = (|veh_yellow) ? (x_s2[5] ? 24'h5c4c20 : 24'h2a2822) : 24'h14202b;
                else if ((x_s2 - 11'd30) < {1'b0, bar_fill_w}) begin
                    if (bar_fill_w >= 10'd4 && (x_s2 - 11'd30) >= ({1'b0, bar_fill_w} - 11'd4))
                        ui_rgb_w = 24'hffffff; // crisp receding cursor tip (starts at x=1029!)
                    else if (stage == 3'd0 && service_level == 2'd2)
                        ui_rgb_w = (frame_cnt[3] ^ x_s2[5]) ? 24'hff384a : 24'h2c8cff;
                    else if (stage == 3'd0 && service_level == 2'd1)
                        ui_rgb_w = 24'hffd24c;
                    else
                        ui_rgb_w = stg_col;
                end else begin
                    ui_rgb_w = (x_s2 == 11'd280 || x_s2 == 11'd530 || x_s2 == 11'd780) ? 24'h2a3f52 : 24'h16232e;
                end
            end
        end
        // Right 350x1050 Chinese Dashboard
        else if (x_s2 >= 11'd1050 && x_s2 < 11'd1400 && y_s2 < 11'd1050) begin
            ui_v_w = 1'b1;
            p_bg   = 24'h0f1922;

            // Header bar
            if (y_s2 <= 11'd56) begin
                p_bg = (y_s2 == 11'd56) ? 24'h283d4f : 24'h162430;
                if (px_s2 >= 12'sd14 && px_s2 <= 12'sd20 && y_s2 >= 11'd12 && y_s2 <= 11'd44)
                    p_bg = 24'h4cc3f0;
            end
            // 5 Card containers (balanced 14px vertical rhythm)
            else if (px_s2 >= 12'sd12 && px_s2 <= 12'sd337 &&
                     ((y_s2 >= 11'd70  && y_s2 <= 11'd298) ||
                      (y_s2 >= 11'd312 && y_s2 <= 11'd504) ||
                      (y_s2 >= 11'd518 && y_s2 <= 11'd770) ||
                      (y_s2 >= 11'd784 && y_s2 <= 11'd914) ||
                      (y_s2 >= 11'd928 && y_s2 <= 11'd1038))) begin
                if (px_s2 == 12'sd12 || px_s2 == 12'sd337 ||
                    y_s2 == 11'd70  || y_s2 == 11'd298 ||
                    y_s2 == 11'd312 || y_s2 == 11'd504 ||
                    y_s2 == 11'd518 || y_s2 == 11'd770 ||
                    y_s2 == 11'd784 || y_s2 == 11'd914 ||
                    y_s2 == 11'd928 || y_s2 == 11'd1038)
                    p_bg = 24'h283d4f;
                else
                    p_bg = 24'h162430;
            end

            // Card 1: 4-Segment Horizontal Stage Bar (py 106..134)
            if (y_s2 >= 11'd106 && y_s2 <= 11'd134 && px_s2 >= 12'sd20 && px_s2 <= 12'sd331) begin
                if (px_s2 <= 12'sd97) begin
                    p_in_pill = 1'b1; p_act = (stage == 3'd0); p_fill = 24'h166240; p_bdr = 24'h46eb94;
                    p_is_bdr = (px_s2 == 12'sd20 || px_s2 == 12'sd97 || y_s2 == 11'd106 || y_s2 == 11'd134);
                end else if (px_s2 <= 12'sd175) begin
                    p_in_pill = 1'b1; p_act = (stage == 3'd1); p_fill = 24'h6e5418; p_bdr = 24'hffcc44;
                    p_is_bdr = (px_s2 == 12'sd98 || px_s2 == 12'sd175 || y_s2 == 11'd106 || y_s2 == 11'd134);
                end else if (px_s2 <= 12'sd253) begin
                    p_in_pill = 1'b1; p_act = (stage == 3'd2); p_fill = 24'h70222a; p_bdr = 24'hff5a60;
                    p_is_bdr = (px_s2 == 12'sd176 || px_s2 == 12'sd253 || y_s2 == 11'd106 || y_s2 == 11'd134);
                end else begin
                    p_in_pill = 1'b1; p_act = (stage == 3'd3); p_fill = 24'h634c18; p_bdr = 24'hffcc44;
                    p_is_bdr = (px_s2 == 12'sd254 || px_s2 == 12'sd331 || y_s2 == 11'd106 || y_s2 == 11'd134);
                end
            end
            // Card 1: Directional Release Matrix (Veh | Ped split)
            else if (y_s2 >= 11'd210 && y_s2 <= 11'd243) begin
                if (px_s2 >= 12'sd34 && px_s2 <= 12'sd122) begin
                    p_in_pill = 1'b1; p_act = (stage != 3'd3 && phase_id == 3'd0);
                    p_fill = 24'h155070; p_bdr = stg_col;
                    p_is_bdr = (px_s2 == 12'sd34 || px_s2 == 12'sd122 || y_s2 == 11'd210 || y_s2 == 11'd243);
                end else if (px_s2 >= 12'sd128 && px_s2 <= 12'sd216) begin
                    p_in_pill = 1'b1; p_act = (stage != 3'd3 && phase_id == 3'd1);
                    p_fill = 24'h155070; p_bdr = stg_col;
                    p_is_bdr = (px_s2 == 12'sd128 || px_s2 == 12'sd216 || y_s2 == 11'd210 || y_s2 == 11'd243);
                end else if (px_s2 >= 12'sd232 && px_s2 <= 12'sd331) begin
                    p_in_pill = 1'b1; p_act = ped_green[0] || (stage != 3'd3 && phase_id == 3'd4);
                    p_fill = 24'h166440; p_bdr = 24'h5effa8;
                    p_is_bdr = (px_s2 == 12'sd232 || px_s2 == 12'sd331 || y_s2 == 11'd210 || y_s2 == 11'd243);
                end
            end else if (y_s2 >= 11'd251 && y_s2 <= 11'd284) begin
                if (px_s2 >= 12'sd34 && px_s2 <= 12'sd122) begin
                    p_in_pill = 1'b1; p_act = (stage != 3'd3 && phase_id == 3'd2);
                    p_fill = 24'h6d4220; p_bdr = stg_col;
                    p_is_bdr = (px_s2 == 12'sd34 || px_s2 == 12'sd122 || y_s2 == 11'd251 || y_s2 == 11'd284);
                end else if (px_s2 >= 12'sd128 && px_s2 <= 12'sd216) begin
                    p_in_pill = 1'b1; p_act = (stage != 3'd3 && phase_id == 3'd3);
                    p_fill = 24'h6d4220; p_bdr = stg_col;
                    p_is_bdr = (px_s2 == 12'sd128 || px_s2 == 12'sd216 || y_s2 == 11'd251 || y_s2 == 11'd284);
                end else if (px_s2 >= 12'sd232 && px_s2 <= 12'sd331) begin
                    p_in_pill = 1'b1; p_act = ped_green[1] || (stage != 3'd3 && phase_id == 3'd5);
                    p_fill = 24'h166440; p_bdr = 24'h5effa8;
                    p_is_bdr = (px_s2 == 12'sd232 || px_s2 == 12'sd331 || y_s2 == 11'd251 || y_s2 == 11'd284);
                end
            end
            // Card 2: Plan / Adaptive / Service pills
            else if (y_s2 >= 11'd348 && y_s2 <= 11'd385) begin
                if (px_s2 >= 12'sd20 && px_s2 <= 12'sd119) begin
                    p_in_pill = 1'b1; p_act = (active_plan == 2'd0); p_fill = 24'h733824; p_bdr = 24'hff8855;
                    p_is_bdr = (px_s2 == 12'sd20 || px_s2 == 12'sd119 || y_s2 == 11'd348 || y_s2 == 11'd385);
                end else if (px_s2 >= 12'sd126 && px_s2 <= 12'sd225) begin
                    p_in_pill = 1'b1; p_act = (active_plan == 2'd1); p_fill = 24'h185e4a; p_bdr = 24'h46eb94;
                    p_is_bdr = (px_s2 == 12'sd126 || px_s2 == 12'sd225 || y_s2 == 11'd348 || y_s2 == 11'd385);
                end else if (px_s2 >= 12'sd232 && px_s2 <= 12'sd331) begin
                    p_in_pill = 1'b1; p_act = (active_plan == 2'd2); p_fill = 24'h5c4a1c; p_bdr = 24'hffcc44;
                    p_is_bdr = (px_s2 == 12'sd232 || px_s2 == 12'sd331 || y_s2 == 11'd348 || y_s2 == 11'd385);
                end
            end else if (y_s2 >= 11'd396 && y_s2 <= 11'd433) begin
                if (px_s2 >= 12'sd20 && px_s2 <= 12'sd119) begin
                    // Layer 1: Fixed timing (SW[9] == 0)
                    p_in_pill = 1'b1; p_act = !adaptive; p_fill = 24'h2c485e; p_bdr = 24'h8ab4cc;
                    p_is_bdr = (px_s2 == 12'sd20 || px_s2 == 12'sd119 || y_s2 == 11'd396 || y_s2 == 11'd433);
                end else if (px_s2 >= 12'sd126 && px_s2 <= 12'sd225) begin
                    // Layer 2: Pure-logic adaptive (SW[9] == 1, SW[3] == 0)
                    p_in_pill = 1'b1; p_act = adaptive && !ai_active; p_fill = 24'h15547a; p_bdr = 24'h55ccff;
                    p_is_bdr = (px_s2 == 12'sd126 || px_s2 == 12'sd225 || y_s2 == 11'd396 || y_s2 == 11'd433);
                end else if (px_s2 >= 12'sd232 && px_s2 <= 12'sd331) begin
                    // Layer 3: AI V4 + MPC adaptive (SW[9] == 1, SW[3] == 1; cyan warm-up -> violet NN ready!)
                    p_in_pill = 1'b1; p_act = adaptive && ai_active;
                    p_fill = ai_nn_ready ? 24'h4e2478 : 24'h18586e;
                    p_bdr  = ai_nn_ready ? 24'hc47eff : 24'h4ee2ff;
                    p_is_bdr = (px_s2 == 12'sd232 || px_s2 == 12'sd331 || y_s2 == 11'd396 || y_s2 == 11'd433);
                end
            end else if (y_s2 >= 11'd444 && y_s2 <= 11'd481) begin
                if (px_s2 >= 12'sd20 && px_s2 <= 12'sd119) begin
                    p_in_pill = 1'b1; p_act = (service_level == 2'd0); p_fill = 24'h2a4454; p_bdr = 24'h86a8bc;
                    p_is_bdr = (px_s2 == 12'sd20 || px_s2 == 12'sd119 || y_s2 == 11'd444 || y_s2 == 11'd481);
                end else if (px_s2 >= 12'sd126 && px_s2 <= 12'sd225) begin
                    p_in_pill = 1'b1; p_act = (service_level == 2'd1); p_fill = 24'h6e5418; p_bdr = 24'hffd24c;
                    p_is_bdr = (px_s2 == 12'sd126 || px_s2 == 12'sd225 || y_s2 == 11'd444 || y_s2 == 11'd481);
                end else if (px_s2 >= 12'sd232 && px_s2 <= 12'sd331) begin
                    p_in_pill = 1'b1; p_act = (service_level == 2'd2); p_fill = 24'h7a202c; p_bdr = 24'hff5566;
                    p_is_bdr = (px_s2 == 12'sd232 || px_s2 == 12'sd331 || y_s2 == 11'd444 || y_s2 == 11'd481);
                end
            end
            // Card 3: Arrival-rate mini pills (EW & NS, compact left-aligned so big total shines!)
            else if (y_s2 >= 11'd562 && y_s2 <= 11'd585 && px_s2 >= 12'sd92 && px_s2 <= 12'sd201) begin
                if      (px_s2 <= 12'sd117) begin p_in_pill = 1'b1; p_act = (arr_rate_ew == 2'd0); p_fill = 24'h284050; p_bdr = 24'h82a4b8; p_is_bdr = (px_s2==12'sd92||px_s2==12'sd117||y_s2==11'd562||y_s2==11'd585); end
                else if (px_s2 >= 12'sd120 && px_s2 <= 12'sd145) begin p_in_pill = 1'b1; p_act = (arr_rate_ew == 2'd1); p_fill = 24'h185c48; p_bdr = 24'h46eb94; p_is_bdr = (px_s2==12'sd120||px_s2==12'sd145||y_s2==11'd562||y_s2==11'd585); end
                else if (px_s2 >= 12'sd148 && px_s2 <= 12'sd173) begin p_in_pill = 1'b1; p_act = (arr_rate_ew == 2'd2); p_fill = 24'h6b5218; p_bdr = 24'hffcc44; p_is_bdr = (px_s2==12'sd148||px_s2==12'sd173||y_s2==11'd562||y_s2==11'd585); end
                else if (px_s2 >= 12'sd176) begin p_in_pill = 1'b1; p_act = (arr_rate_ew == 2'd3); p_fill = 24'h76262e; p_bdr = 24'hff6666; p_is_bdr = (px_s2==12'sd176||px_s2==12'sd201||y_s2==11'd562||y_s2==11'd585); end
            end else if (y_s2 >= 11'd670 && y_s2 <= 11'd693 && px_s2 >= 12'sd92 && px_s2 <= 12'sd201) begin
                if      (px_s2 <= 12'sd117) begin p_in_pill = 1'b1; p_act = (arr_rate_ns == 2'd0); p_fill = 24'h284050; p_bdr = 24'h82a4b8; p_is_bdr = (px_s2==12'sd92||px_s2==12'sd117||y_s2==11'd670||y_s2==11'd693); end
                else if (px_s2 >= 12'sd120 && px_s2 <= 12'sd145) begin p_in_pill = 1'b1; p_act = (arr_rate_ns == 2'd1); p_fill = 24'h185c48; p_bdr = 24'h46eb94; p_is_bdr = (px_s2==12'sd120||px_s2==12'sd145||y_s2==11'd670||y_s2==11'd693); end
                else if (px_s2 >= 12'sd148 && px_s2 <= 12'sd173) begin p_in_pill = 1'b1; p_act = (arr_rate_ns == 2'd2); p_fill = 24'h6b5218; p_bdr = 24'hffcc44; p_is_bdr = (px_s2==12'sd148||px_s2==12'sd173||y_s2==11'd670||y_s2==11'd693); end
                else if (px_s2 >= 12'sd176) begin p_in_pill = 1'b1; p_act = (arr_rate_ns == 2'd3); p_fill = 24'h76262e; p_bdr = 24'hff6666; p_is_bdr = (px_s2==12'sd176||px_s2==12'sd201||y_s2==11'd670||y_s2==11'd693); end
            end
            // Card 4: 6 Pending Requests (Row 1 = EW, Row 2 = NS; Escalating Urgency: Teal -> Amber -> Crimson!)
            else if (y_s2 >= 11'd822 && y_s2 <= 11'd857) begin
                if (px_s2 >= 12'sd20 && px_s2 <= 12'sd119) begin
                    // Tier 1: East-West Ped (Calm Teal)
                    p_in_pill = 1'b1; p_act = pending_ped[0]; p_fill = 24'h144c54; p_bdr = 24'h46d4cc;
                    p_is_bdr = (px_s2 == 12'sd20 || px_s2 == 12'sd119 || y_s2 == 11'd822 || y_s2 == 11'd857);
                end else if (px_s2 >= 12'sd126 && px_s2 <= 12'sd225) begin
                    // Tier 2: East-West Transit (Warm Amber-Gold)
                    p_in_pill = 1'b1; p_act = pending_priority[0]; p_fill = 24'h6b4c14; p_bdr = 24'hffbf3c;
                    p_is_bdr = (px_s2 == 12'sd126 || px_s2 == 12'sd225 || y_s2 == 11'd822 || y_s2 == 11'd857);
                end else if (px_s2 >= 12'sd232 && px_s2 <= 12'sd331) begin
                    // Tier 3: East-West Emergency (Vivid Crimson)
                    p_in_pill = 1'b1; p_act = pending_priority[2]; p_fill = 24'h861826; p_bdr = 24'hff4455;
                    p_is_bdr = (px_s2 == 12'sd232 || px_s2 == 12'sd331 || y_s2 == 11'd822 || y_s2 == 11'd857);
                end
            end else if (y_s2 >= 11'd864 && y_s2 <= 11'd899) begin
                if (px_s2 >= 12'sd20 && px_s2 <= 12'sd119) begin
                    // Tier 1: North-South Ped (Calm Teal)
                    p_in_pill = 1'b1; p_act = pending_ped[1]; p_fill = 24'h144c54; p_bdr = 24'h46d4cc;
                    p_is_bdr = (px_s2 == 12'sd20 || px_s2 == 12'sd119 || y_s2 == 11'd864 || y_s2 == 11'd899);
                end else if (px_s2 >= 12'sd126 && px_s2 <= 12'sd225) begin
                    // Tier 2: North-South Transit (Warm Amber-Gold)
                    p_in_pill = 1'b1; p_act = pending_priority[1]; p_fill = 24'h6b4c14; p_bdr = 24'hffbf3c;
                    p_is_bdr = (px_s2 == 12'sd126 || px_s2 == 12'sd225 || y_s2 == 11'd864 || y_s2 == 11'd899);
                end else if (px_s2 >= 12'sd232 && px_s2 <= 12'sd331) begin
                    // Tier 3: North-South Emergency (Vivid Crimson)
                    p_in_pill = 1'b1; p_act = pending_priority[3]; p_fill = 24'h861826; p_bdr = 24'hff4455;
                    p_is_bdr = (px_s2 == 12'sd232 || px_s2 == 12'sd331 || y_s2 == 11'd864 || y_s2 == 11'd899);
                end
            end

            if (p_in_pill) begin
                p_bg = p_is_bdr ? (p_act ? p_bdr : 24'h2f475b) : (p_act ? p_fill : 24'h1d2e3c);
                p_fg = p_act ? 24'hf6fbff : 24'h6d8699;
            end

            // Card 1: Wide Hero Countdown Banner (px 20..331, py 142..198) + left stage accent stripe
            if (px_s2 >= 12'sd20 && px_s2 <= 12'sd331 && y_s2 >= 11'd142 && y_s2 <= 11'd198) begin
                if (px_s2 == 12'sd20 || px_s2 == 12'sd331 || y_s2 == 11'd142 || y_s2 == 11'd198)
                    p_bg = 24'h283d4f;
                else if (px_s2 <= 12'sd24)
                    p_bg = stg_col;
                else
                    p_bg = 24'h0d161d;
                p_fg = (px_s2 < 12'sd180) ? 24'h8ea7b8 : 24'hc8dce8;
            end
            // Card 1: Directional dots (EW blue / NS orange) & Veh|Ped thin vertical divider
            if (px_s2 >= 12'sd21 && px_s2 <= 12'sd26 && y_s2 >= 11'd224 && y_s2 <= 11'd229)
                p_bg = 24'h57c0f5;
            if (px_s2 >= 12'sd21 && px_s2 <= 12'sd26 && y_s2 >= 11'd265 && y_s2 <= 11'd270)
                p_bg = 24'hf59b52;
            if (px_s2 == 12'sd224 && ((y_s2 >= 11'd214 && y_s2 <= 11'd239) || (y_s2 >= 11'd255 && y_s2 <= 11'd280)))
                p_bg = 24'h2d4356;

            // Card 3: Direction color squares + slim queue bar wells + muted recessed sub-queue strips
            if (px_s2 >= 12'sd22 && px_s2 <= 12'sd33 && y_s2 >= 11'd568 && y_s2 <= 11'd579)
                p_bg = 24'h57c0f5;
            if (px_s2 >= 12'sd22 && px_s2 <= 12'sd33 && y_s2 >= 11'd676 && y_s2 <= 11'd687)
                p_bg = 24'hf59b52;

            if (px_s2 >= 12'sd22 && px_s2 <= 12'sd329 && y_s2 >= 11'd596 && y_s2 <= 11'd608) begin
                if (px_s2 == 12'sd22 || px_s2 == 12'sd329 || y_s2 == 11'd596 || y_s2 == 11'd608)
                    p_bg = 24'h283d4f;
                else if ((px_s2 - 12'sd24) < {1'b0, bar_ew_px} && px_s2 >= 12'sd24)
                    p_bg = 24'h57c0f5;
                else
                    p_bg = 24'h0d161d;
            end
            if (px_s2 >= 12'sd22 && px_s2 <= 12'sd329 && y_s2 >= 11'd616 && y_s2 <= 11'd642) begin
                p_bg = (px_s2 == 12'sd22 || px_s2 == 12'sd329 || y_s2 == 11'd616 || y_s2 == 11'd642)
                       ? 24'h1f3242 : ((px_s2 == 12'sd175 && y_s2 >= 11'd620 && y_s2 <= 11'd638) ? 24'h263c4e : 24'h111d27);
                p_fg = 24'h7691a4;
            end

            if (px_s2 >= 12'sd22 && px_s2 <= 12'sd329 && y_s2 >= 11'd704 && y_s2 <= 11'd716) begin
                if (px_s2 == 12'sd22 || px_s2 == 12'sd329 || y_s2 == 11'd704 || y_s2 == 11'd716)
                    p_bg = 24'h283d4f;
                else if ((px_s2 - 12'sd24) < {1'b0, bar_ns_px} && px_s2 >= 12'sd24)
                    p_bg = 24'hf59b52;
                else
                    p_bg = 24'h0d161d;
            end
            if (px_s2 >= 12'sd22 && px_s2 <= 12'sd329 && y_s2 >= 11'd724 && y_s2 <= 11'd750) begin
                p_bg = (px_s2 == 12'sd22 || px_s2 == 12'sd329 || y_s2 == 11'd724 || y_s2 == 11'd750)
                       ? 24'h1f3242 : ((px_s2 == 12'sd175 && y_s2 >= 11'd728 && y_s2 <= 11'd746) ? 24'h263c4e : 24'h111d27);
                p_fg = 24'h7691a4;
            end

            // Blend 2-bit anti-aliased Chinese font alpha over structural card/pill color
            ui_rgb_w = blend2(p_bg, p_fg, panel_alpha_s2);

            // Overlay live 7-segment numbers on top of dashboard
            // Card 1 primary countdown (26x46 bold digits inside wide hero banner)
            if (y_s2 >= 11'd147 && y_s2 < 11'd193 && px_s2 >= 12'sd204 && px_s2 < 12'sd278) begin
                if (digit26x46(px_s2 - 12'sd206, {1'b0, y_s2} - 12'sd147, (stage == 3'd3) ? 4'd10 : cd_bcd[7:4]) ||
                    digit26x46(px_s2 - 12'sd240, {1'b0, y_s2} - 12'sd147, (stage == 3'd3) ? 4'd10 : cd_bcd[3:0]))
                    ui_rgb_w = stg_col;
            end
            // Card 3 EW Hero Total (18x30 bold bright) + Secondary Straight/Left (10x14 calm muted)
            if (y_s2 >= 11'd556 && y_s2 < 11'd586 && px_s2 >= 12'sd258 && px_s2 < 12'sd330) begin
                if ((qew_bcd[11:8] != 4'd0 && digit18x30(px_s2 - 12'sd262, {1'b0, y_s2} - 12'sd556, qew_bcd[11:8])) ||
                    (qew_bcd[11:4] != 8'd0 && digit18x30(px_s2 - 12'sd284, {1'b0, y_s2} - 12'sd556, qew_bcd[7:4])) ||
                    digit18x30(px_s2 - 12'sd306, {1'b0, y_s2} - 12'sd556, qew_bcd[3:0]))
                    ui_rgb_w = 24'h7ee0ff;
            end
            if (y_s2 >= 11'd622 && y_s2 < 11'd636) begin
                if (digit10x14(px_s2 - 12'sd76,  {1'b0, y_s2} - 12'sd622, qew_str_bcd[7:4]) ||
                    digit10x14(px_s2 - 12'sd89,  {1'b0, y_s2} - 12'sd622, qew_str_bcd[3:0]) ||
                    digit10x14(px_s2 - 12'sd232, {1'b0, y_s2} - 12'sd622, qew_lft_bcd[7:4]) ||
                    digit10x14(px_s2 - 12'sd245, {1'b0, y_s2} - 12'sd622, qew_lft_bcd[3:0]))
                    ui_rgb_w = 24'h8ab8d0;
            end
            // Card 3 NS Hero Total (18x30 bold bright) + Secondary Straight/Left (10x14 calm muted)
            if (y_s2 >= 11'd664 && y_s2 < 11'd694 && px_s2 >= 12'sd258 && px_s2 < 12'sd330) begin
                if ((qns_bcd[11:8] != 4'd0 && digit18x30(px_s2 - 12'sd262, {1'b0, y_s2} - 12'sd664, qns_bcd[11:8])) ||
                    (qns_bcd[11:4] != 8'd0 && digit18x30(px_s2 - 12'sd284, {1'b0, y_s2} - 12'sd664, qns_bcd[7:4])) ||
                    digit18x30(px_s2 - 12'sd306, {1'b0, y_s2} - 12'sd664, qns_bcd[3:0]))
                    ui_rgb_w = 24'hffb86c;
            end
            if (y_s2 >= 11'd730 && y_s2 < 11'd744) begin
                if (digit10x14(px_s2 - 12'sd76,  {1'b0, y_s2} - 12'sd730, qns_str_bcd[7:4]) ||
                    digit10x14(px_s2 - 12'sd89,  {1'b0, y_s2} - 12'sd730, qns_str_bcd[3:0]) ||
                    digit10x14(px_s2 - 12'sd232, {1'b0, y_s2} - 12'sd730, qns_lft_bcd[7:4]) ||
                    digit10x14(px_s2 - 12'sd245, {1'b0, y_s2} - 12'sd730, qns_lft_bcd[3:0]))
                    ui_rgb_w = 24'hc4a07e;
            end
        end
    end

    // Stage 3 registers
    reg        ui_v_s3, ovl_v_s3, ped_v_s3, car_v_s3;
    reg [23:0] ui_rgb_s3, ovl_rgb_s3, ped_rgb_s3, car_rgb_s3, base_rgb_s3;

    always @(posedge clk) begin
        if (reset) begin
            ui_v_s3 <= 1'b0; ovl_v_s3 <= 1'b0; ped_v_s3 <= 1'b0; car_v_s3 <= 1'b0;
            ui_rgb_s3 <= 24'd0; ovl_rgb_s3 <= 24'd0; ped_rgb_s3 <= 24'd0;
            car_rgb_s3 <= 24'd0; base_rgb_s3 <= 24'd0;
        end else begin
            ui_v_s3     <= ui_v_w;
            ui_rgb_s3   <= ui_rgb_w;
            ovl_v_s3    <= ovl_v_w;
            ovl_rgb_s3  <= ovl_rgb_w;
            ped_v_s3    <= ped_v_w;
            ped_rgb_s3  <= ped_rgb_w;
            car_v_s3    <= car_v_w;
            car_rgb_s3  <= car_rgb_w;
            base_rgb_s3 <= base_rgb_s2;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 4 (posedge clk): Final Z-Order Composite Output
    // =========================================================================
    always @(posedge clk) begin
        if (reset) begin
            rgb <= 24'd0;
        end else if (ui_v_s3) begin
            rgb <= ui_rgb_s3;
        end else if (ovl_v_s3) begin
            rgb <= ovl_rgb_s3;
        end else if (ped_v_s3) begin
            rgb <= ped_rgb_s3;
        end else if (car_v_s3) begin
            rgb <= car_rgb_s3;
        end else begin
            rgb <= base_rgb_s3;
        end
    end
endmodule
`default_nettype wire
