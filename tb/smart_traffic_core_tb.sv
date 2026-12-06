`timescale 1ns/1ps
module smart_traffic_core_tb;
  reg clk=0; always #5 clk=~clk;
  reg [31:0] forecast_ew=0,forecast_ns=0;
  reg adaptive_budget_valid=0,adaptive_budget_available=0;
  reg [5:0] adaptive_budget=0;reg [1:0] adaptive_budget_phase=0;
  reg rst=1,sec_tick=0,adapt_enable=0,stats_valid=0,prediction_valid=0;
  reg prediction_available=1;
  reg [1:0] plan_req=1,ped_req=0;
  reg [3:0] priority_req=0;
  reg [7:0] queue_ew=0,queue_ns=0,flow_ew=0,flow_ns=0,predicted_ew=0,predicted_ns=0;
  wire [3:0] veh_red,veh_yellow,veh_green,pending_priority;
  wire [1:0] ped_green,active_plan,service_level,pending_ped;
  wire [2:0] phase_id,stage;
  wire [5:0] countdown,elapsed;
  smart_traffic_core dut(.*);
  integer checks=0,scenarios=0,tick_number=0,entry_tick=0;
  integer yellow_transitions=0,clearance_transitions=0,green_visits=0;
  integer old_stage=2,old_phase=0,old_level=0,old_plan=1;
  integer duration,j,k,first_ped;
  integer trace_file,trace_second=0;
  reg have_previous=0,edge_tick;
  reg [3:0] phases_seen=0;
  reg [31:0] random_state=32'h5eed1234;

  task check;
    input condition; input [1023:0] message;
    begin checks=checks+1; if(condition!==1'b1) begin
      $display("CORE_FAIL t=%0t tick=%0d stage=%0d phase=%0d level=%0d elapsed=%0d: %0s",$time,tick_number,stage,phase_id,service_level,elapsed,message);
      $fatal(1,"smart_traffic_core_tb assertion");
    end end
  endtask
  task seconds;
    input integer amount; integer n;
    begin for(n=0;n<amount;n=n+1) begin
      @(negedge clk);sec_tick=1;@(posedge clk);#2;
      @(negedge clk);sec_tick=0;@(posedge clk);#2;
    end end
  endtask
  task reset_design;
    begin
      @(negedge clk);rst=1;sec_tick=0;plan_req=1;adapt_enable=0;priority_req=0;ped_req=0;
      queue_ew=0;queue_ns=0;flow_ew=0;flow_ns=0;stats_valid=0;prediction_valid=0;predicted_ew=0;predicted_ns=0;
      repeat(3)@(posedge clk);@(negedge clk);rst=0;repeat(2)@(posedge clk);#2;
      check(stage==2 && veh_red==15,"reset must leave all red");
    end
  endtask
  task priority_event;
    input [3:0] bits;
    begin @(negedge clk);priority_req=bits;@(posedge clk);#2;@(negedge clk);priority_req=0;@(posedge clk);#2;end
  endtask
  task pedestrian_event;
    input [1:0] bits;
    begin @(negedge clk);ped_req=bits;@(posedge clk);#2;@(negedge clk);ped_req=0;@(posedge clk);#2;end
  endtask
  task publish;
    input [7:0] qe,qn,fe,fn;
    begin @(negedge clk);queue_ew=qe;queue_ns=qn;flow_ew=fe;flow_ns=fn;stats_valid=1;
      @(posedge clk);#2;@(negedge clk);stats_valid=0;@(posedge clk);#2;end
  endtask
  task await_green;
    input integer phase,level;integer n;
    begin n=0;while(!(stage==0&&phase_id==phase&&service_level==level)&&n<350)begin seconds(1);n=n+1;end
      check(n<350,"requested phase/service did not become green within bounded wait");
    end
  endtask
  task await_stage;
    input integer wanted;integer n;
    begin n=0;while(stage!=wanted&&n<350)begin seconds(1);n=n+1;end
      check(n<350,"stage transition timeout");
    end
  endtask
  task scenario;
    input [1023:0] name;
    begin scenarios=scenarios+1;$display("CORE_SCENARIO %0d: %0s",scenarios,name);end
  endtask

  // Independent safety/timing monitor: public lamps and published state only.
  always @(posedge clk) begin
    edge_tick=sec_tick;
    #1;
    if(rst)begin have_previous=0;tick_number=0;entry_tick=0;end
    else begin
      if(edge_tick)tick_number=tick_number+1;
      if(edge_tick)begin
        trace_second=trace_second+1;
        $fdisplay(trace_file,"%0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",trace_second,scenarios,stage,phase_id,service_level,active_plan,veh_green,veh_yellow,veh_red,ped_green,countdown);
      end
      check((^{veh_red,veh_yellow,veh_green,ped_green,stage,phase_id,countdown,active_plan,service_level})!==1'bx,"unknown value on public status/lamp signals");
      check($countones(veh_green)<=1,"conflicting vehicle greens");
      check($countones(ped_green)<=1,"both pedestrian crossings green");
      check((veh_green&veh_yellow)==0,"same vehicle lamp is green and yellow");
      if(ped_green!=0)check(veh_green==0&&veh_yellow==0&&veh_red==15,"pedestrian green conflicts with vehicle traffic");
      if(stage==3)begin
        check(veh_green==0&&ped_green==0,"night cannot expose any green");
        check(veh_yellow==0||veh_yellow==15,"night yellow must flash all directions together");
      end else begin
        for(integer bitno=0;bitno<4;bitno=bitno+1)
          check((veh_red[bitno]+veh_yellow[bitno]+veh_green[bitno])==1,"each vehicle head must have exactly one active color");
        if(stage==2)check(veh_red==15&&veh_yellow==0&&veh_green==0&&ped_green==0,"all-red clearance output violated");
      end
      if(stage==0&&phase_id<4)begin check(veh_green==(4'b1<<phase_id),"green lamp does not match vehicle phase");phases_seen[phase_id]=1;end
      if(stage==0&&phase_id>=4)check(ped_green==(2'b1<<(phase_id-4)),"pedestrian lamp does not match pedestrian phase");
      if(!have_previous)begin have_previous=1;old_stage=stage;old_phase=phase_id;old_level=service_level;old_plan=active_plan;entry_tick=tick_number;end
      else begin
        if(active_plan!=old_plan)check(old_stage==2&&stage!=2,"plan changed outside safe end of all-red");
        if(stage!=old_stage||phase_id!=old_phase||service_level!=old_level)begin
          check(edge_tick,"phase/service changed without one-second enable");
          duration=tick_number-entry_tick;
          if(old_stage==0)begin
            green_visits=green_visits+1;
            if(old_phase<4)begin
              check(duration>=15&&duration<=45,"vehicle green outside mandatory15..45s bounds");
              check(stage==1,"vehicle green must transition to yellow");
              if(old_level==2)check(duration==15,"urgent green must last exactly15 seconds");
            end else begin check(duration==8,"pedestrian green must last exactly8 seconds");check(stage==2,"pedestrian completion must enter all-red");end
          end
          if(old_stage==1)begin check(duration==3,"yellow safety interval not exactly3 seconds");check(stage==2,"yellow must enter all-red");yellow_transitions=yellow_transitions+1;end
          if(old_stage==2)begin check(duration==1,"all-red safety interval not exactly1 second");check(stage==0||stage==3,"all-red exited into unexpected stage");clearance_transitions=clearance_transitions+1;end
          if(old_stage==3)check(stage==1,"night requests/exit must pass yellow clearance");
          entry_tick=tick_number;
        end
        old_stage=stage;old_phase=phase_id;old_level=service_level;old_plan=active_plan;
      end
    end
  end

  initial begin
    trace_file=$fopen("core_trace.log","w");
    if(!trace_file)$fatal(1,"cannot open core_trace.log");
    $fdisplay(trace_file,"logical_second scenario_id stage phase service plan green yellow red ped countdown");
    $dumpfile("smart_traffic_core.vcd");$dumpvars(0,smart_traffic_core_tb);
    scenario("normal four-phase cycle and exact base timing");
    reset_design;seconds(1);check(stage==0&&phase_id==0&&countdown==20,"normal initial EW straight duration");
    for(j=0;j<4;j=j+1)begin
      check(phase_id==j&&stage==0,"normal phase order");
      seconds((j==0||j==2)?20:15);check(stage==1,"base green expiration");
      seconds(3);check(stage==2,"yellow expiration");seconds(1);
    end
    check(phase_id==0&&phases_seen==15,"all four normal phases visited");

    scenario("plan changes wait through green/yellow and commit at end of clearance");
    reset_design;seconds(1);seconds(5);plan_req=0;
    seconds(15);check(stage==1&&active_plan==1,"plan cannot cut green or commit during yellow");
    seconds(3);check(stage==2&&active_plan==1,"plan cannot commit before full all-red");
    seconds(1);check(phase_id==1&&active_plan==0&&countdown==20,"peak plan phase1 duration");
    plan_req=3;seconds(20);seconds(3);seconds(1);check(active_plan==1&&phase_id==2&&countdown==20,"plan3 aliases normal plan1");

    scenario("urgent arriving during yellow beats pending general, general remains queued");
    reset_design;seconds(1);priority_event(4'b0001);await_stage(1);
    check(elapsed==0,"request waited minimum green before yellow");priority_event(4'b1000);
    seconds(3);check(stage==2,"yellow request cannot bypass clearance");seconds(1);
    check(stage==0&&phase_id==2&&service_level==2&&countdown==15,"yellow arbitration must choose late urgent NS");
    check(pending_priority[0],"lower-priority request lost while urgent selected");
    seconds(15);check(stage==1,"urgent hold must expire at15s");seconds(3);seconds(1);
    check(stage==0&&phase_id==0&&service_level==1&&countdown==30,"queued general EW not served after urgent");

    scenario("urgent preempts an active general service after its minimum green");
    seconds(18);priority_event(4'b0100);seconds(1);
    check(stage==1,"urgent did not interrupt general before30s");seconds(3);seconds(1);
    check(stage==0&&phase_id==0&&service_level==2,"preempting urgent EW not green");
    seconds(15);seconds(3);seconds(1);
    check(stage==0&&phase_id==1&&service_level==0&&active_plan==1,"priority completion did not restore saved next normal phase and original plan");

    scenario("uninterrupted general request retains exactly30-second service");
    reset_design;seconds(1);priority_event(4'b0001);await_green(0,1);
    seconds(29);check(stage==0&&service_level==1&&countdown==1,"general service ended before30 seconds");
    seconds(1);check(stage==1,"general service did not end at30 seconds");seconds(3);seconds(1);
    check(stage==0&&phase_id==1&&service_level==0,"general completion did not resume normal sequence");

    scenario("same-cycle arrival at clearance end is consumed once without loss");
    reset_design;
    @(negedge clk);priority_req=4'b1000;sec_tick=1;@(posedge clk);#2;
    check(stage==0&&phase_id==2&&service_level==2,"same-edge urgent arrival ignored at arbitration boundary");
    @(negedge clk);priority_req=0;sec_tick=0;@(posedge clk);#2;
    check(pending_priority==0,"same-edge selected request was incorrectly queued a second time");

    scenario("equal-class simultaneous emergency requests rotate directions fairly");
    reset_design;seconds(1);priority_event(4'b1100);await_stage(1);seconds(3);seconds(1);
    check(stage==0&&service_level==2&&phase_id==0,"first equal-class urgent direction must start from reset round-robin EW");
    check(pending_priority[3],"opposite simultaneous urgent request lost");
    seconds(15);seconds(3);seconds(1);
    check(stage==0&&service_level==2&&phase_id==2,"second equal-class urgent direction not served");
    check(pending_priority==0,"equal-class urgent queue did not empty");

    scenario("dual pedestrian request fairness with a vehicle phase between crossings");
    reset_design;seconds(1);pedestrian_event(2'b11);await_stage(1);seconds(3);seconds(1);
    check(stage==0&&(phase_id==4||phase_id==5),"pedestrian not selected");first_ped=phase_id;
    seconds(8);check(stage==2,"pedestrian timing independent8s");seconds(1);
    check(stage==0&&phase_id<4&&service_level==0,"pedestrian chain starved vehicle green");
    await_stage(1);seconds(3);seconds(1);
    check(stage==0&&phase_id>=4&&phase_id!=first_ped,"second direction pedestrian request not fairly served");
    seconds(8);seconds(1);check(pending_ped==0,"served pedestrian queue not cleared");

    scenario("urgent request respects an active pedestrian minimum");
    reset_design;seconds(1);pedestrian_event(1);await_stage(1);seconds(3);seconds(1);
    seconds(3);priority_event(4'b1000);seconds(4);check(stage==0&&phase_id==4,"urgent cut active pedestrian crossing short");
    seconds(1);check(stage==2,"pedestrian did not finish at8s");seconds(1);
    check(stage==0&&service_level==2&&phase_id==2,"urgent not served after pedestrian clearance");

    scenario("night yellow flashing and safe emergency entry/return");
    reset_design;plan_req=2;seconds(1);check(stage==3&&active_plan==2,"night plan not activated safely");
    for(j=0;j<4;j=j+1)begin k=veh_yellow;seconds(1);check(veh_yellow!=k,"night yellow did not toggle each logical second");end
    priority_event(4'b1000);await_stage(1);seconds(3);seconds(1);
    check(stage==0&&phase_id==2&&service_level==2,"night emergency service failed");seconds(15);seconds(3);seconds(1);
    check(stage==3&&active_plan==2,"emergency did not restore night plan");
    plan_req=1;await_stage(1);check(active_plan==2,"night plan committed before clearance");seconds(3);seconds(1);
    check(stage==0&&phase_id<4&&active_plan==1,"safe exit from night to normal failed");

    scenario("two nighttime pedestrian requests both progress without normal vehicle phases");
    reset_design;plan_req=2;seconds(1);pedestrian_event(3);await_stage(1);seconds(3);seconds(1);
    check(phase_id>=4&&stage==0,"first night pedestrian missing");first_ped=phase_id;seconds(8);seconds(1);
    check(stage==3,"night pedestrian should return to flash before next crossing");
    k=0;while(!(stage==0&&phase_id>=4&&phase_id!=first_ped)&&k<30)begin seconds(1);k=k+1;end
    check(k<30,"second nighttime pedestrian starved");

    scenario("adaptive timing reaches45s maximum; raw unvalidated stats cannot change budget");
    reset_design;adapt_enable=1;publish(255,255,255,255);seconds(1);
    check(countdown==45,"high validated demand should saturate at45s");
    queue_ew=0;flow_ew=0;seconds(5);check(countdown==40,"raw stats changed adaptive budget without stats_valid");
    seconds(40);check(stage==1,"adaptive maximum did not end at45s");
    publish(0,0,0,0);seconds(3);seconds(1);check(phase_id==1&&countdown==15,"low-demand left phase minimum15s");
    seconds(15);check(stage==1,"minimum green did not expire at15s");

    scenario("fixed plan ignores adaptive demand when disabled");
    reset_design;publish(255,255,255,255);seconds(1);check(countdown==20,"adaptive disabled must preserve normal fixed timing");

    scenario("deterministic randomized mixed requests and asynchronous request timing");
    reset_design;seconds(1);adapt_enable=1;
    for(j=0;j<2500;j=j+1)begin
      random_state={random_state[30:0],random_state[31]^random_state[21]^random_state[1]^random_state[0]};
      if(random_state[4:0]==0)priority_event(4'b1<<random_state[6:5]);
      if(random_state[10:7]==0)pedestrian_event(random_state[12:11]|2'b01);
      if(random_state[18:13]==0)plan_req=random_state[20:19];
      if(random_state[22:21]==0)publish({3'b0,random_state[27:23]},{3'b0,random_state[16:12]},random_state[7:0]&8'h0f,random_state[15:8]&8'h0f);
      seconds(1);
    end
    check(green_visits>40&&yellow_transitions>40&&clearance_transitions>40,"insufficient scenario progress/coverage");
    $display("SMART_TRAFFIC_CORE_PASS checks=%0d scenarios=%0d green_visits=%0d yellow_checks=%0d clearance_checks=%0d random_seed=5eed1234",checks,scenarios,green_visits,yellow_transitions,clearance_transitions);
    $fclose(trace_file);
    $finish;
  end
  initial begin #2000000;$fatal(1,"core TB watchdog expired");end
endmodule
