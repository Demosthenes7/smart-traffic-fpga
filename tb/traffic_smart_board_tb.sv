`timescale 1ns/1ps
module traffic_smart_board_tb;
  reg CLOCK_50=0;always #5 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=4'b1110;
  reg [9:0] SW=10'b0000000001;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  localparam integer CYCLE_SCALE=2;
  traffic_smart #(.CLK_HZ(1000*CYCLE_SCALE)) dut(.*);
  integer checks=0,scenarios=0,priority_pulses=0,ped_pulses=0,arrival_pulses=0;
  integer j,waited,old_count,ew_before,ns_before;
  reg saw_ped=0;
  function [6:0] expected_hex;
    input [3:0] n;
    begin case(n)
    0:expected_hex=7'h40;1:expected_hex=7'h79;2:expected_hex=7'h24;3:expected_hex=7'h30;
    4:expected_hex=7'h19;5:expected_hex=7'h12;6:expected_hex=7'h02;7:expected_hex=7'h78;
    8:expected_hex=7'h00;9:expected_hex=7'h10;10:expected_hex=7'h08;11:expected_hex=7'h03;
    12:expected_hex=7'h46;13:expected_hex=7'h21;14:expected_hex=7'h06;15:expected_hex=7'h0e;
    endcase end
  endfunction
  task check;input condition;input [1023:0] message;
    begin checks=checks+1;if(condition!==1'b1)begin $display("BOARD_FAIL t=%0t stage=%0d phase=%0d %0s",$time,dut.stage,dut.phase_id,message);$fatal(1,"board assertion");end end
  endtask
  task clocks;input integer n;begin repeat(n*CYCLE_SCALE)@(posedge CLOCK_50);#2;end endtask
  task raw_clocks;input integer n;begin repeat(n)@(posedge CLOCK_50);#2;end endtask
  task reset_board;
    begin @(negedge CLOCK_50);KEY=4'b1110;SW=1;clocks(5);@(negedge CLOCK_50);KEY=4'b1111;clocks(6);
      check(dut.rst==0&&dut.stage==2,"reset release must synchronize into all-red");end
  endtask
  task await_condition_green;
    input integer level,phase;
    begin waited=0;while(!(dut.stage==0&&dut.service_level==level&&dut.phase_id==phase)&&waited<100000)begin clocks(1);waited=waited+1;end
      check(waited<100000,"physical inputs did not reach expected service phase");end
  endtask
  always @(posedge CLOCK_50)begin
    #1;
    if(dut.rst)begin priority_pulses=0;ped_pulses=0;arrival_pulses=0;saw_ped=0;end
    else begin
      if(dut.priority_pulse)priority_pulses=priority_pulses+1;
      if(dut.ped_pulse)ped_pulses=ped_pulses+1;
      if(dut.arrival_pulse)arrival_pulses=arrival_pulses+1;
      check($countones(LEDR[3:0])<=1,"board LED vehicle green conflict");
      if(LEDR[6:5]!=0)begin check(LEDR[4:0]==0,"board pedestrian/vehicle conflict");saw_ped=1;end
      check(LEDR[3:0]===dut.veh_green&&LEDR[4]==(|dut.veh_yellow),"board traffic LED mapping");
      check(LEDR[6:5]===dut.ped_green,"board pedestrian LED mapping");
      check(LEDR[7]===((dut.stage==0)&&(dut.service_level!=0)),"priority LED must indicate active priority green");
      check(LEDR[8]==(dut.stage==3),"night LED status mapping");
      check(HEX0===expected_hex(dut.countdown%10)&&HEX1===expected_hex(dut.countdown/10),"decimal countdown display/polarity");
      check(HEX2===expected_hex(dut.phase_id)&&HEX3===expected_hex(dut.active_plan),"phase/plan display mapping");
      if(dut.debug_forecast)begin
        if(dut.prediction_ready)
          check(HEX4===expected_hex(dut.debug_rate_q4[3:0])&&HEX5===expected_hex(dut.debug_rate_q4[7:4]),"held KEY3 must show selected64s forecast Q4 byte");
        else check(HEX4==7'h3f&&HEX5==7'h3f,"forecast debug must show dashes before cold history is ready");
      end else
        check(HEX4===expected_hex(dut.queue_ew>15?15:dut.queue_ew)&&HEX5===expected_hex(dut.queue_ns>15?15:dut.queue_ns),"queue display must saturate at hexadecimal F");
      check(LEDR[9]===((dut.sw_sync[9]&&dut.prediction_ready)?1'b1:dut.heartbeat),"AI-ready/heartbeat LED mapping");
    end
  end
  initial begin
    $dumpfile("traffic_smart_board.vcd");$dumpvars(0,traffic_smart_board_tb);
    scenarios=scenarios+1;$display("BOARD_SCENARIO reset,50MHz-parameterized timebase,20ms priority debounce and held input");
    reset_board;await_condition_green(0,0);
    @(negedge CLOCK_50);SW[4]=1;SW[2]=1;clocks(5);
    @(negedge CLOCK_50);KEY[1]=0;clocks(8);@(negedge CLOCK_50);KEY[1]=1;clocks(30);
    check(priority_pulses==0&&dut.pending_priority==0,"priority input bounce queued an event");
    @(negedge CLOCK_50);KEY[1]=0;clocks(19);check(priority_pulses==0,"priority accepted before20ms");clocks(12);
    check(priority_pulses==1&&dut.pending_priority[3],"SW-selected urgent NS request mapping");
    await_condition_green(2,2);check(LEDR[7]&&LEDR[2],"physical urgent green indicators");
    clocks(40000);check(priority_pulses==1&&dut.pending_priority==0,"held urgent button created repeated requests");
    @(negedge CLOCK_50);KEY[1]=1;clocks(30);

    scenarios=scenarios+1;$display("BOARD_SCENARIO held pedestrian input emits one request and reaches independent crossing");
    reset_board;await_condition_green(0,0);
    @(negedge CLOCK_50);SW[2]=0;KEY[2]=0;clocks(40);
    check(ped_pulses==1&&dut.pending_ped[0],"physical EW pedestrian mapping/debounce");
    await_condition_green(0,4);clocks(30000);
    check(ped_pulses==1&&dut.pending_ped==0&&saw_ped,"held pedestrian key must not continually requeue crossings");
    @(negedge CLOCK_50);KEY[2]=1;clocks(30);

    scenarios=scenarios+1;$display("BOARD_SCENARIO switch traffic tokens counted each second and KEY3 adds one selected vehicle");
    reset_board;
    @(negedge CLOCK_50);SW[6:5]=2;SW[8:7]=3;SW[3]=1;clocks(10);
    waited=0;while(!dut.stats_valid&&waited<1100*CYCLE_SCALE)begin raw_clocks(1);waited=waited+1;end
    check(waited<1100*CYCLE_SCALE&&dut.flow_ew==2&&dut.flow_ns==3,"first1s auto-arrival window wrong/lost boundary arrivals");
    @(negedge CLOCK_50);KEY[3]=0;clocks(35);@(negedge CLOCK_50);KEY[3]=1;clocks(30);
    check(arrival_pulses==1,"vehicle arrival key one-shot");
    waited=0;while(!dut.stats_valid&&waited<1100*CYCLE_SCALE)begin raw_clocks(1);waited=waited+1;end
    check(waited<1100*CYCLE_SCALE&&dut.flow_ew==2&&dut.flow_ns==4,"KEY3 must add exactly one NS vehicle to automatic3/s window");
    check(dut.queue_ns>=7,"NS queue estimate did not retain arrivals while unserved");

    scenarios=scenarios+1;$display("BOARD_SCENARIO raw night switch change waits safe phase boundary");
    reset_board;await_condition_green(0,0);clocks(5000);
    @(negedge CLOCK_50);SW[1:0]=2;clocks(5000);
    check(dut.active_plan==1&&dut.stage==0,"switch changed active plan during green");
    waited=0;while(dut.stage!=3&&waited<30000)begin clocks(1);waited=waited+1;end
    check(waited<30000&&LEDR[8],"physical night selection failed");
    scenarios=scenarios+1;$display("BOARD_SCENARIO trained ROM predictor cold start and Q4 prediction reaches adaptive core");
    reset_board;
    @(negedge CLOCK_50);SW[9]=1;SW[6:5]=1;SW[8:7]=2;clocks(10);
    clocks(7*1000);check(!dut.prediction_ready&&!dut.control_prediction_ready,"V4 must not grant budget before eight valid samples");
    clocks(1000+100);
    check(!dut.prediction_ready&&dut.control_prediction_ready&&dut.control_forecast_source==2,"V4 MA8 bootstrap must precede neural readiness");
    check(dut.u_core.adaptive_budget_seen&&dut.mpc_budget_ready,"bootstrap MA8 MPC did not reach core");
    clocks((dut.AI_INPUTS-1-8)*1000-100);check(!dut.prediction_ready,"trained predictor ready before complete configured history");
    waited=0;while(!dut.prediction_valid&&waited<3000*CYCLE_SCALE)begin raw_clocks(1);waited=waited+1;end
    check(waited<3000*CYCLE_SCALE&&dut.prediction_ready&&!dut.predictor_busy,"trained board predictor did not publish after cold start");
    clocks(2);
    check(dut.u_core.prediction_seen&&dut.u_core.use_prediction,"board trained prediction did not reach adaptive core");
    check(dut.u_core.saved_prediction_ew==dut.predicted_ew&&dut.u_core.saved_prediction_ns==dut.predicted_ns,"board Q4 prediction wires differ from core snapshot");
    waited=0;while(!dut.mpc_budget_valid&&waited<6000*CYCLE_SCALE)begin raw_clocks(1);waited=waited+1;end
    check(waited<6000*CYCLE_SCALE&&dut.mpc_budget_ready&&!dut.mpc_busy,"actual trained forecast did not produce MPC budget");
    clocks(2);
    check(dut.u_core.adaptive_budget_seen&&dut.u_core.use_adaptive_budget,"real MPC budget did not reach core");
    check(dut.u_core.saved_adaptive_budget==dut.mpc_budget,"MPC target differs from accepted core snapshot");
    @(negedge CLOCK_50);KEY[3]=0;clocks(40);
    check(dut.debug_forecast&&HEX4===expected_hex(dut.debug_rate_q4[3:0])&&HEX5===expected_hex(dut.debug_rate_q4[7:4]),"physical KEY3 forecast diagnostic mode");
    @(negedge CLOCK_50);KEY[3]=1;clocks(40);
    check(!dut.debug_forecast,"released KEY3 must return to queue display");
    $display("TRAFFIC_SMART_BOARD_PASS checks=%0d scenarios=%0d CLK_HZ=2000 debounce_cycles=40 AI_INPUTS=%0d",checks,scenarios,dut.AI_INPUTS);$finish;
  end
  initial begin #10000000;$fatal(1,"board TB watchdog expired");end
endmodule
