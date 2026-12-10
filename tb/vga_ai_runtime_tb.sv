`timescale 1ns/1ps
module vga_ai_runtime_tb;
  reg CLOCK_50=0;always #10 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=14;reg [9:0] SW=1;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  traffic_smart #(.CLK_HZ(2000),.ENABLE_AI(1),.VGA_MODE(1)) dut(.*);
  wire [9:0] ref_led;wire [6:0] ref_h0,ref_h1,ref_h2,ref_h3,ref_h4,ref_h5;
  wire [68:0] ref_status;wire [63:0] ref_ext;
  traffic_smart #(.CLK_HZ(2000),.ENABLE_AI(0),.VGA_MODE(1)) pure_logic(
    .CLOCK_50(CLOCK_50),.KEY(KEY),.SW(SW),.LEDR(ref_led),
    .HEX0(ref_h0),.HEX1(ref_h1),.HEX2(ref_h2),.HEX3(ref_h3),.HEX4(ref_h4),.HEX5(ref_h5),
    .video_status(ref_status),.video_ext(ref_ext));
  reg compare_logic=1,completed=0;
  integer checks=0,scenarios=0,seconds_seen=0,manual_events=0,lift_events=0,qualified_mpc_events=0;
  integer n,waited,old_manual,old_total,initial_budget,off_budget;
  reg [7:0] display_byte;
  function [6:0] hex7(input [3:0] v);
    begin case(v)
      0:hex7=7'h40;1:hex7=7'h79;2:hex7=7'h24;3:hex7=7'h30;
      4:hex7=7'h19;5:hex7=7'h12;6:hex7=7'h02;7:hex7=7'h78;
      8:hex7=7'h00;9:hex7=7'h10;10:hex7=7'h08;11:hex7=7'h03;
      12:hex7=7'h46;13:hex7=7'h21;14:hex7=7'h06;default:hex7=7'h0e;
    endcase end
  endfunction
  function integer guarded_budget(input integer cur,spent,raw,active_q,is_left);
    integer target,minimum,maximum,min_b,lock_s;
    begin
      min_b=is_left?5:15;lock_s=is_left?3:6;
      target=raw;minimum=(spent+lock_s>min_b)?spent+lock_s:min_b;if(minimum>45)minimum=45;
      maximum=(active_q==0)?cur:45;
      if(target<min_b)target=min_b;if(target>45)target=45;
      if(target<minimum)target=minimum;if(target>maximum)target=maximum;
      if(target<cur-4)target=cur-4;if(target>cur+4)target=cur+4;
      if(target<minimum)target=minimum;if(target<min_b)target=min_b;if(target>45)target=45;
      guarded_budget=(cur-spent<=lock_s)?cur:target;
    end
  endfunction
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"AI_RUNTIME_FAIL scenario=%0d second=%0d stage=%0d phase=%0d budget=%0d: %s",scenarios,seconds_seen,dut.stage,dut.phase_id,dut.u_core.green_budget,label);end
  endtask
  task clocks(input integer count);begin repeat(count)@(negedge CLOCK_50);end endtask
  task press_car;
    begin KEY[3]=0;clocks(60);KEY[3]=1;clocks(60);end
  endtask
  task wait_publication;
    begin
      @(negedge CLOCK_50);waited=0;
      while(!dut.stats_valid && waited<2100)begin @(negedge CLOCK_50);waited++;end
      check(waited<2100,"real one-second publication missing");
    end
  endtask
  task manual_direction_case(input integer direction,input bit runtime);
    begin
      @(negedge CLOCK_50);SW[2]=direction;SW[8]=runtime;clocks(6);
      old_manual=manual_events;old_total=direction?dut.queue_ns:dut.queue_ew;
      press_car;
      check(manual_events==old_manual+1,"KEY3 must remain a one-shot actual arrival");
      check((direction?dut.queue_ns:dut.queue_ew)==old_total+1,"VGA manual direction must follow SW2, independently of runtime SW8");
    end
  endtask
  always @(posedge CLOCK_50)begin : monitor
    reg accepted,reset_edge,tick_edge,normal_before;
    reg [1:0] phase_edge;
    integer proposed,budget_before,elapsed_before,expected;
    reset_edge=dut.rst;tick_edge=dut.sec_tick;phase_edge=dut.phase_id[1:0];budget_before=dut.u_core.green_budget;
    elapsed_before=dut.elapsed;
    proposed=dut.u_core.use_budget_value;
    expected=guarded_budget(budget_before,elapsed_before,proposed,
      (phase_edge==0)?dut.q_ew_str:((phase_edge==1)?dut.q_ew_lft:((phase_edge==2)?dut.q_ns_str:dut.q_ns_lft)),phase_edge[0]);
    accepted=dut.u_core.vga_apply_mpc_now;
    normal_before=dut.stage==0 && dut.phase_id<4 && dut.service_level==0;
    if(!reset_edge && dut.arrival_pulse)manual_events++;
    #1;
    if(!reset_edge)begin
      if(tick_edge)seconds_seen++;
      check(dut.ai_runtime_en===((dut.ENABLE_AI!=0)&&dut.sw_sync[8]),"runtime qualifier must use synchronized SW8");
      check(video_ext[63:57]==0 && video_ext[56]===dut.fast_2x && video_ext[54]==(dut.ai_runtime_en&&dut.sw_sync[9]) &&
        video_ext[55]==(dut.ai_runtime_en&&dut.sw_sync[9]&&dut.prediction_ready),"runtime/NN-ready extension bits");
      check(LEDR[9]===((dut.ai_runtime_en&&dut.AI_GENERATION>=3&&dut.sw_sync[9]&&dut.prediction_ready)?1'b1:dut.heartbeat),"runtime-aware ready/heartbeat LED");
      check(dut.phase_total>=1 && dut.countdown<=dut.phase_total,"total bounds");
      if(dut.stage==0 && dut.phase_id<4)check(dut.phase_total==dut.u_core.green_budget,"phase_total must follow the existing budget register combinationally");
      if(!dut.ai_runtime_en)check(!dut.core_mpc_budget_valid&&!dut.core_mpc_budget_available,"runtime off must mask both MPC qualifications");
      if(dut.debug_forecast)begin
        if(!dut.prediction_ready)check(HEX4==7'h3f&&HEX5==7'h3f,"cold real NN displays dashes");
        else begin
          display_byte=dut.sw_sync[2]?dut.forecast_ns[31:24]:dut.forecast_ew[31:24];
          check(HEX4===hex7(display_byte[3:0])&&HEX5===hex7(display_byte[7:4]),"ready real NN diagnostic byte must use SW2");
        end
      end else begin
        display_byte=dut.sw_sync[2]?dut.queue_ns:dut.queue_ew;
        check(HEX4===hex7(display_byte[3:0])&&HEX5===hex7(display_byte[7:4]),"VGA full queue byte must use SW2");
      end
      if(compare_logic)begin
        check(video_status===ref_status && video_ext[53:0]===ref_ext[53:0] && LEDR[8:0]===ref_led[8:0],
          "without accepted AI budgets, ENABLE_AI1 has the same real traffic behavior as pure logic");
        if(!dut.debug_forecast)check({HEX5,HEX4,HEX3,HEX2,HEX1,HEX0}==={ref_h5,ref_h4,ref_h3,ref_h2,ref_h1,ref_h0},"pure-logic display behavior differs while runtime/fixed masks MPC");
      end
      if(normal_before && dut.stage==0 && dut.service_level==0 && dut.phase_id[1:0]==phase_edge)begin
        if(accepted)begin
          qualified_mpc_events++;
          check(dut.u_core.green_budget==expected && dut.phase_total==expected,"single actual MPC adoption follows independent step/empty/floor/lock reference");
          if(expected>budget_before)begin
            lift_events++;
            $display("AI_RUNTIME_MPC_LIFT second=%0d phase=%0d before=%0d after=%0d countdown=%0d phase_total=%0d real_mpc=%0d",seconds_seen,dut.phase_id,budget_before,dut.u_core.green_budget,dut.countdown,dut.phase_total,dut.mpc_budget);
          end
        end else check(dut.u_core.green_budget==budget_before,"held cached proposal cannot perform another budget step");
        if(budget_before-elapsed_before<=(phase_edge[0]?3:6))check(dut.u_core.green_budget==budget_before,"real planner cannot rewrite phase-specific final lock window");
        check(dut.countdown>0 && dut.countdown+5>=budget_before-elapsed_before,"normal green stays nonzero and countdown drops at most five per edge");
      end
    end
  end
  initial begin
    scenarios++;clocks(6);KEY=15;clocks(8);
    manual_direction_case(0,0);manual_direction_case(1,0);
    @(negedge CLOCK_50);SW[9]=1;clocks(6);
    check(!dut.ai_runtime_en && video_ext[55:54]==0,"logic layer uses SW9 while runtime remains off");
    manual_direction_case(0,1);
    check(!dut.prediction_ready && video_ext[54] && !video_ext[55],"cold AI request must be distinct from neural readiness");
    @(negedge CLOCK_50);SW[8]=0;SW[9]=0;clocks(6);
    check(!dut.ai_runtime_en && !dut.core_mpc_budget_available && video_ext[55:54]==0,"runtime turns off without changing manual direction");

    scenarios++;
    // A real manual NS stream of one event per second warms the frozen128x256
    // predictor. No model/forecast/queue output is forced or fabricated.
    @(negedge CLOCK_50);SW[2]=1;
    for(n=0;n<130;n++)begin wait_publication;press_car;end
    // A publication invalidates the previous control snapshot until the real
    // 1054-cycle neural pass finishes. Wait for that pass, not just sample count.
    waited=0;
    while(!(dut.prediction_ready && dut.control_prediction_ready && !dut.predictor_busy) && waited<1800)begin @(negedge CLOCK_50);waited++;end
    check(dut.prediction_ready && dut.control_prediction_ready && !dut.predictor_busy,"frozen real NN must publish after complete history and inference latency");
    check(dut.g_vga_statistics.u_vga_stats.overflow_count==0,"directed warmup must preserve every manual arrival");
    check(!dut.ai_runtime_en && !dut.core_mpc_budget_available,"NN history warms independently of runtime gate");
    $display("AI_RUNTIME_REAL_NN_READY second=%0d NN=%h/%h queues=%0d/%0d history=%0d",seconds_seen,dut.forecast_ew,dut.forecast_ns,dut.queue_ew,dut.queue_ns,dut.control_valid_samples);

    scenarios++;
    // Switch on a complete ordinary NS green with SW9 still fixed. The same
    // real planner can compute, but fixed timing must not accept its proposal.
    while((dut.stage==0 && dut.phase_id==2 && dut.elapsed==0)!==1'b1)@(negedge CLOCK_50);
    initial_budget=dut.u_core.green_budget;
    @(negedge CLOCK_50);SW[8]=1;clocks(6);
    check(dut.ai_runtime_en && video_ext[55:54]==0,"AI runtime plus fixed timing is not AI adaptive control");
    waited=0;while(!dut.prediction_ready && waited<1800)begin @(negedge CLOCK_50);waited++;end
    check(dut.prediction_ready,"wait for the current real NN pass before ready-display checks");
    KEY[3]=0;clocks(70);check(dut.debug_forecast,"held KEY3 enables real NN diagnostic");
    SW[2]=0;clocks(6);SW[2]=1;clocks(6);KEY[3]=1;clocks(60);
    check(dut.u_core.green_budget==initial_budget,"SW9 off cannot accept a real MPC budget");
    compare_logic=0;
    @(negedge CLOCK_50);SW[9]=1;clocks(6);
    check(video_ext[55:54]==3 && LEDR[9],"ready AI adaptive layer flags and LED");
    waited=0;
    while(lift_events==0 && waited<16000)begin @(negedge CLOCK_50);waited++;end
    check(lift_events>0 && qualified_mpc_events>0 && dut.phase_total>initial_budget,"actual real-MPC budget must lift the active VGA phase");

    scenarios++;
    @(negedge CLOCK_50);SW[8]=0;clocks(6);off_budget=dut.u_core.green_budget;
    check(!dut.core_mpc_budget_valid&&!dut.core_mpc_budget_available && video_ext[55:54]==0,"turning runtime back off masks all AI control qualification");
    clocks(100);
    check(dut.u_core.green_budget==off_budget && dut.control_valid_samples==128,"turning AI off preserves the current latched phase and qualified NN history");
    check(!dut.debug_forecast,"released key and runtime off restore queue view");
    completed=1;
    $display("VGA_AI_RUNTIME_PASS scenarios=%0d checks=%0d logical_seconds=%0d real_nn_history=%0d qualified_mpc=%0d lifts=%0d",scenarios,checks,seconds_seen,dut.control_valid_samples,qualified_mpc_events,lift_events);
    $finish;
  end
  initial begin #40000000;$fatal(1,"runtime AI watchdog");end
endmodule
