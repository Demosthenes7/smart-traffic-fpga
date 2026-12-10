`timescale 1ns/1ps
// Actual top, keys and registered timebase; no internal force or fake ticks.
module vga_backend_tb;
  localparam integer HZ=100;
  reg CLOCK_50=0;always #10 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=14;reg [9:0] SW=0;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(0),.VGA_MODE(1)) dut(.*);
  reg monitoring=0,completed=0;
  integer checks=0,case_id=0,seconds=0,limit,trace,mark,old_total;
  integer age[0:1],saved_rate[0:1],window_ref[0:1],published_ref[0:1],auto_events[0:1];
  integer pre_q[0:3],pre_axis[0:1],next_axis[0:1],rate[0:1],auto_ref[0:1],manual[0:1];
  integer period_value,j,a,stage_started=0;
  reg [1:0] pre_plan;
  reg [2:0] pre_stage,previous_stage=2,previous_phase=0;
  reg [3:0] pre_green,pre_toggle,expected_depart;
  reg pre_sec,pre_half,pre_manual,pre_dir,pre_reset;
  reg old_manual_toggle;
  reg exit_path=0,masked_entry_seen=0,auto_while_night_plan_seen=0,ped_auto_seen=0;
  integer night_half_checks=0,night_drain_events=0,night_exits=0,independent_starts=0;
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"BACKEND_NIGHT_FAIL case=%0d sec=%0d stage=%0d q=%0d/%0d/%0d/%0d: %s",case_id,seconds,dut.stage,dut.q_ew_str,dut.q_ew_lft,dut.q_ns_str,dut.q_ns_lft,label);end
  endtask
  function integer period_for(input integer band);
    begin case(band)1:period_for=6;2:period_for=3;3:period_for=2;default:period_for=0;endcase end
  endfunction
  always @(posedge CLOCK_50)begin
    pre_plan=dut.active_plan;pre_stage=dut.stage;pre_green=dut.veh_green;pre_toggle=dut.depart_toggle;
    // A terminal GREEN clock admits no new resident even while its old lamp
    // is still green. Derive that edge from the actual next phase/stage.
    if(pre_stage==0 && !(dut.u_core.stage_n==0 && dut.u_core.phase_n==dut.phase_id))pre_green=0;
    pre_sec=dut.sec_tick;pre_half=dut.half_tick;pre_manual=dut.arrival_pulse;pre_dir=dut.sw_sync[2];pre_reset=dut.rst;
    pre_q[0]=dut.q_ew_str;pre_q[1]=dut.q_ew_lft;pre_q[2]=dut.q_ns_str;pre_q[3]=dut.q_ns_lft;
    pre_axis[0]=dut.queue_ew;pre_axis[1]=dut.queue_ns;
    rate[0]=dut.arr_rate_ew;rate[1]=dut.arr_rate_ns;
    expected_depart=0;
    for(j=0;j<4;j++)expected_depart[j]=pre_q[j]>0 &&
      ((pre_stage==3 && pre_sec) || (pre_stage!=3 && pre_green[j] && (pre_sec || pre_half)));
    if(pre_reset)begin
      for(a=0;a<2;a++)begin age[a]=0;saved_rate[a]=0;window_ref[a]=0;published_ref[a]=0;auto_events[a]=0;end
      seconds=0;previous_stage=2;previous_phase=0;stage_started=0;exit_path=0;
    end else begin
      for(a=0;a<2;a++)begin
        auto_ref[a]=0;manual[a]=pre_manual && pre_dir==a;
        period_value=period_for(rate[a]);
        if(pre_stage==3 || pre_plan==2 || saved_rate[a]!=rate[a])age[a]=0;
        else if(pre_sec)begin
          if(rate[a]==0)age[a]=0;
          else begin
            age[a]++;
            if(age[a]==period_value)begin auto_ref[a]=1;age[a]=0;auto_events[a]++;end
          end
        end
        saved_rate[a]=rate[a];
        next_axis[a]=pre_axis[a]+auto_ref[a]+manual[a]-expected_depart[a*2]-expected_depart[a*2+1];
        if(pre_stage==3)begin window_ref[a]=0;published_ref[a]=0;end
        else begin
          window_ref[a]+=auto_ref[a]+manual[a];if(window_ref[a]>255)window_ref[a]=255;
          if(pre_sec)begin published_ref[a]=window_ref[a];window_ref[a]=0;end
        end
      end
    end
    #1;
    if(monitoring && !pre_reset)begin
      if(pre_sec)seconds++;
      check(dut.queue_ew==next_axis[0] && dut.queue_ns==next_axis[1],"real auto_ref/manual arrival and night/day service conservation");
      check((dut.depart_toggle^pre_toggle)===expected_depart,"every actual night drain/day departure toggles exactly once");
      check(dut.flow_ew==((dut.stage==3)?0:published_ref[0]) && dut.flow_ns==((dut.stage==3)?0:published_ref[1]),"flow must be stage-masked with no stale window on either boundary");
      check(dut.queue_ew==dut.q_ew_str+{2'd0,dut.q_ew_lft} && dut.queue_ns==dut.q_ns_str+{2'd0,dut.q_ns_lft},"aggregate identity");
      check(video_ext[63:57]==0 && video_ext[56]==dut.fast_2x && video_ext[55:54]==0 && video_ext[5:0]>=1 && dut.countdown<=video_ext[5:0],"frozen extension/total contract");
      check(dut.q_ew_str<=63 && dut.q_ew_lft<=63 && dut.q_ns_str<=63 && dut.q_ns_lft<=63,"true counters bounded");
      if(pre_stage==3 && pre_half)begin
        check(expected_depart==0,"night half-second cannot drain");night_half_checks++;
      end
      if(pre_stage==3)night_drain_events+=$countones(expected_depart);
      if(dut.stage==3)begin
        check(dut.veh_red==0 && (dut.veh_yellow==0 || dut.veh_yellow==15) && dut.veh_green==0,"night vehicle outputs must be pure yellow flash");
        check(dut.ped_green==0 && dut.ped_flash==0 && dut.veh_cd_valid==0 && !dut.ped_cd_valid && dut.ped_countdown==0 && dut.phase_total==1 && dut.countdown==1,"night countdown/pedestrian metadata");
        check(dut.flow_ew==0 && dut.flow_ns==0,"night external flows must be zero on every clock");
        if(previous_stage!=3 && (dut.g_vga_statistics.u_vga_stats.published_flow_ew!=0 || dut.g_vga_statistics.u_vga_stats.published_flow_ns!=0))masked_entry_seen=1;
      end
      if(pre_stage!=3 && (auto_ref[0] || auto_ref[1]) && dut.active_plan==2)begin
        auto_while_night_plan_seen=1;
        if(dut.stage==0 && dut.phase_id>=4)ped_auto_seen=1;
      end
      if(dut.stage!=previous_stage || dut.phase_id!=previous_phase)begin
        if(previous_stage==1)check(seconds-stage_started==3,"all yellow transitions must last exactly3s");
        if(previous_stage==2)check(seconds-stage_started==1,"all-red must last exactly1s");
        if(previous_stage==0 && previous_phase>=4)check(seconds-stage_started==8,"night independent pedestrian green must last8s");
        if(previous_stage==3 && dut.stage==1)begin
          exit_path=1;night_exits++;
          check(dut.veh_yellow==15 && dut.veh_red==0 && dut.veh_cd_valid==3 && dut.countdown==3 && dut.phase_total==3,"night exit must begin full all-yellow3 with both vehicle countdowns valid");
        end
        if(dut.stage==0 && dut.phase_id>=4)begin
          independent_starts++;
          check(dut.countdown==8 && dut.phase_total==8 && dut.ped_cd_valid,"independent green starts at8");
        end
        if(previous_stage==2 && dut.stage==0)exit_path=0;
        stage_started=seconds;
      end
      if(exit_path && dut.stage==1)check(dut.veh_yellow==15 && dut.veh_cd_valid==3 && dut.ped_green==0,"all-yellow path cannot turn into normal phase yellow");
      if(exit_path && dut.stage==2)check(dut.veh_red==15 && dut.veh_green==0 && dut.veh_yellow==0 && dut.veh_cd_valid==0,"all-red exit fields");
      previous_stage=dut.stage;previous_phase=dut.phase_id;
      if(pre_sec)$fwrite(trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",case_id,seconds,dut.phase_id,dut.stage,dut.countdown,dut.phase_total,dut.q_ew_str,dut.q_ew_lft,dut.q_ns_str,dut.q_ns_lft,dut.flow_ew,dut.flow_ns,dut.depart_toggle,auto_ref[0],auto_ref[1],dut.active_plan,dut.pending_ped);
    end
  end
  task clocks(input integer n);begin repeat(n)@(negedge CLOCK_50);end endtask
  task wait_seconds(input integer n);integer target;begin target=seconds+n;while(seconds<target)@(negedge CLOCK_50);end endtask
  task press(input integer key);begin @(negedge CLOCK_50);KEY[key]=0;clocks(7);KEY[key]=1;clocks(7);end endtask
  task reset_board(input integer plan,band);
    begin
      monitoring=0;@(negedge CLOCK_50);KEY=14;SW=0;SW[8]=0;SW[1:0]=plan;SW[5:4]=band;SW[7:6]=band;
      clocks(5);KEY=15;while(dut.rst!==0)@(negedge CLOCK_50);monitoring=1;
      auto_while_night_plan_seen=0;ped_auto_seen=0;
    end
  endtask
  task enter_empty_night(input integer band);
    begin reset_board(2,band);while(dut.stage!=3)@(negedge CLOCK_50);clocks(5);check(dut.queue_ew==0 && dut.queue_ns==0,"direct night reset may not inject a car");end
  endtask
  task manual_night(input integer axis);
    begin
      SW[2]=axis;SW[8]=0;clocks(4);old_manual_toggle=dut.manual_arrival_toggle[axis];press(3);
      check(dut.stage==3 && (axis?dut.queue_ns:dut.queue_ew)==1,"KEY3 must remain an immediate night manual command");
      check(dut.manual_arrival_toggle[axis]===~old_manual_toggle && dut.flow_ew==0 && dut.flow_ns==0,"night manual metadata without flow leakage");
      wait_seconds(2);check(dut.queue_ew==0 && dut.queue_ns==0,"without new manual commands night returns to zero");
    end
  endtask
  initial begin
    trace=$fopen("logs/vga_backend_night_seconds.csv","w");
    $fwrite(trace,"case,second,phase,stage,countdown,phase_total,q_ew_str,q_ew_lft,q_ns_str,q_ns_lft,flow_ew,flow_ns,depart_toggle,auto_ew,auto_ns,active_plan,pending_ped\n");
    case_id=1;reset_board(0,0);
    while((dut.stage==0 && dut.phase_id==0 && dut.countdown==1)!==1'b1)@(negedge CLOCK_50);
    SW[1:0]=2;
    while(dut.stage!=1)@(negedge CLOCK_50);
    for(integer axis_seed=0;axis_seed<2;axis_seed++)begin SW[2]=axis_seed;SW[8]=0;clocks(4);repeat(6)press(3);end
    check(dut.q_ew_str>0 && dut.q_ew_lft>0 && dut.q_ns_str>0 && dut.q_ns_lft>0,"daytime manual residuals must populate all four queues");
    // Last-second real KEY3 command publishes a nonzero old daytime window
    // on the same edge that changes the FSM to NIGHT; combinational mask wins.
    while((dut.stage==2 && dut.u_timebase.counter==HZ-5)!==1'b1)@(negedge CLOCK_50);
    SW[2]=0;SW[8]=0;KEY[3]=0;clocks(7);KEY[3]=1;clocks(7);
    check(dut.stage==3 && masked_entry_seen,"actual night-entry edge must mask a nonzero previous publication");
    SW[5:4]=3;SW[7:6]=3;
    wait_seconds(7);check(dut.queue_ew==0 && dut.queue_ns==0,"all residual movements drain to zero");
    wait_seconds(60);check(dut.queue_ew==0 && dut.queue_ns==0 && dut.flow_ew==0 && dut.flow_ns==0,"high auto_ref band cannot grow a long-resident night queue");
    manual_night(0);manual_night(1);
    $display("NIGHT_CASE_PASS residual_drain,entry_mask,long_idle,manual drain_events=%0d half_checks=%0d",night_drain_events,night_half_checks);

    case_id=2;enter_empty_night(1);
    SW[3]=1;SW[2]=0;clocks(4);press(1);
    while((dut.stage==0 && dut.service_level==2 && dut.phase_id==0)!==1'b1)@(negedge CLOCK_50);
    check(dut.countdown==15 && dut.phase_total==15,"KEY1 urgent exits night to EW15");
    while(dut.stage!=3)@(negedge CLOCK_50);
    check(!auto_while_night_plan_seen && auto_events[0]==0 && auto_events[1]==0,"night-plan urgent service must never resume automatic arrivals");
    wait_seconds(8);check(dut.queue_ew==0 && dut.queue_ns==0,"return from urgent drains remaining queues");
    $display("NIGHT_CASE_PASS KEY1 night-plan automatic-arrival suppression and safe return");

    case_id=3;enter_empty_night(2);
    SW[2]=1;clocks(4);press(2);
    while((dut.stage==0 && dut.phase_id==5)!==1'b1)@(negedge CLOCK_50);
    check(dut.countdown==8 && dut.ped_green==2 && dut.ped_cd_valid,"KEY2 obtains NS independent actual8s green");
    while(dut.stage!=3)@(negedge CLOCK_50);
    check(!ped_auto_seen && !auto_while_night_plan_seen && auto_events[0]==0 && auto_events[1]==0,"night-plan independent pedestrian green must never resume automatic arrivals");
    wait_seconds(8);check(dut.queue_ew==0 && dut.queue_ns==0,"pedestrian completion returns to night drain");
    $display("NIGHT_CASE_PASS KEY2 independent8s,automatic-arrival suppression,night return");

    case_id=4;enter_empty_night(3);
    SW[1:0]=1;
    while((dut.stage==0 && dut.active_plan==1)!==1'b1)@(negedge CLOCK_50);
    check(dut.phase_id==0 && dut.countdown==15,"plan exit commits only after yellow3/all-red1");
    wait_seconds(30);
    check(dut.stage!=3 && auto_events[0]>0 && auto_events[1]>0 && dut.queue_ns>0,"high2s arrivals resume and remain active after leaving night plan");
    $display("NIGHT_CASE_PASS plan exit,high2s restore,normal4flow queues");
    $fclose(trace);completed=1;
    $display("VGA_BACKEND_NIGHT_PASS cases=4 checks=%0d exits=%0d independent_starts=%0d entry_nonzero_mask=%0d real_half_no_drain_checks=%0d",checks,night_exits,independent_starts,masked_entry_seen,night_half_checks);
    $finish;
  end
  initial begin #10000000;$fatal(1,"night backend watchdog case=%0d sec=%0d",case_id,seconds);end
endmodule
