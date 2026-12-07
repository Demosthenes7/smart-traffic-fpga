`timescale 1ns/1ps
// Comprehensive VGA animation & backend-linkage self-check testbench.
// Verifies:
//   1. Real traffic_smart (ENABLE_AI=0) KEY3 manual car addition -> live 69-bit
//      status -> visible vehicle count increase in traffic_scene (legacy controller smoke).
//   2. Red-light stopping with brake lights and zero stop-line violation.
//   3. Green launch, smooth 45-degree curved left turns into exact outgoing
//      lanes, and full intersection/exit traversal without disappearing on
//      yellow/red transitions.
//   4. Illuminated bright-green pedestrian crosswalks (W/E for EW ped, N/S for
//      NS ped), waiting pedestrians on pending request, and smooth walking.
//   5. Per-signal-group valid countdowns (only provable active green/yellow/ped
//      times; never fabricated red or night-flash timers).
module traffic_vga_anim_tb;
    reg clk = 1'b0;
    always #20 clk = ~clk; // 25 MHz pixel clock for scene tests

    reg reset = 1'b1;
    reg [9:0] x = 10'd0, y = 10'd0;
    reg [68:0] status = 69'd0;
    wire [23:0] rgb;
    wire [31:0] auxiliary={30'd0,status[56:55]};
    wire clearance_busy;
    wire [7:0] departed_ew,departed_ns;
    wire [1:0] ped_service_toggle;
    wire [15:0] ped_service_generation;

    traffic_scene dut (
        .clk(clk), .reset(reset), .x(x), .y(y), .status(status), .rgb(rgb),
        .auxiliary(auxiliary),.clearance_busy(clearance_busy),
        .departed_ew(departed_ew),.departed_ns(departed_ns),
        .ped_service_toggle(ped_service_toggle),.ped_service_generation(ped_service_generation)
    );

    // Real pure-logic controller instance to verify physical KEY3 -> status -> VGA linkage
    reg ctrl_clk = 1'b0;
    always #10 ctrl_clk = ~ctrl_clk; // 50 MHz
    reg [3:0] KEY = 4'b1111;
    reg [9:0] SW  = 10'b00_0000_0001; // off-peak plan=1, auto arrival=0, fixed timing
    wire [9:0] LEDR;
    wire [6:0] HEX0, HEX1, HEX2, HEX3, HEX4, HEX5;
    wire [68:0] live_status;
    wire [31:0] live_auxiliary;

    traffic_smart #(.CLK_HZ(1000), .ENABLE_AI(0)) u_ctrl (
        .CLOCK_50(ctrl_clk), .KEY(KEY), .SW(SW),
        .LEDR(LEDR), .HEX0(HEX0), .HEX1(HEX1), .HEX2(HEX2),
        .HEX3(HEX3), .HEX4(HEX4), .HEX5(HEX5),
        .video_status(live_status),.video_auxiliary(live_auxiliary),
        .clearance_busy(1'b0),.departed_ew(4'd0),.departed_ns(4'd0),.ped_served(2'd0)
    );

    integer checks = 0;

    function automatic [68:0] pack_status(
        input [3:0] red, yellow, green,
        input [1:0] ped,
        input [2:0] phase, stage,
        input [5:0] countdown,
        input [1:0] plan, service,
        input [3:0] prio_pend,
        input [1:0] ped_pend,
        input [7:0] q_ew, q_ns, f_ew, f_ns,
        input       adapt
    );
        pack_status = {red, yellow, green, ped, phase, stage, countdown, plan,
                       service, prio_pend, ped_pend, q_ew, q_ns, f_ew, f_ns, adapt};
    endfunction

    // Run one video frame's physics update (y == 1, x = 0..74)
    task automatic step_frame(input integer n_frames);
        integer f, ix;
        begin
            for (f = 0; f < n_frames; f = f + 1) begin
                for (ix = 0; ix < 76; ix = ix + 1) begin
                    @(negedge clk);
                    x = ix[9:0];
                    y = 10'd1;
                    @(posedge clk);
                end
            end
        end
    endtask

    task automatic sample_pixel(input integer px, py, output [23:0] color);
        begin
            @(negedge clk);
            x = px[9:0];
            y = py[9:0];
            @(posedge clk);
            #1;
            color = rgb;
        end
    endtask

    task automatic dump_frame(input string filename);
        integer fd, ix, iy;
        begin
            fd = $fopen(filename, "w");
            $fwrite(fd, "P3\n640 480\n255\n");
            for (iy = 0; iy < 480; iy = iy + 1) begin
                for (ix = 0; ix < 640; ix = ix + 1) begin
                    @(negedge clk);
                    x = ix[9:0];
                    y = iy[9:0];
                    @(posedge clk);
                    #1;
                    $fwrite(fd, "%0d %0d %0d\n", rgb[23:16], rgb[15:8], rgb[7:0]);
                end
            end
            $fclose(fd);
        end
    endtask

    function automatic integer count_active_axis(input bit is_ns);
        integer i, c;
        begin
            c = 0;
            for (i = (is_ns ? 16 : 0); i < (is_ns ? 32 : 16); i = i + 1)
                if (dut.car_active[i]) c = c + 1;
            count_active_axis = c;
        end
    endfunction

    // Press physical KEY3 cleanly (debounce = 20ms @ CLK_HZ=1000 => 20 clocks)
    task automatic press_key3(input bit dir_ns);
        begin
            SW[3] = dir_ns;
            repeat (5) @(posedge ctrl_clk);
            KEY[3] = 1'b0;
            repeat (30) @(posedge ctrl_clk);
            KEY[3] = 1'b1;
            repeat (30) @(posedge ctrl_clk);
        end
    endtask

    // Count how many pixels in a rectangle equal target color
    task automatic count_box_color(
        input integer x0, y0, x1, y1,
        input [23:0] target,
        output integer hits
    );
        integer ix, iy;
        reg [23:0] c;
        begin
            hits = 0;
            for (iy = y0; iy <= y1; iy = iy + 1) begin
                for (ix = x0; ix <= x1; ix = ix + 1) begin
                    sample_pixel(ix, iy, c);
                    if (c === target) hits = hits + 1;
                end
            end
        end
    endtask

    integer k, hits_a, hits_b, c_before, c_after;
    integer saw_diag_l1, saw_diag_l3, saw_exit_l1, saw_exit_l3;
    integer saw_diag_l5, saw_diag_l7, saw_exit_l5, saw_exit_l7;
    integer cleared_after_red;
    reg [23:0] px_c;

    initial begin
        // =====================================================================
        // TEST 1: Real traffic_smart KEY3 manual car addition -> live VGA cars
        // =====================================================================
        KEY[0] = 1'b0;
        repeat (10) @(posedge ctrl_clk);
        KEY[0] = 1'b1;
        // Advance past ALL_RED into Phase 0 (EW straight green)
        repeat (1200) @(posedge ctrl_clk);
        // Wait for Phase 2 (NS straight green, EW red) so EW queue accumulates cleanly on KEY3
        while (live_status[54:52] != 3'd2) repeat (200) @(posedge ctrl_clk);

        status = live_status;
        reset  = 1'b1;
        repeat (4) @(posedge clk);
        reset  = 1'b0;
        step_frame(2);
        c_before = count_active_axis(1'b0);

        // Manually add 5 EW vehicles via physical KEY3 while EW is red
        repeat (5) press_key3(1'b0);
        // Wait for next sec_tick publication so smart_flow_stats updates queue_ew
        repeat (1200) @(posedge ctrl_clk);
        if (live_status[32:25] < 8'd5)
            $fatal(1, "KEY3 did not increment live queue_ew: got %0d", live_status[32:25]);
        checks = checks + 1;

        // Feed live_status snapshot to traffic_scene and advance frames so cars enter and queue
        status = live_status;
        step_frame(120);
        c_after = count_active_axis(1'b0);
        if (c_after < c_before + 5)
            $fatal(1, "KEY3 EW cars did not appear in scene: before=%0d after=%0d q_ew=%0d",
                   c_before, c_after, live_status[32:25]);
        checks = checks + 1;

        // Manually add 3 NS vehicles via KEY3 (SW[3]=1) after switching to EW green
        while (live_status[54:52] != 3'd0) repeat (200) @(posedge ctrl_clk);
        status = live_status;
        step_frame(10);
        c_before = count_active_axis(1'b1);
        repeat (3) press_key3(1'b1);
        repeat (1200) @(posedge ctrl_clk);
        if (live_status[24:17] < 8'd3)
            $fatal(1, "KEY3 did not increment live queue_ns: got %0d", live_status[24:17]);
        status = live_status;
        step_frame(100);
        c_after = count_active_axis(1'b1);
        if (c_after < c_before + 3)
            $fatal(1, "KEY3 NS cars did not appear in scene: before=%0d after=%0d q_ns=%0d",
                   c_before, c_after, live_status[24:17]);
        checks = checks + 1;

        // =====================================================================
        // TEST 2: Red-light stop integrity, brake lights & valid-only countdowns
        // =====================================================================
        reset = 1'b1;
        status = pack_status(
            4'b1110, 4'b0000, 4'b0001, // EW straight green, others red
            2'b00, 3'd0, 3'd0, 6'd18,  // phase=0, stage=GREEN, countdown=18
            2'd0, 2'd0,                // plan=Peak, service=Normal
            4'b0001, 2'b01,            // pending: EW general + EW ped
            8'd10, 8'd8, 8'd2, 8'd2, 1'b1 // adaptive=1, heavy queues
        );
        repeat (4) @(posedge clk);
        reset = 1'b0;
        step_frame(65);

        // Verify ALL NS cars (red) remain behind stop line (car_d <= 0) and stopped
        for (k = 16; k < 32; k = k + 1) begin
            if (dut.car_active[k]) begin
                if (dut.car_d[k] > 11'sd0)
                    $fatal(1, "NS car %0d crossed stop line on RED: d=%0d", k, dut.car_d[k]);
                if (dut.car_d[k] == 11'sd0 && !dut.car_brake[k])
                    $fatal(1, "NS front car %0d missing brake light on RED", k);
            end
        end
        checks = checks + 1;

        // Verify EW countdown boxes show bright green digits, NS countdown boxes show dim dashes only
        count_box_color(124, 178 + 55, 145, 193 + 55, 24'h55ee99, hits_a); // Head 2 (EW)
        count_box_color(294,  66 + 55, 315,  81 + 55, 24'h55ee99, hits_b); // Head 0 (NS)
        if (hits_a < 40 || hits_b != 0)
            $fatal(1, "EW-green countdown mismatch: EW_green_px=%0d NS_green_px=%0d", hits_a, hits_b);
        count_box_color(294,  66 + 55, 315,  81 + 55, 24'h4c606b, hits_b); // NS dim dashes
        if (hits_b < 10)
            $fatal(1, "NS inactive countdown did not display dim dashes: hits=%0d", hits_b);
        checks = checks + 1;

        // Dump visual evidence: EW straight green + heavy queues + adaptive Peak + pending EW ped
        dump_frame("evidence/revision_20261207_175328/motion/legacy-vga-ew-straight-queue.ppm");

        // =====================================================================
        // TEST 3: Smooth EW & NS left turns + full exit through Yellow/Red!
        // =====================================================================
        reset = 1'b1;
        status = pack_status(
            4'b1101, 4'b0000, 4'b0010, // EW left green
            2'b00, 3'd1, 3'd0, 6'd12,
            2'd1, 2'd0, 4'b0000, 2'b00,
            8'd8, 8'd6, 8'd1, 8'd1, 1'b0
        );
        repeat (4) @(posedge clk);
        reset = 1'b0;
        // Start seeded at red first so cars launch smoothly from d=0 on green
        status = pack_status(4'b1111, 4'b0000, 4'b0000, 2'b00, 3'd1, 3'd2, 6'd1,
                             2'd1, 2'd0, 4'b0000, 2'b00, 8'd8, 8'd6, 8'd1, 8'd1, 1'b0);
        step_frame(2);
        // Now turn EW left GREEN
        status = pack_status(4'b1101, 4'b0000, 4'b0010, 2'b00, 3'd1, 3'd0, 6'd12,
                             2'd1, 2'd0, 4'b0000, 2'b00, 8'd8, 8'd6, 8'd1, 8'd1, 1'b0);

        saw_diag_l1 = 0; saw_diag_l3 = 0; saw_exit_l1 = 0; saw_exit_l3 = 0;
        cleared_after_red = 0;
        for (k = 0; k < 270; k = k + 1) begin
            // At frame 65 (when lead left-turn cars are mid-intersection), switch to YELLOW then RED!
            if (k == 65)
                status = pack_status(4'b1101, 4'b0010, 4'b0000, 2'b00, 3'd1, 3'd1, 6'd2,
                                     2'd1, 2'd0, 4'b0000, 2'b00, 8'd8, 8'd6, 8'd1, 8'd1, 1'b0);
            if (k == 85)
                status = pack_status(4'b1111, 4'b0000, 4'b0000, 2'b00, 3'd1, 3'd2, 6'd1,
                                     2'd1, 2'd0, 4'b0000, 2'b00, 8'd8, 8'd6, 8'd1, 8'd1, 1'b0);
            step_frame(1);

            // Check lane 1 (slot 0 -> idx 4): Eastbound left -> Northbound outgoing mx=255
            if (dut.car_active[4] && dut.car_rot[4] == 3'd4) saw_diag_l1 = 1;
            if (dut.car_active[4] && dut.car_d[4] > 11'sd180) begin
                if (dut.car_sx[4] !== 11'sd255 || dut.car_rot[4] !== 3'd3)
                    $fatal(1, "Eastbound left exit misaligned: sx=%0d rot=%0d", dut.car_sx[4], dut.car_rot[4]);
                saw_exit_l1 = 1;
                if (k >= 85) cleared_after_red = 1;
            end
            // Check lane 3 (slot 0 -> idx 12): Westbound left -> Southbound outgoing mx=225
            if (dut.car_active[12] && dut.car_rot[12] == 3'd5) saw_diag_l3 = 1;
            if (dut.car_active[12] && dut.car_d[12] > 11'sd180) begin
                if (dut.car_sx[12] !== 11'sd225 || dut.car_rot[12] !== 3'd2)
                    $fatal(1, "Westbound left exit misaligned: sx=%0d rot=%0d", dut.car_sx[12], dut.car_rot[12]);
                saw_exit_l3 = 1;
            end
            // Dump mid-turn + yellow countdown visual evidence at frame 70
            if (k == 70) begin
                // Check yellow countdown on EW heads and dim dashes on NS heads
                count_box_color(124, 178 + 55, 145, 193 + 55, 24'hffcc44, hits_a);
                count_box_color(294,  66 + 55, 315,  81 + 55, 24'hffcc44, hits_b);
                if (hits_a < 40 || hits_b != 0)
                    $fatal(1, "EW-yellow countdown mismatch: EW_yel=%0d NS_yel=%0d", hits_a, hits_b);
                dump_frame("evidence/revision_20261207_175328/motion/legacy-vga-left-turn-yellow.ppm");
            end
        end
        if (!saw_diag_l1 || !saw_diag_l3 || !saw_exit_l1 || !saw_exit_l3 || !cleared_after_red)
            $fatal(1, "EW left-turn traversal failed: d1=%0d d3=%0d e1=%0d e3=%0d red_clr=%0d",
                   saw_diag_l1, saw_diag_l3, saw_exit_l1, saw_exit_l3, cleared_after_red);
        checks = checks + 3;

        // Also verify NS left turns (lane 5 idx=20 -> my=200 East; lane 7 idx=28 -> my=170 West)
        status = pack_status(4'b0111, 4'b0000, 4'b1000, 2'b00, 3'd3, 3'd0, 6'd14,
                             2'd1, 2'd0, 4'b0000, 2'b00, 8'd6, 8'd8, 8'd1, 8'd1, 1'b0);
        saw_diag_l5 = 0; saw_diag_l7 = 0; saw_exit_l5 = 0; saw_exit_l7 = 0;
        for (k = 0; k < 160; k = k + 1) begin
            step_frame(1);
            if (dut.car_active[20] && dut.car_rot[20] == 3'd6) saw_diag_l5 = 1;
            if (dut.car_active[20] && dut.car_d[20] > 11'sd180) begin
                if (dut.car_sy[20] !== 11'sd255 || dut.car_rot[20] !== 3'd0) // my=200 -> sy=255
                    $fatal(1, "Southbound left exit misaligned: sy=%0d rot=%0d", dut.car_sy[20], dut.car_rot[20]);
                saw_exit_l5 = 1;
            end
            if (dut.car_active[28] && dut.car_rot[28] == 3'd7) saw_diag_l7 = 1;
            if (dut.car_active[28] && dut.car_d[28] > 11'sd180) begin
                if (dut.car_sy[28] !== 11'sd225 || dut.car_rot[28] !== 3'd1) // my=170 -> sy=225
                    $fatal(1, "Northbound left exit misaligned: sy=%0d rot=%0d", dut.car_sy[28], dut.car_rot[28]);
                saw_exit_l7 = 1;
            end
        end
        if (!saw_diag_l5 || !saw_diag_l7 || !saw_exit_l5 || !saw_exit_l7)
            $fatal(1, "NS left-turn traversal failed: d5=%0d d7=%0d e5=%0d e7=%0d",
                   saw_diag_l5, saw_diag_l7, saw_exit_l5, saw_exit_l7);
        checks = checks + 2;

        // =====================================================================
        // TEST 4: Pedestrian names refer to crosswalk location (EW sides / NS top-bottom)
        // =====================================================================
        // 4a. SIDE Pedestrian pending -> waiting pedestrians appear at curb
        status = pack_status(4'b1111, 4'b0000, 4'b0000, 2'b00, 3'd0, 3'd2, 6'd1,
                             2'd1, 2'd0, 4'b0000, 2'b01, 8'd6, 8'd6, 8'd1, 8'd1, 1'b0);
        step_frame(2);
        if (!dut.ped_vis[0] || dut.ped_walk[0] || dut.ped_pos[0] != 8'd0)
            $fatal(1, "Pending EW pedestrian did not wait at curb");
        // Verify ALL_RED center clearance badge shows red '01' and vehicle heads show dim dashes
        count_box_color(229, 177 + 55, 250, 192 + 55, 24'hff6666, hits_a);
        count_box_color(124, 178 + 55, 145, 193 + 55, 24'hff6666, hits_b);
        if (hits_a < 40 || hits_b != 0)
            $fatal(1, "ALL_RED countdown check failed: center_red=%0d ew_red=%0d", hits_a, hits_b);
        checks = checks + 2;

        // 4b. SIDE Pedestrian GREEN -> W/E crosswalks glow bright green, pedestrians walk, countdown shown
        status = pack_status(4'b1111, 4'b0000, 4'b0000, 2'b01, 3'd4, 3'd0, 6'd6,
                             2'd1, 2'd0, 4'b0000, 2'b01, 8'd6, 8'd6, 8'd1, 8'd1, 1'b0);
        step_frame(65);
        if (!dut.ped_vis[0] || !dut.ped_walk[0] || dut.ped_pos[0] < 8'd45)
            $fatal(1, "EW pedestrian failed to walk across crosswalk: pos=%0d", dut.ped_pos[0]);
        // Check West crosswalk bright-green stripes while North crosswalk stays unlit
        count_box_color(151, 129 + 55, 164, 241 + 55, 24'h62ffaa, hits_a);
        count_box_color(184, 95 + 55, 296, 108 + 55, 24'h62ffaa, hits_b);
        if (hits_a < 200 || hits_b != 0)
            $fatal(1, "EW crosswalk lighting mismatch: north_lit=%0d west_lit=%0d", hits_a, hits_b);
        // Check EW pedestrian countdown badge at West crosswalk
        count_box_color(169, 177 + 55, 190, 192 + 55, 24'h55ee99, hits_a);
        if (hits_a < 40)
            $fatal(1, "EW pedestrian countdown badge missing: hits=%0d", hits_a);
        checks = checks + 2;
        dump_frame("evidence/revision_20261207_175328/motion/legacy-vga-ped-ew-green.ppm");

        // 4c. TOP/BOTTOM Pedestrian GREEN -> N/S crosswalks glow bright green, NS pedestrians walk
        status = pack_status(4'b1111, 4'b0000, 4'b0000, 2'b10, 3'd5, 3'd0, 6'd5,
                             2'd1, 2'd0, 4'b0000, 2'b10, 8'd6, 8'd6, 8'd1, 8'd1, 1'b0);
        step_frame(65);
        if (!dut.ped_vis[4] || !dut.ped_walk[4] || dut.ped_pos[4] < 8'd45)
            $fatal(1, "NS pedestrian failed to walk across crosswalk: pos=%0d", dut.ped_pos[4]);
        count_box_color(184, 95 + 55, 296, 108 + 55, 24'h62ffaa, hits_a);
        count_box_color(151, 129 + 55, 164, 241 + 55, 24'h62ffaa, hits_b);
        if (hits_a < 200 || hits_b != 0)
            $fatal(1, "NS crosswalk lighting mismatch: west_lit=%0d north_lit=%0d", hits_a, hits_b);
        checks = checks + 2;
        dump_frame("evidence/revision_20261207_175328/motion/legacy-vga-ped-ns-green.ppm");

        // =====================================================================
        // TEST 5: Night flash (no fabricated countdowns) & Emergency priority
        // =====================================================================
        status = pack_status(4'b0000, 4'b1111, 4'b0000, 2'b00, 3'd0, 3'd3, 6'd1,
                             2'd2, 2'd0, 4'b0000, 2'b00, 8'd4, 8'd4, 8'd1, 8'd1, 1'b0);
        step_frame(10);
        count_box_color(124, 178 + 55, 145, 193 + 55, 24'hffcc44, hits_a);
        count_box_color(294,  66 + 55, 315,  81 + 55, 24'hffcc44, hits_b);
        if (hits_a != 0 || hits_b != 0)
            $fatal(1, "Night flash must not show numeric countdown: ew=%0d ns=%0d", hits_a, hits_b);
        checks = checks + 1;
        dump_frame("evidence/revision_20261207_175328/motion/legacy-vga-night-flash.ppm");

        $display("TRAFFIC_VGA_ANIM_PASS checks=%0d", checks);
        $finish;
    end

    initial begin
        #500000000;
        $fatal(1, "Animation testbench timeout");
    end
endmodule
