`timescale 1ns/1ps
// One accelerated logical-second enable drives both unchanged-baseline and
// revised controllers. Queue/flow publications use the real RTL stats blocks.
module vga_control_tb;
  reg clk=0; always #5 clk=~clk;
  reg rst=1,sec_tick=0,adapt_enable=0,clearance_busy=0;
  reg [1:0] plan_req=1,ped_req=0,ped_served=0;
  reg [3:0] priority_req=0,manual_ew=0,manual_ns=0;
  reg [1:0] rate_ew=0,rate_ns=0;
  wire [3:0] arrivals_ew=(sec_tick ? {2'b0,rate_ew}:4'd0)+manual_ew;
  wire [3:0] arrivals_ns=(sec_tick ? {2'b0,rate_ns}:4'd0)+manual_ns;
  wire [7:0] queue_ew,queue_ns,flow_ew,flow_ns;
  wire [7:0] old_queue_ew,old_queue_ns,old_flow_ew,old_flow_ns;
  wire stats_valid,old_stats_valid;
  wire [3:0] veh_red,veh_yellow,veh_green,pending_priority;
  wire [1:0] ped_green,ped_admit,active_plan,service_level,pending_ped;
  wire [2:0] phase_id,stage;
  wire [5:0] countdown,elapsed;
  wire [3:0] old_red,old_yellow,old_green,old_pending_priority;
  wire [1:0] old_ped,old_plan,old_level,old_pending_ped;
  wire [2:0] old_phase,old_stage;
  wire [5:0] old_count,old_elapsed;
  wire [3:0] frozen_red,frozen_yellow,frozen_green,frozen_pending_priority;
  wire [1:0] frozen_ped,frozen_plan,frozen_level,frozen_pending_ped;
  wire [2:0] frozen_phase,frozen_stage;
  wire [5:0] frozen_count,frozen_elapsed;

  smart_flow_stats new_stats(.clk(clk),.rst(rst),.sec_tick(sec_tick),
    .arrival_ew(arrivals_ew),.arrival_ns(arrivals_ns),
    .serve_ew(|veh_green[1:0]),.serve_ns(|veh_green[3:2]),
    .flow_ew(flow_ew),.flow_ns(flow_ns),.queue_ew(queue_ew),.queue_ns(queue_ns),.stats_valid(stats_valid));
  smart_flow_stats old_stats(.clk(clk),.rst(rst),.sec_tick(sec_tick),
    .arrival_ew(arrivals_ew),.arrival_ns(arrivals_ns),
    .serve_ew(|old_green[1:0]),.serve_ns(|old_green[3:2]),
    .flow_ew(old_flow_ew),.flow_ns(old_flow_ns),.queue_ew(old_queue_ew),.queue_ns(old_queue_ns),.stats_valid(old_stats_valid));
  smart_traffic_core #(.VGA_MODE(1)) dut(
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
    .priority_req(priority_req),.ped_req(ped_req),.ped_served(ped_served),.clearance_busy(clearance_busy),
    .queue_ew(queue_ew),.queue_ns(queue_ns),.flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0),
    .forecast_ew(32'd0),.forecast_ns(32'd0),.adaptive_budget_valid(1'b0),.adaptive_budget_available(1'b0),
    .adaptive_budget(6'd0),.adaptive_budget_phase(2'd0),
    .veh_red(veh_red),.veh_yellow(veh_yellow),.veh_green(veh_green),.ped_green(ped_green),.ped_admit(ped_admit),
    .phase_id(phase_id),.stage(stage),.countdown(countdown),.active_plan(active_plan),.service_level(service_level),
    .pending_priority(pending_priority),.pending_ped(pending_ped),.elapsed(elapsed));
  smart_traffic_core_before before_core(
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
    .priority_req(priority_req),.ped_req(ped_req),
    .queue_ew(old_queue_ew),.queue_ns(old_queue_ns),.flow_ew(old_flow_ew),.flow_ns(old_flow_ns),.stats_valid(old_stats_valid),
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0),
    .forecast_ew(32'd0),.forecast_ns(32'd0),.adaptive_budget_valid(1'b0),.adaptive_budget_available(1'b0),
    .adaptive_budget(6'd0),.adaptive_budget_phase(2'd0),
    .veh_red(old_red),.veh_yellow(old_yellow),.veh_green(old_green),.ped_green(old_ped),
    .phase_id(old_phase),.stage(old_stage),.countdown(old_count),.active_plan(old_plan),.service_level(old_level),
    .pending_priority(old_pending_priority),.pending_ped(old_pending_ped),.elapsed(old_elapsed));
  // Exact cycle-by-cycle check that the default parameter preserves baseline.
  smart_traffic_core frozen_core(
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
    .priority_req(priority_req),.ped_req(ped_req),.ped_served(ped_served),.clearance_busy(clearance_busy),
    .queue_ew(old_queue_ew),.queue_ns(old_queue_ns),.flow_ew(old_flow_ew),.flow_ns(old_flow_ns),.stats_valid(old_stats_valid),
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0),
    .forecast_ew(32'd0),.forecast_ns(32'd0),.adaptive_budget_valid(1'b0),.adaptive_budget_available(1'b0),
    .adaptive_budget(6'd0),.adaptive_budget_phase(2'd0),
    .veh_red(frozen_red),.veh_yellow(frozen_yellow),.veh_green(frozen_green),.ped_green(frozen_ped),.ped_admit(),
    .phase_id(frozen_phase),.stage(frozen_stage),.countdown(frozen_count),.active_plan(frozen_plan),.service_level(frozen_level),
    .pending_priority(frozen_pending_priority),.pending_ped(frozen_pending_ped),.elapsed(frozen_elapsed));

  integer checks=0,scenario_id=0,logical_second=0,trace_fd;
  integer i,n,target,first_direction,expected_old;
  integer old_s,old_p,old_c;
  reg [1:0] phase_seen=0;
  task check(input bit condition,input string message);
    begin
      checks=checks+1;
      if(!condition) begin
        $display("VGA_CONTROL_FAIL scenario=%0d second=%0d phase=%0d stage=%0d elapsed=%0d count=%0d: %s",
          scenario_id,logical_second,phase_id,stage,elapsed,countdown,message);
        $fatal(1,"vga control assertion");
      end
    end
  endtask
  function integer candidate(input integer p,input integer plan,input bit adaptive,
    input integer qe,input integer qn,input integer fe,input integer fn);
    integer base,value;
    begin
      if(plan==0) begin
        case(p) 0:base=30;1:base=20;2:base=20;default:base=15;endcase
      end else base=(p==0 || p==2)?20:15;
      value=base;
      if(adaptive) value=base+((p<2?qe:qn)>>1)+2*(p<2?fe:fn);
      candidate=(value<15)?15:((value>45)?45:value);
    end
  endfunction
  task reset_case(input string name);
    begin
      scenario_id=scenario_id+1;
      $display("VGA_CONTROL_SCENARIO %0d: %s",scenario_id,name);
      @(negedge clk);rst=1;sec_tick=0;adapt_enable=0;clearance_busy=0;
      plan_req=1;ped_req=0;ped_served=0;priority_req=0;rate_ew=0;rate_ns=0;manual_ew=0;manual_ns=0;
      repeat(3)@(posedge clk);@(negedge clk);rst=0;repeat(3)@(posedge clk);#2;
      logical_second=0;
      check(stage==2 && veh_red==15,"reset all-red");
    end
  endtask
  task second;
    begin
      @(negedge clk);sec_tick=1;
      @(posedge clk);#2;
      @(negedge clk);sec_tick=0;
      repeat(3)@(posedge clk);#2;
      logical_second=logical_second+1;
      $fdisplay(trace_fd,"%0d,%0d,1,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
        scenario_id,logical_second,adapt_enable,flow_ew,flow_ns,queue_ew,queue_ns,
        candidate(phase_id,active_plan,adapt_enable,queue_ew,queue_ns,flow_ew,flow_ns),
        dut.green_budget,countdown,phase_id,stage,elapsed,veh_green,ped_green,ped_admit,clearance_busy,
        old_flow_ew,old_queue_ew,before_core.green_budget,old_count,old_phase,old_stage,old_elapsed);
      $display("TICK case=%0d s=%0d sec_tick=1 EW flow=%0d q=%0d candidate=%0d latched=%0d actual=%0d phase=%0d stage=%0d old_target=%0d old_actual=%0d",
        scenario_id,logical_second,flow_ew,queue_ew,candidate(phase_id,active_plan,adapt_enable,queue_ew,queue_ns,flow_ew,flow_ns),
        dut.green_budget,countdown,phase_id,stage,before_core.green_budget,old_count);
    end
  endtask
  task seconds(input integer count);
    integer j;begin for(j=0;j<count;j=j+1)second;end
  endtask
  task await_phase(input integer wanted,input integer level);
    integer j;begin j=0;
      while(!(stage==0 && phase_id==wanted && service_level==level) && j<400)begin second;j=j+1;end
      check(j<400,"phase/service bounded progress");
    end
  endtask
  task await_stage(input integer wanted);
    integer j;begin j=0;
      while(stage!=wanted && j<400)begin second;j=j+1;end
      check(j<400,"stage bounded progress");
    end
  endtask
  task ped_event(input [1:0] req,input [1:0] served);
    begin @(negedge clk);ped_req=req;ped_served=served;@(posedge clk);#2;
      @(negedge clk);ped_req=0;ped_served=0;@(posedge clk);#2;end
  endtask
  task priority_event(input [3:0] bits);
    begin @(negedge clk);priority_req=bits;@(posedge clk);#2;
      @(negedge clk);priority_req=0;@(posedge clk);#2;end
  endtask

  always @(posedge clk) begin
    #1;
    if(!rst) begin
      check({old_red,old_yellow,old_green,old_ped,old_phase,old_stage,old_count,old_plan,old_level,old_pending_priority,old_pending_ped,old_elapsed}===
        {frozen_red,frozen_yellow,frozen_green,frozen_ped,frozen_phase,frozen_stage,frozen_count,frozen_plan,frozen_level,frozen_pending_priority,frozen_pending_ped,frozen_elapsed},
        "VGA_MODE=0 differs from saved pre-change source");
      check((^{veh_red,veh_yellow,veh_green,ped_green,ped_admit,phase_id,stage,countdown})!==1'bx,"known VGA public outputs");
      check($countones(veh_green)<=1 && $countones(ped_green)<=1,"one vehicle phase and one pedestrian group");
      check((veh_green & veh_yellow)==0 && ped_admit==ped_green,"lamps reflect actual admission");
      if(stage!=0) check(veh_green==0 && ped_admit==0,"clearance/night forbids new admission");
      if(|veh_green[1:0]) check(ped_green[0]==0,"EW vehicles do not cross west/east pedestrian paths");
      if(|veh_green[3:2]) check(ped_green[1]==0,"NS vehicles do not cross north/south pedestrian paths");
      if(veh_green[1] || veh_green[3])check(ped_green==0,"left-turn and pedestrian paths never admitted together");
      if(stage==0 && phase_id<4 && phase_id[0] && elapsed<8)check(veh_green==0,"left-turn pedestrian prefix vehicle red");
      if(stage==0 && service_level==2)check(ped_green==0,"urgent service does not admit pedestrians");
    end
  end

  reg [5:0] edge_count;
  reg edge_tick,edge_reset;
  always @(posedge clk) begin
    edge_count=countdown;edge_tick=sec_tick;edge_reset=rst;
    #1;
    if(!edge_tick && !edge_reset && !$isunknown(edge_count) && countdown!==edge_count)
      $fatal(1,"VGA countdown changed between second enables old=%0d new=%0d phase=%0d",edge_count,countdown,phase_id);
  end
  initial begin
    trace_fd=$fopen("evidence/revision_20261207_175328/vga_control_seconds.csv","w");
    $fdisplay(trace_fd,"case,second,sec_tick_sampled,adaptive,flow_ew,flow_ns,queue_ew,queue_ns,candidate,latched_vehicle_green,countdown,phase,stage,elapsed,vehicle_admit,ped_lamp,ped_admit,clearance_busy,before_flow_ew,before_queue_ew,before_target,before_countdown,before_phase,before_stage,before_elapsed");

    reset_case("same conditions: 3 EW arrivals/s, one initially queued car, SW9 ON at015");
    // Existing one-car queue plus the continuing 3/s stream reproduces the
    // supplied reading exactly; both baseline and revision receive same tokens.
    @(negedge clk);manual_ew=1;@(posedge clk);@(negedge clk);manual_ew=0;rate_ew=3;
    second;check(countdown==20 && old_count==20,"both start fixed20");
    seconds(5);check(countdown==15 && old_count==15,"same starting015");
    adapt_enable=1;
    for(i=0;i<5;i=i+1) begin
      second;
      case(i)0:expected_old=25;1:expected_old=24;2:expected_old=24;3:expected_old=23;default:expected_old=23;endcase
      check(old_count==expected_old,"before015,025,024,024,023,023 reproduced");
      check(countdown==14-i && dut.green_budget==20,"after015,014,013,012,011,010 and locked20");
    end
    await_phase(1,0);check(dut.green_budget>15 && countdown==dut.green_budget+8,"SW9 takes effect only at next normal phase");

    reset_case("zero flow and four normal phases with uninterrupted one-second countdown");
    for(n=0;n<4;n=n+1) begin
      await_phase(n,0);target=dut.green_budget;
      check(target==(n%2==0?20:15),"zero-flow phase baseline budget");
      if(n%2==0)check(ped_green==(n==0?2:1),"straight parallel pedestrian position mapping");
      else check(countdown==target+8 && ped_green==(n==1?2:1),"left begins additional8s pedestrian prefix");
      old_c=countdown;
      while(stage==0 && phase_id==n)begin
        second;
        if(stage==0 && phase_id==n)begin check(countdown==old_c-1,"each phase second decrements exactly one");old_c=countdown;end
      end
      check(stage==1 && countdown==3,"green expiry immediately displays yellow3");
    end

    reset_case("adaptive45 maximum, switch OFF midgreen, next ordinary phase fixed");
    adapt_enable=1;
    @(negedge clk);manual_ew=15;repeat(20)@(posedge clk);@(negedge clk);manual_ew=0;
    clearance_busy=1;second;clearance_busy=0;
    second;check(dut.green_budget==45 && countdown==45,"high validated queue bounded45");
    seconds(5);adapt_enable=0;seconds(5);check(dut.green_budget==45 && countdown==35,"OFF does not shrink current green");
    await_phase(1,0);check(dut.green_budget==15 && countdown==23,"OFF applied next left phase plus8s prefix");

    reset_case("sustained3/s: live queue grows and45 cap remains latched");
    rate_ew=3;rate_ns=3;adapt_enable=1;second;target=dut.green_budget;
    for(i=0;i<12;i=i+1)begin second;check(dut.green_budget==target,"continuous flow does not update active budget");end
    await_phase(1,0);check(dut.green_budget<=45 && dut.green_budget>=15,"next phase bounded15..45");
    await_phase(2,0);check(dut.green_budget==45,"sustained demand reaches45 cap");

    reset_case("left prefix waits for actual crossing clearance and then holds vehicle release");
    await_phase(1,0);clearance_busy=1;
    seconds(4);check(ped_admit==0 && veh_green==0,"second half of prefix clears without new admission");
    seconds(4);check(elapsed==8 && countdown==0 && veh_green==0,"busy at prefix end shows clearing0");
    seconds(5);check(elapsed==8 && countdown==0,"prefix wait does not advance vehicle timer");
    @(negedge clk);clearance_busy=0;repeat(3)@(posedge clk);#2;
    check(veh_green==0 && countdown==0,"midsecond clearance waits for a true second boundary");
    second;
    check(veh_green==2 && countdown==15,"clear crossing releases full15s left vehicle green on second boundary");
    clearance_busy=1;seconds(2);check(veh_green==2 && countdown==13,"own admitted cars do not cancel latched left release");
    clearance_busy=0;

    reset_case("urgent request while ordinary green preserves minimum15/yellow3/all-red1");
    second;seconds(5);priority_event(4'b1000);seconds(9);
    check(stage==0 && elapsed==14,"urgent cannot cut actual green below15");
    second;check(stage==1 && countdown==3,"urgent legal preemption shows yellow immediately");
    seconds(3);check(stage==2 && countdown==1,"yellow lasts3 then all-red1");
    second;check(stage==0 && phase_id==2 && service_level==2 && countdown==15 && ped_green==0,"urgent NS15 starts safely");

    reset_case("urgent can cancel left prefix once admitted pedestrians have cleared");
    await_phase(1,0);seconds(2);clearance_busy=1;priority_event(4'b1000);
    second;check(stage==0 && veh_green==0 && ped_green==0,"pending urgent waits for active pedestrians and closes new entry");
    clearance_busy=0;second;check(stage==1 && countdown==3,"cleared prefix yields without unused15s vehicle hold");
    seconds(4);check(stage==0 && phase_id==2 && service_level==2,"prefix emergency reaches correct service");

    reset_case("all-red object occupancy holds safely past counter width");
    clearance_busy=1;seconds(70);check(stage==2 && elapsed==63 && countdown==0 && veh_green==0,"all-red saturates63 and clearing0");
    clearance_busy=0;second;check(stage==0 && phase_id==0 && countdown==20,"all-red resumes on clearance");

    reset_case("actual pedestrian service, simultaneous new request, independent8s, dual fairness");
    second;ped_event(2'b11,0);await_phase(4,0);
    check(pending_ped==3 && ped_admit==1,"selecting phase does not falsely clear requests");
    ped_event(1,1);check(pending_ped==3,"new same-cycle request survives service acknowledgement");
    ped_event(0,1);check(pending_ped==2,"actual served EW request clears");
    seconds(4);check(stage==0 && phase_id==4 && countdown==4 && ped_green==0,"independent8s phase closes admission after4s");
    ped_event(1,0);check(pending_ped==3,"late request remains queued after entry closes");
    seconds(4);check(stage==2,"independent phase lasts exactly8s");
    second;check(stage==0 && phase_id<4,"vehicle service separates independent pedestrian directions");
    // With no real scene in this controller test, acknowledge only actual
    // requested axis while its admission is exposed, then seek the next one.
    ped_event(0,1);await_phase(5,0);check(ped_admit==2 && pending_ped==2,"round-robin serves pending opposite axis");
    ped_event(0,2);check(pending_ped==0,"second direction actual service clears queue");

    reset_case("night flash and requests retain yellow/all-red transition");
    plan_req=2;second;check(stage==3 && veh_green==0 && ped_admit==0,"night flash admits no new objects");
    ped_event(1,0);second;check(stage==1,"night pedestrian request enters yellow clearance");
    seconds(4);check(stage==0 && phase_id==4,"night request receives independent phase");
    $fclose(trace_fd);
    $display("VGA_CONTROL_PASS checks=%0d scenarios=%0d; baseline exact-cycle default compatibility also passed",checks,scenario_id);
    $finish;
  end
endmodule
