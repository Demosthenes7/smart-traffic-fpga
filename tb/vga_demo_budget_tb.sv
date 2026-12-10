`timescale 1ns/1ps
// Directed final-demo contracts: complete independent cost rollouts for both
// candidate families, legacy default equivalence, and real5/6/7-second exits.
module vga_demo_budget_tb;
  reg clk=0;always #5 clk=~clk;
  reg rst=1;
  integer checks=0,vectors=0,cost_checks=0,left_exits=0,legacy_clocks=0;
  reg start=0,invalidate=0;
  reg [1:0] phase=0;
  reg [5:0] elapsed=0;
  reg [7:0] queue_ew=0,queue_ns=0;
  reg [31:0] forecast_ew=0,forecast_ns=0;
  wire valid5,ready5,busy5,valid15,ready15,busy15,valid_f,ready_f,busy_f;
  wire [5:0] budget5,budget15,budget_f;
  wire [1:0] phase5,phase15,phase_f;
  `define MPC_INPUTS .clk(clk),.rst(rst),.invalidate(invalidate),.start(start),.phase(phase),.elapsed(elapsed), \
    .queue_ew(queue_ew),.queue_ns(queue_ns),.forecast_ew(forecast_ew),.forecast_ns(forecast_ns)
  smart_green_mpc #(.LEFT_MIN_GREEN(5)) short_left(`MPC_INPUTS,
    .budget_valid(valid5),.budget_ready(ready5),.budget(budget5),.budget_phase(phase5),.busy(busy5));
  smart_green_mpc defaults(`MPC_INPUTS,
    .budget_valid(valid15),.budget_ready(ready15),.budget(budget15),.budget_phase(phase15),.busy(busy15));
  smart_green_mpc_frozen frozen(`MPC_INPUTS,
    .budget_valid(valid_f),.budget_ready(ready_f),.budget(budget_f),.budget_phase(phase_f),.busy(busy_f));
  `undef MPC_INPUTS

  reg c_rst=1,c_tick=0,c_stats=0,c_adapt=1,c_valid=0,c_available=0;
  reg [1:0] c_plan=0,c_ped=0;
  reg [3:0] c_prio=0;
  reg [5:0] c_proposal=5;
  reg [1:0] c_tag=0;
  wire [2:0] c_phase,c_stage;
  wire [5:0] c_elapsed,c_count,c_total,c_ped_count;
  wire [3:0] c_green,c_yellow,c_red,c_service;
  wire [1:0] c_ped_green,c_level,c_active,c_pending_ped,c_flash,c_veh_valid;
  wire [3:0] c_pending;
  wire c_ped_valid;
  smart_traffic_core #(.VGA_MODE(1),.PREDICTION_MODE(5)) core(
    .clk(clk),.rst(c_rst),.sec_tick(c_tick),.plan_req(c_plan),.adapt_enable(c_adapt),
    .priority_req(c_prio),.ped_req(c_ped),.queue_ew(8'd0),.queue_ns(8'd0),
    .flow_ew(8'd0),.flow_ns(8'd0),.stats_valid(c_stats),
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0),
    .forecast_ew(32'd0),.forecast_ns(32'd0),.adaptive_budget_valid(c_valid),
    .adaptive_budget_available(c_available),.adaptive_budget(c_proposal),.adaptive_budget_phase(c_tag),
    .veh_red(c_red),.veh_yellow(c_yellow),.veh_green(c_green),.ped_green(c_ped_green),
    .phase_id(c_phase),.stage(c_stage),.countdown(c_count),.active_plan(c_active),.service_level(c_level),
    .pending_priority(c_pending),.pending_ped(c_pending_ped),.elapsed(c_elapsed),
    .q_ew_str(6'd0),.q_ew_lft(6'd0),.q_ns_str(6'd0),.q_ns_lft(6'd0),
    .arr_rate_ew(2'd0),.arr_rate_ns(2'd0),.phase_total(c_total),.veh_cd_valid(c_veh_valid),
    .ped_cd_valid(c_ped_valid),.ped_flash(c_flash),.ped_countdown(c_ped_count),.vga_service_green(c_service));

  integer expected5,expected15;
  integer costs5[0:15],costs15[0:15];
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"DEMO_BUDGET_FAIL vector=%0d core_phase=%0d core_elapsed=%0d budget=%0d: %s",vectors,c_phase,c_elapsed,c_total,label);end
  endtask
  function integer avg(input [31:0] values,input integer head);
    begin case(head) 0:avg=values[7:0];1:avg=values[15:8];2:avg=values[23:16];default:avg=values[31:24];endcase end
  endfunction
  function integer rate(input [31:0] values,input integer step);
    integer head,delta;
    begin
      head=step<8?0:step<16?1:step<32?2:3;
      if(head==0)rate=avg(values,0);
      else begin delta=2*avg(values,head)-avg(values,head-1);rate=delta<0?0:delta;end
    end
  endfunction
  task reference(input integer left_min);
    integer k,t,length,remaining,ph,st,qe,qn,cost,best,best_len,re,rn;
    begin
      best=2147483647;best_len=45;
      for(k=0;k<16;k++)begin
        if(phase[0] && left_min<15)length=k==15?45:left_min+2*k;
        else length=15+2*k;
        remaining=length>elapsed?length-elapsed:1;
        ph=phase;st=0;qe=queue_ew*16;qn=queue_ns*16;cost=0;
        for(t=0;t<32;t++)begin
          re=rate(forecast_ew,t);rn=rate(forecast_ns,t);
          qe=qe+re;qn=qn+rn;
          if(st==0 && ph<2)qe=qe<32?0:qe-32;
          if(st==0 && ph>=2)qn=qn<32?0:qn-32;
          cost=cost+qe+qn;
          if(t==31)cost=cost+8*(qe>qn?qe:qn);
          if(remaining>1)remaining--;
          else if(st==0)begin st=1;remaining=3;end
          else if(st==1)begin st=2;remaining=1;end
          else begin st=0;ph=(ph+1)%4;remaining=(ph%2)?left_min:15;end
        end
        if(left_min==5)costs5[k]=cost;else costs15[k]=cost;
        if(cost<best || (cost==best && length<best_len))begin best=cost;best_len=length;end
      end
      if(left_min==5)expected5=best_len;else expected15=best_len;
    end
  endtask
  task planner_case(input integer p,e,qe,qn,input [31:0] fe,fn);
    integer timeout;
    begin
      @(negedge clk);phase=p;elapsed=e;queue_ew=qe;queue_ns=qn;forecast_ew=fe;forecast_ns=fn;
      reference(5);reference(15);start=1;
      @(posedge clk);#2;check(busy5&&busy15&&!ready5&&!ready15,"both engines snapshot new inputs");
      @(negedge clk);start=0;
      timeout=0;while(!valid5&&timeout<84)begin @(posedge clk);#2;timeout++;end
      check(timeout==83 && valid15 && ready5 && ready15 && !busy5 && !busy15,"unchanged83-clock publication contract");
      check(budget5==expected5 && budget15==expected15 && phase5==p && phase15==p,"selected budgets match complete independent rollout");
      for(integer k=0;k<16;k++)begin
        check(short_left.candidate_costs[k]==costs5[k],"short-left candidate full cost mismatch");
        check(defaults.candidate_costs[k]==costs15[k],"legacy-default candidate full cost mismatch");
        check(defaults.candidate_costs[k]===frozen.candidate_costs[k],"default15 candidate cost differs from actual baseline");
        cost_checks+=3;
      end
      if(qe==0 && qn==0 && fe==0 && fn==0)begin
        check(budget5==(p%2?5:15) && budget15==15,"zero-cost tie picks shortest legal member in each candidate family");
      end
      vectors++;
    end
  endtask
  always @(posedge clk)begin
    #1;
    check({valid15,ready15,busy15,budget15,phase15}==={valid_f,ready_f,busy_f,budget_f,phase_f},"default15 public planner outputs differ from actual baseline");
    legacy_clocks++;
    if(!c_rst)begin
      check($countones(c_green)<=1 && !(|(c_green&c_yellow)),"core lamp interlock");
      if(c_stage==0 && c_phase<4)begin
        check(c_count>0 && c_total>=(c_phase[0]?5:15) && c_total<=45,"active normal countdown never jumps to0 or violates phase floor");
        if(c_phase[0])check(c_ped_green==0 && !c_ped_valid,"short left cannot admit pedestrian");
        else if(c_count<=2)check(c_ped_green==0,"straight final2s pedestrian clearing");
      end
      if(c_stage!=0)check(c_service==0,"clearance cannot issue new departure token");
    end
  end
  task c_cycle(input bit tick);
    begin @(negedge clk);c_tick=tick;c_stats=tick;@(posedge clk);#2;@(negedge clk);c_tick=0;c_stats=0;end
  endtask
  task c_seconds(input integer n);begin repeat(n)c_cycle(1);end endtask
  task core_reset(input bit adaptive,input integer plan);
    begin
      @(negedge clk);c_rst=1;c_tick=0;c_stats=0;c_adapt=adaptive;c_plan=plan;c_ped=0;c_prio=0;c_valid=0;c_available=0;
      repeat(3)@(posedge clk);@(negedge clk);c_rst=0;c_cycle(0);
    end
  endtask
  task enter_left;
    integer watchdog;
    begin
      watchdog=0;
      while(!(c_stage==0 && c_phase==1)&&watchdog<80)begin c_cycle(1);watchdog++;end
      check(watchdog<80 && c_elapsed==0 && c_total==10,"pure-logic entry is actual10-second left green");
    end
  endtask
  task propose(input integer raw);
    integer old;
    begin
      @(negedge clk);c_proposal=raw;c_tag=c_phase[1:0];c_available=1;c_valid=1;
      @(posedge clk);#2;old=c_total;
      @(negedge clk);c_valid=0;
      repeat(12)begin @(posedge clk);#2;check(c_total==old,"cached proposal cannot apply another step");end
    end
  endtask
  task exact_exit(input integer total);
    begin
      check(c_total==total,"short-left admitted budget");
      while(c_elapsed<total-1)begin c_cycle(1);check(c_stage==0 && c_count==total-c_elapsed,"short green real-second countdown");end
      @(negedge clk);c_tick=1;c_stats=1;#1;
      check(c_count==1 && c_service==0,"last1 remains visible and terminal token suppressed");
      @(posedge clk);#2;check(c_stage==1&&c_count==3,"short green exits directly into yellow3 without0");
      @(negedge clk);c_tick=0;c_stats=0;
      c_seconds(2);check(c_stage==1&&c_count==1,"full yellow3");
      c_cycle(1);check(c_stage==2&&c_count==1,"full all-red1");
      c_cycle(1);check(c_stage==0,"normal ring resumes after clearance");left_exits++;
      $display("DEMO_SHORT_LEFT_EXIT total=%0d seconds PASS",total);
    end
  endtask
  initial begin
    repeat(3)@(posedge clk);@(negedge clk);rst=0;
    for(integer p=0;p<4;p++)begin
      planner_case(p,0,0,0,0,0);
      for(integer e=0;e<=44;e+=4)begin
        planner_case(p,e,(p*17+e*7)%127,(p*29+e*3)%127,
          {8'd23,8'd18,8'd11,8'd7},{8'd19,8'd13,8'd9,8'd3});
        planner_case(p,e,(e*5)%64,(e*11)%64,
          {8'd1,8'd0,8'd6,8'd16},{8'd0,8'd8,8'd2,8'd12});
      end
    end
    // Complete legal left-phase paths:10->6->5,10->6 and10 at elapsed4->7.
    core_reset(1,0);enter_left;propose(5);check(c_total==6,"10->6 first bounded publication");propose(5);exact_exit(5);
    core_reset(1,0);enter_left;propose(5);exact_exit(6);
    core_reset(1,0);enter_left;c_seconds(4);propose(5);check(c_total==7,"elapsed4 protects last3 and yields7");propose(45);check(c_total==7,"last3 refuses extension even on new publication");exact_exit(7);
    // Ordinary pending requests may preempt a left only after5 real seconds.
    core_reset(1,0);enter_left;c_prio=8;c_cycle(0);c_prio=0;
    c_seconds(4);check(c_stage==0&&c_elapsed==4,"left priority cannot preempt before5");
    c_cycle(1);check(c_stage==1&&c_count==3,"ordinary left priority preempts at5");
    c_seconds(4);check(c_stage==0&&c_phase==2&&c_level==2&&c_count==15,"urgent hold remains15");
    c_seconds(14);check(c_stage==0&&c_count==1,"urgent not shortened by left minimum");c_cycle(1);check(c_stage==1,"urgent ends at15");
    // Fixed plans and plan11 fast-demo normalization retain prescribed budgets.
    core_reset(0,3);c_cycle(1);check(c_active==0&&c_total==20,"plan11 is fixed peak20");
    c_seconds(20);c_seconds(4);check(c_phase==1&&c_total==15,"fixed peak left remains15");
    c_seconds(14);check(c_stage==0&&c_count==1,"fixed left runs all15");c_cycle(1);check(c_stage==1,"fixed left exits at15");
    core_reset(1,0);enter_left;exact_exit(10);
    $display("VGA_DEMO_BUDGET_PASS checks=%0d vectors=%0d full_candidate_cost_checks=%0d default_baseline_clocks=%0d short_left_exits=%0d",checks,vectors,cost_checks,legacy_clocks,left_exits);
    $finish;
  end
  initial begin #5000000;$fatal(1,"demo budget watchdog");end
endmodule
