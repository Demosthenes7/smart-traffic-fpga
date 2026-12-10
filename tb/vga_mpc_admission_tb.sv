`timescale 1ns/1ps
module vga_mpc_admission_tb;
  reg clk=0; always #5 clk=~clk;
  reg rst=1,sec_tick=0,half_tick=0,manual_pulse=0,manual_dir=0;
  reg [1:0] plan_req=0;
  reg adapt_enable=0;
  reg [3:0] priority_req=0;
  reg [1:0] ped_req=0,arr_rate_ew=0,arr_rate_ns=0;
  reg adaptive_budget_valid=0,adaptive_budget_available=0;
  reg [5:0] adaptive_budget=20;
  reg [1:0] adaptive_budget_phase=0;
  wire [5:0] q_ew_str,q_ew_lft,q_ns_str,q_ns_lft;
  wire [7:0] queue_ew,queue_ns,flow_ew,flow_ns;
  wire stats_valid;
  wire [3:0] depart_toggle;
  wire [1:0] manual_lane_is_left,manual_arrival_toggle;
  wire [3:0] veh_red,veh_yellow,veh_green,vga_service_green;
  wire [1:0] ped_green,active_plan,service_level,pending_ped;
  wire [3:0] pending_priority;
  wire [2:0] stage,phase_id;
  wire [5:0] countdown,elapsed,phase_total;
  wire [3:0] pure_green,pure_service,legacy_green,legacy_service;
  wire [2:0] pure_stage,legacy_stage;
  wire [5:0] pure_elapsed,legacy_elapsed;
  reg completed=0;
  integer checks=0,scenarios=0,cycles=0,blocked_edges=0,normal_edges=0,guard_applies=0,cache_checks=0;
  integer received[0:1],served[0:3],rotor[0:1],expected_q[0:3];
  reg [3:0] expected_depart=0;
  reg [1:0] expected_manual=0;

  smart_traffic_core #(.VGA_MODE(1),.PREDICTION_MODE(5)) dut(
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
    .priority_req(priority_req),.ped_req(ped_req),
    .queue_ew(queue_ew),.queue_ns(queue_ns),.flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0),
    .forecast_ew(32'd0),.forecast_ns(32'd0),
    .adaptive_budget_valid(adaptive_budget_valid),.adaptive_budget_available(adaptive_budget_available),
    .adaptive_budget(adaptive_budget),.adaptive_budget_phase(adaptive_budget_phase),
    .veh_red(veh_red),.veh_yellow(veh_yellow),.veh_green(veh_green),.ped_green(ped_green),
    .phase_id(phase_id),.stage(stage),.countdown(countdown),.active_plan(active_plan),
    .service_level(service_level),.pending_priority(pending_priority),.pending_ped(pending_ped),.elapsed(elapsed),
    .q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft),.q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),
    .arr_rate_ew(arr_rate_ew),.arr_rate_ns(arr_rate_ns),.phase_total(phase_total),
    .veh_cd_valid(),.ped_cd_valid(),.ped_flash(),.ped_countdown(),.vga_service_green(vga_service_green));
  vga_queue_stats stats(
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.half_tick(half_tick),.stage(stage),.active_plan(active_plan),
    .arr_rate_ew(arr_rate_ew),.arr_rate_ns(arr_rate_ns),.manual_pulse(manual_pulse),.manual_dir(manual_dir),
    .veh_green(vga_service_green),.q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft),
    .q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),.queue_ew(queue_ew),.queue_ns(queue_ns),
    .flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),.depart_toggle(depart_toggle),
    .manual_lane_is_left(manual_lane_is_left),.manual_arrival_toggle(manual_arrival_toggle));
  // PREDICTION_MODE0 is the ENABLE_AI0 control path. It sees the same legal
  // inputs, including tempting MPC proposals, but must keep its old service.
  smart_traffic_core #(.VGA_MODE(1),.PREDICTION_MODE(0)) pure_logic(
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
    .priority_req(priority_req),.ped_req(ped_req),
    .queue_ew(queue_ew),.queue_ns(queue_ns),.flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0),
    .forecast_ew(32'd0),.forecast_ns(32'd0),
    .adaptive_budget_valid(adaptive_budget_valid),.adaptive_budget_available(adaptive_budget_available),
    .adaptive_budget(adaptive_budget),.adaptive_budget_phase(adaptive_budget_phase),
    .veh_red(),.veh_yellow(),.veh_green(pure_green),.ped_green(),.phase_id(),.stage(pure_stage),
    .countdown(),.active_plan(),.service_level(),.pending_priority(),.pending_ped(),.elapsed(pure_elapsed),
    .q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft),.q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),
    .arr_rate_ew(arr_rate_ew),.arr_rate_ns(arr_rate_ns),.phase_total(),
    .veh_cd_valid(),.ped_cd_valid(),.ped_flash(),.ped_countdown(),.vga_service_green(pure_service));
  smart_traffic_core #(.VGA_MODE(0),.PREDICTION_MODE(5)) legacy(
    .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(plan_req),.adapt_enable(adapt_enable),
    .priority_req(priority_req),.ped_req(ped_req),
    .queue_ew(queue_ew),.queue_ns(queue_ns),.flow_ew(flow_ew),.flow_ns(flow_ns),.stats_valid(stats_valid),
    .prediction_valid(1'b0),.prediction_available(1'b0),.predicted_ew(8'd0),.predicted_ns(8'd0),
    .forecast_ew(32'd0),.forecast_ns(32'd0),
    .adaptive_budget_valid(adaptive_budget_valid),.adaptive_budget_available(adaptive_budget_available),
    .adaptive_budget(adaptive_budget),.adaptive_budget_phase(adaptive_budget_phase),
    .veh_red(),.veh_yellow(),.veh_green(legacy_green),.ped_green(),.phase_id(),.stage(legacy_stage),
    .countdown(),.active_plan(),.service_level(),.pending_priority(),.pending_ped(),.elapsed(legacy_elapsed),
    .q_ew_str(q_ew_str),.q_ew_lft(q_ew_lft),.q_ns_str(q_ns_str),.q_ns_lft(q_ns_lft),
    .arr_rate_ew(arr_rate_ew),.arr_rate_ns(arr_rate_ns),.phase_total(),
    .veh_cd_valid(),.ped_cd_valid(),.ped_flash(),.ped_countdown(),.vga_service_green(legacy_service));

  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"MPC_ADMISSION_FAIL scenario=%0d cycle=%0d stage=%0d phase=%0d elapsed=%0d budget=%0d: %s",scenarios,cycles,stage,phase_id,elapsed,dut.green_budget,label);end
  endtask
  // Independent test reference: constrain the desired remaining window, then
  // the publication step. No DUT function or next-state signal is evaluated.
  function integer guarded_budget(input integer cur,spent,raw,active_q,is_left);
    integer target,minimum,maximum,min_b,lock_s;
    begin
      min_b=is_left?5:15;lock_s=is_left?3:6;
      target=raw;
      minimum=(spent+lock_s>min_b)?spent+lock_s:min_b;if(minimum>45)minimum=45;
      maximum=(active_q==0)?cur:45;
      if(target<min_b)target=min_b;if(target>45)target=45;
      if(target<minimum)target=minimum;if(target>maximum)target=maximum;
      if(target<cur-4)target=cur-4;if(target>cur+4)target=cur+4;
      if(target<minimum)target=minimum;
      if(target<min_b)target=min_b;if(target>45)target=45;
      guarded_budget=(cur-spent<=lock_s)?cur:target;
    end
  endfunction
  task cycle(input bit tick,half,arrival,direction);
    begin
      @(negedge clk);sec_tick=tick;half_tick=half;manual_pulse=arrival;manual_dir=direction;
      @(posedge clk);#2;
    end
  endtask
  task second;
    begin cycle(1,0,0,0);cycle(0,0,0,0);cycle(0,0,0,0);end
  endtask
  task seconds(input integer n);begin repeat(n)second;end endtask
  task reset_case(input string label);
    begin
      scenarios++;$display("MPC_ADMISSION_SCENARIO %0d %s",scenarios,label);
      @(negedge clk);rst=1;sec_tick=0;half_tick=0;manual_pulse=0;plan_req=0;adapt_enable=0;
      priority_req=0;ped_req=0;arr_rate_ew=0;arr_rate_ns=0;
      adaptive_budget_valid=0;adaptive_budget_available=0;adaptive_budget=20;adaptive_budget_phase=0;
      repeat(3)cycle(0,0,0,0);
      @(negedge clk);rst=0;
      // Ninety real events per axis fill 60 straight and 30 left residents.
      // No sec_tick means none can leave while the controller is in all-red.
      repeat(90)begin cycle(0,0,1,0);cycle(0,0,1,1);end
      cycle(0,0,0,0);
      check(q_ew_str==60 && q_ew_lft==30 && q_ns_str==60 && q_ns_lft==30,"real manual preload");
      second;
      check(stage==0 && phase_id==0 && elapsed==0 && countdown==20,"legal first ordinary VGA green");
      adapt_enable=1;
    end
  endtask
  task accept_budget(input integer proposed);
    integer old_budget,expected,old_applies;
    begin
      // Publication immediately after phase entry has already sampled the
      // previous adapt value. Publish one complete second before a proposal.
      if(!dut.use_adapt)second;
      old_budget=dut.green_budget;old_applies=guard_applies;
      expected=guarded_budget(old_budget,elapsed,proposed,
        (phase_id==0)?q_ew_str:((phase_id==1)?q_ew_lft:((phase_id==2)?q_ns_str:q_ns_lft)),phase_id[0]);
      adaptive_budget_available=1;adaptive_budget_valid=1;
      adaptive_budget=proposed;adaptive_budget_phase=phase_id[1:0];
      cycle(0,0,0,0);
      check(dut.mpc_phase_active && dut.green_budget==expected && guard_applies==old_applies+1,
        "one fresh MODE5 pulse performs exactly one independently guarded adoption");
      adaptive_budget_valid=0;
      repeat(24)begin
        cycle(0,0,0,0);cache_checks++;
        check(adaptive_budget_available && dut.adaptive_budget_seen && dut.accepting_mpc_now &&
          !dut.vga_apply_mpc_now && dut.green_budget==expected && guard_applies==old_applies+1,
          "held available/seen cache cannot repeat a step after valid drops");
      end
      $display("MPC_ADMISSION_GUARD phase=%0d elapsed=%0d old=%0d raw=%0d new=%0d remaining=%0d held_cycles=24",phase_id,elapsed,old_budget,proposed,dut.green_budget,countdown);
    end
  endtask
  task extend_to_45;
    begin while(dut.green_budget<45)accept_budget(45);end
  endtask
  task reach_elapsed(input integer target);
    begin
      while(stage==0 && elapsed<target)second;
      check(stage==0 && phase_id==0 && elapsed==target,"reach target through legal enables");
    end
  endtask
  task terminal(input bit blocked,arrival,input string label);
    reg [3:0] before_depart;
    integer before_queue;
    begin
      @(negedge clk);sec_tick=1;half_tick=1;manual_pulse=arrival;manual_dir=0;
      #1;
      check(stage==0 && phase_id==0 && veh_green==1 && !stats_valid,"terminal test observes real pre-edge vehicle green");
      check(vga_service_green==(blocked?0:1),label);
      before_depart=depart_toggle;before_queue=queue_ew;
      @(posedge clk);#2;
      check(stage==1 && elapsed==0 && countdown==3 && veh_yellow==1 && veh_green==0,"original immediate safety-yellow timing");
      check(!dut.mpc_phase_active,"MPC phase ownership clears on actual exit");
      if(blocked)begin
        blocked_edges++;
        check(depart_toggle==before_depart && queue_ew==before_queue+arrival,"blocked resident remains queued and coincident arrival is retained");
      end else begin
        normal_edges++;
        check(depart_toggle==(before_depart^1) && queue_ew==before_queue-1+arrival,"unaccepted pure-logic phase retains original terminal service");
      end
      $display("MPC_ADMISSION_TERMINAL case=%0d blocked=%0d queue_before=%0d queue_after=%0d depart_before=%h depart_after=%h %s",scenarios,blocked,before_queue,queue_ew,before_depart,depart_toggle,label);
      cycle(0,0,0,0);cycle(0,0,0,0);
      adaptive_budget_valid=0;adaptive_budget_available=0;priority_req=0;ped_req=0;
    end
  endtask
  task clearance;
    begin
      repeat(2)begin second;check(stage==1,"yellow cannot be shortened");end
      second;check(stage==2 && countdown==1,"full three-second yellow then one-second all-red");
      second;check(stage==0 && elapsed==0 && !dut.mpc_phase_active,"next green starts without stale ownership");
    end
  endtask
  task left_two_per_second(input integer lane);
    integer resident_before;
    reg [3:0] token_before;
    begin
      check(stage==0 && phase_id==lane && lane[0] && elapsed==0,"left rate test starts at a real left green entry");
      resident_before=(lane==1)?q_ew_lft:q_ns_lft;token_before=depart_toggle;
      cycle(0,1,0,0);
      check(((lane==1)?q_ew_lft:q_ns_lft)==resident_before-1 &&
            depart_toggle==(token_before^(4'b1<<lane)),"real left half-second admits exactly one resident and one event flip");
      second;
      check(((lane==1)?q_ew_lft:q_ns_lft)==resident_before-2 && depart_toggle==token_before,
            "real left second admits the second resident with its distinct event flip");
      $display("MPC_ADMISSION_LEFT_RATE phase=%0d residents_before=%0d after_half_and_sec=%0d departures=2",lane,resident_before,(lane==1)?q_ew_lft:q_ns_lft);
    end
  endtask

  // Independent conservation ledger for actual manual arrivals and emitted
  // services. It also checks the exact token result on the blocked edge;
  // nothing is deleted or deferred in the expected ledger.
  always @(posedge clk)begin : ledger
    integer lane,axis;
    integer old_budget,old_elapsed,old_phase,expected;
    bit departed,apply_before,normal_before;
    old_budget=dut.green_budget;old_elapsed=elapsed;old_phase=phase_id;
    apply_before=dut.vga_apply_mpc_now;
    normal_before=stage==0 && phase_id<4 && service_level==0;
    expected=guarded_budget(old_budget,old_elapsed,dut.use_budget_value,
      (phase_id==0)?q_ew_str:((phase_id==1)?q_ew_lft:((phase_id==2)?q_ns_str:q_ns_lft)),phase_id[0]);
    cycles++;
    if(rst)begin
      for(lane=0;lane<4;lane++)begin expected_q[lane]=0;served[lane]=0;end
      for(axis=0;axis<2;axis++)begin received[axis]=0;rotor[axis]=0;end
      expected_depart=0;expected_manual=0;
    end else begin
      for(lane=0;lane<4;lane++)begin
        departed=expected_q[lane]>0 && ((stage==3 && sec_tick) ||
          (stage!=3 && vga_service_green[lane] && (sec_tick || half_tick)));
        if(departed)begin expected_q[lane]--;served[lane]++;expected_depart[lane]=~expected_depart[lane];end
      end
      if(manual_pulse)begin
        axis=manual_dir;lane=axis*2+(rotor[axis]==2);
        received[axis]++;expected_q[lane]++;rotor[axis]=(rotor[axis]+1)%3;
        expected_manual[axis]=~expected_manual[axis];
      end
    end
    #1;
    if(!rst && normal_before && stage==0 && phase_id==old_phase && service_level==0)begin
      if(apply_before)begin
        guard_applies++;
        check(dut.green_budget==expected,"actual adoption matches independent four-guard reference");
      end else check(dut.green_budget==old_budget,"cached acceptance cannot change an active budget");
      check(countdown>0,"ordinary GREEN cannot expose zero countdown");
      check(countdown+5>=old_budget-old_elapsed,"one edge cannot remove more than four budget seconds plus one elapsed second");
      if(old_budget-old_elapsed<=(old_phase[0]?3:6))check(dut.green_budget==old_budget,"movement-specific final window locks the actual phase budget");
    end
    check(q_ew_str==expected_q[0] && q_ew_lft==expected_q[1] && q_ns_str==expected_q[2] && q_ns_lft==expected_q[3],"four-movement arrival/service ledger");
    check(queue_ew==received[0]-served[0]-served[1] && queue_ns==received[1]-served[2]-served[3],"all actual arrivals remain queued or served");
    check(depart_toggle===expected_depart && manual_arrival_toggle===expected_manual,"no fabricated or discarded event toggle");
    check(stats.overflow_count==0,"directed legal events must not overflow");
    check(!pure_logic.mpc_phase_active,"ENABLE_AI0 never sets MPC ownership");
    check(legacy_service===legacy_green && !legacy.mpc_phase_active,"VGA_MODE0 service remains identical to original lamp");
    if(!rst)begin
      check($countones(veh_green)<=1,"vehicle light safety interlock");
      if(stage==0 && phase_id<4)check(phase_total==dut.green_budget && phase_total>=(phase_id[0]?5:15) && phase_total<=45,"unique existing budget drives phase_total");
      if(stage!=0)check(!dut.mpc_phase_active,"clearance and night cannot inherit MPC ownership");
    end
  end

  initial begin
    reset_case("MPC45 to15 at elapsed13 smoothly shortens to41, retaining terminal arrival");
    extend_to_45;reach_elapsed(13);accept_budget(15);
    check(countdown==28 && phase_total==41,"45 to15 proposal at elapsed13 adopts41 with28 real seconds remaining");
    reach_elapsed(40);terminal(1,1,"guarded MPC green ends at41 with no extra service");clearance;
    check(phase_id==1 && service_level==0,"ordinary ring proceeds to EW left");
    left_two_per_second(1);
    while(!(stage==0 && phase_id==3))second;
    left_two_per_second(3);

    reset_case("urgent request terminates accepted MPC green at minimum");
    extend_to_45;reach_elapsed(14);
    priority_req=8;cycle(0,0,0,0);priority_req=0;
    terminal(1,0,"urgent pending ends accepted green without terminal departure");clearance;
    check(phase_id==2 && service_level==2 && countdown==15,"urgent target retains original fifteen-second hold");
    seconds(14);@(negedge clk);sec_tick=1;#1;
    check(vga_service_green==4'd0 && veh_green==4,"priority phase closing edge suppresses terminal departure token");
    @(posedge clk);#2;check(stage==1,"urgent hold finishes into original yellow");

    reset_case("pedestrian request terminates accepted MPC green at minimum");
    extend_to_45;reach_elapsed(14);ped_req=2;cycle(0,0,0,0);ped_req=0;
    terminal(1,0,"opposing pedestrian pending ends accepted green without terminal departure");clearance;
    check(phase_id==2 && service_level==0 && ped_green==2,"pedestrian arbitration keeps real parallel target");

    reset_case("MPC upper bound remains45 seconds");
    while(dut.green_budget<45)accept_budget(63);reach_elapsed(44);
    terminal(1,0,"bounded45 ends on time without a new token");

    reset_case("first MPC pulse at remaining6 and remaining5 locks the existing budget");
    reach_elapsed(14);
    check(!dut.mpc_phase_active && countdown==6,"no previous MPC ownership and old remaining is six");
    accept_budget(15);check(countdown==6 && phase_total==20,"remaining6 rejects shortening");
    second;accept_budget(45);check(countdown==5 && phase_total==20,"remaining5 rejects extension");
    reach_elapsed(19);
    adaptive_budget_available=1;adaptive_budget_valid=1;adaptive_budget=15;adaptive_budget_phase=0;
    terminal(1,1,"locked MPC proposal on original terminal edge does not issue a departure");

    reset_case("repeated fresh shortening respects elapsed+6 floor and locks that final window");
    extend_to_45;reach_elapsed(30);
    accept_budget(0);check(phase_total==41,"first lower-bound proposal is one minus4 step");
    accept_budget(0);check(phase_total==37,"next fresh pulse may take one further minus4 step");
    accept_budget(0);check(phase_total==36 && countdown==6,"shortening stops exactly at elapsed+6");
    accept_budget(45);check(phase_total==36,"six-second lock wins over positive proposal");
    second;accept_budget(45);check(countdown==5 && phase_total==36,"five-second lock preserves natural countdown");
    reach_elapsed(35);terminal(1,0,"six-second protected window reaches its real terminal edge");

    reset_case("empty straight movement with nonempty same-axis left cannot extend");
    while(dut.green_budget<44)accept_budget(45);
    repeat(30)begin cycle(0,1,0,0);second;end
    check(q_ew_str==0 && q_ew_lft>0 && phase_total==44 && countdown>6,"actual service empties straight while left residents remain");
    accept_budget(63);check(phase_total==44,"same-axis left queue cannot permit empty straight extension");
    begin : empty_natural_countdown
      integer before_count;
      before_count=countdown;second;
      check(countdown==before_count-1 && phase_total==44,"empty-movement guard does not pause the true second countdown");
    end
    reach_elapsed(43);terminal(1,0,"empty straight completes without a phantom departure");

    reset_case("runtime withdrawal cannot clear an already accepted stage");
    accept_budget(20);reach_elapsed(12);
    adaptive_budget_available=0;cycle(0,0,0,0);
    check(dut.mpc_phase_active && !dut.use_adaptive_budget,"MPC availability can drop while ownership persists");
    reach_elapsed(19);terminal(1,0,"availability off still protects terminal edge");clearance;
    check(phase_id==1 && vga_service_green==veh_green,"withdrawn MPC cannot contaminate next green");

    reset_case("SW9 adaptive withdrawal preserves ownership until actual exit");
    accept_budget(20);reach_elapsed(12);adapt_enable=0;second;
    check(!dut.use_adapt && dut.mpc_phase_active,"real publication samples adaptive off without clearing accepted stage");
    reach_elapsed(19);terminal(1,0,"adaptive off still protects terminal edge");

    reset_case("MODE5 pure-logic stage also suppresses phantom terminal token");
    reach_elapsed(19);check(!dut.mpc_phase_active,"no MPC accepted");
    terminal(1,1,"pure logic blocks phantom yellow-edge service token");

    reset_case("wrong-phase and fixed-timing proposals do not create ownership");
    adapt_enable=0;second;
    adaptive_budget_available=1;adaptive_budget_valid=1;adaptive_budget=45;adaptive_budget_phase=0;
    cycle(0,0,0,0);check(!dut.mpc_phase_active && phase_total==20,"SW9 off rejects matching proposal");
    // Withdraw the fixed-timing proposal before enabling adaptation: an
    // available cached matching proposal is legally eligible on a later clock.
    adaptive_budget_available=0;adaptive_budget_valid=0;cycle(0,0,0,0);
    adaptive_budget_phase=1;adaptive_budget_available=1;adaptive_budget_valid=1;
    adapt_enable=1;second;cycle(0,0,0,0);
    check(!dut.mpc_phase_active && phase_total==20,"wrong-phase proposal is not accepted");
    reach_elapsed(19);terminal(1,0,"rejected proposal still suppresses phantom yellow-edge service token");

    reset_case("night draining continues to use stage rather than service green");
    plan_req=2;reach_elapsed(19);terminal(1,0,"green closing edge suppresses terminal token before night");
    seconds(3);check(stage==2,"night entry waits for yellow clearance");
    second;check(stage==3 && vga_service_green==0,"night has no green permit");
    begin : night_check
      integer ew_before,ns_before;
      reg [3:0] token_before;
      ew_before=queue_ew;ns_before=queue_ns;token_before=depart_toggle;
      cycle(0,1,0,0);
      check(queue_ew==ew_before && queue_ns==ns_before && depart_toggle==token_before,
            "night half-second cannot drain any resident or emit a departure token");
      second;
      check(queue_ew==ew_before-2 && queue_ns==ns_before-2,"night still drains each nonempty movement via stats.stage");
    end
    completed=1;
    $display("VGA_MPC_ADMISSION_PASS scenarios=%0d checks=%0d cycles=%0d blocked_terminal_edges=%0d original_terminal_edges=%0d guarded_applies=%0d cache_hold_checks=%0d",scenarios,checks,cycles,blocked_edges,normal_edges,guard_applies,cache_checks);
    $finish;
  end
  initial begin #1000000;$fatal(1,"MPC admission watchdog");end
endmodule
