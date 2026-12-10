`timescale 1ns/1ps
module vga_backend_core_tb;
 reg clk=0; always #5 clk=~clk;
 reg rst=1,sec_tick=0,adapt_enable=0,stats_valid=0;
 reg [1:0] plan_req=1;
 reg [3:0] priority_req=0;
 reg [1:0] ped_req=0;
 reg [7:0] queue_ew=0,queue_ns=0,flow_ew=0,flow_ns=0;
 reg prediction_valid=0,prediction_available=0,adaptive_budget_valid=0,adaptive_budget_available=0;
 reg [7:0] predicted_ew=0,predicted_ns=0;
 reg [31:0] forecast_ew=0,forecast_ns=0;
 reg [5:0] q_ew_str=0,q_ew_lft=0,q_ns_str=0,q_ns_lft=0;
 reg [1:0] arr_rate_ew=0,arr_rate_ns=0;
 reg [5:0] adaptive_budget=20;
 reg [1:0] adaptive_budget_phase=0;
 wire [3:0] veh_red;
 wire [3:0] veh_yellow;
 wire [3:0] veh_green;
 wire [1:0] ped_green;
 wire [2:0] phase_id;
 wire [2:0] stage;
 wire [5:0] countdown;
 wire [1:0] active_plan;
 wire [1:0] service_level;
 wire [3:0] pending_priority;
 wire [1:0] pending_ped;
 wire [5:0] elapsed;
 wire [3:0] legacy_veh_red;
 wire [3:0] legacy_veh_yellow;
 wire [3:0] legacy_veh_green;
 wire [1:0] legacy_ped_green;
 wire [2:0] legacy_phase_id;
 wire [2:0] legacy_stage;
 wire [5:0] legacy_countdown;
 wire [1:0] legacy_active_plan;
 wire [1:0] legacy_service_level;
 wire [3:0] legacy_pending_priority;
 wire [1:0] legacy_pending_ped;
 wire [5:0] legacy_elapsed;
 wire [3:0] frozen_veh_red;
 wire [3:0] frozen_veh_yellow;
 wire [3:0] frozen_veh_green;
 wire [1:0] frozen_ped_green;
 wire [2:0] frozen_phase_id;
 wire [2:0] frozen_stage;
 wire [5:0] frozen_countdown;
 wire [1:0] frozen_active_plan;
 wire [1:0] frozen_service_level;
 wire [3:0] frozen_pending_priority;
 wire [1:0] frozen_pending_ped;
 wire [5:0] frozen_elapsed;
 wire [5:0] phase_total,ped_countdown;
 wire [1:0] veh_cd_valid,ped_flash;
 wire ped_cd_valid;
 smart_traffic_core #(.VGA_MODE(1)) dut(
 .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
 .priority_req(priority_req),.ped_req(ped_req),.queue_ew(queue_ew),.queue_ns(queue_ns),
 .flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
 .prediction_valid(prediction_valid),.prediction_available(prediction_available),
 .predicted_ew(predicted_ew),.predicted_ns(predicted_ns),.forecast_ew(forecast_ew),.forecast_ns(forecast_ns),
 .adaptive_budget_valid(adaptive_budget_valid),.adaptive_budget_available(adaptive_budget_available),
 .adaptive_budget(adaptive_budget),.adaptive_budget_phase(adaptive_budget_phase),
 .veh_red(veh_red),
 .veh_yellow(veh_yellow),
 .veh_green(veh_green),
 .ped_green(ped_green),
 .phase_id(phase_id),
 .stage(stage),
 .countdown(countdown),
 .active_plan(active_plan),
 .service_level(service_level),
 .pending_priority(pending_priority),
 .pending_ped(pending_ped),
 .elapsed(elapsed),
 .q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft),.q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),
 .arr_rate_ew(arr_rate_ew),.arr_rate_ns(arr_rate_ns),
 .phase_total(phase_total),.veh_cd_valid(veh_cd_valid),.ped_cd_valid(ped_cd_valid),
 .ped_flash(ped_flash),.ped_countdown(ped_countdown),.vga_service_green()
 );
 smart_traffic_core #(.VGA_MODE(0),.PREDICTION_MODE(5),.PREDICTION_FRAC_BITS(4)) legacy(
 .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
 .priority_req(priority_req),.ped_req(ped_req),.queue_ew(queue_ew),.queue_ns(queue_ns),
 .flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
 .prediction_valid(prediction_valid),.prediction_available(prediction_available),
 .predicted_ew(predicted_ew),.predicted_ns(predicted_ns),.forecast_ew(forecast_ew),.forecast_ns(forecast_ns),
 .adaptive_budget_valid(adaptive_budget_valid),.adaptive_budget_available(adaptive_budget_available),
 .adaptive_budget(adaptive_budget),.adaptive_budget_phase(adaptive_budget_phase),
 .veh_red(legacy_veh_red),
 .veh_yellow(legacy_veh_yellow),
 .veh_green(legacy_veh_green),
 .ped_green(legacy_ped_green),
 .phase_id(legacy_phase_id),
 .stage(legacy_stage),
 .countdown(legacy_countdown),
 .active_plan(legacy_active_plan),
 .service_level(legacy_service_level),
 .pending_priority(legacy_pending_priority),
 .pending_ped(legacy_pending_ped),
 .elapsed(legacy_elapsed),
 .q_ew_str(6'd0),.q_ew_lft(6'd0),.q_ns_str(6'd0),.q_ns_lft(6'd0),
 .arr_rate_ew(2'd0),.arr_rate_ns(2'd0),.phase_total(),.veh_cd_valid(),.ped_cd_valid(),.ped_flash(),.ped_countdown(),.vga_service_green()
 );
 smart_traffic_core_frozen #(.PREDICTION_MODE(5),.PREDICTION_FRAC_BITS(4)) frozen(
 .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
 .priority_req(priority_req),.ped_req(ped_req),.queue_ew(queue_ew),.queue_ns(queue_ns),
 .flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
 .prediction_valid(prediction_valid),.prediction_available(prediction_available),
 .predicted_ew(predicted_ew),.predicted_ns(predicted_ns),.forecast_ew(forecast_ew),.forecast_ns(forecast_ns),
 .adaptive_budget_valid(adaptive_budget_valid),.adaptive_budget_available(adaptive_budget_available),
 .adaptive_budget(adaptive_budget),.adaptive_budget_phase(adaptive_budget_phase),
 .veh_red(frozen_veh_red),
 .veh_yellow(frozen_veh_yellow),
 .veh_green(frozen_veh_green),
 .ped_green(frozen_ped_green),
 .phase_id(frozen_phase_id),
 .stage(frozen_stage),
 .countdown(frozen_countdown),
 .active_plan(frozen_active_plan),
 .service_level(frozen_service_level),
 .pending_priority(frozen_pending_priority),
 .pending_ped(frozen_pending_ped),
 .elapsed(frozen_elapsed)
 );
 integer checks=0,scenarios=0,seconds_run=0,i,j,guard,fd,target,r,p,q,expected,period,num,den,straight_floor;
 integer gradient_cases=0,gradient_seconds=0,gradient_q,gradient_expected;
 integer observed_gradient[0:3][0:3];
 reg [2:0] previous_stage=7,previous_phase=7;
 reg [5:0] previous_count=0;
 reg previous_reset=1;
 reg [3:0] seen_phases;
 reg [1:0] seen_people;
 task check(input condition,input [1023:0] message);
 begin checks=checks+1;if(condition!==1'b1)begin
  $display("VGA_BACKEND_CORE_FAIL scenario=%0d s=%0d phase=%0d stage=%0d elapsed=%0d count=%0d %0s",scenarios,seconds_run,phase_id,stage,elapsed,countdown,message);
  $fatal(1,"core verification failure");
 end end endtask
 task clocks(input integer n);begin repeat(n)@(posedge clk);#2;end endtask
 task reset_case(input [1023:0] name);
 begin scenarios=scenarios+1;$display("BACKEND_CORE_SCENARIO %0d %0s",scenarios,name);
  @(negedge clk);rst=1;sec_tick=0;plan_req=0;adapt_enable=0;stats_valid=0;
  q_ew_str=0;q_ew_lft=0;q_ns_str=0;q_ns_lft=0;arr_rate_ew=0;arr_rate_ns=0;
  priority_req=0;ped_req=0;queue_ew=0;queue_ns=0;flow_ew=0;flow_ns=0;
  prediction_valid=0;prediction_available=0;adaptive_budget_valid=0;adaptive_budget_available=0;
  predicted_ew=0;predicted_ns=0;forecast_ew=0;forecast_ns=0;adaptive_budget=20;adaptive_budget_phase=0;
  clocks(3);@(negedge clk);rst=0;clocks(2);seconds_run=0;
  check(stage==2&&countdown==1&&phase_total==1,"reset all-red metadata");
 end endtask
 task second;
 begin @(negedge clk);sec_tick=1;stats_valid=1;@(posedge clk);#2;seconds_run=seconds_run+1;
  $fdisplay(fd,"%0d,%0d,1,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",scenarios,seconds_run,phase_id,stage,elapsed,countdown,phase_total,veh_green,ped_green,ped_flash,ped_cd_valid,ped_countdown,veh_cd_valid,pending_ped,adapt_enable,dut.green_budget,service_level);
  @(negedge clk);sec_tick=0;stats_valid=0;clocks(2);
 end endtask
 task seconds(input integer n);begin repeat(n)second;end endtask
 task await_phase(input integer p,input integer st);
 begin guard=0;while(!(phase_id==p&&stage==st)&&guard<500)begin second;guard=guard+1;end
 check(guard<500,"phase watchdog");end endtask
 // Exercise the externally visible phase, not just the budget function.
 task hold_locked_green(input integer phase_expected,budget_expected);
 begin
  check(stage==0&&phase_id==phase_expected&&elapsed==0,"gradient must observe a real phase-entry boundary");
  for(integer remaining=budget_expected;remaining>=1;remaining=remaining-1)begin
   check(stage==0&&phase_id==phase_expected&&countdown==remaining&&phase_total==budget_expected&&dut.green_budget==budget_expected,
         "phase_total and actual countdown must retain the complete phase-entry budget");
   second;
  end
  check(stage==1&&countdown==3&&phase_total==3,"gradient green expires after its exact budget into yellow3");
 end endtask
 task pedestrian(input [1:0] mask);
 begin @(negedge clk);ped_req=mask;clocks(1);@(negedge clk);ped_req=0;clocks(2);end endtask
 task priority_event(input [3:0] mask);
 begin @(negedge clk);priority_req=mask;clocks(1);@(negedge clk);priority_req=0;clocks(2);end endtask
 always @(posedge clk)begin
  #1;
  check({legacy_veh_red,legacy_veh_yellow,legacy_veh_green,legacy_ped_green,legacy_phase_id,legacy_stage,legacy_countdown,legacy_active_plan,legacy_service_level,legacy_pending_priority,legacy_pending_ped,legacy_elapsed}===
        {frozen_veh_red,frozen_veh_yellow,frozen_veh_green,frozen_ped_green,frozen_phase_id,frozen_stage,frozen_countdown,frozen_active_plan,frozen_service_level,frozen_pending_priority,frozen_pending_ped,frozen_elapsed},"VGA_MODE0 public outputs differ from clean be6 baseline");
  check({legacy.prediction_seen,legacy.adaptive_budget_seen,legacy.saved_prediction_ew,legacy.saved_prediction_ns,legacy.saved_adaptive_budget,legacy.use_prediction,legacy.use_adaptive_budget}===
        {frozen.prediction_seen,frozen.adaptive_budget_seen,frozen.saved_prediction_ew,frozen.saved_prediction_ns,frozen.saved_adaptive_budget,frozen.use_prediction,frozen.use_adaptive_budget},"VGA_MODE0 AI internal snapshot/debug behavior differs");
  check(phase_total>=1&&countdown<=phase_total,"phase_total bound");
  if(!rst)begin
   check($countones(veh_green)<=1,"vehicle phase interlock");
   check((ped_flash&~ped_green)==0,"flash only on a green direction");
   if(!ped_cd_valid)check(ped_countdown==0,"invalid pedestrian countdown must zero");
   else check(ped_countdown>0&&ped_green!=0,"valid pedestrian countdown has a real green");
   if(stage==0&&phase_id<4)begin
    check(phase_total>=(phase_id[0]?10:15)&&phase_total<=45,"vehicle green budget bound");
    check(veh_cd_valid==(phase_id<2?1:2),"green vehicle countdown axis");
    if(phase_id==1||phase_id==3)check(ped_green==0&&ped_flash==0&&!ped_cd_valid,"left turn prohibits every pedestrian");
    else if(countdown>2)begin
     check(ped_green==(phase_id==0?1:2)&&ped_cd_valid,"straight shares exactly parallel crosswalk");
     check(ped_countdown==countdown-2,"parallel countdown reserves final2s");
     check(ped_flash==(countdown<=5?ped_green:0),"straight5..3 flash, earlier steady");
    end else check(ped_green==0&&ped_flash==0&&!ped_cd_valid,"last2s pedestrian red clearing");
   end else if(stage==0&&phase_id>=4)begin
    check(veh_green==0&&veh_yellow==0&&veh_red==15,"independent pedestrian all vehicle red");
    check(phase_total==8&&ped_cd_valid&&ped_countdown==countdown,"independent8s countdown, no straight minus2 rule");
    check(ped_green==(phase_id==4?1:2),"independent full8s actual green");
    check(ped_flash==(countdown<=3?ped_green:0),"independent last3 flash stays green");
   end else begin
    check(ped_green==0&&ped_flash==0&&!ped_cd_valid,"clearance/night pedestrian red");
    if(stage==1)check(phase_total==3&&veh_cd_valid==(dut.yellow_all?3:(phase_id<2?1:2)),"yellow stage countdown valid");
    else check(veh_cd_valid==0&&phase_total==1,"all-red/night valid/total metadata");
   end
   if(!previous_reset&&previous_stage==stage&&previous_phase==phase_id)begin
    if(stage!=3&&sec_tick)check(countdown+1==previous_count,"same phase every real second decrements once");
    else if(!sec_tick)check(countdown==previous_count,"countdown cannot change between seconds");
   end
  end
  previous_stage=stage;previous_phase=phase_id;previous_count=countdown;previous_reset=rst;
 end
 initial begin
  fd=$fopen("logs/vga_backend_core_trace.csv","w");
  $fdisplay(fd,"case,second,sec_tick,phase,stage,elapsed,countdown,phase_total,veh_green,ped_green,ped_flash,ped_valid,ped_countdown,veh_valid,pending_ped,adapt_enable,green_budget,service_level");
  reset_case("all four phases, parallel people, full tail and fixed total");
  second;check(phase_id==0&&countdown==20&&ped_countdown==18,"initial EW straight20 with people18");
  for(i=20;i>=1;i=i-1)begin check(countdown==i&&phase_total==20,"EW straight fixed budget");second;end
  check(stage==1&&countdown==3,"green ends in yellow3");seconds(3);check(stage==2&&countdown==1,"yellow3 ends in all-red1");second;
  check(phase_id==1&&stage==0&&countdown==15&&ped_green==0,"EW left15 has no pedestrian prefix");
  await_phase(2,0);check(countdown==20&&ped_green==2&&ped_countdown==18,"NS parallel green20");
  await_phase(3,0);check(countdown==15&&ped_green==0,"NS left15");await_phase(0,0);

  reset_case("symmetric fixed plans and exact net-clearance/floor vector oracle");
  for(p=0;p<4;p=p+1)begin
   check(dut.vga_normal_budget(0,p,0,0,0)==(p[0]?15:20),"peak symmetric20/15");
   check(dut.vga_normal_budget(1,p,0,0,0)==15,"offpeak all15");
   for(r=0;r<4;r=r+1)for(q=0;q<64;q=q+1)begin
    period=(r==1)?6:(r==2)?3:(r==3)?2:0;
    if(period==0)expected=(q+1)/2;
    else begin num=q*(3*period)+(6*period-3);den=6*period-2;expected=num/den;end
    if(!p[0])begin
     straight_floor=(r==3)?20:(r==2)?17:15;
     if(expected<straight_floor)expected=straight_floor;
    end
    if(expected<(p[0]?10:15))expected=p[0]?10:15;if(expected>45)expected=45;
    check(dut.vga_normal_budget(0,p,1,q,r)==expected,"q0..63 rates0..3 exact net-clearance with movement-specific floor");
    check(dut.vga_normal_budget(1,p,1,q,r)==expected,"adaptive formula is independent of fixed-plan base");
   end
  end
  check(dut.normalize_plan(3)==0 && legacy.normalize_plan(3)==1,"plan11 is VGA peak and remains legacy offpeak");
  plan_req=1;second;check(countdown==15&&phase_total==15,"offpeak actual entry15");
  // Four operating points are observed at actual entry for every movement.
  // Huge unrelated movement queues prove the policy does not use axis totals.
  for(p=0;p<4;p=p+1)for(r=0;r<4;r=r+1)begin
   reset_case("actual phase-entry stop/low/mid/high movement gradient and locked countdown");
   @(negedge clk);adapt_enable=1;
   q_ew_str=63;q_ew_lft=63;q_ns_str=63;q_ns_lft=63;
   arr_rate_ew=3;arr_rate_ns=3;
   gradient_q=p[0]?(3*r):(6*r);
   case(p)
    0:begin q_ew_str=gradient_q;arr_rate_ew=r;end
    1:begin q_ew_lft=gradient_q;arr_rate_ew=r;end
    2:begin q_ns_str=gradient_q;arr_rate_ns=r;end
    3:begin q_ns_lft=gradient_q;arr_rate_ns=r;end
   endcase
   queue_ew={2'd0,q_ew_str}+{2'd0,q_ew_lft};queue_ns={2'd0,q_ns_str}+{2'd0,q_ns_lft};
   flow_ew=1;flow_ns=1;
   gradient_expected=p[0]?10:((r==3)?20:((r==2)?17:15));
   await_phase(p,0);
   check(countdown==gradient_expected&&phase_total==gradient_expected,"actual mild stop/low/mid/high gradient entry seconds");
   observed_gradient[p][r]=countdown;
   $display("ADAPTIVE_GRADIENT phase=%0d band=%0d queued=%0d entry_countdown=%0d phase_total=%0d expected=%0d",p,r,gradient_q,countdown,phase_total,gradient_expected);
   // Change the active movement demand and rate after entry. All subsequent
   // publications must still use the already latched budget for this green.
   @(negedge clk);
   case(p)
    0:begin q_ew_str=(gradient_q==0)?63:0;arr_rate_ew=(r==3)?0:3;end
    1:begin q_ew_lft=(gradient_q==0)?63:0;arr_rate_ew=(r==3)?0:3;end
    2:begin q_ns_str=(gradient_q==0)?63:0;arr_rate_ns=(r==3)?0:3;end
    3:begin q_ns_lft=(gradient_q==0)?63:0;arr_rate_ns=(r==3)?0:3;end
   endcase
   queue_ew={2'd0,q_ew_str}+{2'd0,q_ew_lft};queue_ns={2'd0,q_ns_str}+{2'd0,q_ns_lft};
   hold_locked_green(p,gradient_expected);
   gradient_cases=gradient_cases+1;gradient_seconds=gradient_seconds+seconds_run;
  end

  for(p=0;p<4;p=p+1)begin
   if(!p[0])begin
    check(observed_gradient[p][0]==15&&observed_gradient[p][1]==15&&observed_gradient[p][2]==17&&observed_gradient[p][3]==20,
          "both straight movements must expose stop15 low15 mid17 high20");
    check(observed_gradient[p][1]<observed_gradient[p][2]&&observed_gradient[p][2]<observed_gradient[p][3],
          "actual low straight entry must be shorter than mid and mid shorter than high");
   end else check(observed_gradient[p][0]==10&&observed_gradient[p][1]==10&&observed_gradient[p][2]==10&&observed_gradient[p][3]==10,
                  "ordinary left gradients retain compact10s actual entries");
  end

  reset_case("odd straight queue uses exact ceil and real entry locks16 seconds");
  @(negedge clk);adapt_enable=1;q_ew_str=31;arr_rate_ew=0;queue_ew=31;flow_ew=0;
  second;check(countdown==16&&phase_total==16,"ceil(31/2)=16 without additional queue margin");
  @(negedge clk);q_ew_str=63;arr_rate_ew=3;queue_ew=63;
  hold_locked_green(0,16);

  reset_case("actual straight high-queue exact-clearance budget32 remains locked");
  @(negedge clk);adapt_enable=1;q_ew_str=63;queue_ew=63;arr_rate_ew=0;
  second;check(countdown==32&&phase_total==32,"ceil(63/2)=32 without arrival-band contribution or extra queue margin");
  @(negedge clk);q_ew_str=0;queue_ew=0;
  hold_locked_green(0,32);

  reset_case("actual left high-queue two-per-second budget is32 and remains locked");
  @(negedge clk);adapt_enable=1;q_ew_lft=63;queue_ew=63;arr_rate_ew=0;
  await_phase(1,0);check(countdown==32&&phase_total==32,"left ceil(63/2)=32 without straight headroom or arrival-band contribution");
  @(negedge clk);q_ew_lft=0;queue_ew=0;
  hold_locked_green(1,32);

  reset_case("phase-entry adaptive latch and SW9 next normal phase");
  q_ew_str=60;arr_rate_ew=3;queue_ew=80;flow_ew=3;second;check(dut.green_budget==20,"adaptive off entry20");
  seconds(5);adapt_enable=1;q_ew_str=63;q_ew_lft=63;queue_ew=120;flow_ew=3;seconds(5);
  check(countdown==10&&dut.green_budget==20,"SW9/demand cannot jump or repeat active countdown");
  await_phase(1,0);check(countdown==38&&phase_total==38,"next left applies conservative high-rate ceil(63*6/10)=38 adaptive budget");
  adapt_enable=0;seconds(5);check(countdown==33,"SW9 off does not shrink green");await_phase(2,0);check(countdown==20,"SW9 off applies next normal entry");

  reset_case("current steady request immediately served, other direction waits minimum");
  second;pedestrian(1);check(pending_ped==0,"EW key served by current steady EW parallel green");
  pedestrian(2);check(pending_ped==2,"opposite direction queues");seconds(14);check(stage==0,"pedestrian cannot cut normal minimum15");
  second;check(stage==1,"after15 request starts yellow");seconds(4);
  check(stage==0&&phase_id==2&&pending_ped==0&&dut.ped_block,"day request schedules NS straight plus people");
  pedestrian(1);check(pending_ped==1,"other direction stays pending");seconds(15);
  check(stage==0&&phase_id==2&&countdown==5,"ped-driven slot cannot starve ordinary ring by repeated requests");
  await_phase(1,0);check(dut.normal_next==2,"ordinary ring slot resumes before another request slot");

  reset_case("same-direction key in flash tail remains queued for a new steady service");
  second;seconds(15);check(countdown==5&&ped_flash==1,"EW tail5");pedestrian(1);
  check(pending_ped==1,"flashing current green does not swallow new key");await_phase(0,1);seconds(4);
  check(stage==0&&phase_id==0&&pending_ped==0&&countdown==20,"late EW key schedules fresh parallel straight");

  reset_case("simultaneous and persistent pedestrian requests preserve both axes and all ordinary phases");
  @(negedge clk);ped_req=3;second;seen_phases=0;seen_people=0;
  for(i=0;i<260;i=i+1)begin
   if(stage==0&&phase_id<4)seen_phases[phase_id]=1;
   seen_people=seen_people|ped_green;second;
  end
  check(seen_phases==15&&seen_people==3,"persistent keys cannot starve an ordinary phase or pedestrian direction");
  @(negedge clk);ped_req=0;

  reset_case("night requests own8 actual green seconds, last3flash, then restore night");
  plan_req=2;second;check(stage==3&&veh_cd_valid==0,"night has no fictitious countdown");
  pedestrian(3);second;check(stage==1&&veh_yellow==15&&veh_cd_valid==3,"night request exits through all-yellow");
  seconds(4);check(stage==0&&phase_id==4&&countdown==8&&pending_ped==2,"fair first independent EW8");
  for(i=8;i>=1;i=i-1)begin
   check(stage==0&&phase_id==4&&ped_green==1&&ped_countdown==i,"night independent green is full8, including last2");
   if(i==3)begin pedestrian(1);check(pending_ped==3,"night flash-tail new key remains pending");end
   second;
  end
  check(stage==2,"night pedestrian8 ends all-red");second;check(stage==3,"night flash interval restored between crossings");
  second;check(stage==1&&veh_yellow==15,"pending opposite axis safely leaves flash");seconds(4);
  check(stage==0&&phase_id==5&&countdown==8,"round-robin next NS independent8");
  for(i=8;i>=1;i=i-1)begin check(ped_green==2&&ped_countdown==i,"NS night full green8");second;end

  reset_case("urgent queued during independent night crossing cannot shorten8 actual pedestrian green");
  plan_req=2;second;pedestrian(1);second;seconds(4);
  check(stage==0&&phase_id==4&&countdown==8,"night EW starts independent8");seconds(2);priority_event(8);
  for(i=6;i>=1;i=i-1)begin
   check(stage==0&&phase_id==4&&ped_green==1&&ped_countdown==i,"pending urgent preserves all8 walking seconds");second;
  end
  check(stage==2&&pending_priority[3],"urgent stays queued through completed pedestrian phase");second;
  check(stage==0&&phase_id==2&&service_level==2&&countdown==15,"urgent15 begins after pedestrian all-red");
  seconds(15);check(stage==1,"urgent ends after exactly15 seconds");seconds(4);check(stage==3,"night restored after urgent service");

  reset_case("general30, urgent preemption after15, urgent hold15, normal sequence resumes");
  second;priority_event(1);await_phase(0,1);seconds(4);
  check(stage==0&&phase_id==0&&service_level==1&&countdown==30,"general service30");
  seconds(5);priority_event(8);seconds(9);check(stage==0&&elapsed==14,"urgent waits actual general minimum15");
  second;check(stage==1&&countdown==3,"urgent preempts through yellow3");seconds(4);
  check(stage==0&&phase_id==2&&service_level==2&&countdown==15,"urgent NS holds15");
  for(i=15;i>=1;i=i-1)begin check(stage==0&&service_level==2&&countdown==i,"urgent exactly15");second;end
  seconds(4);check(stage==0&&phase_id==1&&service_level==0,"normal ring saved across both priority services");

  reset_case("randomized default-mode differential AI snapshot compatibility");
  for(j=0;j<3000;j=j+1)begin
   @(negedge clk);sec_tick=(j%3==0);stats_valid=(j%5==0);
   plan_req=$random;adapt_enable=$random;queue_ew=$random;queue_ns=$random;flow_ew=$random;flow_ns=$random;
   priority_req=(j%41==0)?$random:0;ped_req=(j%29==0)?$random:0;
   prediction_available=$random;prediction_valid=(j%7==0);predicted_ew=$random;predicted_ns=$random;forecast_ew=$random;forecast_ns=$random;
   adaptive_budget_available=$random;adaptive_budget_valid=(j%11==0);adaptive_budget=$random;adaptive_budget_phase=$random;
   clocks(1);
  end
  @(negedge clk);sec_tick=0;stats_valid=0;priority_req=0;ped_req=0;
  $fclose(fd);
  $display("VGA_ADAPTIVE_GRADIENT_PASS actual_phase_cases=%0d summed_logical_seconds=%0d straight_seconds=15/15/17/20 left_seconds=10/10/10/10 low_lt_mid_lt_high=PASS",gradient_cases,gradient_seconds);
  $display("VGA_BACKEND_CORE_PASS checks=%0d scenarios=%0d legacy_compare_clocks=all phase_total_and_tail=PASS",checks,scenarios);$finish;
 end
 initial begin #1000000;$fatal(1,"backend core test watchdog");end
endmodule
