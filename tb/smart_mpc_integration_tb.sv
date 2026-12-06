`timescale 1ns/1ps
// MODE5 integration: manually qualified budgets plus one real83-cycle planner.
// No large forecast model is required to test the safety/qualification contract.
module smart_mpc_integration_tb;
  reg clk=0;always #5 clk=~clk;
  reg rst=1,sec_tick=0,adapt_enable=1,stats_valid=0;
  reg [1:0] plan_req=1,ped_req=0;
  reg [3:0] priority_req=0;
  reg [7:0] queue_ew=0,queue_ns=0,flow_ew=0,flow_ns=0;
  reg legacy_valid=0,legacy_available=0;
  reg manual_valid=0,manual_available=0,use_real_planner=0;
  reg [5:0] manual_budget=20;
  reg [1:0] manual_phase=0;
  reg planner_start=0,planner_cancel=0;
  wire planner_valid,planner_ready,planner_busy;
  wire [5:0] planner_budget;
  wire [1:0] planner_phase;
  wire adaptive_budget_valid=use_real_planner?planner_valid:manual_valid;
  wire adaptive_budget_available=use_real_planner?planner_ready:manual_available;
  wire [5:0] adaptive_budget=use_real_planner?planner_budget:manual_budget;
  wire [1:0] adaptive_budget_phase=use_real_planner?planner_phase:manual_phase;
  wire [3:0] veh_red,veh_yellow,veh_green,pending_priority;
  wire [1:0] ped_green,active_plan,service_level,pending_ped;
  wire [2:0] phase_id,stage;
  wire [5:0] countdown,elapsed;
  wire [5:0] green_budget=dut.green_budget;
  smart_traffic_core #(.PREDICTION_FRAC_BITS(4),.PREDICTION_MODE(5)) dut (
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
    .priority_req(priority_req),.ped_req(ped_req),.queue_ew(queue_ew),.queue_ns(queue_ns),
    .flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
    .prediction_valid(legacy_valid),.prediction_available(legacy_available),
    .predicted_ew(8'd0),.predicted_ns(8'd0),.forecast_ew(32'd0),.forecast_ns(32'd0),
    .adaptive_budget_valid(adaptive_budget_valid),.adaptive_budget_available(adaptive_budget_available),
    .adaptive_budget(adaptive_budget),.adaptive_budget_phase(adaptive_budget_phase),
    .veh_red(veh_red),.veh_yellow(veh_yellow),.veh_green(veh_green),.ped_green(ped_green),
    .phase_id(phase_id),.stage(stage),.countdown(countdown),.active_plan(active_plan),
    .service_level(service_level),.pending_priority(pending_priority),.pending_ped(pending_ped),.elapsed(elapsed)
  );
  smart_green_mpc #(.HORIZON(32),.TERMINAL_WEIGHT(8),.LANES(8)) planner (
    .clk(clk),.rst(rst),.invalidate(stats_valid||planner_cancel),.start(planner_start),
    .phase(phase_id[1:0]),.elapsed(elapsed),.queue_ew(queue_ew),.queue_ns(queue_ns),
    .forecast_ew(32'd0),.forecast_ns(32'd0),.budget_valid(planner_valid),
    .budget_ready(planner_ready),.budget(planner_budget),.budget_phase(planner_phase),.busy(planner_busy)
  );

  integer checks=0,scenarios=0,logical_second=0,clock_count=0;
  integer old_stage=2,old_phase=0,old_level=0,entry_second=0;
  integer vehicle_exits=0,yellow_exits=0,red_exits=0,urgent_exits=0,pedestrian_exits=0;
  integer n,p,duration,accepted_clock,waited,latency;
  reg initialized=0,edge_tick;
  reg [3:0] phase_coverage=0;
  reg [5:0] held_budget,held_elapsed;
  reg [2:0] held_stage,held_phase;

  task check;
    input condition;input [1023:0] message;
    begin
      checks=checks+1;
      if(condition!==1'b1)begin
        $display("MPC_INTEGRATION_FAIL scenario=%0d second=%0d stage=%0d phase=%0d level=%0d elapsed=%0d budget=%0d: %0s",
          scenarios,logical_second,stage,phase_id,service_level,elapsed,green_budget,message);
        $fatal(1,"MPC integration assertion");
      end
    end
  endtask
  task scenario;
    input [1023:0] name;
    begin scenarios=scenarios+1;$display("MPC_INTEGRATION_SCENARIO %0d: %0s",scenarios,name);end
  endtask
  task clocks;
    input integer amount;
    begin repeat(amount)begin @(posedge clk);#2;end end
  endtask
  task reset_design;
    input real_mode;
    begin
      @(negedge clk);rst=1;sec_tick=0;adapt_enable=1;stats_valid=0;
      plan_req=1;ped_req=0;priority_req=0;queue_ew=0;queue_ns=0;flow_ew=0;flow_ns=0;
      legacy_valid=0;legacy_available=0;manual_valid=0;manual_available=0;manual_budget=20;manual_phase=0;
      use_real_planner=real_mode;planner_start=0;planner_cancel=0;
      clocks(3);@(negedge clk);rst=0;clocks(2);
      check(stage==2&&veh_red==15&&countdown==1,"reset must enter one-second all red");
    end
  endtask
  task publish_stats;
    input [7:0] qe,qn,fe,fn;input enabled;
    begin
      @(negedge clk);queue_ew=qe;queue_ns=qn;flow_ew=fe;flow_ns=fn;
      adapt_enable=enabled;stats_valid=1;manual_valid=0;manual_available=0;
      @(posedge clk);#2;@(negedge clk);stats_valid=0;clocks(1);
    end
  endtask
  task publish_budget;
    input [5:0] value;input [1:0] tag;input available;
    begin
      @(negedge clk);manual_budget=value;manual_phase=tag;manual_available=available;manual_valid=1;
      @(posedge clk);#2;@(negedge clk);manual_valid=0;clocks(1);
    end
  endtask
  task legacy_event;
    begin
      @(negedge clk);legacy_valid=1;legacy_available=1;@(posedge clk);#2;
      @(negedge clk);legacy_valid=0;clocks(1);
    end
  endtask
  task tick;
    begin @(negedge clk);sec_tick=1;@(posedge clk);#2;@(negedge clk);sec_tick=0;clocks(1);end
  endtask
  task seconds;
    input integer amount;
    begin repeat(amount)tick;end
  endtask
  task fresh_tick;
    input [5:0] value;
    begin publish_budget(value,phase_id[1:0],1);tick;end
  endtask
  task request;
    input [3:0] pri;input [1:0] ped;
    begin
      @(negedge clk);priority_req=pri;ped_req=ped;@(posedge clk);#2;
      @(negedge clk);priority_req=0;ped_req=0;clocks(1);
    end
  endtask
  task expect_budget;
    input integer value;input [1023:0] message;
    begin
      check(green_budget==value,message);
      if(stage==0&&phase_id<4)check(countdown==((value>elapsed)?value-elapsed:0),"countdown does not reflect expected budget");
    end
  endtask
  task enter_phase;
    input integer target;
    integer limit;
    begin
      reset_design(0);publish_stats(0,0,0,0,1);tick;limit=0;
      while(!(stage==0&&phase_id==target)&&limit<220)begin tick;limit=limit+1;end
      check(limit<220&&service_level==0&&elapsed==0,"cannot reach normal phase at elapsed0");
    end
  endtask

  always @(posedge clk)begin
    clock_count=clock_count+1;edge_tick=sec_tick;
    if(rst)logical_second=0;else if(edge_tick)logical_second=logical_second+1;
    #1;
    if(rst)begin initialized=0;old_stage=2;old_phase=0;old_level=0;entry_second=0;end
    else begin
      check((^{stage,phase_id,service_level,veh_red,veh_yellow,veh_green,ped_green,countdown})!==1'bx,"unknown public outputs");
      check($countones(veh_green)<=1&&$countones(ped_green)<=1,"conflicting green signals");
      check((veh_green&veh_yellow)==0,"same vehicle head green/yellow conflict");
      if(ped_green!=0)check(veh_red==15&&veh_green==0&&veh_yellow==0,"pedestrian vehicle conflict");
      if(stage==3)check(veh_green==0&&ped_green==0&&(veh_yellow==0||veh_yellow==15),"invalid night output");
      else for(integer b=0;b<4;b=b+1)
        check($countones({veh_red[b],veh_yellow[b],veh_green[b]})==1,"vehicle head must have one color");
      if(stage==2)check(veh_red==15&&veh_green==0&&veh_yellow==0,"all-red output violated");
      if(stage==0&&phase_id<4)begin
        phase_coverage=phase_coverage|(4'b1<<phase_id);
        check(veh_green==(4'b1<<phase_id),"green output does not match phase");
        check(green_budget>=15&&green_budget<=45,"public vehicle budget outside15..45");
      end
      if(!initialized)begin
        initialized=1;old_stage=stage;old_phase=phase_id;old_level=service_level;entry_second=logical_second;
      end else if(stage!=old_stage||phase_id!=old_phase||service_level!=old_level)begin
        check(edge_tick,"MPC caused phase/service change outside sec_tick");
        duration=logical_second-entry_second;
        if(old_stage==0)begin
          if(old_phase<4)begin
            vehicle_exits=vehicle_exits+1;
            check(duration>=15&&duration<=45&&stage==1,"vehicle timing or yellow exit violated");
            if(old_level==2)begin urgent_exits=urgent_exits+1;check(duration==15,"urgent green not15seconds");end
          end else begin pedestrian_exits=pedestrian_exits+1;check(duration==8&&stage==2,"pedestrian must complete8seconds then red");end
        end
        if(old_stage==1)begin yellow_exits=yellow_exits+1;check(duration==3&&stage==2,"yellow must be3seconds");end
        if(old_stage==2)begin red_exits=red_exits+1;check(duration==1&&(stage==0||stage==3),"all-red must be1second");end
        if(old_stage==3)check(stage==1,"night exit bypassed yellow");
        old_stage=stage;old_phase=phase_id;old_level=service_level;entry_second=logical_second;
      end
    end
  end

  initial begin
    scenario("fresh matching phase accepted;wrong phase cannot apply in any vehicle phase");
    for(p=0;p<4;p=p+1)begin
      enter_phase(p);publish_budget(63,(p+1)%4,1);
      if(p%2)expect_budget(15,"wrong phase changed left-turn fallback");
      else expect_budget(20,"wrong phase changed straight fallback");
      publish_budget(27,p,1);expect_budget(27,"matching phase27-second proposal not accepted");
    end
    @(negedge clk);manual_available=0;clocks(2);seconds(19);
    check(stage==0&&phase_id==0,"full four-phase sequence did not return to0");

    scenario("MPC proposals clamp15/45 and full endpoint timings remain safe");
    enter_phase(0);publish_budget(0,0,1);expect_budget(15,"zero proposal must clamp15");
    repeat(14)fresh_tick(0);check(stage==0&&countdown==1,"min green ended before15");
    fresh_tick(0);check(stage==1,"minimum target did not end at15");seconds(4);
    enter_phase(0);publish_budget(63,0,1);expect_budget(45,"63 proposal must clamp45");
    repeat(44)fresh_tick(63);check(stage==0&&countdown==1,"max green ended before45");
    fresh_tick(63);check(stage==1,"maximum target did not end at45");seconds(4);

    scenario("available0 rejects valid;raw unqualified budgets cannot change snapshot");
    enter_phase(0);publish_budget(63,0,0);expect_budget(20,"unavailable proposal was applied");
    @(negedge clk);manual_available=1;clocks(3);tick;
    expect_budget(20,"rejected proposal resurfaced when availability rose without new valid");
    publish_budget(27,0,1);expect_budget(27,"qualified proposal reference");
    @(negedge clk);manual_budget=63;manual_phase=2;clocks(5);
    expect_budget(27,"raw unqualified proposal or phase replaced accepted snapshot");
    @(negedge clk);manual_available=0;clocks(2);expect_budget(20,"availability loss did not restore logic immediately");

    scenario("new statistics cancel old and simultaneous MPC proposal;fallback uses saved data");
    enter_phase(0);publish_budget(37,0,1);expect_budget(37,"fresh proposal before statistics");
    @(negedge clk);queue_ew=4;queue_ns=0;flow_ew=1;flow_ns=0;stats_valid=1;
    manual_budget=45;manual_phase=0;manual_valid=1;manual_available=1;
    @(posedge clk);#2;expect_budget(24,"same-edge stats must beat stale MPC publication");
    @(negedge clk);stats_valid=0;manual_valid=0;clocks(2);expect_budget(24,"same-edge canceled MPC result resurfaced");
    @(negedge clk);queue_ew=255;queue_ns=255;flow_ew=255;flow_ns=255;clocks(3);
    expect_budget(24,"raw statistics without stats_valid changed fallback or high-water state");

    scenario("legacy forecast-valid cannot supply or replace the MPC budget");
    enter_phase(0);legacy_event;expect_budget(20,"raw forecast event supplied a nonexistent MPC budget");
    publish_budget(29,0,1);legacy_event;expect_budget(29,"forecast event replaced fresh MPC proposal");
    @(negedge clk);manual_available=0;clocks(2);legacy_event;expect_budget(20,"raw forecast event revived withdrawn MPC result");

    scenario("two-second expiry restores logic before the deadline state decision");
    enter_phase(0);publish_stats(4,0,1,0,1);publish_budget(30,0,1);
    tick;expect_budget(30,"MPC expired before first following tick");check(countdown==29,"first tick countdown");
    tick;expect_budget(24,"MPC did not expire at second following tick");check(countdown==22,"expiry fallback countdown");
    enter_phase(0);repeat(20)fresh_tick(45);
    check(stage==0&&elapsed==20&&green_budget==45,"fresh proposal must hold at elapsed20");
    legacy_event;tick;
    check(stage==1&&countdown==3,"expired MPC/legacy-valid extended green one extra second");seconds(4);

    scenario("a proposal below elapsed waits for sec_tick and preserves full clearance");
    enter_phase(0);repeat(20)fresh_tick(45);publish_budget(15,0,1);
    expect_budget(15,"short proposal not accepted");check(elapsed==20&&countdown==0,"negative remaining time must saturate0");
    clocks(7);check(stage==0&&elapsed==20,"budget changed state asynchronously");
    tick;check(stage==1&&countdown==3,"next tick must start yellow");seconds(3);
    check(stage==2&&countdown==1,"yellow clearance not3seconds");tick;
    check(stage==0&&phase_id==1,"all-red not1second before next phase");

    scenario("adapt0 overrides MPC and high-water guard with fixed plan timing");
    enter_phase(0);publish_stats(255,255,255,255,0);publish_budget(63,0,1);
    expect_budget(20,"adapt0 must keep fixed straight20 even at high water");
    repeat(19)fresh_tick(63);check(stage==0&&countdown==1,"fixed phase ended early");
    fresh_tick(63);check(stage==1,"fixed phase exceeded20");seconds(4);
    publish_budget(63,1,1);expect_budget(15,"adapt0 must keep fixed left15");

    scenario("capacity guard needs both published queues>=224 and only normal adaptive service");
    enter_phase(0);publish_stats(224,223,0,0,1);publish_budget(15,0,1);
    expect_budget(15,"one queue below224 must not trigger guard");
    publish_stats(223,224,0,0,1);publish_budget(15,0,1);
    expect_budget(15,"opposite one-sided high watermark must not trigger guard");
    @(negedge clk);queue_ew=224;queue_ns=224;clocks(3);publish_budget(15,0,1);
    expect_budget(15,"raw unpublished224 must not trigger guard");
    publish_stats(224,224,0,0,1);publish_budget(15,0,1);expect_budget(45,"both published224 must force45");
    @(negedge clk);queue_ew=0;queue_ns=0;clocks(3);publish_budget(15,0,1);
    expect_budget(45,"raw unpublished drop must not withdraw guard");
    publish_stats(224,223,0,0,1);publish_budget(15,0,1);expect_budget(15,"fresh below-threshold snapshot must remove guard");

    scenario("high-water guard cannot postpone urgent arbitration after minimum green");
    enter_phase(0);publish_stats(224,224,0,0,1);publish_budget(15,0,1);expect_budget(45,"high-water setup");
    request(4'b1000,0);repeat(14)fresh_tick(63);
    check(stage==0&&elapsed==14,"urgent broke minimum15");
    fresh_tick(63);check(stage==1,"high water postponed urgent beyond minimum15");seconds(4);
    check(stage==0&&phase_id==2&&service_level==2&&countdown==15,"urgent NS not selected after clearance");
    for(n=0;n<14;n=n+1)begin fresh_tick((n%2)?0:63);expect_budget(15,"MPC/high-water changed urgent budget");end
    check(countdown==1,"urgent ended before15");fresh_tick(63);check(stage==1,"urgent exceeded15");seconds(4);

    scenario("high-water guard cannot postpone pedestrian;active crossing cannot be preempted");
    enter_phase(0);publish_stats(224,224,0,0,1);request(0,2'b01);
    repeat(14)fresh_tick(63);check(stage==0&&elapsed==14,"pedestrian bypassed vehicle minimum");
    fresh_tick(63);check(stage==1,"high water postponed pedestrian beyond minimum15");seconds(4);
    check(stage==0&&phase_id==4&&countdown==8,"pedestrian did not get independent8seconds");
    held_budget=green_budget;publish_budget(0,0,1);
    check(green_budget==held_budget&&countdown==8,"matching low bits of pedestrian phase admitted MPC budget");
    fresh_tick(63);fresh_tick(0);request(4'b1000,0);
    repeat(5)begin fresh_tick(63);check(stage==0&&phase_id==4,"urgent/MPC interrupted pedestrian");end
    check(countdown==1,"pedestrian7-second countdown");fresh_tick(0);
    check(stage==2,"pedestrian did not finish at8");tick;
    check(stage==0&&phase_id==2&&service_level==2&&countdown==15,"urgent must wait for completed pedestrian clearance");
    repeat(15)fresh_tick(63);check(stage==1,"urgent after pedestrian must still finish at15");seconds(4);

    scenario("general priority retains30seconds despite MPC and capacity guard");
    enter_phase(0);publish_stats(224,224,0,0,1);request(4'b0001,0);
    repeat(15)fresh_tick(63);check(stage==1,"general request was postponed by guard");seconds(4);
    check(stage==0&&phase_id==0&&service_level==1&&countdown==30,"general priority30-second entry");
    for(n=0;n<29;n=n+1)begin fresh_tick((n%2)?0:63);expect_budget(30,"ordinary MPC/guard changed general priority");end
    check(stage==0&&countdown==1,"general priority ended before30");fresh_tick(63);check(stage==1,"general priority exceeded30");seconds(4);

    scenario("MPC proposals cannot alter yellow,all-red or night service");
    enter_phase(0);repeat(15)fresh_tick(15);check(stage==1,"clearance test did not enter yellow");
    held_budget=green_budget;publish_budget(63,0,1);
    check(stage==1&&countdown==3&&green_budget==held_budget,"MPC altered yellow state or held budget");
    seconds(3);check(stage==2&&countdown==1,"yellow3 endpoint");held_budget=green_budget;
    publish_budget(63,0,1);check(stage==2&&countdown==1&&green_budget==held_budget,"MPC altered all-red state or held budget");tick;
    reset_design(0);publish_stats(0,0,0,0,1);@(negedge clk);plan_req=2;tick;
    check(stage==3,"night plan entry");held_budget=green_budget;publish_budget(63,0,1);
    clocks(5);check(stage==3&&green_budget==held_budget&&veh_green==0,"MPC affected nonvehicle night mode");
    seconds(2);@(negedge clk);plan_req=1;tick;check(stage==1,"night exit must use yellow");seconds(4);

    scenario("real MPC publishes after83clocks;only budget changes and invalidation falls back");
    reset_design(1);publish_stats(0,0,0,0,1);tick;expect_budget(20,"real planner initial fallback20");
    held_stage=stage;held_phase=phase_id;held_elapsed=elapsed;
    @(negedge clk);planner_start=1;@(posedge clk);#2;accepted_clock=clock_count;
    check(planner_busy&&!planner_ready,"real planner did not accept start");
    @(negedge clk);planner_start=0;waited=0;
    while(!planner_valid&&waited<100)begin
      clocks(1);waited=waited+1;
      check(stage==held_stage&&phase_id==held_phase&&elapsed==held_elapsed,"real MPC changed state without sec_tick");
      if(!planner_valid)expect_budget(20,"incomplete MPC output affected budget");
    end
    latency=clock_count-accepted_clock;
    check(planner_valid&&planner_ready&&!planner_busy&&latency==83,"real planner publication must take83clocks");
    check(planner_budget==15&&planner_phase==0,"zero-queue/no-arrival tie must select shortest15-second budget");
    clocks(1);expect_budget(15,"core did not sample actual MPC result on following clock");
    check(stage==held_stage&&phase_id==held_phase&&elapsed==held_elapsed,"real result changed state asynchronously");
    check(!planner_valid,"real planner valid must be single-cycle");
    @(negedge clk);planner_cancel=1;clocks(2);expect_budget(20,"real planner withdrawal did not restore logic");
    check(stage==0&&elapsed==0,"planner invalidation changed phase or elapsed");
    @(negedge clk);planner_cancel=0;

    check(phase_coverage==15&&vehicle_exits>12&&yellow_exits>12&&urgent_exits>=2&&pedestrian_exits>=1,
          "insufficient completed phase/special-service coverage");
    $display("SMART_MPC_INTEGRATION_PASS checks=%0d scenarios=%0d vehicle_exits=%0d urgent_exits=%0d pedestrian_exits=%0d yellow_exits=%0d red_exits=%0d real_mpc_latency=%0d",
      checks,scenarios,vehicle_exits,urgent_exits,pedestrian_exits,yellow_exits,red_exits,latency);
    $finish;
  end
  initial begin #5000000;$fatal(1,"MPC integration watchdog expired");end
endmodule
