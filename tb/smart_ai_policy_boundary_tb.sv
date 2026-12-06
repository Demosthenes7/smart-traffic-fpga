`timescale 1ns/1ps
// Directed MODE3/MODE4 properties. Expected numbers are hand-derived cases,
// not a second implementation of the complete budget function.
module smart_ai_policy_boundary_tb;
  reg clk=0; always #5 clk=~clk;
  reg rst=1,sec_tick=0,adapt_enable=1,stats_valid=0;
  reg prediction_valid=0,prediction_available=0;
  reg [1:0] plan_req=1,ped_req=0;
  reg [3:0] priority_req=0;
  reg [7:0] queue_ew=0,queue_ns=0,flow_ew=0,flow_ns=0;
  reg [7:0] predicted_ew=0,predicted_ns=0;
  reg [31:0] forecast_ew=0,forecast_ns=0;
  wire [3:0] veh_red[0:1],veh_yellow[0:1],veh_green[0:1],pending_priority[0:1];
  wire [1:0] ped_green[0:1],active_plan[0:1],service_level[0:1],pending_ped[0:1];
  wire [2:0] phase_id[0:1],stage[0:1];
  wire [5:0] countdown[0:1],elapsed[0:1],budget[0:1];
  genvar g;
  generate for(g=0;g<2;g=g+1)begin: modes
    smart_traffic_core #(
      .PREDICTION_FRAC_BITS(4),.PREDICTION_MODE(g+3),
      .PRESSURE_BASE_DELTA(-8),.PRESSURE_OWN_QUEUE_Q4(8),
      .PRESSURE_OTHER_QUEUE_Q4(0),.PRESSURE_OWN_FORECAST(16),
      .PRESSURE_OTHER_FORECAST(12),.PREDICTION_OWN_HEAD(0),
      .PREDICTION_OTHER_EVEN_HEAD(2),.PREDICTION_OTHER_ODD_HEAD(0)
    ) dut (
      .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),
      .adapt_enable(adapt_enable),.priority_req(priority_req),.ped_req(ped_req),
      .queue_ew(queue_ew),.queue_ns(queue_ns),.flow_ew(flow_ew),.flow_ns(flow_ns),
      .stats_valid(stats_valid),.prediction_valid(prediction_valid),
      .prediction_available(prediction_available),
      .predicted_ew(predicted_ew),.predicted_ns(predicted_ns),
      .adaptive_budget_valid(1'b0),.adaptive_budget_available(1'b0),.adaptive_budget(6'd0),.adaptive_budget_phase(2'd0),
      .forecast_ew(forecast_ew),.forecast_ns(forecast_ns),
      .veh_red(veh_red[g]),.veh_yellow(veh_yellow[g]),.veh_green(veh_green[g]),
      .ped_green(ped_green[g]),.phase_id(phase_id[g]),.stage(stage[g]),
      .countdown(countdown[g]),.active_plan(active_plan[g]),
      .service_level(service_level[g]),.pending_priority(pending_priority[g]),
      .pending_ped(pending_ped[g]),.elapsed(elapsed[g])
    );
    assign budget[g]=dut.green_budget;
  end endgenerate

  integer checks=0,scenarios=0,logical_second=0;
  integer old_stage[0:1],old_phase[0:1],old_level[0:1],entry_second[0:1];
  integer transitions[0:1],green_checks[0:1],yellow_checks[0:1],red_checks[0:1];
  reg have_previous[0:1];
  reg [3:0] phase_coverage[0:1];
  reg edge_tick;
  integer side,duration,n,p;

  function [31:0] heads;
    input [7:0] h0,h1,h2,h3;
    begin heads={h3,h2,h1,h0};end
  endfunction
  task check;
    input condition;input [1023:0] message;
    begin
      checks=checks+1;
      if(condition!==1'b1)begin
        $display("AI_POLICY_BOUNDARY_FAIL scenario=%0d sec=%0d M3=%0d/%0d/%0d budget=%0d M4=%0d/%0d/%0d budget=%0d: %0s",
          scenarios,logical_second,stage[0],phase_id[0],elapsed[0],budget[0],
          stage[1],phase_id[1],elapsed[1],budget[1],message);
        $fatal(1,"AI policy boundary assertion");
      end
    end
  endtask
  task scenario;
    input [1023:0] name;
    begin scenarios=scenarios+1;$display("AI_POLICY_BOUNDARY_SCENARIO %0d: %0s",scenarios,name);end
  endtask
  task clocks;
    input integer amount;
    begin repeat(amount)begin @(posedge clk);#2;end end
  endtask
  task reset_design;
    begin
      @(negedge clk);rst=1;sec_tick=0;adapt_enable=1;stats_valid=0;
      prediction_valid=0;prediction_available=0;plan_req=1;ped_req=0;priority_req=0;
      queue_ew=0;queue_ns=0;flow_ew=0;flow_ns=0;predicted_ew=0;predicted_ns=0;
      forecast_ew=0;forecast_ns=0;
      clocks(3);@(negedge clk);rst=0;clocks(2);
      check(stage[0]==2&&stage[1]==2&&veh_red[0]==15&&veh_red[1]==15,
            "reset must start both modes in all red");
    end
  endtask
  task publish_stats;
    input [7:0] qe,qn,fe,fn;input enabled;
    begin
      @(negedge clk);queue_ew=qe;queue_ns=qn;flow_ew=fe;flow_ns=fn;
      adapt_enable=enabled;stats_valid=1;prediction_available=0;prediction_valid=0;
      @(posedge clk);#2;@(negedge clk);stats_valid=0;clocks(1);
    end
  endtask
  task publish_prediction;
    input [7:0] pe,pn;input [31:0] ew,ns;input available;
    begin
      @(negedge clk);predicted_ew=pe;predicted_ns=pn;forecast_ew=ew;forecast_ns=ns;
      prediction_available=available;prediction_valid=1;
      @(posedge clk);#2;@(negedge clk);prediction_valid=0;clocks(1);
    end
  endtask
  task tick;
    begin
      @(negedge clk);sec_tick=1;@(posedge clk);#2;
      @(negedge clk);sec_tick=0;clocks(1);
    end
  endtask
  task seconds;
    input integer amount;
    begin repeat(amount)tick;end
  endtask
  task refresh_tick;
    begin publish_prediction(predicted_ew,predicted_ns,forecast_ew,forecast_ns,1);tick;end
  endtask
  task extreme_prediction;
    input integer flip;
    begin
      // Deliberately make scalar and multi-head forecasts disagree; special
      // service timings must ignore both predictions independently.
      if(flip%2)publish_prediction(255,0,heads(0,255,0,255),heads(255,0,255,0),1);
      else publish_prediction(0,255,heads(255,0,255,0),heads(0,255,0,255),1);
    end
  endtask
  task request;
    input [3:0] pri;input [1:0] ped;
    begin
      @(negedge clk);priority_req=pri;ped_req=ped;@(posedge clk);#2;
      @(negedge clk);priority_req=0;ped_req=0;clocks(1);
    end
  endtask
  task expect_budget;
    input integer m3,m4;input [1023:0] label;
    begin
      check(budget[0]==m3&&budget[1]==m4,label);
      if(stage[0]==0&&phase_id[0]<4)
        check(countdown[0]==((m3>elapsed[0])?(m3-elapsed[0]):0),"MODE3 public countdown disagrees with expected budget");
      if(stage[1]==0&&phase_id[1]<4)
        check(countdown[1]==((m4>elapsed[1])?(m4-elapsed[1]):0),"MODE4 public countdown disagrees with expected budget");
    end
  endtask
  task enter_normal_phase;
    input integer wanted;
    integer waited;
    begin
      reset_design;publish_stats(0,0,0,0,1);tick;waited=0;
      while(!(stage[0]==0&&stage[1]==0&&phase_id[0]==wanted&&phase_id[1]==wanted)&&waited<220)begin
        tick;waited=waited+1;
      end
      check(waited<220&&service_level[0]==0&&service_level[1]==0,
            "failed to reach requested normal phase without predictions");
      check(elapsed[0]==0&&elapsed[1]==0,"phase test must begin at zero elapsed time");
    end
  endtask
  task await_service;
    input integer wanted_phase,wanted_level;
    integer waited;
    begin
      waited=0;
      while(!(stage[0]==0&&stage[1]==0&&phase_id[0]==wanted_phase&&phase_id[1]==wanted_phase&&
              service_level[0]==wanted_level&&service_level[1]==wanted_level)&&waited<240)begin
        extreme_prediction(waited);tick;waited=waited+1;
      end
      check(waited<240,"pending service did not become active in both modes");
    end
  endtask

  // Independent public-output monitor, including non-second clock edges.
  always @(posedge clk)begin
    edge_tick=sec_tick;
    if(rst)logical_second=0;
    else if(edge_tick)logical_second=logical_second+1;
    #1;
    for(integer s=0;s<2;s=s+1)begin
      if(rst)begin
        have_previous[s]=0;old_stage[s]=2;old_phase[s]=0;old_level[s]=0;entry_second[s]=0;
      end else begin
        check((^{veh_red[s],veh_yellow[s],veh_green[s],ped_green[s],stage[s],phase_id[s],countdown[s]})!==1'bx,
              "unknown public lamp/state/countdown");
        check($countones(veh_green[s])<=1&&$countones(ped_green[s])<=1,"conflicting green outputs");
        check((veh_green[s]&veh_yellow[s])==0,"vehicle green/yellow conflict");
        if(ped_green[s]!=0)check(veh_red[s]==15&&veh_green[s]==0&&veh_yellow[s]==0,"pedestrian crossing conflicts with vehicles");
        if(stage[s]!=3)begin
          for(integer bitno=0;bitno<4;bitno=bitno+1)
            check($countones({veh_red[s][bitno],veh_yellow[s][bitno],veh_green[s][bitno]})==1,
                  "vehicle head must have exactly one lamp");
        end
        if(stage[s]==2)check(veh_red[s]==15&&veh_green[s]==0&&veh_yellow[s]==0,"clearance must be all red");
        if(stage[s]==0&&phase_id[s]<4)begin
          phase_coverage[s]=phase_coverage[s]|(4'b1<<phase_id[s]);
          check(veh_green[s]==(4'b1<<phase_id[s]),"active green does not match phase");
        end
        if(!have_previous[s])begin
          have_previous[s]=1;old_stage[s]=stage[s];old_phase[s]=phase_id[s];
          old_level[s]=service_level[s];entry_second[s]=logical_second;
        end else if(stage[s]!=old_stage[s]||phase_id[s]!=old_phase[s]||service_level[s]!=old_level[s])begin
          check(edge_tick,"phase/stage/service changed outside a logical-second enable");
          duration=logical_second-entry_second[s];transitions[s]=transitions[s]+1;
          if(old_stage[s]==0)begin
            if(old_phase[s]<4)begin
              green_checks[s]=green_checks[s]+1;
              check(duration>=15&&duration<=45,"vehicle green duration outside15..45seconds");
              check(stage[s]==1,"vehicle green must end through yellow");
              if(old_level[s]==2)check(duration==15,"urgent service must last exactly15seconds");
            end else begin
              check(duration==8&&stage[s]==2,"pedestrian crossing must last8seconds then all red");
            end
          end
          if(old_stage[s]==1)begin
            yellow_checks[s]=yellow_checks[s]+1;
            check(duration==3&&stage[s]==2,"yellow must last3seconds then all red");
          end
          if(old_stage[s]==2)begin
            red_checks[s]=red_checks[s]+1;
            check(duration==1&&(stage[s]==0||stage[s]==3),"all-red clearance must last1second");
          end
          old_stage[s]=stage[s];old_phase[s]=phase_id[s];old_level[s]=service_level[s];entry_second[s]=logical_second;
        end
      end
    end
  end

  initial begin
    for(side=0;side<2;side=side+1)begin
      transitions[side]=0;green_checks[side]=0;yellow_checks[side]=0;red_checks[side]=0;
      phase_coverage[side]=0;have_previous[side]=0;
    end

    scenario("Q4 units and true positive/negative bounds with exact15/45-second service");
    enter_normal_phase(0);
    publish_prediction(16,0,heads(16,0,0,0),heads(0,0,0,0),1);
    expect_budget(28,28,"base20-delta8 plus16seconds for rate1 must give28");
    publish_prediction(255,0,heads(255,0,0,0),heads(0,0,0,0),1);
    expect_budget(45,45,"large own forecast must clamp total budget to45");
    repeat(44)refresh_tick;
    check(stage[0]==0&&stage[1]==0&&countdown[0]==1&&countdown[1]==1,"maximum green ended before45seconds");
    refresh_tick;check(stage[0]==1&&stage[1]==1,"maximum green did not finish at45seconds");
    seconds(4);
    enter_normal_phase(0);
    publish_prediction(0,255,heads(0,0,0,0),heads(255,0,255,0),1);
    expect_budget(15,15,"negative pressure must clamp to15 without unsigned wrapping");
    repeat(14)refresh_tick;
    check(stage[0]==0&&stage[1]==0&&countdown[0]==1&&countdown[1]==1,"minimum green ended early");
    refresh_tick;check(stage[0]==1&&stage[1]==1,"minimum target did not finish at15seconds");
    seconds(4);

    scenario("signed half rounding and zero opposing-queue coefficient");
    reset_design;@(negedge clk);plan_req=0;publish_stats(0,0,0,0,1);tick;
    publish_prediction(0,2,heads(0,0,0,0),heads(2,0,2,0),1);
    expect_budget(21,21,"peak30-8 plus negative1.5 must round to21");
    publish_stats(1,0,0,0,1);publish_prediction(0,0,0,0,1);
    expect_budget(23,23,"peak30-8 plus queue contribution0.5 must round to23");
    publish_stats(1,255,0,0,1);publish_prediction(0,0,0,0,1);
    expect_budget(23,23,"B0 must not introduce an opposing queue penalty");

    scenario("phase0/2 choose opposing32-second head;phase1/3 choose opposing8-second head");
    for(p=0;p<4;p=p+1)begin
      enter_normal_phase(p);
      if(p<2)publish_prediction(16,0,heads(16,255,255,255),heads(0,255,32,255),1);
      else publish_prediction(0,16,heads(0,255,32,255),heads(16,255,255,255),1);
      if(p%2)expect_budget(23,23,"odd phases must ignore opposing32-second head");
      else expect_budget(28,15,"even MODE4 must react to opposing32-second rate2;MODE3 uses scalar0");
      if(p<2)publish_prediction(16,16,heads(16,0,0,0),heads(16,0,0,0),1);
      else publish_prediction(16,16,heads(16,0,0,0),heads(16,0,0,0),1);
      if(p%2)expect_budget(15,15,"odd phases must use opposing8-second rate1");
      else expect_budget(16,28,"even MODE4 ignores opposing8-second head while MODE3 reacts");
    end
    // End a complete phase3 as well, so all four phase durations reach monitor exits.
    @(negedge clk);prediction_available=0;clocks(2);seconds(19);
    check(stage[0]==0&&stage[1]==0&&phase_id[0]==0&&phase_id[1]==0,"four-phase sequence did not return to0");

    scenario("unselected heads and scalar ports cannot leak into the selected MODE4 heads");
    enter_normal_phase(0);
    publish_prediction(16,0,heads(16,0,0,0),heads(0,0,0,0),1);expect_budget(28,28,"selected-head reference");
    publish_prediction(16,0,heads(16,255,255,255),heads(255,255,0,255),1);
    expect_budget(28,28,"unselected own/other heads must have no effect at even phase");
    publish_prediction(255,0,heads(16,1,2,3),heads(0,4,0,5),1);
    expect_budget(45,28,"MODE4 must ignore legacy scalar forecast while MODE3 uses it");
    publish_prediction(16,0,heads(32,1,2,3),heads(0,4,0,5),1);
    expect_budget(28,44,"own head0 rate2 must produce44 only in MODE4");
    publish_prediction(16,0,heads(0,255,255,255),heads(0,255,0,255),1);
    expect_budget(28,15,"unselected heads cannot replace zero selected own head");

    scenario("raw statistics,adapt and forecasts cannot replace valid snapshots");
    enter_normal_phase(0);publish_stats(4,0,1,0,1);
    expect_budget(24,24,"logic snapshot queue4/flow1 gives24");
    @(negedge clk);queue_ew=255;queue_ns=255;flow_ew=255;flow_ns=255;adapt_enable=0;
    clocks(5);expect_budget(24,24,"unqualified raw statistics or adapt bit changed saved snapshot");
    publish_prediction(16,0,heads(16,0,0,0),0,1);
    expect_budget(30,30,"prediction must use saved queue4 and saved adaptive enable");
    @(negedge clk);predicted_ew=255;predicted_ns=255;forecast_ew=32'hffffffff;forecast_ns=32'hffffffff;
    clocks(5);expect_budget(30,30,"raw forecast without prediction_valid changed accepted forecast");

    scenario("valid without availability is rejected;availability loss restores logic immediately");
    reset_design;publish_stats(4,0,1,0,1);
    publish_prediction(255,0,heads(255,0,0,0),0,0);
    @(negedge clk);prediction_available=1;clocks(2);tick;
    expect_budget(24,24,"unavailable data must not become accepted when available rises without a new valid");
    publish_prediction(16,0,heads(16,0,0,0),0,1);expect_budget(30,30,"qualified forecast must be accepted");
    @(negedge clk);prediction_available=0;clocks(2);
    expect_budget(24,24,"ready drop must restore saved logic budget without waiting for tick");

    scenario("second following tick expires forecast before the state decision");
    enter_normal_phase(0);publish_stats(4,0,1,0,1);
    publish_prediction(16,0,heads(16,0,0,0),0,1);expect_budget(30,30,"fresh forecast budget");
    tick;expect_budget(30,30,"forecast must remain usable through the first following tick");
    check(countdown[0]==29&&countdown[1]==29,"first tick countdown");
    tick;expect_budget(24,24,"forecast must expire at the second tick and restore logic");
    check(countdown[0]==22&&countdown[1]==22,"second tick must use fallback budget");
    enter_normal_phase(0);publish_prediction(255,0,heads(255,0,0,0),0,1);
    repeat(20)refresh_tick;
    check(stage[0]==0&&stage[1]==0&&elapsed[0]==20&&elapsed[1]==20,
          "fresh45-second forecast must still retain green at20seconds");
    // The last refresh was immediately before the previous tick: this next
    // tick is its second. Expiry must influence this transition, not one later.
    tick;check(stage[0]==1&&stage[1]==1,"expired forecast extended green one extra second past fallback deadline");
    seconds(4);

    scenario("shrinking target below elapsed does not cause a mid-second transition");
    enter_normal_phase(0);publish_prediction(255,0,heads(255,0,0,0),0,1);
    repeat(20)refresh_tick;
    check(elapsed[0]==20&&elapsed[1]==20&&stage[0]==0&&stage[1]==0,"high prediction did not retain green through20seconds");
    publish_prediction(0,255,0,heads(255,0,255,0),1);
    expect_budget(15,15,"shrunken target");
    clocks(6);check(stage[0]==0&&stage[1]==0&&elapsed[0]==20&&elapsed[1]==20,
                    "prediction update cut phase before sec_tick");
    check(countdown[0]==0&&countdown[1]==0,"negative remaining time must display0");
    tick;check(stage[0]==1&&stage[1]==1&&countdown[0]==3&&countdown[1]==3,
               "next second must begin full yellow after shrunken target");
    seconds(4);

    scenario("adapt_enable0 retains fixed20/15-second timing despite extreme forecasts");
    reset_design;publish_stats(255,255,255,255,0);extreme_prediction(1);tick;
    expect_budget(20,20,"fixed straight green must remain20");
    for(n=0;n<19;n=n+1)begin extreme_prediction(n);tick;end
    check(stage[0]==0&&stage[1]==0&&countdown[0]==1&&countdown[1]==1,"fixed green ended before20seconds");
    extreme_prediction(1);tick;check(stage[0]==1&&stage[1]==1,"fixed green did not end at20");
    seconds(4);expect_budget(15,15,"fixed left green must remain15");

    scenario("uninterrupted general priority retains30seconds under disagreeing predictions");
    enter_normal_phase(0);request(4'b0001,0);await_service(0,1);expect_budget(30,30,"general priority budget30");
    for(n=0;n<29;n=n+1)begin extreme_prediction(n);tick;check(service_level[0]==1&&service_level[1]==1&&stage[0]==0&&stage[1]==0,"AI shortened general priority");end
    check(countdown[0]==1&&countdown[1]==1,"general priority29-second countdown");
    extreme_prediction(0);tick;check(stage[0]==1&&stage[1]==1,"general priority did not finish at30");
    seconds(4);

    scenario("urgent preemption respects minimum green;urgent15 and pedestrian8 ignore prediction changes");
    enter_normal_phase(0);request(4'b0001,0);await_service(0,1);
    for(n=0;n<10;n=n+1)begin extreme_prediction(n);tick;end
    request(4'b1000,0);
    for(n=0;n<4;n=n+1)begin extreme_prediction(n);tick;end
    check(stage[0]==0&&stage[1]==0&&elapsed[0]==14&&elapsed[1]==14,"urgent violated general minimum15");
    extreme_prediction(1);tick;check(stage[0]==1&&stage[1]==1,"urgent did not preempt at general minimum15");
    seconds(4);check(stage[0]==0&&stage[1]==0&&phase_id[0]==2&&phase_id[1]==2&&service_level[0]==2&&service_level[1]==2,"urgent NS not entered after complete clearance");
    expect_budget(15,15,"urgent prediction-independent15-second budget");
    for(n=0;n<14;n=n+1)begin
      extreme_prediction(n);tick;
      if(n==3)request(0,2'b01);
      check(stage[0]==0&&stage[1]==0&&service_level[0]==2&&service_level[1]==2,"prediction/pedestrian cut urgent service short");
    end
    check(countdown[0]==1&&countdown[1]==1,"urgent14-second countdown");
    extreme_prediction(1);tick;check(stage[0]==1&&stage[1]==1,"urgent did not finish at15");
    seconds(4);check(stage[0]==0&&stage[1]==0&&phase_id[0]==4&&phase_id[1]==4&&countdown[0]==8&&countdown[1]==8,"queued pedestrian not entered with8seconds");
    for(n=0;n<2;n=n+1)begin extreme_prediction(n);tick;end
    request(4'b0100,0);
    for(n=0;n<5;n=n+1)begin extreme_prediction(n);tick;check(stage[0]==0&&stage[1]==0&&phase_id[0]==4&&phase_id[1]==4,"prediction/urgent cut pedestrian crossing short");end
    check(countdown[0]==1&&countdown[1]==1,"pedestrian7-second countdown");
    extreme_prediction(1);tick;check(stage[0]==2&&stage[1]==2,"pedestrian must finish at8seconds");
    tick;check(stage[0]==0&&stage[1]==0&&phase_id[0]==0&&phase_id[1]==0&&service_level[0]==2&&service_level[1]==2,"urgent EW must wait until pedestrian clearance completes");
    for(n=0;n<15;n=n+1)begin extreme_prediction(n);tick;end
    check(stage[0]==1&&stage[1]==1,"second urgent15-second endpoint");
    seconds(4);check(stage[0]==0&&stage[1]==0&&phase_id[0]==1&&phase_id[1]==1&&service_level[0]==0&&service_level[1]==0,"special service must restore saved normal sequence");

    check(phase_coverage[0]==15&&phase_coverage[1]==15,"all four vehicle phases must be exercised in both modes");
    check(green_checks[0]>10&&green_checks[1]>10&&yellow_checks[0]>10&&yellow_checks[1]>10,
          "insufficient completed safe transitions");
    $display("SMART_AI_POLICY_BOUNDARY_PASS checks=%0d scenarios=%0d modes=3,4 green_checks=%0d,%0d yellow_checks=%0d,%0d red_checks=%0d,%0d",
      checks,scenarios,green_checks[0],green_checks[1],yellow_checks[0],yellow_checks[1],red_checks[0],red_checks[1]);
    $finish;
  end
  initial begin #5000000;$fatal(1,"AI policy boundary watchdog expired");end
endmodule
