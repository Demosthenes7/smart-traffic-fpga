`default_nettype none
// 1400x1050 @ 60 Hz (101 MHz CVT-RB) Clean-Slate Procedural Vector Renderer.
// - 6-stage pure posedge pixel_clk pipeline (PIPE_LATENCY = 6, 101 MHz timing closure)
// - VBLANK multi-cycle physics update (y = 1051..1053): 8 clk/car, 2 clk/proj, 2 clk/ped
// - 0 DSP (shift-add + sq6 LUT + 4-step mod20, zero '*' and zero '%')
// - Cached 16-entry inbox register table (zero 72:1 reads in pixel pipeline)
// - Bidirectional 6-lane intersection (2 straight + 1 left incoming per arm)
// - 72 stateful vehicles (12 incoming lanes x 6 slots) mapped 1:1 to 4 movement queues
// - 32 articulated pedestrians with pure-frontend sidewalk gathering & bidirectional crossing
// - 6-step infinite Night Mode lone-entity showcase loop (strictly <= 1 active entity)
// - Right-anchored shrinking top countdown bar (starts at far right 100%)
// - 350x1050 2-bit anti-aliased Chinese dashboard ROM (registered M10K output)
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
    wire       fast_2x              = ext[56]; // peak 0.5s demo: physics advances twice per frame

    wire night_mode = (active_plan == 2'd2) || (stage == 3'd3);

    // -------------------------------------------------------------------------
    // 350x1050 2-bit anti-aliased Chinese dashboard alpha ROM (~72 M10K)
    // Stage 0 addr reg -> Stage 1 M10K addr -> Stage 2 M10K out reg (panel_alpha_s2)
    // -------------------------------------------------------------------------
    wire panel_en = (x >= 11'd1050) && (x < 11'd1400) && (y < 11'd1050);
    wire [18:0] y19 = {8'd0, y};
    wire [18:0] y_row_a = (y19 << 8) + (y19 << 6);
    wire [18:0] y_row_b = (y19 << 5) - (y19 << 1);
    wire [18:0] panel_addr = (y_row_a + y_row_b) + {8'd0, (x - 11'd1050)};
    reg  [18:0] panel_addr_s0;
    wire [1:0]  panel_alpha_s2;

    always @(posedge clk) begin
        if (reset) panel_addr_s0 <= 19'd0;
        else       panel_addr_s0 <= panel_en ? panel_addr : 19'd0;
    end

`ifdef FPGA_SYNTHESIS
    altsyncram #(
        .operation_mode("ROM"),
        .width_a(2),
        .widthad_a(19),
        .numwords_a(367500),
        .init_file("assets/panel_1400p.mif"),
        .outdata_reg_a("CLOCK0"),
        .intended_device_family("Cyclone V"),
        .lpm_type("altsyncram")
    ) panel_rom (
        .clock0(clk), .clocken0(1'b1), .aclr0(1'b0), .rden_a(1'b1),
        .wren_a(1'b0), .data_a(2'd0),
        .address_a(panel_addr_s0),
        .q_a(panel_alpha_s2)
    );
`else
    reg [1:0] panel_mem [0:367499];
    reg [1:0] panel_sim_q1, panel_sim_q2;
    assign panel_alpha_s2 = panel_sim_q2;
    initial begin
        $readmemh("assets/panel_1400p.hex", panel_mem);
    end
    always @(posedge clk) begin
        panel_sim_q1 <= panel_mem[panel_addr_s0];
        panel_sim_q2 <= panel_sim_q1;
    end
`endif

    // -------------------------------------------------------------------------
    // Helper functions (0 DSP, 0 divider)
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

    // Exact 8-bit modulo 20 via 4-step subtraction (zero hardware divider!)
    function [4:0] mod20_u8;
        input [7:0] v;
        reg [7:0] t;
        begin
            t = v;
            if (t >= 8'd160) t = t - 8'd160;
            if (t >= 8'd80)  t = t - 8'd80;
            if (t >= 8'd40)  t = t - 8'd40;
            if (t >= 8'd20)  t = t - 8'd20;
            mod20_u8 = t[4:0];
        end
    endfunction

    // 64-entry R=160 quarter circle: theta=k*pi/126, rounded {fwd[7:0], side[7:0]}.
    // Generated by scripts/generate_arc160_lut.py; constant case, zero multipliers/DSPs.
    function [15:0] arc160_lut;
        input [5:0] k;
        begin
            case (k)
                6'd0: arc160_lut = {8'd0, 8'd0};
                6'd1: arc160_lut = {8'd4, 8'd0};
                6'd2: arc160_lut = {8'd8, 8'd0};
                6'd3: arc160_lut = {8'd12, 8'd0};
                6'd4: arc160_lut = {8'd16, 8'd1};
                6'd5: arc160_lut = {8'd20, 8'd1};
                6'd6: arc160_lut = {8'd24, 8'd2};
                6'd7: arc160_lut = {8'd28, 8'd2};
                6'd8: arc160_lut = {8'd32, 8'd3};
                6'd9: arc160_lut = {8'd36, 8'd4};
                6'd10: arc160_lut = {8'd39, 8'd5};
                6'd11: arc160_lut = {8'd43, 8'd6};
                6'd12: arc160_lut = {8'd47, 8'd7};
                6'd13: arc160_lut = {8'd51, 8'd8};
                6'd14: arc160_lut = {8'd55, 8'd10};
                6'd15: arc160_lut = {8'd58, 8'd11};
                6'd16: arc160_lut = {8'd62, 8'd13};
                6'd17: arc160_lut = {8'd66, 8'd14};
                6'd18: arc160_lut = {8'd69, 8'd16};
                6'd19: arc160_lut = {8'd73, 8'd18};
                6'd20: arc160_lut = {8'd77, 8'd19};
                6'd21: arc160_lut = {8'd80, 8'd21};
                6'd22: arc160_lut = {8'd83, 8'd23};
                6'd23: arc160_lut = {8'd87, 8'd26};
                6'd24: arc160_lut = {8'd90, 8'd28};
                6'd25: arc160_lut = {8'd93, 8'd30};
                6'd26: arc160_lut = {8'd97, 8'd32};
                6'd27: arc160_lut = {8'd100, 8'd35};
                6'd28: arc160_lut = {8'd103, 8'd37};
                6'd29: arc160_lut = {8'd106, 8'd40};
                6'd30: arc160_lut = {8'd109, 8'd43};
                6'd31: arc160_lut = {8'd112, 8'd45};
                6'd32: arc160_lut = {8'd115, 8'd48};
                6'd33: arc160_lut = {8'd117, 8'd51};
                6'd34: arc160_lut = {8'd120, 8'd54};
                6'd35: arc160_lut = {8'd123, 8'd57};
                6'd36: arc160_lut = {8'd125, 8'd60};
                6'd37: arc160_lut = {8'd128, 8'd63};
                6'd38: arc160_lut = {8'd130, 8'd67};
                6'd39: arc160_lut = {8'd132, 8'd70};
                6'd40: arc160_lut = {8'd134, 8'd73};
                6'd41: arc160_lut = {8'd137, 8'd77};
                6'd42: arc160_lut = {8'd139, 8'd80};
                6'd43: arc160_lut = {8'd141, 8'd83};
                6'd44: arc160_lut = {8'd142, 8'd87};
                6'd45: arc160_lut = {8'd144, 8'd91};
                6'd46: arc160_lut = {8'd146, 8'd94};
                6'd47: arc160_lut = {8'd147, 8'd98};
                6'd48: arc160_lut = {8'd149, 8'd102};
                6'd49: arc160_lut = {8'd150, 8'd105};
                6'd50: arc160_lut = {8'd152, 8'd109};
                6'd51: arc160_lut = {8'd153, 8'd113};
                6'd52: arc160_lut = {8'd154, 8'd117};
                6'd53: arc160_lut = {8'd155, 8'd121};
                6'd54: arc160_lut = {8'd156, 8'd124};
                6'd55: arc160_lut = {8'd157, 8'd128};
                6'd56: arc160_lut = {8'd158, 8'd132};
                6'd57: arc160_lut = {8'd158, 8'd136};
                6'd58: arc160_lut = {8'd159, 8'd140};
                6'd59: arc160_lut = {8'd159, 8'd144};
                6'd60: arc160_lut = {8'd160, 8'd148};
                6'd61: arc160_lut = {8'd160, 8'd152};
                6'd62: arc160_lut = {8'd160, 8'd156};
                6'd63: arc160_lut = {8'd160, 8'd160};
                default: arc160_lut = {8'd160, 8'd160};
            endcase
        end
    endfunction

    // Unsigned 6-bit square LUT (zero multiplier / zero DSP)
    function [11:0] sq6;
        input [5:0] v;
        begin
            case (v)
                6'd0: sq6 = 12'd0;     6'd1: sq6 = 12'd1;     6'd2: sq6 = 12'd4;     6'd3: sq6 = 12'd9;
                6'd4: sq6 = 12'd16;    6'd5: sq6 = 12'd25;    6'd6: sq6 = 12'd36;    6'd7: sq6 = 12'd49;
                6'd8: sq6 = 12'd64;    6'd9: sq6 = 12'd81;    6'd10: sq6 = 12'd100;  6'd11: sq6 = 12'd121;
                6'd12: sq6 = 12'd144;  6'd13: sq6 = 12'd169;  6'd14: sq6 = 12'd196;  6'd15: sq6 = 12'd225;
                6'd16: sq6 = 12'd256;  6'd17: sq6 = 12'd289;  6'd18: sq6 = 12'd324;  6'd19: sq6 = 12'd361;
                6'd20: sq6 = 12'd400;  6'd21: sq6 = 12'd441;  6'd22: sq6 = 12'd484;  6'd23: sq6 = 12'd529;
                6'd24: sq6 = 12'd576;  6'd25: sq6 = 12'd625;  6'd26: sq6 = 12'd676;  6'd27: sq6 = 12'd729;
                6'd28: sq6 = 12'd784;  6'd29: sq6 = 12'd841;  6'd30: sq6 = 12'd900;  6'd31: sq6 = 12'd961;
                6'd32: sq6 = 12'd1024; 6'd33: sq6 = 12'd1089; 6'd34: sq6 = 12'd1156; 6'd35: sq6 = 12'd1225;
                6'd36: sq6 = 12'd1296; 6'd37: sq6 = 12'd1369; 6'd38: sq6 = 12'd1444; 6'd39: sq6 = 12'd1521;
                6'd40: sq6 = 12'd1600; 6'd41: sq6 = 12'd1681; 6'd42: sq6 = 12'd1764; 6'd43: sq6 = 12'd1849;
                6'd44: sq6 = 12'd1936; 6'd45: sq6 = 12'd2025; 6'd46: sq6 = 12'd2116; 6'd47: sq6 = 12'd2209;
                6'd48: sq6 = 12'd2304; 6'd49: sq6 = 12'd2401; 6'd50: sq6 = 12'd2500; 6'd51: sq6 = 12'd2601;
                6'd52: sq6 = 12'd2704; 6'd53: sq6 = 12'd2809; 6'd54: sq6 = 12'd2916; 6'd55: sq6 = 12'd3025;
                6'd56: sq6 = 12'd3136; 6'd57: sq6 = 12'd3249; 6'd58: sq6 = 12'd3364; 6'd59: sq6 = 12'd3481;
                6'd60: sq6 = 12'd3600; 6'd61: sq6 = 12'd3721; 6'd62: sq6 = 12'd3844; 6'd63: sq6 = 12'd3969;
                default: sq6 = 12'd0;
            endcase
        end
    endfunction

    // -------------------------------------------------------------------------
    // Precomputed per-frame BCD values & right-anchored bar width (0..1000)
    // -------------------------------------------------------------------------
    reg [9:0]  bar_fill_w;
    reg [16:0] div_rem;
    reg [9:0]  div_quot;
    reg [5:0]  div_den;
    reg [7:0]  cd_bcd, ped_cd_bcd, qew_str_bcd, qew_lft_bcd, qns_str_bcd, qns_lft_bcd;
    reg [11:0] qew_bcd, qns_bcd;

    // -------------------------------------------------------------------------
    // Stateful 72-vehicle (12 lanes x 6 slots) + 32-pedestrian + Night Loop
    // Updated sequentially during VBLANK scanlines y = 1051..1053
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

    // Cached 16-entry inbox table (zero 72:1 lookup in pixel pipeline!)
    reg [4:0]  inbox_cnt;
    reg        inbox_v    [0:15];
    reg signed [11:0] inbox_sx   [0:15];
    reg signed [11:0] inbox_sy   [0:15];
    reg [2:0]  inbox_rot  [0:15];
    reg        inbox_brk  [0:15];
    reg [3:0]  inbox_lane [0:15];
    reg [2:0]  inbox_slot [0:15];

    // 32 pedestrians: 4 crosswalks (0=N, 1=S, 2=W, 3=E) x 2 ends x 4 slots
    reg [1:0]  ped_state [0:31]; // 0=IDLE 1=APPROACH 2=WAIT 3=CROSS
    reg signed [10:0] ped_prog [0:31]; // signed progress: -64..0 approach, 0..372 cross+exit
    reg [10:0] ped_sx    [0:31];
    reg [10:0] ped_sy    [0:31];
    reg [7:0]  ped_spawn_tmr;

    // 6-step Night Mode Lone-Entity Showcase Loop (strictly <= 1 active entity on map!)
    reg        night_active;
    reg [2:0]  night_step;   // 0=E_str, 1=S_lft, 2=N_ped, 3=W_str, 4=N_str, 5=E_ped
    reg [7:0]  night_pause;  // 90-frame quiet pause between entities
    reg signed [11:0] night_d;
    reg        night_is_ped;
    reg signed [11:0] night_sx, night_sy;
    reg [2:0]  night_rot;
    reg        day_clear_now;

    // -------------------------------------------------------------------------
    // Multi-cycle VBLANK Car Physics Registers (y == 1051, x = 16..591, 8 clk/car)
    // -------------------------------------------------------------------------
    reg [6:0]  u_idx_r, u_base_r, scan_idx_r;
    reg [3:0]  u_lane_r;
    reg [2:0]  u_slot_r, scan_slot_r;
    reg        cur_act_r;
    reg signed [11:0] cur_d_r;
    reg [5:0]  u_q_r;
    reg [1:0]  u_rank_r, u_mvt_r;
    reg        u_green_r, u_is_left_r, u_manual_here_r;
    reg signed [11:0] u_spawn_r;
    reg [2:0]  u_target_r;
    reg [2:0]  acc_wait_cnt, acc_rear_slot;
    reg signed [11:0] acc_ahead_d, acc_min_d, acc_rear_d;
    // A backend arrival is already a queued vehicle. Place a new left-turn
    // actor at the actual queue tail, rather than upstream of a half-second
    // departure token. Existing admitted actors retain their own progress.
    wire signed [11:0] left_queue_spawn_d = (acc_wait_cnt != 0) ?
        (acc_rear_d - 12'sd46) : 12'sd0;
    wire signed [11:0] spawn_commit_d = u_is_left_r ? left_queue_spawn_d : u_spawn_r;


    // Lightweight combinational lane metadata decode from registered u_lane_r (used at sub==0)
    reg [5:0]  u_q_w;
    reg [1:0]  u_rank_w, u_mvt_w;
    reg        u_green_w, u_is_left_w, u_manual_here_w;
    reg signed [11:0] u_spawn_w;

    always @* begin
        u_is_left_w = (u_lane_r == 4'd0 || u_lane_r == 4'd3 || u_lane_r == 4'd6 || u_lane_r == 4'd9);
        case (u_lane_r)
            4'd0:  begin u_q_w = q_ew_lft; u_rank_w = 2'd0; u_green_w = veh_green[1]; u_mvt_w = 2'd1; end
            4'd1:  begin u_q_w = q_ew_str; u_rank_w = 2'd0; u_green_w = veh_green[0]; u_mvt_w = 2'd0; end
            4'd2:  begin u_q_w = q_ew_str; u_rank_w = 2'd2; u_green_w = veh_green[0]; u_mvt_w = 2'd0; end
            4'd3:  begin u_q_w = q_ew_lft; u_rank_w = 2'd1; u_green_w = veh_green[1]; u_mvt_w = 2'd1; end
            4'd4:  begin u_q_w = q_ew_str; u_rank_w = 2'd1; u_green_w = veh_green[0]; u_mvt_w = 2'd0; end
            4'd5:  begin u_q_w = q_ew_str; u_rank_w = 2'd3; u_green_w = veh_green[0]; u_mvt_w = 2'd0; end
            4'd6:  begin u_q_w = q_ns_lft; u_rank_w = 2'd0; u_green_w = veh_green[3]; u_mvt_w = 2'd3; end
            4'd7:  begin u_q_w = q_ns_str; u_rank_w = 2'd0; u_green_w = veh_green[2]; u_mvt_w = 2'd2; end
            4'd8:  begin u_q_w = q_ns_str; u_rank_w = 2'd2; u_green_w = veh_green[2]; u_mvt_w = 2'd2; end
            4'd9:  begin u_q_w = q_ns_lft; u_rank_w = 2'd1; u_green_w = veh_green[3]; u_mvt_w = 2'd3; end
            4'd10: begin u_q_w = q_ns_str; u_rank_w = 2'd1; u_green_w = veh_green[2]; u_mvt_w = 2'd2; end
            default: begin u_q_w = q_ns_str; u_rank_w = 2'd3; u_green_w = veh_green[2]; u_mvt_w = 2'd2; end
        endcase
        u_spawn_w = (u_lane_r < 4'd6) ? -12'sd332 : -12'sd318;
        u_manual_here_w = 1'b0;
        if (stage != 3'd3) begin
            if (manual_pending[0]) begin
                if (manual_is_left_lat[0]) begin
                    if ((manual_ew_lft_rr == 1'b0 && u_lane_r == 4'd0) ||
                        (manual_ew_lft_rr == 1'b1 && u_lane_r == 4'd3)) u_manual_here_w = 1'b1;
                end else begin
                    if ((manual_ew_str_rr == 2'd0 && u_lane_r == 4'd1) ||
                        (manual_ew_str_rr == 2'd1 && u_lane_r == 4'd4) ||
                        (manual_ew_str_rr == 2'd2 && u_lane_r == 4'd2) ||
                        (manual_ew_str_rr == 2'd3 && u_lane_r == 4'd5)) u_manual_here_w = 1'b1;
                end
            end
            if (manual_pending[1]) begin
                if (manual_is_left_lat[1]) begin
                    if ((manual_ns_lft_rr == 1'b0 && u_lane_r == 4'd6) ||
                        (manual_ns_lft_rr == 1'b1 && u_lane_r == 4'd9)) u_manual_here_w = 1'b1;
                end else begin
                    if ((manual_ns_str_rr == 2'd0 && u_lane_r == 4'd7) ||
                        (manual_ns_str_rr == 2'd1 && u_lane_r == 4'd10) ||
                        (manual_ns_str_rr == 2'd2 && u_lane_r == 4'd8) ||
                        (manual_ns_str_rr == 2'd3 && u_lane_r == 4'd11)) u_manual_here_w = 1'b1;
                end
            end
        end
    end

    // Target count from registered u_q_r, u_rank_r, u_is_left_r (latched at sub==1)
    reg [5:0] u_qminus_w;
    reg [2:0] u_target_w;
    always @* begin
        u_qminus_w = 6'd0;
        if (stage == 3'd3) begin
            u_target_w = 3'd0;
        end else if (u_q_r > {4'd0, u_rank_r}) begin
            u_qminus_w = u_q_r - 6'd1 - {4'd0, u_rank_r};
            if (u_is_left_r) begin
                if (u_qminus_w >= 6'd10) u_target_w = 3'd6;
                else u_target_w = {1'b0, u_qminus_w[3:1]} + 3'd1;
            end else begin
                if (u_qminus_w >= 6'd20) u_target_w = 3'd6;
                else u_target_w = {1'b0, u_qminus_w[4:2]} + 3'd1;
            end
        end else begin
            u_target_w = 3'd0;
        end
    end

    // Commit-beat combinational evaluation from pure registered accumulators (used at sub==7)
    reg        u_is_dep_lane, u_release_now;
    reg signed [11:0] u_max_d, u_next_d;
    always @* begin
        case (u_mvt_r)
            2'd0: u_is_dep_lane = (acc_wait_cnt > u_target_r) || (u_rank_r == dep_rr_ew_str);
            2'd1: u_is_dep_lane = (acc_wait_cnt > u_target_r) || (u_rank_r[0] == dep_rr_ew_lft);
            2'd2: u_is_dep_lane = (acc_wait_cnt > u_target_r) || (u_rank_r == dep_rr_ns_str);
            default: u_is_dep_lane = (acc_wait_cnt > u_target_r) || (u_rank_r[0] == dep_rr_ns_lft);
        endcase
        // Strict crossing invariant: credit is consumed only for a real d <= 0 -> d > 0 crossing.
        // 1x: d in [-3..0], ahead > 50; 2x: d in [-7..0], ahead > 54.
        // Thus next d <= step < ahead - 46; the spacing clamp cannot swallow a grant.
        u_release_now = u_green_r && (stage != 3'd3) && (dep_credit[u_mvt_r] != 3'd0) && !dep_granted[u_mvt_r] &&
                        u_is_dep_lane && (cur_d_r <= 12'sd0) &&
                        (cur_d_r > (fast_2x ? -12'sd8 : -12'sd4)) &&
                        (acc_ahead_d > (fast_2x ? 12'sd54 : 12'sd50));

        u_max_d = acc_ahead_d - 12'sd46;
        if (cur_d_r <= 12'sd0 && !u_release_now) begin
            if (u_max_d > 12'sd0) u_max_d = 12'sd0;
        end
        u_next_d = cur_d_r + (fast_2x ? 12'sd8 : 12'sd4);
    end

    // -------------------------------------------------------------------------
    // 2-Cycle Projection LUT (registered inputs p_d_r & p_lane_lat -> < 3.5 ns)
    // Shared by daytime cars (y == 1052, x = 1..144) & night showcase (y == 1053, x = 64..65)
    // -------------------------------------------------------------------------
    reg [6:0]  p_idx_r, p_idx_lat;
    reg [3:0]  p_lane_r, p_lane_lat;
    reg [2:0]  p_slot_r, p_slot_lat;
    reg        p_act_r, p_brk_r;
    reg signed [11:0] p_d_r;
    reg signed [11:0] p_sx_reg, p_sy_reg;
    reg [2:0]  p_rot_reg;
    reg        p_inbox_reg;

    reg signed [11:0] p_dx, p_dy, p_after;
    reg [7:0]  p_u;
    reg [15:0] p_arc;
    reg signed [11:0] p_fwd, p_side;
    reg [2:0]  p_rot;
    reg        p_inbox;

    always @* begin
        p_dx = 12'sd0; p_dy = 12'sd0; p_rot = 3'd0;
        p_u = 8'd0; p_arc = 16'd0; p_fwd = 12'sd0; p_side = 12'sd0; p_after = 12'sd0;

        case (p_lane_lat)
            4'd1:  begin p_dx = -12'sd218 + p_d_r; p_dy =  12'sd69;          p_rot = 3'd0; end
            4'd2:  begin p_dx = -12'sd218 + p_d_r; p_dy =  12'sd111;         p_rot = 3'd0; end
            4'd4:  begin p_dx =  12'sd218 - p_d_r; p_dy = -12'sd69;          p_rot = 3'd1; end
            4'd5:  begin p_dx =  12'sd218 - p_d_r; p_dy = -12'sd111;         p_rot = 3'd1; end
            4'd7:  begin p_dx = -12'sd69;          p_dy = -12'sd218 + p_d_r; p_rot = 3'd2; end
            4'd8:  begin p_dx = -12'sd111;         p_dy = -12'sd218 + p_d_r; p_rot = 3'd2; end
            4'd10: begin p_dx =  12'sd69;          p_dy =  12'sd218 - p_d_r; p_rot = 3'd3; end
            4'd11: begin p_dx =  12'sd111;         p_dy =  12'sd218 - p_d_r; p_rot = 3'd3; end
            default: begin
                // Approach joins the R=160 arc at (-133,27), rotated per arm.
                if (p_d_r <= 12'sd85) begin
                    case (p_lane_lat)
                        4'd0: begin p_dx = -12'sd218 + p_d_r; p_dy =  12'sd27;          p_rot = 3'd0; end
                        4'd3: begin p_dx =  12'sd218 - p_d_r; p_dy = -12'sd27;          p_rot = 3'd1; end
                        4'd6: begin p_dx = -12'sd27;          p_dy = -12'sd218 + p_d_r; p_rot = 3'd2; end
                        default: begin p_dx = 12'sd27;        p_dy =  12'sd218 - p_d_r; p_rot = 3'd3; end
                    endcase
                end else if (p_d_r <= 12'sd336) begin
                    // u=1..251 selects k=0..62; the exit uses the exact (160,160) tangent endpoint.
                    p_u    = p_d_r - 12'sd85;
                    p_arc  = arc160_lut(p_u[7:2]);
                    p_fwd  = {4'd0, p_arc[15:8]};
                    p_side = {4'd0, p_arc[7:0]};
                    case (p_lane_lat)
                        4'd0: begin
                            p_dx  = -12'sd133 + p_fwd;
                            p_dy  =  12'sd27 - p_side;
                            p_rot = (p_u < 8'd63) ? 3'd0 : (p_u < 8'd189) ? 3'd4 : 3'd3;
                        end
                        4'd3: begin
                            p_dx  =  12'sd133 - p_fwd;
                            p_dy  = -12'sd27 + p_side;
                            p_rot = (p_u < 8'd63) ? 3'd1 : (p_u < 8'd189) ? 3'd5 : 3'd2;
                        end
                        4'd6: begin
                            p_dx  = -12'sd27 + p_side;
                            p_dy  = -12'sd133 + p_fwd;
                            p_rot = (p_u < 8'd63) ? 3'd2 : (p_u < 8'd189) ? 3'd6 : 3'd0;
                        end
                        default: begin
                            p_dx  =  12'sd27 - p_side;
                            p_dy  =  12'sd133 - p_fwd;
                            p_rot = (p_u < 8'd63) ? 3'd3 : (p_u < 8'd189) ? 3'd7 : 3'd1;
                        end
                    endcase
                end else begin
                    p_after = p_d_r - 12'sd336;
                    case (p_lane_lat)
                        4'd0: begin p_dx =  12'sd27;            p_dy = -12'sd133 - p_after; p_rot = 3'd3; end
                        4'd3: begin p_dx = -12'sd27;            p_dy =  12'sd133 + p_after; p_rot = 3'd2; end
                        4'd6: begin p_dx =  12'sd133 + p_after; p_dy =  12'sd27;            p_rot = 3'd0; end
                        default: begin p_dx = -12'sd133 - p_after; p_dy = -12'sd27;         p_rot = 3'd1; end
                    endcase
                end
            end
        endcase
        p_inbox = (p_dx >= -12'sd200 && p_dx <= 12'sd200 && p_dy >= -12'sd200 && p_dy <= 12'sd200);
    end

    // 2-cycle Pedestrian update registers (y == 1053, x = 0..63)
    reg [4:0]  ped_idx_lat;
    reg signed [10:0] ped_prog_lat;

    // -------------------------------------------------------------------------
    // Sequential VBLANK Physics Update (runs once per frame at y = 1051..1053)
    // -------------------------------------------------------------------------
    integer k_init;
    reg [4:0]  pi_u;
    reg [1:0]  pcw, psl;
    reg        pside, paxis, pgo, pflt, pwait_req;
    reg signed [10:0] p_prog_n, p_dx_n, p_dy_n, p_stagger_x, p_stagger_y;
    reg signed [11:0] scan_d_v;
    reg        scan_act_v;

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
            u_idx_r           <= 7'd0;
            u_base_r          <= 7'd0;
            scan_idx_r        <= 7'd0;
            u_lane_r          <= 4'd0;
            u_slot_r          <= 3'd0;
            scan_slot_r       <= 3'd0;
            cur_act_r         <= 1'b0;
            cur_d_r           <= 12'sd0;
            u_q_r             <= 6'd0;
            u_rank_r          <= 2'd0;
            u_mvt_r           <= 2'd0;
            u_green_r         <= 1'b0;
            u_is_left_r       <= 1'b0;
            u_manual_here_r   <= 1'b0;
            u_spawn_r         <= -12'sd332;
            u_target_r        <= 3'd0;
            acc_wait_cnt      <= 3'd0;
            acc_rear_slot     <= 3'd0;
            acc_ahead_d       <= 12'sd1200;
            acc_min_d         <= 12'sd1200;
            acc_rear_d        <= 12'sd1200;
            p_idx_r           <= 7'd0;
            p_idx_lat         <= 7'd0;
            p_lane_r          <= 4'd0;
            p_lane_lat        <= 4'd0;
            p_slot_r          <= 3'd0;
            p_slot_lat        <= 3'd0;
            p_act_r           <= 1'b0;
            p_brk_r           <= 1'b0;
            p_d_r             <= 12'sd0;
            p_sx_reg          <= 12'sd0;
            p_sy_reg          <= 12'sd0;
            p_rot_reg         <= 3'd0;
            p_inbox_reg       <= 1'b0;
            ped_idx_lat       <= 5'd0;
            ped_prog_lat      <= 11'sd0;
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
                inbox_v[k_init]    <= 1'b0;
                inbox_sx[k_init]   <= 12'sd0;
                inbox_sy[k_init]   <= 12'sd0;
                inbox_rot[k_init]  <= 3'd0;
                inbox_brk[k_init]  <= 1'b0;
                inbox_lane[k_init] <= 4'd0;
                inbox_slot[k_init] <= 3'd0;
            end
            for (k_init = 0; k_init < 32; k_init = k_init + 1) begin
                ped_state[k_init] <= 2'd0;
                ped_prog[k_init]  <= 11'sd0;
                ped_sx[k_init]    <= 11'd0;
                ped_sy[k_init]    <= 11'd0;
            end
        end else if (y == 11'd1051) begin
            // -----------------------------------------------------------------
            // 1. Per-frame edges, 1-per-cycle BCDs, 10-step bar divider (x = 0..15)
            // -----------------------------------------------------------------
            if (x == 11'd0) begin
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

                // Setup 10-step restoring divider: 1000 * countdown / phase_total
                div_den       <= (phase_total == 6'd0) ? 6'd1 : phase_total;
                div_rem       <= ({11'd0, countdown} << 10) - ({11'd0, countdown} << 4) - ({11'd0, countdown} << 3);
                div_quot      <= 10'd0;
                cd_bcd        <= bin6_to_bcd(countdown);
                day_clear_now <= 1'b1;
            end else if (x >= 11'd1 && x <= 11'd10) begin
                case (x[3:0])
                    4'd1:  begin
                        ped_cd_bcd <= bin6_to_bcd(ped_countdown);
                        if (div_rem >= {1'b0, div_den, 9'd0}) begin div_rem <= div_rem - {1'b0, div_den, 9'd0}; div_quot[9] <= 1'b1; end
                    end
                    4'd2:  begin
                        qew_str_bcd <= bin6_to_bcd(q_ew_str);
                        if (div_rem >= {2'b0, div_den, 8'd0}) begin div_rem <= div_rem - {2'b0, div_den, 8'd0}; div_quot[8] <= 1'b1; end
                    end
                    4'd3:  begin
                        qew_lft_bcd <= bin6_to_bcd(q_ew_lft);
                        if (div_rem >= {3'b0, div_den, 7'd0}) begin div_rem <= div_rem - {3'b0, div_den, 7'd0}; div_quot[7] <= 1'b1; end
                    end
                    4'd4:  begin
                        qns_str_bcd <= bin6_to_bcd(q_ns_str);
                        if (div_rem >= {4'b0, div_den, 6'd0}) begin div_rem <= div_rem - {4'b0, div_den, 6'd0}; div_quot[6] <= 1'b1; end
                    end
                    4'd5:  begin
                        qns_lft_bcd <= bin6_to_bcd(q_ns_lft);
                        if (div_rem >= {5'b0, div_den, 5'd0}) begin div_rem <= div_rem - {5'b0, div_den, 5'd0}; div_quot[5] <= 1'b1; end
                    end
                    4'd6:  begin
                        qew_bcd <= bin8_to_bcd(queue_ew);
                        if (div_rem >= {6'b0, div_den, 4'd0}) begin div_rem <= div_rem - {6'b0, div_den, 4'd0}; div_quot[4] <= 1'b1; end
                    end
                    4'd7:  begin
                        qns_bcd <= bin8_to_bcd(queue_ns);
                        if (div_rem >= {7'b0, div_den, 3'd0}) begin div_rem <= div_rem - {7'b0, div_den, 3'd0}; div_quot[3] <= 1'b1; end
                    end
                    4'd8:  if (div_rem >= {8'b0, div_den, 2'd0}) begin div_rem <= div_rem - {8'b0, div_den, 2'd0}; div_quot[2] <= 1'b1; end
                    4'd9:  if (div_rem >= {9'b0, div_den, 1'd0}) begin div_rem <= div_rem - {9'b0, div_den, 1'd0}; div_quot[1] <= 1'b1; end
                    default: if (div_rem >= {10'b0, div_den})    begin div_rem <= div_rem - {10'b0, div_den};       div_quot[0] <= 1'b1; end
                endcase
            end else if (x == 11'd11) begin
                if (div_quot > 10'd1000) bar_fill_w <= 10'd1000;
                else if (countdown >= div_den) bar_fill_w <= 10'd1000;
                else bar_fill_w <= div_quot;
            end else if (x == 11'd15) begin
                u_idx_r  <= 7'd0;
                u_lane_r <= 4'd0;
                u_slot_r <= 3'd0;
                u_base_r <= 7'd0;
            end
            // -----------------------------------------------------------------
            // 2. Multi-cycle 72-vehicle physics update (x = 16..591, 8 clk/car)
            //    sub = x[2:0]: 0=fetch, 1..6=scan 1 slot/clk, 7=commit & advance
            // -----------------------------------------------------------------
            else if (x >= 11'd16 && x < 11'd592) begin
                if (x[2:0] == 3'd0) begin
                    cur_act_r       <= car_active[u_idx_r];
                    cur_d_r         <= car_d[u_idx_r];
                    u_q_r           <= u_q_w;
                    u_rank_r        <= u_rank_w;
                    u_mvt_r         <= u_mvt_w;
                    u_green_r       <= u_green_w;
                    u_is_left_r     <= u_is_left_w;
                    u_manual_here_r <= u_manual_here_w;
                    u_spawn_r       <= u_spawn_w;
                    acc_wait_cnt    <= 3'd0;
                    acc_ahead_d     <= 12'sd1200;
                    acc_min_d       <= 12'sd1200;
                    acc_rear_d      <= 12'sd1200;
                    acc_rear_slot   <= 3'd0;
                    scan_idx_r      <= u_base_r;
                    scan_slot_r     <= 3'd0;
                end else if (x[2:0] <= 3'd6) begin
                    if (x[2:0] == 3'd1)
                        u_target_r <= u_target_w;
                    scan_act_v = car_active[scan_idx_r];
                    scan_d_v   = car_d[scan_idx_r];
                    if (scan_act_v) begin
                        if (scan_d_v <= 12'sd0) begin
                            acc_wait_cnt <= acc_wait_cnt + 3'd1;
                            if (scan_d_v < acc_rear_d) begin
                                acc_rear_d    <= scan_d_v;
                                acc_rear_slot <= scan_slot_r;
                            end
                        end
                        if (scan_d_v < acc_min_d)
                            acc_min_d <= scan_d_v;
                        if (scan_slot_r != u_slot_r) begin
                            if ((scan_d_v > cur_d_r) ||
                                (scan_d_v == cur_d_r && scan_slot_r < u_slot_r)) begin
                                if (scan_d_v < acc_ahead_d)
                                    acc_ahead_d <= scan_d_v;
                            end
                        end
                    end
                    scan_idx_r  <= scan_idx_r + 7'd1;
                    scan_slot_r <= scan_slot_r + 3'd1;
                end else begin
                    // sub == 7: commit vehicle u_idx_r from pure registered state
                    if (!seeded) begin
                        if (u_slot_r < u_target_r) begin
                            car_active[u_idx_r] <= 1'b1;
                            if (u_green_r && u_slot_r == 3'd0) begin
                                car_d[u_idx_r]     <= u_is_left_r ? 12'sd210 : 12'sd170;
                                car_brake[u_idx_r] <= 1'b0;
                            end else begin
                                case (u_slot_r)
                                    3'd0: car_d[u_idx_r] <= 12'sd0;
                                    3'd1: car_d[u_idx_r] <= -12'sd46;
                                    3'd2: car_d[u_idx_r] <= -12'sd92;
                                    3'd3: car_d[u_idx_r] <= -12'sd138;
                                    3'd4: car_d[u_idx_r] <= -12'sd184;
                                    default: car_d[u_idx_r] <= -12'sd230;
                                endcase
                                car_brake[u_idx_r] <= !u_green_r;
                            end
                        end else begin
                            car_active[u_idx_r] <= 1'b0;
                            car_brake[u_idx_r]  <= 1'b0;
                            car_d[u_idx_r]      <= 12'sd0;
                        end
                    end else begin
                        if (cur_act_r) begin
                            if (stage == 3'd3 && cur_d_r <= 12'sd0) begin
                                car_active[u_idx_r] <= 1'b0;
                                car_brake[u_idx_r]  <= 1'b0;
                            end else if (cur_d_r <= 12'sd0 && !u_green_r &&
                                         (acc_wait_cnt > u_target_r) && (u_slot_r == acc_rear_slot)) begin
                                car_active[u_idx_r] <= 1'b0;
                                car_brake[u_idx_r]  <= 1'b0;
                            end else if (u_next_d >= 12'sd760) begin
                                car_active[u_idx_r] <= 1'b0;
                                car_brake[u_idx_r]  <= 1'b0;
                            end else if (u_next_d >= u_max_d) begin
                                car_d[u_idx_r]     <= u_max_d;
                                car_brake[u_idx_r] <= !u_green_r;
                            end else begin
                                car_d[u_idx_r]     <= u_next_d;
                                car_brake[u_idx_r] <= 1'b0;
                                if (u_release_now) begin
                                    dep_credit[u_mvt_r]  <= dep_credit[u_mvt_r] - 3'd1;
                                    dep_granted[u_mvt_r] <= 1'b1;
                                    case (u_mvt_r)
                                        2'd0: dep_rr_ew_str <= dep_rr_ew_str + 2'd1;
                                        2'd1: dep_rr_ew_lft <= ~dep_rr_ew_lft;
                                        2'd2: dep_rr_ns_str <= dep_rr_ns_str + 2'd1;
                                        default: dep_rr_ns_lft <= ~dep_rr_ns_lft;
                                    endcase
                                end
                            end
                            if (cur_d_r > 12'sd0 && u_next_d < 12'sd760)
                                day_clear_now <= 1'b0;
                        end else begin
                            if ((u_manual_here_r || (acc_wait_cnt < u_target_r)) &&
                                (u_is_left_r ? (acc_min_d >= (spawn_commit_d + 12'sd46)) :
                                               (acc_min_d > (u_spawn_r + 12'sd48)))) begin
                                car_active[u_idx_r] <= 1'b1;
                                car_d[u_idx_r]      <= spawn_commit_d;
                                car_brake[u_idx_r]  <= 1'b0;
                                if (u_manual_here_r) begin
                                    if (u_lane_r < 4'd6) begin
                                        manual_pending[0] <= 1'b0;
                                        if (u_is_left_r) manual_ew_lft_rr <= ~manual_ew_lft_rr;
                                        else             manual_ew_str_rr <= manual_ew_str_rr + 2'd1;
                                    end else begin
                                        manual_pending[1] <= 1'b0;
                                        if (u_is_left_r) manual_ns_lft_rr <= ~manual_ns_lft_rr;
                                        else             manual_ns_str_rr <= manual_ns_str_rr + 2'd1;
                                    end
                                end
                            end
                        end
                    end

                    // Advance running vehicle/lane/slot counters
                    u_idx_r <= u_idx_r + 7'd1;
                    if (u_slot_r == 3'd5) begin
                        u_slot_r <= 3'd0;
                        u_lane_r <= u_lane_r + 4'd1;
                        u_base_r <= u_base_r + 7'd6;
                    end else begin
                        u_slot_r <= u_slot_r + 3'd1;
                    end
                end
            end else if (x == 11'd592) begin
                if (dep_credit[0] != 3'd0 && !dep_granted[0]) dep_rr_ew_str <= dep_rr_ew_str + 2'd1;
                if (dep_credit[1] != 3'd0 && !dep_granted[1]) dep_rr_ew_lft <= ~dep_rr_ew_lft;
                if (dep_credit[2] != 3'd0 && !dep_granted[2]) dep_rr_ns_str <= dep_rr_ns_str + 2'd1;
                if (dep_credit[3] != 3'd0 && !dep_granted[3]) dep_rr_ns_lft <= ~dep_rr_ns_lft;
            end
        end else if (y == 11'd1052) begin
            // -----------------------------------------------------------------
            // 3. Project 72 cars (4 clk/car, x = 4..291) & build cached 16-entry inbox table
            //    Decouples arc160_lut/projection from 72-car/16-inbox fanout.
            // -----------------------------------------------------------------
            if (x == 11'd0) begin
                inbox_cnt <= 5'd0;
                for (k_init = 0; k_init < 16; k_init = k_init + 1)
                    inbox_v[k_init] <= 1'b0;
                p_idx_r  <= 7'd0;
                p_lane_r <= 4'd0;
                p_slot_r <= 3'd0;
            end else if (x >= 11'd4 && x <= 11'd291) begin
                if (x[1:0] == 2'd0) begin
                    // Cycle 0: latch vehicle state for registered projection LUT
                    p_act_r    <= car_active[p_idx_r];
                    p_d_r      <= car_d[p_idx_r];
                    p_brk_r    <= car_brake[p_idx_r];
                    p_idx_lat  <= p_idx_r;
                    p_lane_lat <= p_lane_r;
                    p_slot_lat <= p_slot_r;
                    p_idx_r    <= p_idx_r + 7'd1;
                    if (p_slot_r == 3'd5) begin
                        p_slot_r <= 3'd0;
                        p_lane_r <= p_lane_r + 4'd1;
                    end else begin
                        p_slot_r <= p_slot_r + 3'd1;
                    end
                end else if (x[1:0] == 2'd1) begin
                    // Cycle 1: register projection outputs (fanout=1, isolates arc160_lut!)
                    p_sx_reg    <= 12'sd525 + p_dx;
                    p_sy_reg    <= 12'sd539 + p_dy;
                    p_rot_reg   <= p_rot;
                    p_inbox_reg <= p_inbox;
                end else if (x[1:0] == 2'd2) begin
                    // Cycle 2: pure register-to-register commit to car_* and cached inbox_*
                    car_sx[p_idx_lat]     <= p_sx_reg;
                    car_sy[p_idx_lat]     <= p_sy_reg;
                    car_rot[p_idx_lat]    <= p_rot_reg;
                    car_in_box[p_idx_lat] <= p_act_r && p_inbox_reg;
                    if (p_act_r && p_inbox_reg && inbox_cnt < 5'd16) begin
                        inbox_v[inbox_cnt[3:0]]    <= 1'b1;
                        inbox_sx[inbox_cnt[3:0]]   <= p_sx_reg;
                        inbox_sy[inbox_cnt[3:0]]   <= p_sy_reg;
                        inbox_rot[inbox_cnt[3:0]]  <= p_rot_reg;
                        inbox_brk[inbox_cnt[3:0]]  <= p_brk_r;
                        inbox_lane[inbox_cnt[3:0]] <= p_lane_lat;
                        inbox_slot[inbox_cnt[3:0]] <= p_slot_lat;
                        inbox_cnt                  <= inbox_cnt + 5'd1;
                    end
                end
            end
        end else if (y == 11'd1053) begin
            // -----------------------------------------------------------------
            // 4. Update 32 pedestrians (2 clk/ped, x = 0..63) + Night loop (x = 64..66)
            // -----------------------------------------------------------------
            if (x < 11'd64) begin
                if (x[0] == 1'b0) begin
                    // Cycle 0: update ped_state & ped_prog
                    pi_u      = x[5:1];
                    pcw       = pi_u[4:3];
                    pside     = pi_u[2];
                    psl       = pi_u[1:0];
                    paxis     = pcw[1];
                    pgo       = ped_green[paxis];
                    pflt      = ped_flash[paxis];
                    pwait_req = pending_ped[paxis];
                    p_prog_n  = ped_prog[pi_u];

                    if (!seeded) begin
                        if (stage == 3'd3) begin
                            ped_state[pi_u] <= 2'd0;
                            p_prog_n = 11'sd0;
                        end else if (pgo) begin
                            ped_state[pi_u] <= 2'd3;
                            p_prog_n = 11'sd35 + ({9'd0, psl} << 5) + ({10'd0, pside} << 4);
                        end else if (psl < (pwait_req ? 2'd3 : 2'd2)) begin
                            ped_state[pi_u] <= 2'd2;
                            p_prog_n = 11'sd0;
                        end else begin
                            ped_state[pi_u] <= 2'd0;
                            p_prog_n = -11'sd64;
                        end
                    end else if (stage == 3'd3) begin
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
                            2'd0: begin
                                if (!pgo) begin
                                    if ((pwait_req && ped_spawn_tmr[4:0] == pi_u) ||
                                        (!pwait_req && ped_spawn_tmr == {pi_u, 3'b000})) begin
                                        ped_state[pi_u] <= 2'd1;
                                        p_prog_n = -11'sd64;
                                    end
                                end
                            end
                            2'd1: begin
                                if (ped_prog[pi_u] < 11'sd0)
                                    p_prog_n = ped_prog[pi_u] + (fast_2x ? 11'sd2 : 11'sd1);
                                else begin
                                    ped_state[pi_u] <= 2'd2;
                                    p_prog_n = 11'sd0;
                                end
                            end
                            2'd2: begin
                                p_prog_n = 11'sd0;
                                if (pgo && !pflt && (frame_cnt[3:2] == psl)) begin
                                    ped_state[pi_u] <= 2'd3;
                                    p_prog_n = fast_2x ? 11'sd4 : 11'sd2;
                                end
                            end
                            default: begin
                                if (ped_prog[pi_u] < (pcw < 2'd2 ? 11'sd372 : 11'sd324))
                                    p_prog_n = ped_prog[pi_u] + ((pflt || !pgo) ?
                                        (fast_2x ? 11'sd6 : 11'sd3) : (fast_2x ? 11'sd4 : 11'sd2));
                                else begin
                                    ped_state[pi_u] <= 2'd0;
                                    p_prog_n = -11'sd64;
                                end
                            end
                        endcase
                    end
                    ped_prog[pi_u] <= p_prog_n;
                    ped_idx_lat    <= pi_u;
                    ped_prog_lat   <= p_prog_n;
                end else begin
                    // Cycle 1: compute ped screen coords from registered ped_idx_lat & ped_prog_lat
                    pcw         = ped_idx_lat[4:3];
                    pside       = ped_idx_lat[2];
                    psl         = ped_idx_lat[1:0];
                    p_stagger_x = psl[0] ? 11'sd18 : 11'sd0;
                    p_stagger_y = psl[1] ? 11'sd9  : -11'sd9;
                    case (pcw)
                        2'd0: begin
                            p_dx_n = pside ? (11'sd172 - ped_prog_lat + p_stagger_x)
                                           : (-11'sd172 + ped_prog_lat - p_stagger_x);
                            p_dy_n = -11'sd156 + p_stagger_y;
                        end
                        2'd1: begin
                            p_dx_n = pside ? (-11'sd172 + ped_prog_lat - p_stagger_x)
                                           : (11'sd172 - ped_prog_lat + p_stagger_x);
                            p_dy_n = 11'sd156 + p_stagger_y;
                        end
                        2'd2: begin
                            p_dx_n = -11'sd156 + p_stagger_y;
                            p_dy_n = pside ? (11'sd144 - ped_prog_lat + p_stagger_x)
                                           : (-11'sd144 + ped_prog_lat - p_stagger_x);
                        end
                        default: begin
                            p_dx_n = 11'sd156 + p_stagger_y;
                            p_dy_n = pside ? (-11'sd144 + ped_prog_lat - p_stagger_x)
                                           : (11'sd144 - ped_prog_lat + p_stagger_x);
                        end
                    endcase
                    ped_sx[ped_idx_lat] <= 11'd525 + p_dx_n;
                    ped_sy[ped_idx_lat] <= 11'd539 + p_dy_n;
                end
            end else if (x == 11'd64) begin
                // Night showcase Cycle 0: load shared projection registers
                p_d_r <= night_d;
                case (night_step)
                    3'd0: p_lane_lat <= 4'd1;
                    3'd1: p_lane_lat <= 4'd6;
                    3'd3: p_lane_lat <= 4'd4;
                    default: p_lane_lat <= 4'd10;
                endcase
            end else if (x == 11'd65) begin
                // Night showcase Cycle 1: register projection outputs
                p_sx_reg  <= 12'sd525 + p_dx;
                p_sy_reg  <= 12'sd539 + p_dy;
                p_rot_reg <= p_rot;
            end else if (x == 11'd66) begin
                // Night showcase Cycle 2: update state machine & commit registered coords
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
                                night_sx  <= p_sx_reg;
                                night_sy  <= p_sy_reg;
                                night_rot <= p_rot_reg;
                            end else begin
                                night_active <= 1'b0;
                                night_pause  <= 8'd90;
                                night_step   <= (night_step == 3'd5) ? 3'd0 : (night_step + 3'd1);
                            end
                        end
                    end
                end else begin
                    night_active <= 1'b0;
                    night_pause  <= 8'd20;
                    night_step   <= 3'd0;
                end
            end else if (x == 11'd67) begin
                seeded        <= 1'b1;
                frame_cnt     <= frame_cnt + 8'd1;
                ped_spawn_tmr <= ped_spawn_tmr + 8'd1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // 7-segment digit helpers & 2-bit alpha blend helper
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
                4'd10: seg7 = 7'b0000001;
                default: seg7 = 7'b0000000;
            endcase
        end
    endfunction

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

    // Tight per-orientation vehicle bounding-box helper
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

    function ped_bbox_hit;
        input signed [11:0] pdx, pdy;
        begin
            ped_bbox_hit = (pdx >= -12'sd12 && pdx <= 12'sd12 && pdy >= -12'sd15 && pdy <= 12'sd15);
        end
    endfunction

    // Procedural white road arrow helper
    function road_arrow_px;
        input signed [11:0] ax, ay;
        input is_left;
        reg signed [11:0] aay;
        begin
            aay = (ay < 0) ? -ay : ay;
            if (!is_left) begin
                road_arrow_px =
                    (ax >= -12'sd26 && ax <= 12'sd8 && aay <= 12'sd3) ||
                    (ax > 12'sd8 && ax <= 12'sd26 && ((aay <<< 1) <= (12'sd26 - ax) + 12'sd2));
            end else begin
                road_arrow_px =
                    (ax >= -12'sd26 && ax <= 12'sd10 && ay >= 12'sd1 && ay <= 12'sd7) ||
                    (ax >= 12'sd4 && ax <= 12'sd10 && ay >= -12'sd5 && ay <= 12'sd4) ||
                    (ay >= -12'sd15 && ay < -12'sd4 &&
                     ((ax >= 12'sd7 ? (ax - 12'sd7) : (12'sd7 - ax)) <= (ay + 12'sd15)));
            end
        end
    endfunction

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

    // =========================================================================
    // PIPELINE STAGE 1: Coords, Zone/Lane/Ped Prefetch, 1-of-12 Tree, Mod-20
    // =========================================================================
    wire signed [11:0] sx_w  = {1'b0, x};
    wire signed [11:0] sy_w  = {1'b0, y};
    wire signed [11:0] dx_w  = sx_w - 12'sd525;
    wire signed [11:0] dy_w  = sy_w - 12'sd539;
    wire signed [11:0] adx_w = (dx_w < 0) ? -dx_w : dx_w;
    wire signed [11:0] ady_w = (dy_w < 0) ? -dy_w : dy_w;
    wire               in_map_w = (x < 11'd1050) && (y >= 11'd28);

    reg        in_box_zone_w, in_any_lane_w;
    reg [3:0]  cur_lane_w;
    always @* begin
        in_box_zone_w = (adx_w <= 12'sd175 && ady_w <= 12'sd175);
        in_any_lane_w = 1'b0;
        cur_lane_w    = 4'd0;
        if (!in_box_zone_w && in_map_w) begin
            if (ady_w <= 12'sd132) begin
                in_any_lane_w = 1'b1;
                if      (dy_w >=  12'sd6  && dy_w <  12'sd48) cur_lane_w = (dx_w > 0) ? 4'd6 : 4'd0;
                else if (dy_w >=  12'sd48 && dy_w <  12'sd90) cur_lane_w = 4'd1;
                else if (dy_w >=  12'sd90)                    cur_lane_w = 4'd2;
                else if (dy_w <= -12'sd6  && dy_w > -12'sd48) cur_lane_w = (dx_w < 0) ? 4'd9 : 4'd3;
                else if (dy_w <= -12'sd48 && dy_w > -12'sd90) cur_lane_w = 4'd4;
                else if (dy_w <= -12'sd90)                    cur_lane_w = 4'd5;
                else in_any_lane_w = 1'b0;
            end else if (adx_w <= 12'sd132) begin
                in_any_lane_w = 1'b1;
                if      (dx_w <= -12'sd6  && dx_w > -12'sd48) cur_lane_w = (dy_w > 0) ? 4'd3 : 4'd6;
                else if (dx_w <= -12'sd48 && dx_w > -12'sd90) cur_lane_w = 4'd7;
                else if (dx_w <= -12'sd90)                    cur_lane_w = 4'd8;
                else if (dx_w >=  12'sd6  && dx_w <  12'sd48) cur_lane_w = (dy_w < 0) ? 4'd0 : 4'd9;
                else if (dx_w >=  12'sd48 && dx_w <  12'sd90) cur_lane_w = 4'd10;
                else if (dx_w >=  12'sd90)                    cur_lane_w = 4'd11;
                else in_any_lane_w = 1'b0;
            end
        end
    end

    // Non-overlapping 1-of-12 park tree selector (100% identical to 12-tree layout)
    reg        tree_en_w;
    reg signed [11:0] tree_tx_w, tree_ty_w;
    reg [5:0]  tree_r_w;
    always @* begin
        tree_en_w = 1'b0;
        tree_tx_w = 12'sd0;
        tree_ty_w = 12'sd0;
        tree_r_w  = 6'd0;
        if (in_map_w && adx_w > 12'sd190 && ady_w > 12'sd190) begin
            if (dx_w < 0 && dy_w < 0) begin
                if      (adx_w > 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w = -12'sd470; tree_ty_w = -12'sd445; tree_r_w = 6'd26; end
                else if (adx_w <= 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w = -12'sd230; tree_ty_w = -12'sd440; tree_r_w = 6'd24; end
                else if (adx_w > 12'sd345 && ady_w <= 12'sd345) begin tree_en_w = 1'b1; tree_tx_w = -12'sd460; tree_ty_w = -12'sd240; tree_r_w = 6'd22; end
            end else if (dx_w > 0 && dy_w < 0) begin
                if      (adx_w > 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w =  12'sd465; tree_ty_w = -12'sd440; tree_r_w = 6'd28; end
                else if (adx_w <= 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w =  12'sd235; tree_ty_w = -12'sd435; tree_r_w = 6'd23; end
                else if (adx_w > 12'sd345 && ady_w <= 12'sd345) begin tree_en_w = 1'b1; tree_tx_w =  12'sd455; tree_ty_w = -12'sd235; tree_r_w = 6'd21; end
            end else if (dx_w < 0 && dy_w > 0) begin
                if      (adx_w > 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w = -12'sd465; tree_ty_w =  12'sd440; tree_r_w = 6'd26; end
                else if (adx_w <= 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w = -12'sd235; tree_ty_w =  12'sd430; tree_r_w = 6'd24; end
                else if (adx_w > 12'sd345 && ady_w <= 12'sd345) begin tree_en_w = 1'b1; tree_tx_w = -12'sd455; tree_ty_w =  12'sd235; tree_r_w = 6'd22; end
            end else begin
                if      (adx_w > 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w =  12'sd465; tree_ty_w =  12'sd440; tree_r_w = 6'd28; end
                else if (adx_w <= 12'sd345 && ady_w > 12'sd345) begin tree_en_w = 1'b1; tree_tx_w =  12'sd230; tree_ty_w =  12'sd435; tree_r_w = 6'd22; end
                else if (adx_w > 12'sd345 && ady_w <= 12'sd345) begin tree_en_w = 1'b1; tree_tx_w =  12'sd465; tree_ty_w =  12'sd245; tree_r_w = 6'd23; end
            end
        end
    end

    wire in_pns_w  = in_map_w && (adx_w <= 12'sd280) &&
                     ((dy_w >= -12'sd186 && dy_w <= -12'sd126) || (dy_w >= 12'sd126 && dy_w <= 12'sd186));
    wire pns_sel_w = (dy_w >= 12'sd0); // 0=North(0..7), 1=South(8..15)
    wire in_pwe_w  = in_map_w && (ady_w <= 12'sd280) &&
                     ((dx_w >= -12'sd186 && dx_w <= -12'sd126) || (dx_w >= 12'sd126 && dx_w <= 12'sd186));
    wire pwe_sel_w = (dx_w >= 12'sd0); // 0=West(16..23), 1=East(24..31)

    wire [7:0] cw_x_off_w = dx_w[7:0] + 8'd126;
    wire [7:0] cw_y_off_w = dy_w[7:0] + 8'd126;

    // Stage 0 registers (isolates coord/zone/lane decode from 12:1 lane MUX!)
    reg [10:0] x_s0, y_s0;
    reg signed [11:0] dx_s0, dy_s0, adx_s0, ady_s0, px_s0;
    reg        in_map_s0, in_box_s0, in_any_lane_s0;
    reg [3:0]  cur_lane_s0;
    reg        in_pns_s0, pns_sel_s0, in_pwe_s0, pwe_sel_s0;
    reg        tree_en_s0;
    reg signed [11:0] tree_ux_s0, tree_uy_s0;
    reg [11:0] tree_r2_s0;
    reg [4:0]  cw_x_mod20_s0, cw_y_mod20_s0;

    always @(posedge clk) begin
        if (reset) begin
            x_s0 <= 11'd0; y_s0 <= 11'd0;
            dx_s0 <= 12'sd0; dy_s0 <= 12'sd0; adx_s0 <= 12'sd0; ady_s0 <= 12'sd0; px_s0 <= 12'sd0;
            in_map_s0 <= 1'b0; in_box_s0 <= 1'b0; in_any_lane_s0 <= 1'b0; cur_lane_s0 <= 4'd0;
            in_pns_s0 <= 1'b0; pns_sel_s0 <= 1'b0; in_pwe_s0 <= 1'b0; pwe_sel_s0 <= 1'b0;
            tree_en_s0 <= 1'b0; tree_ux_s0 <= 12'sd0; tree_uy_s0 <= 12'sd0; tree_r2_s0 <= 12'd0;
            cw_x_mod20_s0 <= 5'd0; cw_y_mod20_s0 <= 5'd0;
        end else begin
            x_s0 <= x; y_s0 <= y;
            dx_s0 <= dx_w; dy_s0 <= dy_w; adx_s0 <= adx_w; ady_s0 <= ady_w;
            px_s0 <= sx_w - 12'sd1050;
            in_map_s0 <= in_map_w; in_box_s0 <= in_box_zone_w;
            in_any_lane_s0 <= in_any_lane_w; cur_lane_s0 <= cur_lane_w;
            in_pns_s0 <= in_pns_w; pns_sel_s0 <= pns_sel_w;
            in_pwe_s0 <= in_pwe_w; pwe_sel_s0 <= pwe_sel_w;
            tree_en_s0 <= tree_en_w;
            tree_ux_s0 <= dx_w - tree_tx_w;
            tree_uy_s0 <= dy_w - tree_ty_w;
            tree_r2_s0 <= sq6(tree_r_w);
            cw_x_mod20_s0 <= mod20_u8(cw_x_off_w);
            cw_y_mod20_s0 <= mod20_u8(cw_y_off_w);
        end
    end

    // Stage 1 registers (pure registered 12:1 lane MUX + 2:1 ped MUX, < 4 ns!)
    reg [10:0] x_s1, y_s1;
    reg signed [11:0] dx_s1, dy_s1, adx_s1, ady_s1, px_s1;
    reg        in_map_s1, in_box_s1, in_any_lane_s1;
    reg [3:0]  cur_lane_s1;
    reg        ln_act_s1 [0:5];
    reg signed [11:0] ln_sx_s1 [0:5];
    reg signed [11:0] ln_sy_s1 [0:5];
    reg [2:0]  ln_rot_s1 [0:5];
    reg        ln_brk_s1 [0:5];
    reg        in_pns_s1, in_pwe_s1;
    reg [1:0]  pns_st_s1 [0:7];
    reg [10:0] pns_sx_s1 [0:7];
    reg [10:0] pns_sy_s1 [0:7];
    reg [1:0]  pwe_st_s1 [0:7];
    reg [10:0] pwe_sx_s1 [0:7];
    reg [10:0] pwe_sy_s1 [0:7];
    reg        tree_en_s1;
    reg signed [11:0] tree_ux_s1, tree_uy_s1;
    reg [11:0] tree_r2_s1;
    reg [4:0]  cw_x_mod20_s1, cw_y_mod20_s1;

    integer s1i;
    always @(posedge clk) begin
        if (reset) begin
            x_s1 <= 11'd0; y_s1 <= 11'd0;
            dx_s1 <= 12'sd0; dy_s1 <= 12'sd0; adx_s1 <= 12'sd0; ady_s1 <= 12'sd0; px_s1 <= 12'sd0;
            in_map_s1 <= 1'b0; in_box_s1 <= 1'b0; in_any_lane_s1 <= 1'b0; cur_lane_s1 <= 4'd0;
            in_pns_s1 <= 1'b0; in_pwe_s1 <= 1'b0;
            tree_en_s1 <= 1'b0; tree_ux_s1 <= 12'sd0; tree_uy_s1 <= 12'sd0; tree_r2_s1 <= 12'd0;
            cw_x_mod20_s1 <= 5'd0; cw_y_mod20_s1 <= 5'd0;
            for (s1i = 0; s1i < 6; s1i = s1i + 1) begin
                ln_act_s1[s1i] <= 1'b0; ln_sx_s1[s1i] <= 12'sd0; ln_sy_s1[s1i] <= 12'sd0;
                ln_rot_s1[s1i] <= 3'd0; ln_brk_s1[s1i] <= 1'b0;
            end
            for (s1i = 0; s1i < 8; s1i = s1i + 1) begin
                pns_st_s1[s1i] <= 2'd0; pns_sx_s1[s1i] <= 11'd0; pns_sy_s1[s1i] <= 11'd0;
                pwe_st_s1[s1i] <= 2'd0; pwe_sx_s1[s1i] <= 11'd0; pwe_sy_s1[s1i] <= 11'd0;
            end
        end else begin
            x_s1 <= x_s0; y_s1 <= y_s0;
            dx_s1 <= dx_s0; dy_s1 <= dy_s0; adx_s1 <= adx_s0; ady_s1 <= ady_s0; px_s1 <= px_s0;
            in_map_s1 <= in_map_s0; in_box_s1 <= in_box_s0;
            in_any_lane_s1 <= in_any_lane_s0; cur_lane_s1 <= cur_lane_s0;
            // Explicit 12:1 MUX per slot from registered cur_lane_s0 (no 72:1 index adder!)
            for (s1i = 0; s1i < 6; s1i = s1i + 1) begin
                case (cur_lane_s0)
                    4'd0:  begin ln_act_s1[s1i] <= car_active[0  + s1i]; ln_sx_s1[s1i] <= car_sx[0  + s1i]; ln_sy_s1[s1i] <= car_sy[0  + s1i]; ln_rot_s1[s1i] <= car_rot[0  + s1i]; ln_brk_s1[s1i] <= car_brake[0  + s1i]; end
                    4'd1:  begin ln_act_s1[s1i] <= car_active[6  + s1i]; ln_sx_s1[s1i] <= car_sx[6  + s1i]; ln_sy_s1[s1i] <= car_sy[6  + s1i]; ln_rot_s1[s1i] <= car_rot[6  + s1i]; ln_brk_s1[s1i] <= car_brake[6  + s1i]; end
                    4'd2:  begin ln_act_s1[s1i] <= car_active[12 + s1i]; ln_sx_s1[s1i] <= car_sx[12 + s1i]; ln_sy_s1[s1i] <= car_sy[12 + s1i]; ln_rot_s1[s1i] <= car_rot[12 + s1i]; ln_brk_s1[s1i] <= car_brake[12 + s1i]; end
                    4'd3:  begin ln_act_s1[s1i] <= car_active[18 + s1i]; ln_sx_s1[s1i] <= car_sx[18 + s1i]; ln_sy_s1[s1i] <= car_sy[18 + s1i]; ln_rot_s1[s1i] <= car_rot[18 + s1i]; ln_brk_s1[s1i] <= car_brake[18 + s1i]; end
                    4'd4:  begin ln_act_s1[s1i] <= car_active[24 + s1i]; ln_sx_s1[s1i] <= car_sx[24 + s1i]; ln_sy_s1[s1i] <= car_sy[24 + s1i]; ln_rot_s1[s1i] <= car_rot[24 + s1i]; ln_brk_s1[s1i] <= car_brake[24 + s1i]; end
                    4'd5:  begin ln_act_s1[s1i] <= car_active[30 + s1i]; ln_sx_s1[s1i] <= car_sx[30 + s1i]; ln_sy_s1[s1i] <= car_sy[30 + s1i]; ln_rot_s1[s1i] <= car_rot[30 + s1i]; ln_brk_s1[s1i] <= car_brake[30 + s1i]; end
                    4'd6:  begin ln_act_s1[s1i] <= car_active[36 + s1i]; ln_sx_s1[s1i] <= car_sx[36 + s1i]; ln_sy_s1[s1i] <= car_sy[36 + s1i]; ln_rot_s1[s1i] <= car_rot[36 + s1i]; ln_brk_s1[s1i] <= car_brake[36 + s1i]; end
                    4'd7:  begin ln_act_s1[s1i] <= car_active[42 + s1i]; ln_sx_s1[s1i] <= car_sx[42 + s1i]; ln_sy_s1[s1i] <= car_sy[42 + s1i]; ln_rot_s1[s1i] <= car_rot[42 + s1i]; ln_brk_s1[s1i] <= car_brake[42 + s1i]; end
                    4'd8:  begin ln_act_s1[s1i] <= car_active[48 + s1i]; ln_sx_s1[s1i] <= car_sx[48 + s1i]; ln_sy_s1[s1i] <= car_sy[48 + s1i]; ln_rot_s1[s1i] <= car_rot[48 + s1i]; ln_brk_s1[s1i] <= car_brake[48 + s1i]; end
                    4'd9:  begin ln_act_s1[s1i] <= car_active[54 + s1i]; ln_sx_s1[s1i] <= car_sx[54 + s1i]; ln_sy_s1[s1i] <= car_sy[54 + s1i]; ln_rot_s1[s1i] <= car_rot[54 + s1i]; ln_brk_s1[s1i] <= car_brake[54 + s1i]; end
                    4'd10: begin ln_act_s1[s1i] <= car_active[60 + s1i]; ln_sx_s1[s1i] <= car_sx[60 + s1i]; ln_sy_s1[s1i] <= car_sy[60 + s1i]; ln_rot_s1[s1i] <= car_rot[60 + s1i]; ln_brk_s1[s1i] <= car_brake[60 + s1i]; end
                    default: begin ln_act_s1[s1i] <= car_active[66 + s1i]; ln_sx_s1[s1i] <= car_sx[66 + s1i]; ln_sy_s1[s1i] <= car_sy[66 + s1i]; ln_rot_s1[s1i] <= car_rot[66 + s1i]; ln_brk_s1[s1i] <= car_brake[66 + s1i]; end
                endcase
            end
            in_pns_s1 <= in_pns_s0;
            in_pwe_s1 <= in_pwe_s0;
            for (s1i = 0; s1i < 8; s1i = s1i + 1) begin
                pns_st_s1[s1i] <= pns_sel_s0 ? ped_state[8 + s1i]  : ped_state[s1i];
                pns_sx_s1[s1i] <= pns_sel_s0 ? ped_sx[8 + s1i]     : ped_sx[s1i];
                pns_sy_s1[s1i] <= pns_sel_s0 ? ped_sy[8 + s1i]     : ped_sy[s1i];
                pwe_st_s1[s1i] <= pwe_sel_s0 ? ped_state[24 + s1i] : ped_state[16 + s1i];
                pwe_sx_s1[s1i] <= pwe_sel_s0 ? ped_sx[24 + s1i]    : ped_sx[16 + s1i];
                pwe_sy_s1[s1i] <= pwe_sel_s0 ? ped_sy[24 + s1i]    : ped_sy[16 + s1i];
            end
            tree_en_s1 <= tree_en_s0;
            tree_ux_s1 <= tree_ux_s0;
            tree_uy_s1 <= tree_uy_s0;
            tree_r2_s1 <= tree_r2_s0;
            cw_x_mod20_s1 <= cw_x_mod20_s0;
            cw_y_mod20_s1 <= cw_y_mod20_s0;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 2: Parallel Hit Bitmasks, Single Tree sq6, Corner sq6
    // =========================================================================
    wire signed [11:0] sx_s1 = {1'b0, x_s1};
    wire signed [11:0] sy_s1 = {1'b0, y_s1};

    // Single tree distance evaluation from registered tree_ux_s1, tree_uy_s1, tree_r2_s1
    reg [1:0] tree_res_w;
    reg signed [11:0] t_lx, t_ly, t_sx, t_sy, t_aux, t_auy, t_alx, t_aly, t_asx, t_asy;
    reg [12:0] t_d2, t_l2, t_s2, t_r2_ext, t_r2_lit;
    always @* begin
        tree_res_w = 2'd0;
        t_lx = tree_ux_s1 + 12'sd6; t_ly = tree_uy_s1 + 12'sd6;
        t_sx = tree_ux_s1 - 12'sd5; t_sy = tree_uy_s1 - 12'sd6;
        t_aux = (tree_ux_s1 < 0) ? -tree_ux_s1 : tree_ux_s1;
        t_auy = (tree_uy_s1 < 0) ? -tree_uy_s1 : tree_uy_s1;
        t_alx = (t_lx < 0) ? -t_lx : t_lx;
        t_aly = (t_ly < 0) ? -t_ly : t_ly;
        t_asx = (t_sx < 0) ? -t_sx : t_sx;
        t_asy = (t_sy < 0) ? -t_sy : t_sy;
        t_d2 = 13'd0; t_l2 = 13'd0; t_s2 = 13'd0;
        t_r2_ext = {1'b0, tree_r2_s1};
        t_r2_lit = {2'b0, tree_r2_s1[11:1]};
        if (tree_en_s1 && t_aux <= 12'sd36 && t_auy <= 12'sd36) begin
            t_d2 = {1'b0, sq6(t_aux[5:0])} + {1'b0, sq6(t_auy[5:0])};
            t_l2 = {1'b0, sq6(t_alx[5:0])} + {1'b0, sq6(t_aly[5:0])};
            t_s2 = {1'b0, sq6(t_asx[5:0])} + {1'b0, sq6(t_asy[5:0])};
            if (t_d2 <= t_r2_ext)
                tree_res_w = (t_l2 <= t_r2_lit) ? 2'd3 : 2'd2;
            else if (t_s2 <= t_r2_ext)
                tree_res_w = 2'd1;
        end
    end

    wire cr_in_w = (adx_s1 > 12'sd132 && adx_s1 <= 12'sd156 && ady_s1 > 12'sd132 && ady_s1 <= 12'sd156);
    wire signed [11:0] cr_dx_w = 12'sd156 - adx_s1;
    wire signed [11:0] cr_dy_w = 12'sd156 - ady_s1;
    wire [12:0] cr_d2_w = cr_in_w ? ({1'b0, sq6(cr_dx_w[5:0])} + {1'b0, sq6(cr_dy_w[5:0])}) : 13'd0;

    // Stage 2 registers
    reg [10:0] x_s2, y_s2;
    reg signed [11:0] dx_s2, dy_s2, adx_s2, ady_s2, px_s2;
    reg        in_map_s2, in_box_s2, in_any_lane_s2;
    reg [3:0]  cur_lane_s2;
    reg        night_car_hit_s2, night_ped_hit_s2;
    reg [15:0] inbox_hit_s2;
    reg [5:0]  lane_hit_s2;
    reg [7:0]  pns_hit_s2, pwe_hit_s2;
    reg signed [11:0] ln_sx_s2 [0:5];
    reg signed [11:0] ln_sy_s2 [0:5];
    reg [2:0]  ln_rot_s2 [0:5];
    reg        ln_brk_s2 [0:5];
    reg [1:0]  pns_st_s2 [0:7];
    reg [10:0] pns_sx_s2 [0:7];
    reg [10:0] pns_sy_s2 [0:7];
    reg [1:0]  pwe_st_s2 [0:7];
    reg [10:0] pwe_sx_s2 [0:7];
    reg [10:0] pwe_sy_s2 [0:7];
    reg [1:0]  tree_res_s2;
    reg        cr_in_s2;
    reg [12:0] cr_d2_s2;
    reg [4:0]  cw_x_mod20_s2, cw_y_mod20_s2;

    integer s2i;
    always @(posedge clk) begin
        if (reset) begin
            x_s2 <= 11'd0; y_s2 <= 11'd0;
            dx_s2 <= 12'sd0; dy_s2 <= 12'sd0; adx_s2 <= 12'sd0; ady_s2 <= 12'sd0; px_s2 <= 12'sd0;
            in_map_s2 <= 1'b0; in_box_s2 <= 1'b0; in_any_lane_s2 <= 1'b0; cur_lane_s2 <= 4'd0;
            night_car_hit_s2 <= 1'b0; night_ped_hit_s2 <= 1'b0;
            inbox_hit_s2 <= 16'd0; lane_hit_s2 <= 6'd0;
            pns_hit_s2 <= 8'd0; pwe_hit_s2 <= 8'd0;
            tree_res_s2 <= 2'd0; cr_in_s2 <= 1'b0; cr_d2_s2 <= 13'd0;
            cw_x_mod20_s2 <= 5'd0; cw_y_mod20_s2 <= 5'd0;
            for (s2i = 0; s2i < 6; s2i = s2i + 1) begin
                ln_sx_s2[s2i] <= 12'sd0; ln_sy_s2[s2i] <= 12'sd0;
                ln_rot_s2[s2i] <= 3'd0; ln_brk_s2[s2i] <= 1'b0;
            end
            for (s2i = 0; s2i < 8; s2i = s2i + 1) begin
                pns_st_s2[s2i] <= 2'd0; pns_sx_s2[s2i] <= 11'd0; pns_sy_s2[s2i] <= 11'd0;
                pwe_st_s2[s2i] <= 2'd0; pwe_sx_s2[s2i] <= 11'd0; pwe_sy_s2[s2i] <= 11'd0;
            end
        end else begin
            x_s2 <= x_s1; y_s2 <= y_s1;
            dx_s2 <= dx_s1; dy_s2 <= dy_s1; adx_s2 <= adx_s1; ady_s2 <= ady_s1; px_s2 <= px_s1;
            in_map_s2 <= in_map_s1; in_box_s2 <= in_box_s1;
            in_any_lane_s2 <= in_any_lane_s1; cur_lane_s2 <= cur_lane_s1;

            night_car_hit_s2 <= in_map_s1 && (stage == 3'd3) && night_active && !night_is_ped &&
                                car_bbox_hit(sx_s1 - night_sx, sy_s1 - night_sy, night_rot, 1'b1);
            night_ped_hit_s2 <= in_map_s1 && (stage == 3'd3) && night_active && night_is_ped &&
                                ped_bbox_hit(sx_s1 - night_sx, sy_s1 - night_sy);

            for (s2i = 0; s2i < 16; s2i = s2i + 1) begin
                inbox_hit_s2[s2i] <= in_map_s1 && !(stage == 3'd3 && night_active && !night_is_ped) &&
                                     in_box_s1 && inbox_v[s2i] &&
                                     car_bbox_hit(sx_s1 - inbox_sx[s2i], sy_s1 - inbox_sy[s2i], inbox_rot[s2i], 1'b0);
            end
            for (s2i = 0; s2i < 6; s2i = s2i + 1) begin
                lane_hit_s2[s2i] <= in_map_s1 && !(stage == 3'd3 && night_active && !night_is_ped) &&
                                    in_any_lane_s1 && ln_act_s1[s2i] &&
                                    car_bbox_hit(sx_s1 - ln_sx_s1[s2i], sy_s1 - ln_sy_s1[s2i], ln_rot_s1[s2i], 1'b0);
                ln_sx_s2[s2i]  <= ln_sx_s1[s2i];
                ln_sy_s2[s2i]  <= ln_sy_s1[s2i];
                ln_rot_s2[s2i] <= ln_rot_s1[s2i];
                ln_brk_s2[s2i] <= ln_brk_s1[s2i];
            end
            for (s2i = 0; s2i < 8; s2i = s2i + 1) begin
                pns_hit_s2[s2i] <= in_map_s1 && !(stage == 3'd3 && night_active && night_is_ped) &&
                                   in_pns_s1 && (pns_st_s1[s2i] != 2'd0) &&
                                   ped_bbox_hit(sx_s1 - {1'b0, pns_sx_s1[s2i]}, sy_s1 - {1'b0, pns_sy_s1[s2i]});
                pwe_hit_s2[s2i] <= in_map_s1 && !(stage == 3'd3 && night_active && night_is_ped) &&
                                   in_pwe_s1 && (pwe_st_s1[s2i] != 2'd0) &&
                                   ped_bbox_hit(sx_s1 - {1'b0, pwe_sx_s1[s2i]}, sy_s1 - {1'b0, pwe_sy_s1[s2i]});
                pns_st_s2[s2i] <= pns_st_s1[s2i]; pns_sx_s2[s2i] <= pns_sx_s1[s2i]; pns_sy_s2[s2i] <= pns_sy_s1[s2i];
                pwe_st_s2[s2i] <= pwe_st_s1[s2i]; pwe_sx_s2[s2i] <= pwe_sx_s1[s2i]; pwe_sy_s2[s2i] <= pwe_sy_s1[s2i];
            end

            tree_res_s2   <= tree_res_w;
            cr_in_s2      <= cr_in_w;
            cr_d2_s2      <= cr_d2_w;
            cw_x_mod20_s2 <= cw_x_mod20_s1;
            cw_y_mod20_s2 <= cw_y_mod20_s1;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 3: Winner Priority MUX + Full Procedural Map Base Color
    // =========================================================================
    reg        c_hit_w, c_brk_w;
    reg signed [11:0] c_sx_w, c_sy_w;
    reg [2:0]  c_rot_w, c_slot_w;
    reg [3:0]  c_lane_w;
    reg [3:0]  ib_win;
    reg [2:0]  ln_win;
    integer    w3i;

    always @* begin
        c_hit_w  = 1'b0;
        c_sx_w   = 12'sd0; c_sy_w = 12'sd0;
        c_rot_w  = 3'd0;   c_brk_w = 1'b0;
        c_lane_w = 4'd0;   c_slot_w = 3'd0;
        ib_win   = 4'd0;   ln_win = 3'd0;

        if (night_car_hit_s2) begin
            c_hit_w  = 1'b1;
            c_sx_w   = night_sx;
            c_sy_w   = night_sy;
            c_rot_w  = night_rot;
            c_brk_w  = 1'b0;
            c_lane_w = (night_step == 3'd0) ? 4'd1 : (night_step == 3'd1) ? 4'd6 :
                       (night_step == 3'd3) ? 4'd4 : 4'd10;
            c_slot_w = 3'd0;
        end else if (|inbox_hit_s2) begin
            for (w3i = 15; w3i >= 0; w3i = w3i - 1)
                if (inbox_hit_s2[w3i]) ib_win = w3i[3:0];
            c_hit_w  = 1'b1;
            c_sx_w   = inbox_sx[ib_win];
            c_sy_w   = inbox_sy[ib_win];
            c_rot_w  = inbox_rot[ib_win];
            c_brk_w  = inbox_brk[ib_win];
            c_lane_w = inbox_lane[ib_win];
            c_slot_w = inbox_slot[ib_win];
        end else if (|lane_hit_s2) begin
            for (w3i = 5; w3i >= 0; w3i = w3i - 1)
                if (lane_hit_s2[w3i]) ln_win = w3i[2:0];
            c_hit_w  = 1'b1;
            c_sx_w   = ln_sx_s2[ln_win];
            c_sy_w   = ln_sy_s2[ln_win];
            c_rot_w  = ln_rot_s2[ln_win];
            c_brk_w  = ln_brk_s2[ln_win];
            c_lane_w = cur_lane_s2;
            c_slot_w = ln_win;
        end
    end

    reg        p_hit_w, p_walk_w;
    reg [10:0] p_sx_w, p_sy_w;
    reg [1:0]  p_col_w;
    reg [2:0]  p_win;

    always @* begin
        p_hit_w  = 1'b0; p_walk_w = 1'b0;
        p_sx_w   = 11'd0; p_sy_w = 11'd0;
        p_col_w  = 2'd0; p_win = 3'd0;
        if (night_ped_hit_s2) begin
            p_hit_w  = 1'b1;
            p_sx_w   = night_sx[10:0];
            p_sy_w   = night_sy[10:0];
            p_walk_w = 1'b1;
            p_col_w  = 2'd0;
        end else if (|pns_hit_s2) begin
            for (w3i = 7; w3i >= 0; w3i = w3i - 1)
                if (pns_hit_s2[w3i]) p_win = w3i[2:0];
            p_hit_w  = 1'b1;
            p_sx_w   = pns_sx_s2[p_win];
            p_sy_w   = pns_sy_s2[p_win];
            p_walk_w = (pns_st_s2[p_win] == 2'd1 || pns_st_s2[p_win] == 2'd3);
            p_col_w  = p_win[1:0];
        end else if (|pwe_hit_s2) begin
            for (w3i = 7; w3i >= 0; w3i = w3i - 1)
                if (pwe_hit_s2[w3i]) p_win = w3i[2:0];
            p_hit_w  = 1'b1;
            p_sx_w   = pwe_sx_s2[p_win];
            p_sy_w   = pwe_sy_s2[p_win];
            p_walk_w = (pwe_st_s2[p_win] == 2'd1 || pwe_st_s2[p_win] == 2'd3);
            p_col_w  = p_win[1:0];
        end
    end

    // Procedural map color (zero sq6, zero %, zero tree_px!)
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
    wire [3:0] chev_anim = frame_cnt[5:2];

    reg [23:0] base_rgb_w;
    reg        in_road_w, in_sw_w;
    reg        road_arrow_w;
    reg signed [11:0] arr_ax, arr_ay;
    reg        cw_ovl_v_w, is_cw_stripe;
    reg [23:0] cw_ovl_rgb_w;
    reg signed [11:0] ch_a, ch_b;

    // 3A. Park / buildings / trees / sidewalks / base road / medians / stop lines
    always @* begin
        base_rgb_w = col_grass;
        in_road_w  = 1'b0;
        in_sw_w    = 1'b0;

        if (in_map_s2) begin
            if (adx_s2 >= 12'sd172 && adx_s2 <= 12'sd505 && ady_s2 >= 12'sd172 && ady_s2 <= 12'sd490)
                base_rgb_w = col_lawn;

            if (dx_s2 >= -12'sd435 && dx_s2 <= -12'sd265 && dy_s2 >= -12'sd400 && dy_s2 <= -12'sd300) begin
                if (dx_s2 >= -12'sd429 && dy_s2 >= -12'sd394) base_rgb_w = col_roof_sh;
            end
            if (dx_s2 >= -12'sd441 && dx_s2 <= -12'sd271 && dy_s2 >= -12'sd406 && dy_s2 <= -12'sd306) begin
                base_rgb_w = col_roof;
                if (dy_s2 >= -12'sd388 && dy_s2 <= -12'sd378 && dx_s2 >= -12'sd400 && dx_s2 <= -12'sd312)
                    base_rgb_w = col_roof_sh;
                if (dy_s2 >= -12'sd346 && dy_s2 <= -12'sd326 &&
                    ((dx_s2 >= -12'sd420 && dx_s2 <= -12'sd402) ||
                     (dx_s2 >= -12'sd390 && dx_s2 <= -12'sd372) ||
                     (dx_s2 >= -12'sd360 && dx_s2 <= -12'sd342) ||
                     (dx_s2 >= -12'sd330 && dx_s2 <= -12'sd312) ||
                     (dx_s2 >= -12'sd300 && dx_s2 <= -12'sd284)))
                    base_rgb_w = col_window;
            end
            if (dx_s2 >= 12'sd271 && dx_s2 <= 12'sd441 && dy_s2 >= 12'sd306 && dy_s2 <= 12'sd406)
                base_rgb_w = col_roof_sh;
            if (dx_s2 >= 12'sd265 && dx_s2 <= 12'sd435 && dy_s2 >= 12'sd300 && dy_s2 <= 12'sd400) begin
                base_rgb_w = col_roof;
                if (dy_s2 >= 12'sd330 && dy_s2 <= 12'sd364 &&
                    ((dx_s2 >= 12'sd284 && dx_s2 <= 12'sd302) ||
                     (dx_s2 >= 12'sd314 && dx_s2 <= 12'sd332) ||
                     (dx_s2 >= 12'sd344 && dx_s2 <= 12'sd362) ||
                     (dx_s2 >= 12'sd374 && dx_s2 <= 12'sd392) ||
                     (dx_s2 >= 12'sd404 && dx_s2 <= 12'sd420)))
                    base_rgb_w = col_window;
            end
            if (dx_s2 >= 12'sd290 && dx_s2 <= 12'sd420 && dy_s2 >= -12'sd410 && dy_s2 <= -12'sd280) begin
                if (dx_s2 >= 12'sd312 && dx_s2 <= 12'sd398 && dy_s2 >= -12'sd388 && dy_s2 <= -12'sd302)
                    base_rgb_w = col_grass;
                else
                    base_rgb_w = col_sidewalk;
            end
            if (dx_s2 >= -12'sd420 && dx_s2 <= -12'sd270 && dy_s2 >= 12'sd320 && dy_s2 <= 12'sd390) begin
                if (dx_s2 >= -12'sd396 && dx_s2 <= -12'sd294 && dy_s2 >= 12'sd344 && dy_s2 <= 12'sd366)
                    base_rgb_w = col_roof_sh;
                else
                    base_rgb_w = col_sidewalk;
            end

            if      (tree_res_s2 == 2'd3) base_rgb_w = col_tree_lit;
            else if (tree_res_s2 == 2'd2) base_rgb_w = col_tree;
            else if (tree_res_s2 == 2'd1) base_rgb_w = col_tree_sh;

            in_road_w = (adx_s2 <= 12'sd132) || (ady_s2 <= 12'sd132) || (cr_in_s2 && (cr_d2_s2 > 13'd576));
            in_sw_w   = !in_road_w && ((adx_s2 <= 12'sd156) || (ady_s2 <= 12'sd156) ||
                                       (adx_s2 <= 12'sd216 && ady_s2 <= 12'sd216));

            if (in_sw_w) begin
                base_rgb_w = col_sidewalk;
                if (adx_s2 <= 12'sd135 || ady_s2 <= 12'sd135 ||
                    (cr_in_s2 && cr_d2_s2 > 13'd441))
                    base_rgb_w = col_curb;
            end else if (in_road_w) begin
                base_rgb_w = (adx_s2 <= 12'sd132 && ady_s2 <= 12'sd132) ? col_center : col_road;

                if ((ady_s2 >= 12'sd186 && (adx_s2 >= 12'sd3 && adx_s2 <= 12'sd5)) ||
                    (adx_s2 >= 12'sd186 && (ady_s2 >= 12'sd3 && ady_s2 <= 12'sd5)))
                    base_rgb_w = col_median;

                if (adx_s2 >= 12'sd186 && ((ady_s2 >= 12'sd47 && ady_s2 <= 12'sd49) ||
                                           (ady_s2 >= 12'sd89 && ady_s2 <= 12'sd91))) begin
                    if (adx_s2 <= 12'sd290 || (adx_s2[5:0] < 6'd20))
                        base_rgb_w = col_mark;
                end
                if (ady_s2 >= 12'sd186 && ((adx_s2 >= 12'sd47 && adx_s2 <= 12'sd49) ||
                                           (adx_s2 >= 12'sd89 && adx_s2 <= 12'sd91))) begin
                    if (ady_s2 <= 12'sd290 || (ady_s2[5:0] < 6'd20))
                        base_rgb_w = col_mark;
                end

                if ((dx_s2 >= -12'sd191 && dx_s2 <= -12'sd186 && dy_s2 >=  12'sd6 && dy_s2 <=  12'sd130) ||
                    (dx_s2 >=  12'sd186 && dx_s2 <=  12'sd191 && dy_s2 >= -12'sd130 && dy_s2 <= -12'sd6) ||
                    (dy_s2 >= -12'sd191 && dy_s2 <= -12'sd186 && dx_s2 >= -12'sd130 && dx_s2 <= -12'sd6) ||
                    (dy_s2 >=  12'sd186 && dy_s2 <=  12'sd191 && dx_s2 >=  12'sd6 && dx_s2 <=  12'sd130))
                    base_rgb_w = col_mark;
            end

            if (!ped_green[0] && pending_ped[0] &&
                adx_s2 >= 12'sd133 && adx_s2 <= 12'sd138 && ady_s2 >= 12'sd140 && ady_s2 <= 12'sd172)
                base_rgb_w = frame_cnt[3] ? 24'hffbf3c : 24'ha87c24;
            if (!ped_green[1] && pending_ped[1] &&
                ady_s2 >= 12'sd133 && ady_s2 <= 12'sd138 && adx_s2 >= 12'sd140 && adx_s2 <= 12'sd172)
                base_rgb_w = frame_cnt[3] ? 24'hffbf3c : 24'ha87c24;
        end
    end

    // 3B. Parallel 12 procedural road arrows (merged into base_rgb_s4 in Stage 4!)
    always @* begin
        road_arrow_w = 1'b0;
        arr_ax       = 12'sd0;
        arr_ay       = 12'sd0;
        if (in_map_s2 && in_road_w) begin
            if (dx_s2 >= -12'sd286 && dx_s2 <= -12'sd230 && dy_s2 > 12'sd6) begin
                arr_ax = dx_s2 + 12'sd258;
                if      (dy_s2 < 12'sd48) begin arr_ay = dy_s2 - 12'sd27;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b1); end
                else if (dy_s2 < 12'sd90) begin arr_ay = dy_s2 - 12'sd69;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
                else                      begin arr_ay = dy_s2 - 12'sd111; road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
            end else if (dx_s2 >= 12'sd230 && dx_s2 <= 12'sd286 && dy_s2 < -12'sd6) begin
                arr_ax = 12'sd258 - dx_s2;
                if      (dy_s2 > -12'sd48) begin arr_ay = -12'sd27 - dy_s2;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b1); end
                else if (dy_s2 > -12'sd90) begin arr_ay = -12'sd69 - dy_s2;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
                else                       begin arr_ay = -12'sd111 - dy_s2; road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
            end else if (dy_s2 >= -12'sd286 && dy_s2 <= -12'sd230 && dx_s2 < -12'sd6) begin
                arr_ax = dy_s2 + 12'sd258;
                if      (dx_s2 > -12'sd48) begin arr_ay = -12'sd27 - dx_s2;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b1); end
                else if (dx_s2 > -12'sd90) begin arr_ay = -12'sd69 - dx_s2;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
                else                       begin arr_ay = -12'sd111 - dx_s2; road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
            end else if (dy_s2 >= 12'sd230 && dy_s2 <= 12'sd286 && dx_s2 > 12'sd6) begin
                arr_ax = 12'sd258 - dy_s2;
                if      (dx_s2 < 12'sd48) begin arr_ay = dx_s2 - 12'sd27;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b1); end
                else if (dx_s2 < 12'sd90) begin arr_ay = dx_s2 - 12'sd69;  road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
                else                      begin arr_ay = dx_s2 - 12'sd111; road_arrow_w = road_arrow_px(arr_ax, arr_ay, 1'b0); end
            end
        end
    end

    // 3C. Parallel crosswalks & marching chevrons (merged into base_rgb_s4 in Stage 4!)
    always @* begin
        cw_ovl_v_w   = 1'b0;
        cw_ovl_rgb_w = 24'd0;
        is_cw_stripe = 1'b0;
        ch_a         = 12'sd0;
        ch_b         = 12'sd0;
        if (in_map_s2 && in_road_w) begin
            if (adx_s2 <= 12'sd126 && ady_s2 >= 12'sd137 && ady_s2 <= 12'sd175) begin
                is_cw_stripe = (ady_s2 >= 12'sd140 && ady_s2 <= 12'sd172 && cw_x_mod20_s2 < 5'd12);
                if (ped_green[0]) begin
                    cw_ovl_v_w = 1'b1;
                    if (ady_s2 <= 12'sd139 || ady_s2 >= 12'sd173)
                        cw_ovl_rgb_w = ped_ew_bright ? 24'h46eb94 : 24'h289660;
                    else if (is_cw_stripe)
                        cw_ovl_rgb_w = ped_ew_bright ? 24'h5effa8 : 24'h2ea86a;
                    else
                        cw_ovl_rgb_w = 24'h1b4d3b;
                end else if (is_cw_stripe) begin
                    cw_ovl_v_w   = 1'b1;
                    cw_ovl_rgb_w = col_mark;
                end
            end
            if (ady_s2 <= 12'sd126 && adx_s2 >= 12'sd137 && adx_s2 <= 12'sd175) begin
                is_cw_stripe = (adx_s2 >= 12'sd140 && adx_s2 <= 12'sd172 && cw_y_mod20_s2 < 5'd12);
                if (ped_green[1]) begin
                    cw_ovl_v_w = 1'b1;
                    if (adx_s2 <= 12'sd139 || adx_s2 >= 12'sd173)
                        cw_ovl_rgb_w = ped_ns_bright ? 24'h46eb94 : 24'h289660;
                    else if (is_cw_stripe)
                        cw_ovl_rgb_w = ped_ns_bright ? 24'h5effa8 : 24'h2ea86a;
                    else
                        cw_ovl_rgb_w = 24'h1b4d3b;
                end else if (is_cw_stripe) begin
                    cw_ovl_v_w   = 1'b1;
                    cw_ovl_rgb_w = col_mark;
                end
            end

            if (ped_green[0] && adx_s2 <= 12'sd118) begin
                if (dy_s2 >= -12'sd134 && dy_s2 <= -12'sd124) begin
                    ch_b = (dy_s2 >= -12'sd129) ? (dy_s2 + 12'sd129) : (-12'sd129 - dy_s2);
                    ch_a = (dx_s2 - {8'd0, chev_anim}) & 12'sd31;
                    if (ch_a == (12'sd6 - ch_b) || ch_a == (12'sd7 - ch_b) || ch_a == (12'sd8 - ch_b)) begin
                        cw_ovl_v_w = 1'b1; cw_ovl_rgb_w = 24'h5effa8;
                    end
                end else if (dy_s2 >= 12'sd124 && dy_s2 <= 12'sd134) begin
                    ch_b = (dy_s2 >= 12'sd129) ? (dy_s2 - 12'sd129) : (12'sd129 - dy_s2);
                    ch_a = (dx_s2 + {8'd0, chev_anim}) & 12'sd31;
                    if (ch_a == (12'sd6 + ch_b) || ch_a == (12'sd7 + ch_b) || ch_a == (12'sd8 + ch_b)) begin
                        cw_ovl_v_w = 1'b1; cw_ovl_rgb_w = 24'h5effa8;
                    end
                end
            end
            if (ped_green[1] && ady_s2 <= 12'sd118) begin
                if (dx_s2 >= -12'sd134 && dx_s2 <= -12'sd124) begin
                    ch_b = (dx_s2 >= -12'sd129) ? (dx_s2 + 12'sd129) : (-12'sd129 - dx_s2);
                    ch_a = (dy_s2 - {8'd0, chev_anim}) & 12'sd31;
                    if (ch_a == (12'sd6 - ch_b) || ch_a == (12'sd7 - ch_b) || ch_a == (12'sd8 - ch_b)) begin
                        cw_ovl_v_w = 1'b1; cw_ovl_rgb_w = 24'h5effa8;
                    end
                end else if (dx_s2 >= 12'sd124 && dx_s2 <= 12'sd134) begin
                    ch_b = (dx_s2 >= 12'sd129) ? (dx_s2 - 12'sd129) : (12'sd129 - dx_s2);
                    ch_a = (dy_s2 + {8'd0, chev_anim}) & 12'sd31;
                    if (ch_a == (12'sd6 + ch_b) || ch_a == (12'sd7 + ch_b) || ch_a == (12'sd8 + ch_b)) begin
                        cw_ovl_v_w = 1'b1; cw_ovl_rgb_w = 24'h5effa8;
                    end
                end
            end
        end
    end

    // 3D. Pre-decode signal head box & local lamp offset (splits box decode from Stage 4 sq6!)
    reg        sig_hit2, sig_bdr2, sig_is_ew2;
    reg [1:0]  sig_slot2, sig_head_id2;
    reg signed [11:0] slx2, sly2, lcx2, lcy2;
    always @* begin
        sig_hit2 = 1'b0; sig_bdr2 = 1'b0; sig_is_ew2 = 1'b0;
        sig_slot2 = 2'd0; sig_head_id2 = 2'd0;
        slx2 = 12'sd0; sly2 = 12'sd0; lcx2 = 12'sd0; lcy2 = 12'sd0;
        if (in_map_s2) begin
            if (dx_s2 >= 12'sd18 && dx_s2 < 12'sd114 && dy_s2 >= -12'sd214 && dy_s2 < -12'sd188) begin
                sig_hit2 = 1'b1; sig_is_ew2 = 1'b0; sig_head_id2 = 2'd0;
                slx2 = dx_s2 - 12'sd18; sly2 = dy_s2 + 12'sd214;
            end else if (dx_s2 >= -12'sd114 && dx_s2 < -12'sd18 && dy_s2 >= 12'sd188 && dy_s2 < 12'sd214) begin
                sig_hit2 = 1'b1; sig_is_ew2 = 1'b0; sig_head_id2 = 2'd1;
                slx2 = dx_s2 + 12'sd114; sly2 = dy_s2 - 12'sd188;
            end else if (dx_s2 >= -12'sd214 && dx_s2 < -12'sd188 && dy_s2 >= -12'sd114 && dy_s2 < -12'sd18) begin
                sig_hit2 = 1'b1; sig_is_ew2 = 1'b1; sig_head_id2 = 2'd2;
                slx2 = dy_s2 + 12'sd114; sly2 = dx_s2 + 12'sd214;
            end else if (dx_s2 >= 12'sd188 && dx_s2 < 12'sd214 && dy_s2 >= 12'sd18 && dy_s2 < 12'sd114) begin
                sig_hit2 = 1'b1; sig_is_ew2 = 1'b1; sig_head_id2 = 2'd3;
                slx2 = dy_s2 - 12'sd18; sly2 = dx_s2 - 12'sd188;
            end
            if (sig_hit2) begin
                sig_bdr2 = (slx2 == 0 || slx2 == 95 || sly2 == 0 || sly2 == 25);
                if      (slx2 < 12'sd26) begin sig_slot2 = 2'd0; lcx2 = slx2 - 12'sd15; end
                else if (slx2 < 12'sd48) begin sig_slot2 = 2'd1; lcx2 = slx2 - 12'sd37; end
                else if (slx2 < 12'sd70) begin sig_slot2 = 2'd2; lcx2 = slx2 - 12'sd59; end
                else                     begin sig_slot2 = 2'd3; lcx2 = slx2 - 12'sd81; end
                lcy2 = sly2 - 12'sd13;
            end
        end
    end

    // Stage 3 registers
    reg [10:0] x_s3, y_s3;
    reg signed [11:0] dx_s3, dy_s3, adx_s3, ady_s3, px_s3;
    reg        in_map_s3;
    reg [23:0] base_rgb_s3;
    reg        road_arrow_s3, cw_ovl_v_s3;
    reg [23:0] cw_ovl_rgb_s3;
    reg        sig_hit_s3, sig_bdr_s3, sig_is_ew_s3;
    reg [1:0]  sig_slot_s3, sig_head_id_s3;
    reg signed [11:0] lcx_s3, lcy_s3;
    reg [1:0]  panel_alpha_s3;
    reg        car_hit_s3, car_brk_s3;
    reg signed [11:0] car_sx_s3, car_sy_s3;
    reg [2:0]  car_rot_s3, car_slot_s3;
    reg [3:0]  car_lane_s3;
    reg        ped_hit_s3, ped_walk_s3;
    reg [10:0] ped_sx_s3, ped_sy_s3;
    reg [1:0]  ped_col_s3;

    always @(posedge clk) begin
        if (reset) begin
            x_s3 <= 11'd0; y_s3 <= 11'd0;
            dx_s3 <= 12'sd0; dy_s3 <= 12'sd0; adx_s3 <= 12'sd0; ady_s3 <= 12'sd0; px_s3 <= 12'sd0;
            in_map_s3 <= 1'b0; base_rgb_s3 <= 24'd0; panel_alpha_s3 <= 2'd0;
            road_arrow_s3 <= 1'b0; cw_ovl_v_s3 <= 1'b0; cw_ovl_rgb_s3 <= 24'd0;
            sig_hit_s3 <= 1'b0; sig_bdr_s3 <= 1'b0; sig_is_ew_s3 <= 1'b0;
            sig_slot_s3 <= 2'd0; sig_head_id_s3 <= 2'd0;
            lcx_s3 <= 12'sd0; lcy_s3 <= 12'sd0;
            car_hit_s3 <= 1'b0; car_brk_s3 <= 1'b0;
            car_sx_s3 <= 12'sd0; car_sy_s3 <= 12'sd0;
            car_rot_s3 <= 3'd0; car_slot_s3 <= 3'd0; car_lane_s3 <= 4'd0;
            ped_hit_s3 <= 1'b0; ped_walk_s3 <= 1'b0;
            ped_sx_s3 <= 11'd0; ped_sy_s3 <= 11'd0; ped_col_s3 <= 2'd0;
        end else begin
            x_s3 <= x_s2; y_s3 <= y_s2;
            dx_s3 <= dx_s2; dy_s3 <= dy_s2; adx_s3 <= adx_s2; ady_s3 <= ady_s2; px_s3 <= px_s2;
            in_map_s3 <= in_map_s2;
            base_rgb_s3 <= base_rgb_w;
            road_arrow_s3 <= road_arrow_w;
            cw_ovl_v_s3 <= cw_ovl_v_w;
            cw_ovl_rgb_s3 <= cw_ovl_rgb_w;
            sig_hit_s3 <= sig_hit2; sig_bdr_s3 <= sig_bdr2; sig_is_ew_s3 <= sig_is_ew2;
            sig_slot_s3 <= sig_slot2; sig_head_id_s3 <= sig_head_id2;
            lcx_s3 <= lcx2; lcy_s3 <= lcy2;
            panel_alpha_s3 <= panel_alpha_s2;
            car_hit_s3 <= c_hit_w; car_brk_s3 <= c_brk_w;
            car_sx_s3 <= c_sx_w; car_sy_s3 <= c_sy_w;
            car_rot_s3 <= c_rot_w; car_slot_s3 <= c_slot_w; car_lane_s3 <= c_lane_w;
            ped_hit_s3 <= p_hit_w; ped_walk_s3 <= p_walk_w;
            ped_sx_s3 <= p_sx_w; ped_sy_s3 <= p_sy_w; ped_col_s3 <= p_col_w;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 4: Local Coords, sq6 Distances, Signal/CD/UI Structure Prep
    // =========================================================================
    wire [23:0] stg_col =
        (stage == 3'd0) ? 24'h46eb94 :
        (stage == 3'd1) ? 24'hffcc44 :
        (stage == 3'd2) ? 24'hff5a60 :
                          ((|veh_yellow) ? 24'hffcc44 : 24'h4e616e);

    // 4A. Car local rotated coords & body color
    reg signed [11:0] cdx3, cdy3, clx3, cly3, alx3, aly3;
    reg        c_is_left3, c_prio3;
    reg [23:0] c_body3;
    always @* begin
        cdx3 = {1'b0, x_s3} - car_sx_s3;
        cdy3 = {1'b0, y_s3} - car_sy_s3;
        case (car_rot_s3)
            3'd0: begin clx3 = cdx3;        cly3 = cdy3;        end
            3'd1: begin clx3 = -cdx3;       cly3 = -cdy3;       end
            3'd2: begin clx3 = cdy3;        cly3 = -cdx3;       end
            3'd3: begin clx3 = -cdy3;       cly3 = cdx3;        end
            3'd4: begin clx3 = cdx3 - cdy3; cly3 = cdx3 + cdy3; end
            3'd5: begin clx3 = -cdx3 + cdy3; cly3 = -cdx3 - cdy3; end
            3'd6: begin clx3 = cdx3 + cdy3; cly3 = cdy3 - cdx3; end
            default: begin clx3 = -cdx3 - cdy3; cly3 = cdx3 - cdy3; end
        endcase
        alx3 = (clx3 < 0) ? -clx3 : clx3;
        aly3 = (cly3 < 0) ? -cly3 : cly3;
        c_is_left3 = (car_lane_s3 == 4'd0 || car_lane_s3 == 4'd3 || car_lane_s3 == 4'd6 || car_lane_s3 == 4'd9);
        c_prio3    = (stage == 3'd0 && service_level != 2'd0 && !c_is_left3 && car_slot_s3 == 3'd0 &&
                      ((phase_id == 3'd0 && car_lane_s3 < 4'd6) || (phase_id == 3'd2 && car_lane_s3 >= 4'd6)));
        if (c_prio3)
            c_body3 = (service_level == 2'd2) ? 24'hf2f7fa : 24'hffd24c;
        else if (car_lane_s3 < 4'd6) begin
            case (car_slot_s3[1:0])
                2'd0: c_body3 = 24'h57c0f5;
                2'd1: c_body3 = 24'h3ba3e3;
                2'd2: c_body3 = 24'h78d4fa;
                default: c_body3 = 24'h4bb2eb;
            endcase
        end else begin
            case (car_slot_s3[1:0])
                2'd0: c_body3 = 24'hf59b52;
                2'd1: c_body3 = 24'hfca844;
                2'd2: c_body3 = 24'he87d4c;
                default: c_body3 = 24'hf7b95c;
            endcase
        end
    end

    // 4B. Ped local coords & head_d2
    reg signed [11:0] pdx3, pdy3, apdx3, apdy3, apdy_h3;
    reg [12:0] head_d2_3;
    reg [23:0] p_coat3;
    wire       p_step3 = ped_walk_s3 && (frame_cnt[3] ^ ped_col_s3[0]);
    always @* begin
        pdx3    = {1'b0, x_s3} - {1'b0, ped_sx_s3};
        pdy3    = {1'b0, y_s3} - {1'b0, ped_sy_s3};
        apdx3   = (pdx3 < 0) ? -pdx3 : pdx3;
        apdy3   = (pdy3 < 0) ? -pdy3 : pdy3;
        apdy_h3 = (pdy3 + 12'sd8 < 0) ? -(pdy3 + 12'sd8) : (pdy3 + 12'sd8);
        if (apdx3 <= 12'sd12 && apdy_h3 <= 12'sd12)
            head_d2_3 = {1'b0, sq6(apdx3[5:0])} + {1'b0, sq6(apdy_h3[5:0])};
        else
            head_d2_3 = 13'd999;
        case (ped_col_s3)
            2'd0: p_coat3 = 24'hffe45e;
            2'd1: p_coat3 = 24'hff6f88;
            2'd2: p_coat3 = 24'h5ee8ff;
            default: p_coat3 = 24'hff9a52;
        endcase
    end

    // 4C. Gantry / Signal Lamp sq6 (from registered lcx_s3, lcy_s3 -> < 3.5 ns!) / Countdown box prep
    reg        gantry_v3;
    reg [23:0] gantry_rgb3;
    reg signed [11:0] alcx3, alcy3;
    reg [12:0] lamp_d2_3;
    reg        cd_hit3, cd_en3;
    reg signed [11:0] cbx3, cby3;
    reg [23:0] cd_col3;
    reg [3:0]  cd_t3, cd_o3;

    always @* begin
        gantry_v3    = 1'b0; gantry_rgb3 = 24'd0;
        alcx3        = (lcx_s3 < 0) ? -lcx_s3 : lcx_s3;
        alcy3        = (lcy_s3 < 0) ? -lcy_s3 : lcy_s3;
        lamp_d2_3    = (sig_hit_s3 && alcx3 <= 12'sd12 && alcy3 <= 12'sd12)
                       ? ({1'b0, sq6(alcx3[5:0])} + {1'b0, sq6(alcy3[5:0])})
                       : 13'd999;
        cd_hit3 = 1'b0; cd_en3 = 1'b0; cbx3 = 12'sd0; cby3 = 12'sd0;
        cd_col3 = 24'h4c6270; cd_t3 = 4'd10; cd_o3 = 4'd10;

        if (in_map_s3) begin
            if ((adx_s3 <= 12'sd156 && ady_s3 >= 12'sd199 && ady_s3 <= 12'sd203) ||
                (ady_s3 <= 12'sd156 && adx_s3 >= 12'sd199 && adx_s3 <= 12'sd203)) begin
                gantry_v3   = 1'b1;
                gantry_rgb3 = (ady_s3 == 12'sd201 || adx_s3 == 12'sd201) ? 24'h627785 : 24'h263540;
            end

            // Countdown box select
            if (dx_s3 >= 12'sd120 && dx_s3 < 12'sd166 && dy_s3 >= -12'sd216 && dy_s3 < -12'sd186) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 - 12'sd120; cby3 = dy_s3 + 12'sd216;
                cd_en3  = veh_cd_valid[1]; cd_col3 = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t3   = cd_bcd[7:4]; cd_o3 = cd_bcd[3:0];
            end else if (dx_s3 >= -12'sd166 && dx_s3 < -12'sd120 && dy_s3 >= 12'sd186 && dy_s3 < 12'sd216) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 + 12'sd166; cby3 = dy_s3 - 12'sd186;
                cd_en3  = veh_cd_valid[1]; cd_col3 = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t3   = cd_bcd[7:4]; cd_o3 = cd_bcd[3:0];
            end else if (dx_s3 >= -12'sd224 && dx_s3 < -12'sd178 && dy_s3 >= -12'sd15 && dy_s3 < 12'sd15) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 + 12'sd224; cby3 = dy_s3 + 12'sd15;
                cd_en3  = veh_cd_valid[0]; cd_col3 = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t3   = cd_bcd[7:4]; cd_o3 = cd_bcd[3:0];
            end else if (dx_s3 >= 12'sd178 && dx_s3 < 12'sd224 && dy_s3 >= -12'sd15 && dy_s3 < 12'sd15) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 - 12'sd178; cby3 = dy_s3 + 12'sd15;
                cd_en3  = veh_cd_valid[0]; cd_col3 = (stage == 3'd1) ? 24'hffcc44 : 24'h46eb94;
                cd_t3   = cd_bcd[7:4]; cd_o3 = cd_bcd[3:0];
            end else if (ped_cd_valid && ped_green[0] &&
                         dx_s3 >= 12'sd208 && dx_s3 < 12'sd254 && dy_s3 >= -12'sd172 && dy_s3 < -12'sd142) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 - 12'sd208; cby3 = dy_s3 + 12'sd172;
                cd_en3  = 1'b1; cd_col3 = ped_ew_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t3   = ped_cd_bcd[7:4]; cd_o3 = ped_cd_bcd[3:0];
            end else if (ped_cd_valid && ped_green[0] &&
                         dx_s3 >= -12'sd254 && dx_s3 < -12'sd208 && dy_s3 >= 12'sd142 && dy_s3 < 12'sd172) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 + 12'sd254; cby3 = dy_s3 - 12'sd142;
                cd_en3  = 1'b1; cd_col3 = ped_ew_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t3   = ped_cd_bcd[7:4]; cd_o3 = ped_cd_bcd[3:0];
            end else if (ped_cd_valid && ped_green[1] &&
                         dx_s3 >= -12'sd180 && dx_s3 < -12'sd134 && dy_s3 >= -12'sd226 && dy_s3 < -12'sd196) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 + 12'sd180; cby3 = dy_s3 + 12'sd226;
                cd_en3  = 1'b1; cd_col3 = ped_ns_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t3   = ped_cd_bcd[7:4]; cd_o3 = ped_cd_bcd[3:0];
            end else if (ped_cd_valid && ped_green[1] &&
                         dx_s3 >= 12'sd134 && dx_s3 < 12'sd180 && dy_s3 >= 12'sd196 && dy_s3 < 12'sd226) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 - 12'sd134; cby3 = dy_s3 - 12'sd196;
                cd_en3  = 1'b1; cd_col3 = ped_ns_bright ? 24'h5effa8 : 24'h2ea86a;
                cd_t3   = ped_cd_bcd[7:4]; cd_o3 = ped_cd_bcd[3:0];
            end else if (stage == 3'd2 && dx_s3 >= -12'sd23 && dx_s3 < 12'sd23 && dy_s3 >= -12'sd15 && dy_s3 < 12'sd15) begin
                cd_hit3 = 1'b1; cbx3 = dx_s3 + 12'sd23; cby3 = dy_s3 + 12'sd15;
                cd_en3  = 1'b1; cd_col3 = 24'hff5a60;
                cd_t3   = cd_bcd[7:4]; cd_o3 = cd_bcd[3:0];
            end
        end
    end

    // 4D. Top Countdown Bar + Dashboard Card/Pill Base Color (no blend2, no digits yet!)
    reg        top_v3, panel_v3;
    reg [23:0] top_rgb3, p_bg3, p_fg3, p_fill3, p_bdr3;
    reg        p_in_pill3, p_act3, p_is_bdr3;
    reg [10:0] bar_ew_px, bar_ns_px;

    always @* begin
        top_v3    = 1'b0; top_rgb3 = 24'h0f1922;
        panel_v3  = 1'b0;
        p_bg3     = 24'h0f1922;
        p_fg3     = 24'heef6fa;
        p_fill3   = 24'h1d2e3c;
        p_bdr3    = 24'h2f475b;
        p_in_pill3 = 1'b0; p_act3 = 1'b0; p_is_bdr3 = 1'b0;
        bar_ew_px = (queue_ew >= 8'd36) ? 11'd304 : ({3'd0, queue_ew} << 3) + ({6'd0, queue_ew[7:3]});
        bar_ns_px = (queue_ns >= 8'd36) ? 11'd304 : ({3'd0, queue_ns} << 3) + ({6'd0, queue_ns[7:3]});
        if (bar_ew_px > 11'd304) bar_ew_px = 11'd304;
        if (bar_ns_px > 11'd304) bar_ns_px = 11'd304;

        if (x_s3 < 11'd1050 && y_s3 < 11'd28) begin
            top_v3   = 1'b1;
            top_rgb3 = night_mode ? 24'h0b131a : 24'h0f1922;
            if (y_s3 == 11'd27)
                top_rgb3 = 24'h283d4f;
            else if (x_s3 >= 11'd8 && x_s3 <= 11'd21 && y_s3 >= 11'd7 && y_s3 <= 11'd20)
                top_rgb3 = stg_col;
            else if (x_s3 >= 11'd28 && x_s3 <= 11'd1031 && y_s3 >= 11'd6 && y_s3 <= 11'd21) begin
                if (x_s3 <= 11'd29 || x_s3 >= 11'd1030 || y_s3 <= 11'd7 || y_s3 >= 11'd20)
                    top_rgb3 = 24'h283d4f;
                else if (stage == 3'd3)
                    top_rgb3 = (|veh_yellow) ? (x_s3[5] ? 24'h5c4c20 : 24'h2a2822) : 24'h14202b;
                else if ((x_s3 - 11'd30) < {1'b0, bar_fill_w}) begin
                    if (bar_fill_w >= 10'd4 && (x_s3 - 11'd30) >= ({1'b0, bar_fill_w} - 11'd4))
                        top_rgb3 = 24'hffffff;
                    else if (stage == 3'd0 && service_level == 2'd2)
                        top_rgb3 = (frame_cnt[3] ^ x_s3[5]) ? 24'hff384a : 24'h2c8cff;
                    else if (stage == 3'd0 && service_level == 2'd1)
                        top_rgb3 = 24'hffd24c;
                    else
                        top_rgb3 = stg_col;
                end else begin
                    top_rgb3 = (x_s3 == 11'd280 || x_s3 == 11'd530 || x_s3 == 11'd780) ? 24'h2a3f52 : 24'h16232e;
                end
            end
        end else if (x_s3 >= 11'd1050 && x_s3 < 11'd1400 && y_s3 < 11'd1050) begin
            panel_v3 = 1'b1;
            p_bg3    = 24'h0f1922;

            if (y_s3 <= 11'd56) begin
                p_bg3 = (y_s3 == 11'd56) ? 24'h283d4f : 24'h162430;
                if (px_s3 >= 12'sd14 && px_s3 <= 12'sd20 && y_s3 >= 11'd12 && y_s3 <= 11'd44)
                    p_bg3 = 24'h4cc3f0;
            end else if (px_s3 >= 12'sd12 && px_s3 <= 12'sd337 &&
                         ((y_s3 >= 11'd70  && y_s3 <= 11'd298) ||
                          (y_s3 >= 11'd312 && y_s3 <= 11'd504) ||
                          (y_s3 >= 11'd518 && y_s3 <= 11'd770) ||
                          (y_s3 >= 11'd784 && y_s3 <= 11'd914) ||
                          (y_s3 >= 11'd928 && y_s3 <= 11'd1038))) begin
                if (px_s3 == 12'sd12 || px_s3 == 12'sd337 ||
                    y_s3 == 11'd70  || y_s3 == 11'd298 ||
                    y_s3 == 11'd312 || y_s3 == 11'd504 ||
                    y_s3 == 11'd518 || y_s3 == 11'd770 ||
                    y_s3 == 11'd784 || y_s3 == 11'd914 ||
                    y_s3 == 11'd928 || y_s3 == 11'd1038)
                    p_bg3 = 24'h283d4f;
                else
                    p_bg3 = 24'h162430;
            end

            // Card 1: 4-Segment Stage Bar
            if (y_s3 >= 11'd106 && y_s3 <= 11'd134 && px_s3 >= 12'sd20 && px_s3 <= 12'sd331) begin
                if (px_s3 <= 12'sd97) begin
                    p_in_pill3 = 1'b1; p_act3 = (stage == 3'd0); p_fill3 = 24'h166240; p_bdr3 = 24'h46eb94;
                    p_is_bdr3 = (px_s3 == 12'sd20 || px_s3 == 12'sd97 || y_s3 == 11'd106 || y_s3 == 11'd134);
                end else if (px_s3 <= 12'sd175) begin
                    p_in_pill3 = 1'b1; p_act3 = (stage == 3'd1); p_fill3 = 24'h6e5418; p_bdr3 = 24'hffcc44;
                    p_is_bdr3 = (px_s3 == 12'sd98 || px_s3 == 12'sd175 || y_s3 == 11'd106 || y_s3 == 11'd134);
                end else if (px_s3 <= 12'sd253) begin
                    p_in_pill3 = 1'b1; p_act3 = (stage == 3'd2); p_fill3 = 24'h70222a; p_bdr3 = 24'hff5a60;
                    p_is_bdr3 = (px_s3 == 12'sd176 || px_s3 == 12'sd253 || y_s3 == 11'd106 || y_s3 == 11'd134);
                end else begin
                    p_in_pill3 = 1'b1; p_act3 = (stage == 3'd3); p_fill3 = 24'h634c18; p_bdr3 = 24'hffcc44;
                    p_is_bdr3 = (px_s3 == 12'sd254 || px_s3 == 12'sd331 || y_s3 == 11'd106 || y_s3 == 11'd134);
                end
            end else if (y_s3 >= 11'd210 && y_s3 <= 11'd243) begin
                if (px_s3 >= 12'sd34 && px_s3 <= 12'sd122) begin
                    p_in_pill3 = 1'b1; p_act3 = (stage != 3'd3 && phase_id == 3'd0);
                    p_fill3 = 24'h155070; p_bdr3 = stg_col;
                    p_is_bdr3 = (px_s3 == 12'sd34 || px_s3 == 12'sd122 || y_s3 == 11'd210 || y_s3 == 11'd243);
                end else if (px_s3 >= 12'sd128 && px_s3 <= 12'sd216) begin
                    p_in_pill3 = 1'b1; p_act3 = (stage != 3'd3 && phase_id == 3'd1);
                    p_fill3 = 24'h155070; p_bdr3 = stg_col;
                    p_is_bdr3 = (px_s3 == 12'sd128 || px_s3 == 12'sd216 || y_s3 == 11'd210 || y_s3 == 11'd243);
                end else if (px_s3 >= 12'sd232 && px_s3 <= 12'sd331) begin
                    p_in_pill3 = 1'b1; p_act3 = ped_green[0] || (stage != 3'd3 && phase_id == 3'd4);
                    p_fill3 = 24'h166440; p_bdr3 = 24'h5effa8;
                    p_is_bdr3 = (px_s3 == 12'sd232 || px_s3 == 12'sd331 || y_s3 == 11'd210 || y_s3 == 11'd243);
                end
            end else if (y_s3 >= 11'd251 && y_s3 <= 11'd284) begin
                if (px_s3 >= 12'sd34 && px_s3 <= 12'sd122) begin
                    p_in_pill3 = 1'b1; p_act3 = (stage != 3'd3 && phase_id == 3'd2);
                    p_fill3 = 24'h6d4220; p_bdr3 = stg_col;
                    p_is_bdr3 = (px_s3 == 12'sd34 || px_s3 == 12'sd122 || y_s3 == 11'd251 || y_s3 == 11'd284);
                end else if (px_s3 >= 12'sd128 && px_s3 <= 12'sd216) begin
                    p_in_pill3 = 1'b1; p_act3 = (stage != 3'd3 && phase_id == 3'd3);
                    p_fill3 = 24'h6d4220; p_bdr3 = stg_col;
                    p_is_bdr3 = (px_s3 == 12'sd128 || px_s3 == 12'sd216 || y_s3 == 11'd251 || y_s3 == 11'd284);
                end else if (px_s3 >= 12'sd232 && px_s3 <= 12'sd331) begin
                    p_in_pill3 = 1'b1; p_act3 = ped_green[1] || (stage != 3'd3 && phase_id == 3'd5);
                    p_fill3 = 24'h166440; p_bdr3 = 24'h5effa8;
                    p_is_bdr3 = (px_s3 == 12'sd232 || px_s3 == 12'sd331 || y_s3 == 11'd251 || y_s3 == 11'd284);
                end
            end else if (y_s3 >= 11'd348 && y_s3 <= 11'd385) begin
                if (px_s3 >= 12'sd20 && px_s3 <= 12'sd119) begin
                    p_in_pill3 = 1'b1; p_act3 = (active_plan == 2'd0); p_fill3 = 24'h733824; p_bdr3 = 24'hff8855;
                    p_is_bdr3 = (px_s3 == 12'sd20 || px_s3 == 12'sd119 || y_s3 == 11'd348 || y_s3 == 11'd385);
                end else if (px_s3 >= 12'sd126 && px_s3 <= 12'sd225) begin
                    p_in_pill3 = 1'b1; p_act3 = (active_plan == 2'd1); p_fill3 = 24'h185e4a; p_bdr3 = 24'h46eb94;
                    p_is_bdr3 = (px_s3 == 12'sd126 || px_s3 == 12'sd225 || y_s3 == 11'd348 || y_s3 == 11'd385);
                end else if (px_s3 >= 12'sd232 && px_s3 <= 12'sd331) begin
                    p_in_pill3 = 1'b1; p_act3 = (active_plan == 2'd2); p_fill3 = 24'h5c4a1c; p_bdr3 = 24'hffcc44;
                    p_is_bdr3 = (px_s3 == 12'sd232 || px_s3 == 12'sd331 || y_s3 == 11'd348 || y_s3 == 11'd385);
                end
            end else if (y_s3 >= 11'd396 && y_s3 <= 11'd433) begin
                if (px_s3 >= 12'sd20 && px_s3 <= 12'sd119) begin
                    p_in_pill3 = 1'b1; p_act3 = !adaptive; p_fill3 = 24'h2c485e; p_bdr3 = 24'h8ab4cc;
                    p_is_bdr3 = (px_s3 == 12'sd20 || px_s3 == 12'sd119 || y_s3 == 11'd396 || y_s3 == 11'd433);
                end else if (px_s3 >= 12'sd126 && px_s3 <= 12'sd225) begin
                    p_in_pill3 = 1'b1; p_act3 = adaptive && !ai_active; p_fill3 = 24'h15547a; p_bdr3 = 24'h55ccff;
                    p_is_bdr3 = (px_s3 == 12'sd126 || px_s3 == 12'sd225 || y_s3 == 11'd396 || y_s3 == 11'd433);
                end else if (px_s3 >= 12'sd232 && px_s3 <= 12'sd331) begin
                    p_in_pill3 = 1'b1; p_act3 = adaptive && ai_active;
                    p_fill3 = ai_nn_ready ? 24'h4e2478 : 24'h18586e;
                    p_bdr3  = ai_nn_ready ? 24'hc47eff : 24'h4ee2ff;
                    p_is_bdr3 = (px_s3 == 12'sd232 || px_s3 == 12'sd331 || y_s3 == 11'd396 || y_s3 == 11'd433);
                end
            end else if (y_s3 >= 11'd444 && y_s3 <= 11'd481) begin
                if (px_s3 >= 12'sd20 && px_s3 <= 12'sd119) begin
                    p_in_pill3 = 1'b1; p_act3 = (service_level == 2'd0); p_fill3 = 24'h2a4454; p_bdr3 = 24'h86a8bc;
                    p_is_bdr3 = (px_s3 == 12'sd20 || px_s3 == 12'sd119 || y_s3 == 11'd444 || y_s3 == 11'd481);
                end else if (px_s3 >= 12'sd126 && px_s3 <= 12'sd225) begin
                    p_in_pill3 = 1'b1; p_act3 = (service_level == 2'd1); p_fill3 = 24'h6e5418; p_bdr3 = 24'hffd24c;
                    p_is_bdr3 = (px_s3 == 12'sd126 || px_s3 == 12'sd225 || y_s3 == 11'd444 || y_s3 == 11'd481);
                end else if (px_s3 >= 12'sd232 && px_s3 <= 12'sd331) begin
                    p_in_pill3 = 1'b1; p_act3 = (service_level == 2'd2); p_fill3 = 24'h7a202c; p_bdr3 = 24'hff5566;
                    p_is_bdr3 = (px_s3 == 12'sd232 || px_s3 == 12'sd331 || y_s3 == 11'd444 || y_s3 == 11'd481);
                end
            end else if (y_s3 >= 11'd562 && y_s3 <= 11'd585 && px_s3 >= 12'sd92 && px_s3 <= 12'sd201) begin
                if      (px_s3 <= 12'sd117) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ew == 2'd0); p_fill3 = 24'h284050; p_bdr3 = 24'h82a4b8; p_is_bdr3 = (px_s3==12'sd92||px_s3==12'sd117||y_s3==11'd562||y_s3==11'd585); end
                else if (px_s3 >= 12'sd120 && px_s3 <= 12'sd145) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ew == 2'd1); p_fill3 = 24'h185c48; p_bdr3 = 24'h46eb94; p_is_bdr3 = (px_s3==12'sd120||px_s3==12'sd145||y_s3==11'd562||y_s3==11'd585); end
                else if (px_s3 >= 12'sd148 && px_s3 <= 12'sd173) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ew == 2'd2); p_fill3 = 24'h6b5218; p_bdr3 = 24'hffcc44; p_is_bdr3 = (px_s3==12'sd148||px_s3==12'sd173||y_s3==11'd562||y_s3==11'd585); end
                else if (px_s3 >= 12'sd176) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ew == 2'd3); p_fill3 = 24'h76262e; p_bdr3 = 24'hff6666; p_is_bdr3 = (px_s3==12'sd176||px_s3==12'sd201||y_s3==11'd562||y_s3==11'd585); end
            end else if (y_s3 >= 11'd670 && y_s3 <= 11'd693 && px_s3 >= 12'sd92 && px_s3 <= 12'sd201) begin
                if      (px_s3 <= 12'sd117) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ns == 2'd0); p_fill3 = 24'h284050; p_bdr3 = 24'h82a4b8; p_is_bdr3 = (px_s3==12'sd92||px_s3==12'sd117||y_s3==11'd670||y_s3==11'd693); end
                else if (px_s3 >= 12'sd120 && px_s3 <= 12'sd145) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ns == 2'd1); p_fill3 = 24'h185c48; p_bdr3 = 24'h46eb94; p_is_bdr3 = (px_s3==12'sd120||px_s3==12'sd145||y_s3==11'd670||y_s3==11'd693); end
                else if (px_s3 >= 12'sd148 && px_s3 <= 12'sd173) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ns == 2'd2); p_fill3 = 24'h6b5218; p_bdr3 = 24'hffcc44; p_is_bdr3 = (px_s3==12'sd148||px_s3==12'sd173||y_s3==11'd670||y_s3==11'd693); end
                else if (px_s3 >= 12'sd176) begin p_in_pill3 = 1'b1; p_act3 = (arr_rate_ns == 2'd3); p_fill3 = 24'h76262e; p_bdr3 = 24'hff6666; p_is_bdr3 = (px_s3==12'sd176||px_s3==12'sd201||y_s3==11'd670||y_s3==11'd693); end
            end else if (y_s3 >= 11'd822 && y_s3 <= 11'd857) begin
                if (px_s3 >= 12'sd20 && px_s3 <= 12'sd119) begin
                    p_in_pill3 = 1'b1; p_act3 = pending_ped[0]; p_fill3 = 24'h144c54; p_bdr3 = 24'h46d4cc;
                    p_is_bdr3 = (px_s3 == 12'sd20 || px_s3 == 12'sd119 || y_s3 == 11'd822 || y_s3 == 11'd857);
                end else if (px_s3 >= 12'sd126 && px_s3 <= 12'sd225) begin
                    p_in_pill3 = 1'b1; p_act3 = pending_priority[0]; p_fill3 = 24'h6b4c14; p_bdr3 = 24'hffbf3c;
                    p_is_bdr3 = (px_s3 == 12'sd126 || px_s3 == 12'sd225 || y_s3 == 11'd822 || y_s3 == 11'd857);
                end else if (px_s3 >= 12'sd232 && px_s3 <= 12'sd331) begin
                    p_in_pill3 = 1'b1; p_act3 = pending_priority[2]; p_fill3 = 24'h861826; p_bdr3 = 24'hff4455;
                    p_is_bdr3 = (px_s3 == 12'sd232 || px_s3 == 12'sd331 || y_s3 == 11'd822 || y_s3 == 11'd857);
                end
            end else if (y_s3 >= 11'd864 && y_s3 <= 11'd899) begin
                if (px_s3 >= 12'sd20 && px_s3 <= 12'sd119) begin
                    p_in_pill3 = 1'b1; p_act3 = pending_ped[1]; p_fill3 = 24'h144c54; p_bdr3 = 24'h46d4cc;
                    p_is_bdr3 = (px_s3 == 12'sd20 || px_s3 == 12'sd119 || y_s3 == 11'd864 || y_s3 == 11'd899);
                end else if (px_s3 >= 12'sd126 && px_s3 <= 12'sd225) begin
                    p_in_pill3 = 1'b1; p_act3 = pending_priority[1]; p_fill3 = 24'h6b4c14; p_bdr3 = 24'hffbf3c;
                    p_is_bdr3 = (px_s3 == 12'sd126 || px_s3 == 12'sd225 || y_s3 == 11'd864 || y_s3 == 11'd899);
                end else if (px_s3 >= 12'sd232 && px_s3 <= 12'sd331) begin
                    p_in_pill3 = 1'b1; p_act3 = pending_priority[3]; p_fill3 = 24'h861826; p_bdr3 = 24'hff4455;
                    p_is_bdr3 = (px_s3 == 12'sd232 || px_s3 == 12'sd331 || y_s3 == 11'd864 || y_s3 == 11'd899);
                end
            end

            if (p_in_pill3) begin
                p_bg3 = p_is_bdr3 ? (p_act3 ? p_bdr3 : 24'h2f475b) : (p_act3 ? p_fill3 : 24'h1d2e3c);
                p_fg3 = p_act3 ? 24'hf6fbff : 24'h6d8699;
            end

            if (px_s3 >= 12'sd20 && px_s3 <= 12'sd331 && y_s3 >= 11'd142 && y_s3 <= 11'd198) begin
                if (px_s3 == 12'sd20 || px_s3 == 12'sd331 || y_s3 == 11'd142 || y_s3 == 11'd198)
                    p_bg3 = 24'h283d4f;
                else if (px_s3 <= 12'sd24)
                    p_bg3 = stg_col;
                else
                    p_bg3 = 24'h0d161d;
                p_fg3 = (px_s3 < 12'sd180) ? 24'h8ea7b8 : 24'hc8dce8;
            end
            if (px_s3 >= 12'sd21 && px_s3 <= 12'sd26 && y_s3 >= 11'd224 && y_s3 <= 11'd229)
                p_bg3 = 24'h57c0f5;
            if (px_s3 >= 12'sd21 && px_s3 <= 12'sd26 && y_s3 >= 11'd265 && y_s3 <= 11'd270)
                p_bg3 = 24'hf59b52;
            if (px_s3 == 12'sd224 && ((y_s3 >= 11'd214 && y_s3 <= 11'd239) || (y_s3 >= 11'd255 && y_s3 <= 11'd280)))
                p_bg3 = 24'h2d4356;

            if (px_s3 >= 12'sd22 && px_s3 <= 12'sd33 && y_s3 >= 11'd568 && y_s3 <= 11'd579)
                p_bg3 = 24'h57c0f5;
            if (px_s3 >= 12'sd22 && px_s3 <= 12'sd33 && y_s3 >= 11'd676 && y_s3 <= 11'd687)
                p_bg3 = 24'hf59b52;

            if (px_s3 >= 12'sd22 && px_s3 <= 12'sd329 && y_s3 >= 11'd596 && y_s3 <= 11'd608) begin
                if (px_s3 == 12'sd22 || px_s3 == 12'sd329 || y_s3 == 11'd596 || y_s3 == 11'd608)
                    p_bg3 = 24'h283d4f;
                else if ((px_s3 - 12'sd24) < {1'b0, bar_ew_px} && px_s3 >= 12'sd24)
                    p_bg3 = 24'h57c0f5;
                else
                    p_bg3 = 24'h0d161d;
            end
            if (px_s3 >= 12'sd22 && px_s3 <= 12'sd329 && y_s3 >= 11'd616 && y_s3 <= 11'd642) begin
                p_bg3 = (px_s3 == 12'sd22 || px_s3 == 12'sd329 || y_s3 == 11'd616 || y_s3 == 11'd642)
                        ? 24'h1f3242 : ((px_s3 == 12'sd175 && y_s3 >= 11'd620 && y_s3 <= 11'd638) ? 24'h263c4e : 24'h111d27);
                p_fg3 = 24'h7691a4;
            end
            if (px_s3 >= 12'sd22 && px_s3 <= 12'sd329 && y_s3 >= 11'd704 && y_s3 <= 11'd716) begin
                if (px_s3 == 12'sd22 || px_s3 == 12'sd329 || y_s3 == 11'd704 || y_s3 == 11'd716)
                    p_bg3 = 24'h283d4f;
                else if ((px_s3 - 12'sd24) < {1'b0, bar_ns_px} && px_s3 >= 12'sd24)
                    p_bg3 = 24'hf59b52;
                else
                    p_bg3 = 24'h0d161d;
            end
            if (px_s3 >= 12'sd22 && px_s3 <= 12'sd329 && y_s3 >= 11'd724 && y_s3 <= 11'd750) begin
                p_bg3 = (px_s3 == 12'sd22 || px_s3 == 12'sd329 || y_s3 == 11'd724 || y_s3 == 11'd750)
                        ? 24'h1f3242 : ((px_s3 == 12'sd175 && y_s3 >= 11'd728 && y_s3 <= 11'd746) ? 24'h263c4e : 24'h111d27);
                p_fg3 = 24'h7691a4;
            end
        end
    end

    // Stage 4 registers
    reg [10:0] y_s4;
    reg signed [11:0] px_s4;
    reg [23:0] base_rgb_s4;
    reg [1:0]  panel_alpha_s4;
    reg        car_hit_s4, car_brk_s4, c_is_left_s4, c_prio_s4;
    reg [2:0]  car_rot_s4;
    reg [23:0] c_body_s4;
    reg signed [11:0] clx_s4, cly_s4, alx_s4, aly_s4;
    reg        ped_hit_s4, p_step_s4;
    reg signed [11:0] pdx_s4, pdy_s4, apdx_s4, apdy_s4;
    reg [12:0] head_d2_s4;
    reg [23:0] p_coat_s4;
    reg        gantry_v_s4, sig_hit_s4, sig_bdr_s4, sig_is_ew_s4;
    reg [23:0] gantry_rgb_s4;
    reg [1:0]  sig_slot_s4, sig_head_id_s4;
    reg signed [11:0] lcx_s4, lcy_s4;
    reg [12:0] lamp_d2_s4;
    reg        cd_hit_s4, cd_en_s4;
    reg signed [11:0] cbx_s4, cby_s4;
    reg [23:0] cd_col_s4;
    reg [3:0]  cd_t_s4, cd_o_s4;
    reg        top_v_s4, panel_v_s4;
    reg [23:0] top_rgb_s4, p_bg_s4, p_fg_s4;

    always @(posedge clk) begin
        if (reset) begin
            y_s4 <= 11'd0; px_s4 <= 12'sd0;
            base_rgb_s4 <= 24'd0; panel_alpha_s4 <= 2'd0;
            car_hit_s4 <= 1'b0; car_brk_s4 <= 1'b0; c_is_left_s4 <= 1'b0; c_prio_s4 <= 1'b0;
            car_rot_s4 <= 3'd0; c_body_s4 <= 24'd0;
            clx_s4 <= 12'sd0; cly_s4 <= 12'sd0; alx_s4 <= 12'sd0; aly_s4 <= 12'sd0;
            ped_hit_s4 <= 1'b0; p_step_s4 <= 1'b0;
            pdx_s4 <= 12'sd0; pdy_s4 <= 12'sd0; apdx_s4 <= 12'sd0; apdy_s4 <= 12'sd0;
            head_d2_s4 <= 13'd999; p_coat_s4 <= 24'd0;
            gantry_v_s4 <= 1'b0; gantry_rgb_s4 <= 24'd0;
            sig_hit_s4 <= 1'b0; sig_bdr_s4 <= 1'b0; sig_is_ew_s4 <= 1'b0;
            sig_slot_s4 <= 2'd0; sig_head_id_s4 <= 2'd0;
            lcx_s4 <= 12'sd0; lcy_s4 <= 12'sd0; lamp_d2_s4 <= 13'd999;
            cd_hit_s4 <= 1'b0; cd_en_s4 <= 1'b0; cbx_s4 <= 12'sd0; cby_s4 <= 12'sd0;
            cd_col_s4 <= 24'd0; cd_t_s4 <= 4'd0; cd_o_s4 <= 4'd0;
            top_v_s4 <= 1'b0; panel_v_s4 <= 1'b0;
            top_rgb_s4 <= 24'd0; p_bg_s4 <= 24'd0; p_fg_s4 <= 24'd0;
        end else begin
            y_s4 <= y_s3; px_s4 <= px_s3;
            base_rgb_s4 <= cw_ovl_v_s3 ? cw_ovl_rgb_s3 : (road_arrow_s3 ? col_mark : base_rgb_s3);
            panel_alpha_s4 <= panel_alpha_s3;
            car_hit_s4 <= car_hit_s3; car_brk_s4 <= car_brk_s3;
            c_is_left_s4 <= c_is_left3; c_prio_s4 <= c_prio3;
            car_rot_s4 <= car_rot_s3; c_body_s4 <= c_body3;
            clx_s4 <= clx3; cly_s4 <= cly3; alx_s4 <= alx3; aly_s4 <= aly3;
            ped_hit_s4 <= ped_hit_s3; p_step_s4 <= p_step3;
            pdx_s4 <= pdx3; pdy_s4 <= pdy3; apdx_s4 <= apdx3; apdy_s4 <= apdy3;
            head_d2_s4 <= head_d2_3; p_coat_s4 <= p_coat3;
            gantry_v_s4 <= gantry_v3; gantry_rgb_s4 <= gantry_rgb3;
            sig_hit_s4 <= sig_hit_s3; sig_bdr_s4 <= sig_bdr_s3; sig_is_ew_s4 <= sig_is_ew_s3;
            sig_slot_s4 <= sig_slot_s3; sig_head_id_s4 <= sig_head_id_s3;
            lcx_s4 <= lcx_s3; lcy_s4 <= lcy_s3; lamp_d2_s4 <= lamp_d2_3;
            cd_hit_s4 <= cd_hit3; cd_en_s4 <= cd_en3; cbx_s4 <= cbx3; cby_s4 <= cby3;
            cd_col_s4 <= cd_col3; cd_t_s4 <= cd_t3; cd_o_s4 <= cd_o3;
            top_v_s4 <= top_v3; panel_v_s4 <= panel_v3;
            top_rgb_s4 <= top_rgb3; p_bg_s4 <= p_bg3; p_fg_s4 <= p_fg3;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 5: Ultra-Shallow Final Layer Color Decoders
    // =========================================================================
    // 5A. Car pixel decoder
    reg        car_v_w;
    reg [23:0] car_rgb_w;
    always @* begin
        car_v_w   = 1'b0;
        car_rgb_w = 24'd0;
        if (car_hit_s4) begin
            if (car_rot_s4 < 3'd4) begin
                if (alx_s4 <= 12'sd17 && aly_s4 <= 12'sd10 && (alx_s4 + aly_s4) <= 12'sd25) begin
                    car_v_w = 1'b1;
                    if (alx_s4 >= 12'sd16 || aly_s4 >= 12'sd9 || (alx_s4 + aly_s4) == 12'sd25)
                        car_rgb_w = 24'h131e26;
                    else if (clx_s4 >= 12'sd14 && clx_s4 <= 12'sd15 && (aly_s4 >= 12'sd5 && aly_s4 <= 12'sd8)) begin
                        if (c_is_left_s4 && cly_s4 < 0 && frame_cnt[4])
                            car_rgb_w = 24'hffa812;
                        else
                            car_rgb_w = 24'hfff9d4;
                    end else if (clx_s4 >= -12'sd15 && clx_s4 <= -12'sd14 && aly_s4 <= 12'sd8) begin
                        if (car_brk_s4)
                            car_rgb_w = 24'hff2838;
                        else if (aly_s4 >= 12'sd5)
                            car_rgb_w = 24'h9e323b;
                        else
                            car_rgb_w = c_body_s4;
                    end else if (clx_s4 >= 12'sd4 && clx_s4 <= 12'sd9 && aly_s4 <= 12'sd7) begin
                        car_rgb_w = (clx_s4 >= 12'sd6 && clx_s4 <= 12'sd7 && cly_s4 >= -12'sd5 && cly_s4 <= -12'sd3)
                                    ? 24'h9cdbf0 : 24'h223644;
                    end else if (clx_s4 >= -12'sd11 && clx_s4 <= -12'sd8 && aly_s4 <= 12'sd6) begin
                        car_rgb_w = 24'h223644;
                    end else if (c_prio_s4 && service_level == 2'd2 &&
                                 clx_s4 >= -12'sd2 && clx_s4 <= 12'sd2 && aly_s4 <= 12'sd5) begin
                        car_rgb_w = (cly_s4 < 0) ? (frame_cnt[3] ? 24'hff2244 : 24'h2288ff)
                                                 : (frame_cnt[3] ? 24'h2288ff : 24'hff2244);
                    end else begin
                        car_rgb_w = c_body_s4;
                    end
                end else if (night_mode && !car_brk_s4 &&
                             clx_s4 >= 12'sd18 && clx_s4 <= 12'sd45 &&
                             aly_s4 <= (12'sd6 + ((clx_s4 - 12'sd16) >> 2))) begin
                    car_v_w   = 1'b1;
                    car_rgb_w = (clx_s4 < 12'sd26) ? 24'hc4d0a0 :
                                (clx_s4 < 12'sd36) ? 24'h748874 : 24'h42545a;
                end
            end else begin
                if (alx_s4 <= 12'sd24 && aly_s4 <= 12'sd14 && (alx_s4 + aly_s4) <= 12'sd35) begin
                    car_v_w = 1'b1;
                    if (alx_s4 >= 12'sd22 || aly_s4 >= 12'sd12 || (alx_s4 + aly_s4) >= 12'sd34)
                        car_rgb_w = 24'h131e26;
                    else if (clx_s4 >= 12'sd18 && aly_s4 >= 12'sd6)
                        car_rgb_w = (c_is_left_s4 && cly_s4 < 0 && frame_cnt[4]) ? 24'hffa812 : 24'hfff9d4;
                    else if (clx_s4 <= -12'sd18 && aly_s4 >= 12'sd6)
                        car_rgb_w = car_brk_s4 ? 24'hff2838 : 24'h9e323b;
                    else if (clx_s4 >= 12'sd5 && clx_s4 <= 12'sd12 && aly_s4 <= 12'sd10)
                        car_rgb_w = 24'h223644;
                    else if (clx_s4 <= -12'sd11 && clx_s4 >= -12'sd16 && aly_s4 <= 12'sd8)
                        car_rgb_w = 24'h223644;
                    else
                        car_rgb_w = c_body_s4;
                end
            end
        end
    end

    // 5B. Pedestrian pixel decoder
    reg        ped_v_w;
    reg [23:0] ped_rgb_w;
    always @* begin
        ped_v_w   = 1'b0;
        ped_rgb_w = 24'd0;
        if (ped_hit_s4) begin
            if (head_d2_s4 <= 13'd30) begin
                ped_v_w   = 1'b1;
                ped_rgb_w = (head_d2_s4 >= 13'd20) ? 24'h121c24 :
                            (pdy_s4 <= -12'sd10) ? 24'h2c2420 : 24'hffe2c0;
            end else if (pdy_s4 >= -12'sd3 && pdy_s4 <= 12'sd6 && apdx_s4 <= 12'sd9 && (apdx_s4 + apdy_s4) <= 12'sd14) begin
                ped_v_w   = 1'b1;
                ped_rgb_w = (pdy_s4 == -12'sd3 || pdy_s4 == 12'sd6 || apdx_s4 == 12'sd9 || (apdx_s4 + apdy_s4) == 12'sd14)
                            ? 24'h121c24 : p_coat_s4;
            end else if (pdy_s4 >= 12'sd7 && pdy_s4 <= 12'sd13) begin
                if (p_step_s4) begin
                    if ((pdx_s4 >= -12'sd6 && pdx_s4 <= -12'sd1) ||
                        (pdx_s4 >=  12'sd2 && pdx_s4 <=  12'sd7 && pdy_s4 <= 12'sd10)) begin
                        ped_v_w   = 1'b1;
                        ped_rgb_w = (pdy_s4 >= 12'sd12 || apdx_s4 >= 12'sd6) ? 24'h121c24 : 24'h263848;
                    end
                end else begin
                    if ((pdx_s4 >= -12'sd6 && pdx_s4 <= -12'sd1 && pdy_s4 <= 12'sd10) ||
                        (pdx_s4 >=  12'sd2 && pdx_s4 <=  12'sd7)) begin
                        ped_v_w   = 1'b1;
                        ped_rgb_w = (pdy_s4 >= 12'sd12 || apdx_s4 >= 12'sd6) ? 24'h121c24 : 24'h263848;
                    end
                end
            end
        end
    end

    // 5C. Overlay (gantry + signal lamp + countdown digits)
    reg        ovl_v_w, lamp_on4;
    reg [23:0] ovl_rgb_w;
    always @* begin
        ovl_v_w   = gantry_v_s4;
        ovl_rgb_w = gantry_rgb_s4;
        lamp_on4  = 1'b0;

        if (sig_hit_s4) begin
            ovl_v_w   = 1'b1;
            ovl_rgb_w = sig_bdr_s4 ? 24'h3e5260 : 24'h1b2730;
            if (lamp_d2_s4 <= 13'd64) begin
                case (sig_slot_s4)
                    2'd0: lamp_on4 = sig_is_ew_s4 ? ((|veh_red[1:0]) && !(|veh_green[1:0]) && !(|veh_yellow[1:0]))
                                                  : ((|veh_red[3:2]) && !(|veh_green[3:2]) && !(|veh_yellow[3:2]));
                    2'd1: lamp_on4 = sig_is_ew_s4 ? (|veh_yellow[1:0]) : (|veh_yellow[3:2]);
                    2'd2: lamp_on4 = sig_is_ew_s4 ? veh_green[0] : veh_green[2];
                    default: lamp_on4 = sig_is_ew_s4 ? veh_green[1] : veh_green[3];
                endcase
                if (sig_slot_s4 == 2'd3) begin
                    ovl_rgb_w = 24'h26353e;
                    case (sig_head_id_s4)
                        2'd0: if (lens_left_arrow(lcx_s4, lcy_s4))    ovl_rgb_w = lamp_on4 ? 24'h46eb94 : 24'h344854;
                        2'd1: if (lens_left_arrow(-lcx_s4, -lcy_s4))  ovl_rgb_w = lamp_on4 ? 24'h46eb94 : 24'h344854;
                        2'd2: if (lens_left_arrow(-lcx_s4, lcy_s4))   ovl_rgb_w = lamp_on4 ? 24'h46eb94 : 24'h344854;
                        default: if (lens_left_arrow(lcx_s4, -lcy_s4)) ovl_rgb_w = lamp_on4 ? 24'h46eb94 : 24'h344854;
                    endcase
                end else begin
                    if (!lamp_on4)              ovl_rgb_w = 24'h2c3b44;
                    else if (sig_slot_s4 == 2'd0) ovl_rgb_w = 24'hff5a60;
                    else if (sig_slot_s4 == 2'd1) ovl_rgb_w = 24'hffcc44;
                    else                          ovl_rgb_w = 24'h46eb94;
                end
            end
        end

        if (cd_hit_s4) begin
            ovl_v_w = 1'b1;
            if (cbx_s4 == 0 || cbx_s4 == 45 || cby_s4 == 0 || cby_s4 == 29)
                ovl_rgb_w = cd_en_s4 ? cd_col_s4 : 24'h344856;
            else if (digit14x22(cbx_s4 - 12'sd7,  cby_s4 - 12'sd4, cd_en_s4 ? cd_t_s4 : 4'd10) ||
                     digit14x22(cbx_s4 - 12'sd25, cby_s4 - 12'sd4, cd_en_s4 ? cd_o_s4 : 4'd10))
                ovl_rgb_w = cd_en_s4 ? cd_col_s4 : 24'h4c6270;
            else
                ovl_rgb_w = 24'h0d161d;
        end
    end

    // 5D. UI final blend2 + dashboard live digits
    reg        ui_v_w;
    reg [23:0] ui_rgb_w;
    always @* begin
        ui_v_w   = top_v_s4 || panel_v_s4;
        ui_rgb_w = top_rgb_s4;
        if (panel_v_s4) begin
            ui_rgb_w = blend2(p_bg_s4, p_fg_s4, panel_alpha_s4);

            if (y_s4 >= 11'd147 && y_s4 < 11'd193 && px_s4 >= 12'sd204 && px_s4 < 12'sd278) begin
                if (digit26x46(px_s4 - 12'sd206, {1'b0, y_s4} - 12'sd147, (stage == 3'd3) ? 4'd10 : cd_bcd[7:4]) ||
                    digit26x46(px_s4 - 12'sd240, {1'b0, y_s4} - 12'sd147, (stage == 3'd3) ? 4'd10 : cd_bcd[3:0]))
                    ui_rgb_w = stg_col;
            end
            if (y_s4 >= 11'd556 && y_s4 < 11'd586 && px_s4 >= 12'sd258 && px_s4 < 12'sd330) begin
                if ((qew_bcd[11:8] != 4'd0 && digit18x30(px_s4 - 12'sd262, {1'b0, y_s4} - 12'sd556, qew_bcd[11:8])) ||
                    (qew_bcd[11:4] != 8'd0 && digit18x30(px_s4 - 12'sd284, {1'b0, y_s4} - 12'sd556, qew_bcd[7:4])) ||
                    digit18x30(px_s4 - 12'sd306, {1'b0, y_s4} - 12'sd556, qew_bcd[3:0]))
                    ui_rgb_w = 24'h7ee0ff;
            end
            if (y_s4 >= 11'd622 && y_s4 < 11'd636) begin
                if (digit10x14(px_s4 - 12'sd76,  {1'b0, y_s4} - 12'sd622, qew_str_bcd[7:4]) ||
                    digit10x14(px_s4 - 12'sd89,  {1'b0, y_s4} - 12'sd622, qew_str_bcd[3:0]) ||
                    digit10x14(px_s4 - 12'sd232, {1'b0, y_s4} - 12'sd622, qew_lft_bcd[7:4]) ||
                    digit10x14(px_s4 - 12'sd245, {1'b0, y_s4} - 12'sd622, qew_lft_bcd[3:0]))
                    ui_rgb_w = 24'h8ab8d0;
            end
            if (y_s4 >= 11'd664 && y_s4 < 11'd694 && px_s4 >= 12'sd258 && px_s4 < 12'sd330) begin
                if ((qns_bcd[11:8] != 4'd0 && digit18x30(px_s4 - 12'sd262, {1'b0, y_s4} - 12'sd664, qns_bcd[11:8])) ||
                    (qns_bcd[11:4] != 8'd0 && digit18x30(px_s4 - 12'sd284, {1'b0, y_s4} - 12'sd664, qns_bcd[7:4])) ||
                    digit18x30(px_s4 - 12'sd306, {1'b0, y_s4} - 12'sd664, qns_bcd[3:0]))
                    ui_rgb_w = 24'hffb86c;
            end
            if (y_s4 >= 11'd730 && y_s4 < 11'd744) begin
                if (digit10x14(px_s4 - 12'sd76,  {1'b0, y_s4} - 12'sd730, qns_str_bcd[7:4]) ||
                    digit10x14(px_s4 - 12'sd89,  {1'b0, y_s4} - 12'sd730, qns_str_bcd[3:0]) ||
                    digit10x14(px_s4 - 12'sd232, {1'b0, y_s4} - 12'sd730, qns_lft_bcd[7:4]) ||
                    digit10x14(px_s4 - 12'sd245, {1'b0, y_s4} - 12'sd730, qns_lft_bcd[3:0]))
                    ui_rgb_w = 24'hc4a07e;
            end
        end
    end

    // Stage 5 registers
    reg        ui_v_s5, ovl_v_s5, ped_v_s5, car_v_s5;
    reg [23:0] ui_rgb_s5, ovl_rgb_s5, ped_rgb_s5, car_rgb_s5, base_rgb_s5;

    always @(posedge clk) begin
        if (reset) begin
            ui_v_s5 <= 1'b0; ovl_v_s5 <= 1'b0; ped_v_s5 <= 1'b0; car_v_s5 <= 1'b0;
            ui_rgb_s5 <= 24'd0; ovl_rgb_s5 <= 24'd0; ped_rgb_s5 <= 24'd0;
            car_rgb_s5 <= 24'd0; base_rgb_s5 <= 24'd0;
        end else begin
            ui_v_s5     <= ui_v_w;
            ui_rgb_s5   <= ui_rgb_w;
            ovl_v_s5    <= ovl_v_w;
            ovl_rgb_s5  <= ovl_rgb_w;
            ped_v_s5    <= ped_v_w;
            ped_rgb_s5  <= ped_rgb_w;
            car_v_s5    <= car_v_w;
            car_rgb_s5  <= car_rgb_w;
            base_rgb_s5 <= base_rgb_s4;
        end
    end

    // =========================================================================
    // PIPELINE STAGE 6 (posedge clk): Final Z-Order Composite Output
    // =========================================================================
    always @(posedge clk) begin
        if (reset) begin
            rgb <= 24'd0;
        end else if (ui_v_s5) begin
            rgb <= ui_rgb_s5;
        end else if (ovl_v_s5) begin
            rgb <= ovl_rgb_s5;
        end else if (ped_v_s5) begin
            rgb <= ped_rgb_s5;
        end else if (car_v_s5) begin
            rgb <= car_rgb_s5;
        end else begin
            rgb <= base_rgb_s5;
        end
    end
endmodule
`default_nettype wire
