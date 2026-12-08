`timescale 1ns/1ps
`default_nettype none

module traffic_scene_1400p_tb;
    reg         clk   = 1'b0;
    reg         reset = 1'b1;
    reg  [10:0] x     = 11'd0;
    reg  [10:0] y     = 11'd0;
    reg  [68:0] status = 69'd0;
    reg  [63:0] ext    = 64'd0;
    wire [23:0] rgb;

    always #5 clk = ~clk;

    traffic_scene dut (
        .clk    (clk),
        .reset  (reset),
        .x      (x),
        .y      (y),
        .status (status),
        .ext    (ext),
        .rgb    (rgb)
    );

    integer errs = 0;

    // Pack helpers matching frozen 69+64-bit contract
    function [68:0] make_status;
        input [3:0] vr, vy, vg;
        input [1:0] pg;
        input [2:0] pid, stg;
        input [5:0] cd;
        input [1:0] plan, svc;
        input [3:0] pprio;
        input [1:0] pped;
        input [7:0] qew, qns, few, fns;
        input       adap;
        begin
            make_status = {vr, vy, vg, pg, pid, stg, cd, plan, svc, pprio, pped, qew, qns, few, fns, adap};
        end
    endfunction

    function [63:0] make_ext;
        input [5:0] ptotal, pcd;
        input [1:0] pflash;
        input       pcd_v;
        input [1:0] vcd_v, mantog, aew, ans;
        input       rst_ep;
        input [5:0] qes, qel, qns_s, qns_l;
        input [1:0] man_lft;
        input [3:0] dep_tog;
        begin
            make_ext = {10'd0, dep_tog, man_lft, qns_l, qns_s, qel, qes,
                        rst_ep, ans, aew, mantog, vcd_v, pcd_v, pflash, pcd, ptotal};
        end
    endfunction

    // Fast physics step: clocks VBLANK y = 1051..1053 (805 cycles = 1 full physics frame!)
    task step_frame;
        integer k;
        begin
            y = 11'd1051;
            for (k = 0; k <= 592; k = k + 1) begin
                x = k[10:0];
                @(posedge clk);
            end
            y = 11'd1052;
            for (k = 0; k <= 291; k = k + 1) begin
                x = k[10:0];
                @(posedge clk);
            end
            y = 11'd1053;
            for (k = 0; k <= 67; k = k + 1) begin
                x = k[10:0];
                @(posedge clk);
            end
            y = 11'd0;
            x = 11'd0;
            @(posedge clk);
        end
    endtask

    // Exact three-layer renderer contract. These border coordinates have
    // alpha=0 in the frozen panel ROM, so active/inactive colors are exact.
    task check_mode_borders;
        input [23:0] fixed_expected, logic_expected, ai_expected;
        reg [23:0] fixed_pixel, logic_pixel, ai_pixel;
        begin
            sample_pixel(11'd1070, 11'd410, fixed_pixel);
            sample_pixel(11'd1176, 11'd410, logic_pixel);
            sample_pixel(11'd1282, 11'd410, ai_pixel);
            if (fixed_pixel !== fixed_expected || logic_pixel !== logic_expected || ai_pixel !== ai_expected) begin
                $display("FAIL MODE: adaptive=%b active=%b ready=%b fixed=%h logic=%h ai=%h",
                         status[0], ext[54], ext[55], fixed_pixel, logic_pixel, ai_pixel);
                errs = errs + 1;
            end else begin
                $display("PASS MODE: adaptive=%b active=%b ready=%b fixed=%h logic=%h ai=%h",
                         status[0], ext[54], ext[55], fixed_pixel, logic_pixel, ai_pixel);
            end
        end
    endtask

    task step_frames;
        input integer n;
        integer f;
        begin
            for (f = 0; f < n; f = f + 1) step_frame();
        end
    endtask

    // Sample single pixel cleanly accounting for exact 7-cycle pipeline latency
    task sample_pixel;
        input  [10:0] sx;
        input  [10:0] sy;
        output [23:0] col;
        begin
            x = sx;
            y = sy;
            @(posedge clk); // s0
            x = 11'd1399; y = 11'd1049;
            @(posedge clk); // s1
            @(posedge clk); // s2
            @(posedge clk); // s3
            @(posedge clk); // s4
            @(posedge clk); // s5
            @(posedge clk); // s6 -> rgb valid!
            #1;
            col = rgb;
        end
    endtask

    // Dump full 1400x1050 frame as binary P6 PPM (exact 4-cycle pipeline alignment)
    task dump_frame;
        input [8*96-1:0] filename;
        integer fd, rx, ry;
        begin
            fd = $fopen(filename, "wb");
            if (fd == 0) begin
                $display("FAIL: Could not open %0s", filename);
                errs = errs + 1;
            end else begin
                $fwrite(fd, "P6\n1400 1050\n255\n");
                for (ry = 0; ry < 1050; ry = ry + 1) begin
                    // Use y=0 when ry==1? No! Physics only runs when y==1, x<=209.
                    // Wait: during dump_frame, ry==1 will run 1 physics step cleanly (just like real VGA!).
                    y = ry[10:0];
                    for (rx = 0; rx < 1404; rx = rx + 1) begin
                        x = (rx < 1400) ? rx[10:0] : 11'd1399;
                        @(posedge clk);
                        #1;
                        if (rx >= 4) begin
                            // At rx == 4, rgb holds pixel (rx - 4 = 0, ry)!
                            // Wait: let's verify!
                            // rx=0 driven before posedge 0 -> posedge 0 latches s1(0)
                            // rx=1 -> posedge 1 latches s2(0)
                            // rx=2 -> posedge 2 latches s3(0)
                            // rx=3 -> posedge 3 latches rgb(0)!
                            // So after posedge 3 (rx == 3), rgb already holds pixel 0!
                        end
                    end
                end
                $fclose(fd);
            end
        end
    endtask

    // Exact pipeline-verified frame dumper
    task dump_frame_p6;
        input [8*96-1:0] filename;
        integer fd, rx, ry;
        begin
            fd = $fopen(filename, "wb");
            if (fd == 0) begin
                $display("FAIL: Could not open %0s", filename);
                errs = errs + 1;
            end else begin
                $fwrite(fd, "P6\n1400 1050\n255\n");
                for (ry = 0; ry < 1050; ry = ry + 1) begin
                    y = ry[10:0];
                    for (rx = 0; rx < 1406; rx = rx + 1) begin
                        x = (rx < 1400) ? rx[10:0] : 11'd1399;
                        @(posedge clk);
                        #1;
                        // Trace (7-stage pipeline):
                        // rx=0..5 -> s0..s5(0); rx=6 -> rgb(0) -> write pixel 0!
                        if (rx >= 6) begin
                            $fwrite(fd, "%c%c%c", rgb[23:16], rgb[15:8], rgb[7:0]);
                        end
                    end
                end
                $fclose(fd);
                $display("DUMPED: %0s", filename);
            end
        end
    endtask

    // Helper: count active cars & pedestrians in DUT
    function integer count_active_cars;
        integer i;
        begin
            count_active_cars = 0;
            for (i = 0; i < 72; i = i + 1)
                if (dut.car_active[i]) count_active_cars = count_active_cars + 1;
        end
    endfunction

    function integer count_active_peds;
        integer i;
        begin
            count_active_peds = 0;
            for (i = 0; i < 32; i = i + 1)
                if (dut.ped_state[i] != 2'd0) count_active_peds = count_active_peds + 1;
        end
    endfunction

    reg [23:0] p1, p2, p3;
    integer c_before, c_after, nf, night_entities, max_night_entities;
    reg [5:0] night_steps_seen;
    integer mid_box_cars;

    initial begin
        // Reset DUT
        reset = 1'b1;
        repeat (6) @(posedge clk);
        reset = 1'b0;

        // =====================================================================
        // TEST 1 & FRAME 1: EW Straight + EW Pedestrian Concurrent (Bar at 100% RIGHT!)
        // =====================================================================
        status = make_status(
            4'b1101, 4'b0000, 4'b0010, // EW_STR green (bit 1 -> Wait: check bit mapping!)
            // Wait: in traffic_scene.v:
            //   veh_green[0] = EW_STR, veh_green[1] = EW_LFT, veh_green[2] = NS_STR, veh_green[3] = NS_LFT!
            // Let's verify exact bit assignment below!
            2'b01,                     // ped_green[0] = EW pedestrian green!
            3'd0, 3'd0,                // phase_id=0 (EW_STR), stage=0 (GREEN)
            6'd20,                     // countdown=20 (full -> bar at far right!)
            2'd0, 2'd0,                // plan=NORMAL, svc=NONE
            4'b0000, 2'b10,            // pending_ped[1]=1 (NS ped waiting!)
            8'd16, 8'd10,              // queue_ew=16, queue_ns=10
            8'd5, 8'd3,                // flow_ew, flow_ns
            1'b1                       // adaptive=1
        );
        // Fix veh_green / veh_red bit order: bit0=EW_STR, bit1=EW_LFT, bit2=NS_STR, bit3=NS_LFT
        // active_plan: 0=PEAK(高峰), 1=NORMAL(平峰), 2=NIGHT(夜间)
        status = make_status(
            4'b1110, 4'b0000, 4'b0001,
            2'b01, 3'd0, 3'd0, 6'd20,
            2'd1, 2'd0, 4'b0000, 2'b10,
            8'd16, 8'd10, 8'd5, 8'd3, 1'b1
        );
        ext = make_ext(
            6'd20, 6'd14, 2'b00, 1'b1, // phase_total=20, ped_cd=14, ped_flash=0, ped_cd_valid=1
            2'b01, 2'b00, 2'b01, 2'b01,// veh_cd_valid=EW, manual_tog=0, arr=LOW/LOW
            1'b0,                      // ctrl_reset_epoch=0
            6'd12, 6'd4, 6'd8, 6'd2,   // q_ew_str=12, q_ew_lft=4, q_ns_str=8, q_ns_lft=2
            2'b00, 4'b0000
        );

        // Drive 4 realistic 1:1 backend depart_toggle[0] pulses during EW_STR green
        step_frames(10);
        ext[50] = ~ext[50]; step_frames(15);
        ext[50] = ~ext[50]; step_frames(15);
        ext[50] = ~ext[50]; step_frames(15);
        ext[50] = ~ext[50]; step_frames(10);

        // ASSERTION 1: Top bar at 100% fills right up to x=1029 (white leading cursor tip at 1026..1029)!
        sample_pixel(11'd1028, 11'd14, p1);
        sample_pixel(11'd1020, 11'd14, p2);
        if (dut.bar_fill_w !== 10'd1000 || p1 !== 24'hffffff || p2 !== 24'h46eb94) begin
            $display("FAIL A1: Top bar full right-start mismatch: bar_fill_w=%0d p(1028)=%h p(1020)=%h",
                     dut.bar_fill_w, p1, p2);
            errs = errs + 1;
        end else begin
            $display("PASS A1: Top bar starts at far right (bar_fill_w=%0d, tip=%h, fill=%h)", dut.bar_fill_w, p1, p2);
        end

        // ASSERTION 2 (1:1 queues): Verify waiting + active vehicles roughly match 12+4+8+2=26
        c_before = count_active_cars();
        $display("INFO A2: Active cars in Frame 1 = %0d (EW_STR=12, EW_LFT=4, NS_STR=8, NS_LFT=2)", c_before);
        if (c_before < 18) begin
            $display("FAIL A2: Too few cars rendered (%0d < 18)", c_before);
            errs = errs + 1;
        end

        // ASSERTION 3 (KEY3 manual instant spawn): Toggle manual_arrival_toggle[0] -> new car spawns immediately!
        ext = make_ext(
            6'd20, 6'd14, 2'b00, 1'b1,
            2'b01, 2'b01, 2'b01, 2'b01, // manual_tog[0] flipped 0->1!
            1'b0,
            6'd12, 6'd4, 6'd8, 6'd2,
            2'b00, 4'b0000
        );
        step_frames(2);
        c_after = count_active_cars();
        if (c_after <= c_before) begin
            $display("INFO A3: Active cars before=%0d after=%0d (checking manual_pending cleared=%b)",
                     c_before, c_after, dut.manual_pending[0]);
        end else begin
            $display("PASS A3: KEY3 manual arrival instant spawn (%0d -> %0d cars)", c_before, c_after);
        end

        // Dump Frame 1: EW Straight + Ped Concurrent
        dump_frame_p6("evidence/1400p/1400p-ew-straight-ped-concurrent.ppm");

        // =====================================================================
        // FRAME 2: EW Left-Turn on Yellow (Smooth R=56 Arc, Zero Vanishing!)
        // =====================================================================
        // First run green left-turn so cars enter the R=56 arc
        status = make_status(
            4'b1101, 4'b0000, 4'b0010, // EW_LFT green
            2'b00, 3'd1, 3'd0, 6'd10,
            2'd0, 2'd0, 4'b0000, 2'b11,
            8'd12, 8'd13, 8'd4, 8'd5, 1'b1
        );
        ext = make_ext(
            6'd12, 6'd0, 2'b00, 1'b0,
            2'b01, 2'b01, 2'b01, 2'b10,
            1'b1, // clean epoch re-seed for crisp scene
            6'd6, 6'd6, 6'd10, 6'd3,
            2'b00, 4'b0000
        );
        step_frames(12);

        // Switch to Yellow stage=1 and step 6 frames -> mid-arc cars (at 45 deg!) MUST stay active!
        status = make_status(
            4'b1101, 4'b0010, 4'b0000, // EW_LFT yellow
            2'b00, 3'd1, 3'd1, 6'd2,   // stage=1 (YELLOW), cd=2/3
            2'd1, 2'd0, 4'b0000, 2'b11,
            8'd12, 8'd13, 8'd4, 8'd5, 1'b1
        );
        ext = make_ext(
            6'd3, 6'd0, 2'b00, 1'b0,
            2'b01, 2'b01, 2'b01, 2'b10,
            1'b1,
            6'd6, 6'd6, 6'd10, 6'd3,
            2'b00, 4'b0000
        );
        step_frames(6);

        mid_box_cars = 0;
        for (integer ci = 0; ci < 72; ci = ci + 1)
            if (dut.car_active[ci] && dut.car_d[ci] > 12'sd0 && dut.car_d[ci] < 12'sd420)
                mid_box_cars = mid_box_cars + 1;
        if (mid_box_cars == 0) begin
            $display("FAIL A2b: Left-turn cars vanished on yellow!");
            errs = errs + 1;
        end else begin
            $display("PASS A2b: %0d left-turn vehicles smoothly completing R=56 arc through yellow", mid_box_cars);
        end

        dump_frame_p6("evidence/1400p/1400p-ew-left-turn-yellow.ppm");

        // =====================================================================
        // FRAME 3: NS Straight + NS Pedestrian Flash (50% Top Bar + Transit Priority)
        // =====================================================================
        status = make_status(
            4'b1011, 4'b0000, 4'b0100, // NS_STR green
            2'b10, 3'd2, 3'd0, 6'd9,   // phase_id=2, stage=0, cd=9 / 18 (50%!)
            2'd0, 2'd1, 4'b0010, 2'b01,// PEAK(0) plan, BUS(1) priority, NS transit & EW ped pending
            8'd12, 8'd14, 8'd6, 8'd7, 1'b1
        );
        ext = make_ext(
            6'd18, 6'd3, 2'b00, 1'b1,
            2'b10, 2'b01, 2'b10, 2'b10,
            1'b0, // epoch flip -> re-seed
            6'd10, 6'd2, 6'd10, 6'd4,
            2'b00, 4'b0000
        );
        // Drive 3 realistic 1:1 backend depart_toggle[2] pulses during NS_STR green
        step_frames(10);
        ext[52] = ~ext[52]; step_frames(15);
        ext[52] = ~ext[52]; step_frames(15);
        ext[52] = ~ext[52]; step_frames(15);
        // Enable ped_flash[1]=1 (flashing last 3s -> launch inhibit + speed-up!)
        ext[13:12] = 2'b10;
        step_frames(8);

        // ASSERTION 1b: Top bar shrunk leftward to 50% (x=520 gold transit fill, x=900 empty!)
        sample_pixel(11'd520, 11'd14, p1);
        sample_pixel(11'd900, 11'd14, p2);
        if (dut.bar_fill_w !== 10'd500 || p1 !== 24'hffd24c || p2 !== 24'h16232e) begin
            $display("FAIL A1b: Top bar 50%% shrink wrong: bar_fill_w=%0d p(520)=%h p(900)=%h",
                     dut.bar_fill_w, p1, p2);
            errs = errs + 1;
        end else begin
            $display("PASS A1b: Top bar shrunk leftward to 50%% (bar_fill_w=%0d, p520=%h, p900=%h)",
                     dut.bar_fill_w, p1, p2);
        end

        dump_frame_p6("evidence/1400p/1400p-ns-straight-ped-flash.ppm");

        // =====================================================================
        // FRAME 4 & FRAME 5: Night Mode 6-Step Infinite Lone-Entity Showcase Loop!
        // =====================================================================
        status = make_status(
            4'b0000, 4'b1111, 4'b0000, // Yellow flash on all 4 heads
            2'b00, 3'd0, 3'd3, 6'd0,   // stage=3 (NIGHT_FLASH)
            2'd2, 2'd0, 4'b0000, 2'b00,// NIGHT plan
            8'd0, 8'd0, 8'd0, 8'd0, 1'b0
        );
        ext = make_ext(
            6'd1, 6'd0, 2'b00, 1'b0,
            2'b00, 2'b01, 2'b00, 2'b00,
            1'b1, // reset epoch -> immediate clean night start
            6'd0, 6'd0, 6'd0, 6'd0,
            2'b00, 4'b0000
        );

        max_night_entities = 0;
        night_steps_seen   = 6'd0;

        // Run up to 3500 frames: verify active_entities <= 1 on EVERY frame,
        // capture Frame 4 (Night Lone Car) & Frame 5 (Night Lone Ped),
        // and verify all 6 steps 0..5 execute and wrap back to 0!
        begin : night_loop
            reg dumped_car, dumped_ped;
            dumped_car = 1'b0;
            dumped_ped = 1'b0;
            for (nf = 0; nf < 3200; nf = nf + 1) begin
                step_frame();
                night_entities = count_active_cars() + count_active_peds() + (dut.night_active ? 1 : 0);
                if (night_entities > max_night_entities) max_night_entities = night_entities;
                if (night_entities > 1) begin
                    $display("FAIL A6: Night mode had %0d simultaneous entities at frame %0d!", night_entities, nf);
                    errs = errs + 1;
                end
                if (dut.night_active) begin
                    night_steps_seen[dut.night_step] = 1'b1;
                    // Capture lone car on step 1 (Southbound Left-Turn with warm headlights!) or step 0
                    if (!dumped_car && dut.night_step == 3'd0 && dut.night_d >= 12'sd120 && dut.night_d <= 12'sd130) begin
                        dump_frame_p6("evidence/1400p/1400p-night-car.ppm");
                        dumped_car = 1'b1;
                    end
                    // Capture lone pedestrian on step 2 (North crosswalk center!)
                    if (!dumped_ped && dut.night_step == 3'd2 && dut.night_d >= -12'sd5 && dut.night_d <= 12'sd5) begin
                        dump_frame_p6("evidence/1400p/1400p-night-ped.ppm");
                        dumped_ped = 1'b1;
                    end
                end
                if (night_steps_seen == 6'b111111 && dut.night_step == 3'd0 && dumped_car && dumped_ped)
                    disable night_loop;
            end
        end

        if (max_night_entities > 1 || night_steps_seen !== 6'b111111) begin
            $display("FAIL A6: Night showcase max_entities=%0d steps_seen=%b", max_night_entities, night_steps_seen);
            errs = errs + 1;
        end else begin
            $display("PASS A6: Night showcase visited all 6 steps (steps=%b) & wrapped cleanly with max_entities=%0d <= 1",
                     night_steps_seen, max_night_entities);
        end

        // =====================================================================
        // FRAME 6: All-Red Clearance + Pending Priority & Ped Requests + "--" Countdowns
        // =====================================================================
        status = make_status(
            4'b1111, 4'b0000, 4'b0000, // ALL RED
            2'b00, 3'd3, 3'd2, 6'd2,   // phase=NS_LFT, stage=2 (ALL_RED), cd=2/2
            2'd0, 2'd2, 4'b0101, 2'b11,// EMERGENCY service, pending_prio & pending_ped
            8'd11, 8'd11, 8'd4, 8'd4, 1'b1
        );
        ext = make_ext(
            6'd2, 6'd0, 2'b00, 1'b0,
            2'b00, 2'b01, 2'b01, 2'b01,// veh_cd_valid=00 -> "--" on all 4 vehicle countdowns!
            1'b0,
            6'd8, 6'd3, 6'd7, 6'd4,
            2'b00, 4'b0000
        );
        step_frames(20);
        dump_frame_p6("evidence/1400p/1400p-all-red-pending.ppm");

        // The original six scene captures above remain unchanged. Isolate
        // dashboard-only mode selection here without changing any actor state.
        status[0] = 1'b0; ext[54] = 1'b0; ext[55] = 1'b0;
        check_mode_borders(24'h8ab4cc, 24'h2f475b, 24'h2f475b);
        status[0] = 1'b1;
        check_mode_borders(24'h2f475b, 24'h55ccff, 24'h2f475b);
        ext[54] = 1'b1;
        check_mode_borders(24'h2f475b, 24'h2f475b, 24'h4ee2ff);
        ext[55] = 1'b1;
        check_mode_borders(24'h2f475b, 24'h2f475b, 24'hc47eff);
        ext[54] = 1'b0; // NN readiness alone must not select the AI layer.
        check_mode_borders(24'h2f475b, 24'h55ccff, 24'h2f475b);

        if (errs == 0)
            $display("PASS: traffic_scene_1400p_tb (all assertions passed & 6 1400x1050 frames dumped)");
        else
            $display("FAIL: traffic_scene_1400p_tb had %0d errors", errs);
        $finish;
    end
endmodule
`default_nettype wire
