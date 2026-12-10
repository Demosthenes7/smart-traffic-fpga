`timescale 1ns/1ps
// Guard arithmetic boundaries plus real clocked publication/cache behavior.
// Queue values are legal core input stimulus; no internal register is forced.
module vga_mpc_guard_tb;
  reg clk=0;always #5 clk=~clk;
  reg rst=1,sec_tick=0,stats_valid=0,adapt_enable=0;
  reg adaptive_budget_valid=0,adaptive_budget_available=0;
  reg [5:0] adaptive_budget=20;
  reg [5:0] q_ew_str=8,q_ew_lft=12,q_ns_str=6,q_ns_lft=7;
  wire [7:0] queue_ew={2'd0,q_ew_str}+{2'd0,q_ew_lft};
  wire [7:0] queue_ns={2'd0,q_ns_str}+{2'd0,q_ns_lft};
  wire [2:0] stage,phase_id;
  wire [5:0] countdown,elapsed,phase_total;
  reg completed=0;
  integer checks=0,arithmetic_cases=0,publications=0,held_checks=0;
  `define CORE_INPUTS \
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(2'd0),.adapt_enable(adapt_enable), \
    .priority_req(4'd0),.ped_req(2'd0),.queue_ew(queue_ew),.queue_ns(queue_ns), \
    .flow_ew(8'd0),.flow_ns(8'd0),.stats_valid(stats_valid), \
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0), \
    .forecast_ew(32'd0),.forecast_ns(32'd0),.adaptive_budget_valid(adaptive_budget_valid), \
    .adaptive_budget_available(adaptive_budget_available),.adaptive_budget(adaptive_budget), \
    .adaptive_budget_phase(2'd0),.q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft), \
    .q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),.arr_rate_ew(2'd0),.arr_rate_ns(2'd0), \
    .veh_red(),.veh_yellow(),.veh_green(),.ped_green(),.active_plan(),.service_level(), \
    .pending_priority(),.pending_ped(),.veh_cd_valid(),.ped_cd_valid(),.ped_flash(), \
    .ped_countdown(),.vga_service_green()
  smart_traffic_core #(.VGA_MODE(1),.PREDICTION_MODE(5)) dut(`CORE_INPUTS,
    .stage(stage),.phase_id(phase_id),.countdown(countdown),.elapsed(elapsed),.phase_total(phase_total));
  smart_traffic_core #(.VGA_MODE(0),.PREDICTION_MODE(5)) legacy(`CORE_INPUTS,
    .stage(),.phase_id(),.countdown(),.elapsed(),.phase_total());
  smart_traffic_core #(.VGA_MODE(1),.PREDICTION_MODE(0)) pure_logic(`CORE_INPUTS,
    .stage(),.phase_id(),.countdown(),.elapsed(),.phase_total());
  `undef CORE_INPUTS
  task check(input bit ok,input string message);
    begin checks++;if(!ok)$fatal(1,"MPC_GUARD_FAIL elapsed=%0d budget=%0d: %s",elapsed,dut.green_budget,message);end
  endtask
  function integer reference_budget(input integer cur,spent,raw,active_q,is_left);
    integer target,minimum,maximum,min_b,lock_s;
    begin
      min_b=is_left?5:15;lock_s=is_left?3:6;
      target=raw;minimum=(spent+lock_s>min_b)?spent+lock_s:min_b;if(minimum>45)minimum=45;
      maximum=(active_q==0)?cur:45;
      if(target<min_b)target=min_b;if(target>45)target=45;
      if(target<minimum)target=minimum;if(target>maximum)target=maximum;
      if(target<cur-4)target=cur-4;if(target>cur+4)target=cur+4;
      if(target<minimum)target=minimum;if(target<min_b)target=min_b;if(target>45)target=45;
      reference_budget=(cur-spent<=lock_s)?cur:target;
    end
  endfunction
  task clock_edge;begin @(posedge clk);#2;@(negedge clk);end endtask
  task pulse(input integer raw,expected);
    integer before_budget;
    begin
      before_budget=dut.green_budget;adaptive_budget=raw;
      adaptive_budget_available=1;adaptive_budget_valid=1;
      #1;check(dut.vga_apply_mpc_now,"fresh one-clock publication is eligible");
      clock_edge;publications++;
      check(dut.green_budget==expected,"clocked fresh publication applies the expected guarded step");
      adaptive_budget_valid=0;
      repeat(24)begin
        clock_edge;held_checks++;
        check(dut.accepting_mpc_now && dut.adaptive_budget_seen && !dut.vga_apply_mpc_now &&
          dut.green_budget==expected,"available/seen held high cannot repeatedly step");
      end
      check(pure_logic.green_budget==20 && !pure_logic.mpc_phase_active,"pure-logic active phase remains entry-latched");
      $display("MPC_GUARD_PUBLICATION raw=%0d old=%0d new=%0d own_straight=%0d same_axis_left=%0d held_cycles=24",raw,before_budget,dut.green_budget,q_ew_str,q_ew_lft);
    end
  endtask
  initial begin : run
    integer cur,spent,raw,nonempty,expected,actual,is_left,min_b,lock_s;
    repeat(3)clock_edge;rst=0;sec_tick=1;clock_edge;sec_tick=0;clock_edge;
    check(stage==0 && phase_id==0 && countdown==20,"ordinary green starts through the real all-red expiry");
    // Exhaust all 6-bit proposals, legal active budgets, elapsed through one
    // beyond terminal, and both empty/nonempty flow classes.
    for(is_left=0;is_left<2;is_left++)begin
    min_b=is_left?5:15;lock_s=is_left?3:6;
    for(cur=min_b;cur<=45;cur++)for(spent=0;spent<=cur+1;spent++)
      for(raw=0;raw<64;raw++)for(nonempty=0;nonempty<2;nonempty++)begin
        expected=reference_budget(cur,spent,raw,nonempty,is_left);
        actual=dut.vga_guarded_mpc_budget(cur[5:0],spent[5:0],raw[5:0],nonempty[5:0],is_left[0]);
        arithmetic_cases++;
        check(actual==expected,"independent exhaustive guard arithmetic mismatch");
        if(cur-spent<=lock_s)check(actual==cur,"exhaustive movement-specific final-window lock");
        else begin
          check(actual>=min_b && actual<=45 && actual>=spent+lock_s,"exhaustive absolute and remaining-window floors");
          check(actual-cur<=4 && cur-actual<=4,"exhaustive one-publication plus/minus4 bound");
          if(nonempty==0)check(actual<=cur,"exhaustive empty own-movement forbids extension");
        end
      end
    end
    check(dut.vga_guarded_mpc_budget(45,13,15,8,0)==41,"known45 to15 at13 regression");
    check(dut.vga_guarded_mpc_budget(37,30,0,8,0)==36,"known elapsed+6 floor");
    check(dut.vga_guarded_mpc_budget(36,30,45,8,0)==36 &&
          dut.vga_guarded_mpc_budget(36,31,45,8,0)==36,"known remaining6 and5 lock");
    check(dut.vga_guarded_mpc_budget(10,0,5,8,1)==6,"left10 to5 takes one minus4 step to6");
    check(dut.vga_guarded_mpc_budget(6,0,5,8,1)==5,"next fresh left step reaches5");
    check(dut.vga_guarded_mpc_budget(10,4,5,8,1)==7,"left elapsed4 floor permits7");
    check(dut.vga_guarded_mpc_budget(7,4,45,8,1)==7,"left last3 locks7 budget");
    adapt_enable=1;stats_valid=1;clock_edge;stats_valid=0;clock_edge;
    pulse(45,24);check(legacy.green_budget==45,"VGA_MODE0 retains unguarded45 adoption");
    pulse(15,20);check(legacy.green_budget==15,"VGA_MODE0 retains unguarded45 to15 adoption");
    q_ew_str=0;check(q_ew_lft>0 && queue_ew>0,"only same-axis left queue remains");
    pulse(45,20);check(legacy.green_budget==45,"legacy remains unaffected by VGA empty-flow guard");
    sec_tick=1;clock_edge;sec_tick=0;clock_edge;
    check(elapsed==1 && phase_total==20 && countdown==19,"empty movement still counts down on a real sec_tick");
    completed=1;
    $display("VGA_MPC_GUARD_PASS arithmetic_cases=%0d checks=%0d publications=%0d held_cache_checks=%0d",arithmetic_cases,checks,publications,held_checks);
    $finish;
  end
  initial begin #1000000;$fatal(1,"MPC guard watchdog");end
endmodule
