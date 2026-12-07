`timescale 1ns/1ps
module vga_board_control_tb;
    reg clk = 0;
    always #5 clk = ~clk;
    reg power_reset = 1;
    reg [3:0] KEY = 4'b1111;
    reg [9:0] SW = 10'd0;
    reg sec_tick = 0;
    wire control_reset, adaptive;
    wire [3:0] priority_req, arrival_ew, arrival_ns;
    wire [1:0] ped_req, plan_req, rate_ew, rate_ns, manual_override;
    wire [2:0] group_id;
    vga_board_control #(.CLK_HZ(1000)) dut (.*);

    reg f_rst = 1, f_tick = 0;
    reg [3:0] f_aew = 0, f_ans = 0, f_dew = 0, f_dns = 0;
    wire [7:0] flow_ew, flow_ns, queue_ew, queue_ns;
    wire stats_valid;
    vga_flow_stats stats (
        .clk(clk), .rst(f_rst), .sec_tick(f_tick),
        .arrival_ew(f_aew), .arrival_ns(f_ans),
        .departed_ew(f_dew), .departed_ns(f_dns),
        .flow_ew(flow_ew), .flow_ns(flow_ns),
        .queue_ew(queue_ew), .queue_ns(queue_ns), .stats_valid(stats_valid)
    );

    integer checks = 0, scenarios = 0;
    integer reset_count = 0, priority_count = 0, ped_count = 0;
    integer manual_ew_count = 0, manual_ns_count = 0;
    reg [3:0] last_priority = 0, pending_priority = 0;
    reg [1:0] last_ped = 0, pending_ped = 0;
    integer p_before, r_before, h_before, a_before, n_before, i, j;
    integer model_qew, model_qns, model_wew, model_wns;
    integer expected_few, expected_fns, expected_qew, expected_qns;
    reg [31:0] random_state = 32'h24ab8371;

    task check;
        input condition;
        input [1023:0] message;
        begin
            checks = checks + 1;
            if (condition !== 1'b1) begin
                $display("VGA_BOARD_CONTROL_FAIL t=%0t group=%0d keys=%b sw=%b ready=%b arm=%b %0s",
                    $time, group_id, KEY, SW, dut.command_ready, dut.key_armed, message);
                $fatal(1, "board-control assertion");
            end
        end
    endtask
    task clocks;
        input integer n;
        begin repeat (n) @(posedge clk); #2; end
    endtask
    task select_group;
        input [3:0] selection;
        begin @(negedge clk); SW[3:0] = selection; clocks(65); end
    endtask
    task press;
        input integer key_index;
        begin
            @(negedge clk); KEY[key_index] = 0; clocks(35);
            @(negedge clk); KEY[key_index] = 1; clocks(35);
        end
    endtask
    task tick;
        input integer ew, ns;
        begin
            @(negedge clk); sec_tick = 1; #1;
            check(arrival_ew == ew && arrival_ns == ns, "automatic rate tick mismatch");
            clocks(1); @(negedge clk); sec_tick = 0; clocks(1);
        end
    endtask
    task stat_step;
        input [3:0] aew, ans, dew, dns;
        input publish;
        begin
            @(negedge clk);
            f_aew = aew; f_ans = ans; f_dew = dew; f_dns = dns; f_tick = publish;
            model_qew = model_qew + aew - dew;
            model_qns = model_qns + ans - dns;
            if (model_qew < 0) model_qew = 0;
            if (model_qns < 0) model_qns = 0;
            if (model_qew > 255) model_qew = 255;
            if (model_qns > 255) model_qns = 255;
            model_wew = model_wew + aew;
            model_wns = model_wns + ans;
            if (model_wew > 255) model_wew = 255;
            if (model_wns > 255) model_wns = 255;
            if (publish) begin
                expected_few = model_wew; expected_fns = model_wns;
                model_wew = 0; model_wns = 0;
            end
            expected_qew = model_qew; expected_qns = model_qns;
            clocks(1);
            check(stats.queued_ew == model_qew && stats.queued_ns == model_qns,
                "immediate queue must subtract actual departure tokens on every clock");
            check(flow_ew == expected_few && flow_ns == expected_fns &&
                  queue_ew == expected_qew && queue_ns == expected_qns,
                "published flow or immediate queue differs from arrival/departure reference");
            check(stats_valid == publish, "statistics valid must equal publication pulse");
        end
    endtask

    // Observe one-shot commands between rising edges, avoiding stimulus races.
    always @(negedge clk) begin
        if (power_reset) begin
            pending_priority = 0; pending_ped = 0;
        end else begin
            if (control_reset) begin
                reset_count = reset_count + 1;
                pending_priority = 0; pending_ped = 0;
                $display("BOARD_EVENT reset t=%0t group=%0d", $time, group_id);
            end
            if (priority_req != 0) begin
                priority_count = priority_count + 1;
                last_priority = priority_req;
                pending_priority = pending_priority | priority_req;
                $display("BOARD_EVENT priority t=%0t group=%0d bits=%b", $time, group_id, priority_req);
            end
            if (ped_req != 0) begin
                ped_count = ped_count + 1;
                last_ped = ped_req;
                pending_ped = pending_ped | ped_req;
                $display("BOARD_EVENT pedestrian t=%0t group=%0d bits=%b", $time, group_id, ped_req);
            end
            if (!sec_tick) begin
                manual_ew_count = manual_ew_count + arrival_ew;
                manual_ns_count = manual_ns_count + arrival_ns;
            end
        end
    end

    initial begin
        clocks(5); @(negedge clk); power_reset = 0; clocks(65);
        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO startup, group guard and declared default demonstration rates EW=1 NS=1");
        check(group_id == 0 && plan_req == 0 && rate_ew == 1 && rate_ns == 1 &&
              manual_override == 0 && !adaptive, "power-on defaults");
        check(dut.command_ready && dut.key_armed == 4'b1111, "released power-on keys did not arm");
        tick(1, 1);

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO KEY0 bounce is rejected and four keys are one-shot");
        r_before = reset_count;
        for (i = 0; i < 5; i = i + 1) begin
            @(negedge clk); KEY[0] = 0; clocks(3);
            @(negedge clk); KEY[0] = 1; clocks(3);
        end
        clocks(35);
        check(reset_count == r_before, "KEY0 contact bounce generated reset");
        a_before = manual_ew_count;
        @(negedge clk); KEY[3] = 0; clocks(110);
        check(manual_ew_count == a_before + 1, "held manual arrival must add one EW vehicle");
        @(negedge clk); KEY[3] = 1; clocks(35);
        @(negedge clk); SW[4] = 1; clocks(5);
        n_before = manual_ns_count; press(3);
        check(manual_ns_count == n_before + 1, "SW4 must select NS manual arrival");

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO priority group maps all four keys, including KEY0 without reset");
        select_group(4'b0001);
        check(group_id == 1, "priority group decode");
        for (i = 0; i < 4; i = i + 1) begin
            p_before = priority_count; r_before = reset_count;
            press(i);
            check(priority_count == p_before + 1 && last_priority == (4'b0001 << i),
                "priority KEY0..3 must map EW normal, NS normal, EW urgent, NS urgent");
            check(reset_count == r_before, "priority KEY0 must never reset controller");
        end
        check(pending_priority == 4'b1111, "request retention harness did not capture priority commands");

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO pedestrian and timing groups, inactive keys cannot reset");
        select_group(4'b0010);
        h_before = ped_count; press(1);
        check(ped_count == h_before + 1 && last_ped == 2'b01, "EW-position crosswalk request KEY1 mapping");
        h_before = ped_count; press(2);
        check(ped_count == h_before + 1 && last_ped == 2'b10, "NS-position crosswalk request KEY2 mapping");
        r_before = reset_count; h_before = ped_count;
        press(0); press(3);
        check(reset_count == r_before && ped_count == h_before, "unused pedestrian keys generated a command");
        select_group(4'b0100);
        press(3); check(plan_req == 2, "KEY3 timing must select night");
        press(2); check(plan_req == 1, "KEY2 timing must select off-peak");
        press(1); check(plan_req == 0, "KEY1 timing must select peak");
        r_before = reset_count; press(0);
        check(reset_count == r_before, "timing KEY0 must be inactive");

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO automatic rate adjustments saturate at 0 and 3, persist after exit");
        select_group(4'b1000);
        r_before = reset_count;
        press(0); check(rate_ew == 0 && manual_override == 1, "first EW adjustment must latch explicit zero");
        press(0); check(rate_ew == 0, "EW lower boundary must saturate");
        tick(0, 1);
        for (i = 1; i <= 4; i = i + 1) begin
            press(1); check(rate_ew == ((i > 3) ? 3 : i), "EW increment saturation");
        end
        press(2); check(rate_ns == 0 && manual_override == 3, "first NS adjustment must latch explicit zero");
        press(2); check(rate_ns == 0, "NS lower boundary must saturate");
        tick(3, 0);
        for (i = 1; i <= 4; i = i + 1) begin
            press(3); check(rate_ns == ((i > 3) ? 3 : i), "NS increment saturation");
        end
        check(reset_count == r_before, "rate-group KEY0 must decrement without reset");
        select_group(4'b0000); tick(3, 3);
        @(negedge clk); SW[8:5] = 4'b1111; clocks(6);
        check(group_id == 0 && rate_ew == 3 && rate_ns == 3 && dut.command_ready,
            "SW5..8 must not alter command group, rates or arming");
        tick(3, 3);

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO illegal multi-selection rejects all keys, retains pending work and automatic traffic");
        select_group(4'b0011);
        check(group_id == 5 && !dut.command_ready, "multiple SW0..3 selections must show illegal group");
        p_before = priority_count; h_before = ped_count; r_before = reset_count;
        a_before = manual_ew_count; n_before = manual_ns_count;
        @(negedge clk); KEY = 0; clocks(80);
        check(priority_count == p_before && ped_count == h_before && reset_count == r_before &&
              manual_ew_count == a_before && manual_ns_count == n_before,
            "illegal selection accepted a new key command");
        check(pending_priority == 15 && pending_ped == 3 && plan_req == 0 &&
              rate_ew == 3 && rate_ns == 3, "illegal group must retain existing work and settings");
        @(negedge clk); SW[9] = 1; clocks(5);
        check(adaptive == 1, "SW9 adaptive control must remain independent of illegal group");
        tick(3, 3);
        @(negedge clk); KEY = 15; clocks(40);

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO held keys must release after switching groups, including pre-debounce hold");
        select_group(4'b0001);
        p_before = priority_count;
        @(negedge clk); KEY[1] = 0; clocks(40);
        check(priority_count == p_before + 1 && last_priority == 2, "priority hold initial command");
        h_before = ped_count;
        select_group(4'b0010); clocks(50);
        check(ped_count == h_before, "held KEY1 was reinterpreted as a new pedestrian command");
        @(negedge clk); KEY[1] = 1; clocks(35); press(1);
        check(ped_count == h_before + 1 && last_ped == 1, "released KEY1 failed to rearm in pedestrian group");
        select_group(4'b0000);
        @(negedge clk); KEY[3] = 0; clocks(8);
        p_before = priority_count;
        select_group(4'b0001); clocks(60);
        check(priority_count == p_before, "key pressed before group transition became an urgent request");
        @(negedge clk); KEY[3] = 1; clocks(35); press(3);
        check(priority_count == p_before + 1 && last_priority == 8, "KEY3 did not rearm after a real release");

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO switch bounce blocks keys before 20ms stable group, release bounce cannot rearm");
        select_group(4'b0000);
        p_before = priority_count; h_before = ped_count; r_before = reset_count;
        @(negedge clk); KEY[0] = 0;
        for (i = 0; i < 8; i = i + 1) begin
            @(negedge clk); SW[3:0] = (i[0] ? 4'b0010 : 4'b0001); clocks(5);
        end
        @(negedge clk); SW[3:0] = 4'b0001; clocks(60);
        check(priority_count == p_before && ped_count == h_before && reset_count == r_before,
            "switch bounce or held key bypassed group stabilization");
        // A five-cycle high bounce cannot qualify as release of the held key.
        @(negedge clk); KEY[0] = 1; clocks(5);
        @(negedge clk); KEY[0] = 0; clocks(50);
        check(priority_count == p_before, "release bounce rearmed held KEY0");
        @(negedge clk); KEY[0] = 1; clocks(35); press(0);
        check(priority_count == p_before + 1 && last_priority == 1 && reset_count == r_before,
            "debounced KEY0 release/repress did not produce priority only");

        scenarios = scenarios + 1;
        $display("BOARD_SCENARIO default KEY0 is one synchronous reset, settings clear, held keys stay blocked");
        select_group(4'b0100); press(3); check(plan_req == 2, "reset preparation plan");
        select_group(4'b0000);
        r_before = reset_count; a_before = manual_ew_count; n_before = manual_ns_count;
        @(negedge clk); KEY[0] = 0; clocks(50);
        check(reset_count == r_before + 1 && plan_req == 0 && rate_ew == 1 && rate_ns == 1 &&
              manual_override == 0 && pending_priority == 0 && pending_ped == 0,
            "default KEY0 must synchronously reset controller settings exactly once");
        @(negedge clk); KEY[3] = 0; clocks(50);
        @(negedge clk); KEY[0] = 1; clocks(60);
        check(reset_count == r_before + 1 && manual_ew_count == a_before && manual_ns_count == n_before,
            "traffic reset or a key held across reset generated a new command");
        @(negedge clk); KEY[3] = 1; clocks(40); press(3);
        check(manual_ns_count == n_before + 1, "manual key failed after all reset-held keys released");
        check(adaptive == 1, "traffic reset must preserve independent SW9 position");
        tick(1, 1);

        scenarios = scenarios + 1;
        $display("STATS_SCENARIO departures on arbitrary frames, boundary events and saturation");
        model_qew = 0; model_qns = 0; model_wew = 0; model_wns = 0;
        expected_few = 0; expected_fns = 0; expected_qew = 0; expected_qns = 0;
        @(negedge clk); f_rst = 0;
        stat_step(5, 3, 0, 0, 0);
        check(queue_ew == 5 && stats.queued_ew == 5, "queue output must expose immediate arrivals to frame snapshots");
        stat_step(0, 0, 2, 1, 0);
        stat_step(1, 2, 1, 3, 1);
        check(flow_ew == 6 && flow_ns == 5 && queue_ew == 3 && queue_ns == 1,
            "publication-edge arrivals/departures must be included exactly once");
        stat_step(0, 0, 0, 0, 0);
        for (i = 0; i < 20; i = i + 1) stat_step(15, 15, 0, 0, 0);
        check(stats.queued_ew == 255 && stats.queued_ns == 255, "queue overflow must saturate");
        for (i = 0; i < 20; i = i + 1) stat_step(0, 0, 15, 15, 0);
        stat_step(0, 0, 0, 0, 1);
        check(flow_ew == 255 && flow_ns == 255 && queue_ew == 0 && queue_ns == 0,
            "flow saturation and departure underflow must remain independent");
        stat_step(1, 2, 15, 15, 1);
        check(queue_ew == 0 && queue_ns == 0 && flow_ew == 1 && flow_ns == 2,
            "underflow must clamp without discarding incoming flow count");
        for (i = 0; i < 1000; i = i + 1) begin
            random_state = {random_state[30:0], random_state[31] ^ random_state[21] ^ random_state[1] ^ random_state[0]};
            stat_step(random_state[3:0], random_state[7:4], random_state[11:8],
                      random_state[15:12], (i % 37) == 0);
        end
        stat_step(0, 0, 0, 0, 1);
        $display("VGA_BOARD_CONTROL_PASS checks=%0d scenarios=%0d reset_events=%0d priority_events=%0d pedestrian_events=%0d randomized_stats_cycles=1000 debounce_cycles=20",
            checks, scenarios, reset_count, priority_count, ped_count);
        $finish;
    end
    initial begin #1000000; $fatal(1, "board-control TB watchdog expired"); end
endmodule
