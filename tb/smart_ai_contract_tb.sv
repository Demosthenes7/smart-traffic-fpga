`timescale 1ns/1ps
module smart_ai_contract_tb;
  reg clk=0;always #5 clk=~clk;
  reg [31:0] forecast_ew=0,forecast_ns=0;
  reg adaptive_budget_valid=0,adaptive_budget_available=0;
  reg [5:0] adaptive_budget=0;reg [1:0] adaptive_budget_phase=0;
  reg rst=1,sec_tick=0,adapt_enable=1,stats_valid=0,prediction_valid=0,prediction_available=0;
  reg [1:0] plan_req=1,ped_req=0;
  reg [3:0] priority_req=0;
  reg [7:0] queue_ew=0,queue_ns=0,flow_ew=0,flow_ns=0,predicted_ew=0,predicted_ns=0;
  wire [3:0] veh_red,veh_yellow,veh_green,pending_priority;
  wire [1:0] ped_green,active_plan,service_level,pending_ped;
  wire [2:0] phase_id,stage;wire [5:0] countdown,elapsed;
  smart_traffic_core #(.PREDICTION_FRAC_BITS(4)) dut(.*);
  integer checks=0,scenarios=0,second=0,n,old_stage=2,old_phase=0,old_level=0,entry=0,duration;
  task check;input condition;input [1023:0] message;
    begin checks=checks+1;if(condition!==1'b1)begin $display("AI_CONTRACT_FAIL sec=%0d %0s",second,message);$fatal(1,"AI interface contract");end end
  endtask
  task tick;
    begin
      @(negedge clk);sec_tick=1;@(posedge clk);#2;second=second+1;
      check($countones(veh_green)<=1,"green conflict");
      if(ped_green!=0)check(veh_red==15&&veh_green==0&&veh_yellow==0,"pedestrian conflict");
      if(stage!=old_stage||phase_id!=old_phase||service_level!=old_level)begin
        duration=second-entry;
        case(old_stage)
          0:if(old_phase<4)begin
            check(duration>=15&&duration<=45,"AI violated vehicle green bounds");
            if(old_level==2)check(duration==15,"AI changed urgent duration");
          end else check(duration==8,"AI changed pedestrian duration");
          1:check(duration==3,"AI changed yellow duration");
          2:check(duration==1,"AI changed all-red duration");
        endcase
        old_stage=stage;old_phase=phase_id;old_level=service_level;entry=second;
      end
      @(negedge clk);sec_tick=0;@(posedge clk);#2;
    end
  endtask
  task publish;input [7:0] prediction;input available;
    begin @(negedge clk);stats_valid=1;prediction_valid=1;prediction_available=available;
      predicted_ew=prediction;predicted_ns=prediction;@(posedge clk);#2;
      @(negedge clk);stats_valid=0;prediction_valid=0;@(posedge clk);#2;end
  endtask
  initial begin
    repeat(3)@(posedge clk);@(negedge clk);rst=0;
    scenarios=scenarios+1;publish(0,0);tick;
    check(stage==0&&phase_id==0&&dut.green_budget==20,"baseline budget");
    publish(12,1);check(dut.green_budget==22,"Q4 rate0.75 => round1.5=2 seconds");
    publish(255,1);check(dut.green_budget==45,"maximum predicted demand must clip45");
    tick;check(dut.green_budget==45,"fresh prediction must remain valid first second");
    tick;check(dut.green_budget==20&&!dut.use_prediction,"two-second timeout must fall back");
    scenarios=scenarios+1;publish(255,1);
    @(negedge clk);prediction_available=0;@(posedge clk);#2;
    check(dut.green_budget==20,"ready drop must immediately restore logic budget");
    publish(255,0);check(dut.green_budget==20&&!dut.use_prediction,"valid without available must not affect budget");
    scenarios=scenarios+1;
    for(n=0;n<220;n=n+1)begin
      publish((n%2)?255:0,1);
      @(negedge clk);priority_req=(n==20)?4'b0100:0;ped_req=(n==70)?2'b11:0;
      tick;
      @(negedge clk);priority_req=0;ped_req=0;
    end
    $display("SMART_AI_CONTRACT_PASS checks=%0d scenarios=%0d",checks,scenarios);$finish;
  end
  initial begin #100000;$fatal(1,"AI contract watchdog");end
endmodule
