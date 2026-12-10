`timescale 1ns/1ps
`default_nettype none
// Real top-level pins, 20 ms debouncers and the frozen 128x256 neural model.
// No state, tick, queue or predictor signal is forced.
module vga_demo_burst_tb;
  localparam integer HZ=4000;
  reg CLOCK_50=0;always #5 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=14;reg [9:0] SW=10'h104;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(1),.VGA_MODE(1),.VGA_MANUAL_BURST(10)) dut(.*);
  integer checks=0,cycles=0,samples=0,manual_events=0,scenario=0;
  integer arrived[0:1],served[0:3],rejected[0:3],expected_q[0:3],arrivals_now[0:3];
  integer q_before[0:3],rotor[0:1],expected_overflow=0;
  integer last_sec=-1,last_half=-1,last_slot=-1,last_base_sec=-1,last_base_half=-1,last_base_quarter=-1;
  integer last_switch=-1,normal_sec_intervals=0,fast_sec_intervals=0,normal_slot_intervals=0,fast_slot_intervals=0;
  integer nn_start=-1,nn_first_sample=-1,nn_latency=-1,nn_publications=0;
  integer raw20_samples=0,night_auto_checks=0,fast_debounce_checks=0,normal_debounce_checks=0;
  integer key3_low_cycle=-1,pre_checks=0,old_manual,old_str,old_left,old_samples,old_epoch;
  integer first_ped_second=-1,ped_ticks=0,night_priority_starts=0,night_ped_starts=0;
  integer fd;reg prev_fast=0,complete=0,reset_released=0;
  reg [2:0] last_stage=2,last_phase=0;
  reg [3:0] expected_depart,pre_toggles;
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"DEMO_BURST_FAIL scenario=%0d cycle=%0d samples=%0d stage=%0d phase=%0d %s",scenario,cycles,samples,dut.stage,dut.phase_id,label);end
  endtask
  task clocks(input integer n);begin repeat(n)@(negedge CLOCK_50);end endtask
  task wait_samples(input integer n);integer timeout;begin
    timeout=0;while(samples<n && timeout<HZ*(n+2))begin @(negedge CLOCK_50);timeout++;end
    check(samples>=n,"missing actual statistical samples");
  end endtask
  task press(input integer key);integer old_events;begin
    @(negedge CLOCK_50);old_events=manual_events;KEY[key]=0;clocks(100);KEY[key]=1;clocks(100);
    if(key==3)check(manual_events==old_events+1,"one held KEY3 press must create exactly one +10 command");
  end endtask
  task short_key3;begin
    old_manual=manual_events;@(negedge CLOCK_50);KEY[3]=0;clocks(60);KEY[3]=1;clocks(100);
    check(manual_events==old_manual,"15ms KEY3 pulse must fail the unchanged 20ms debounce in either speed");
  end endtask
  task set_fast(input bit value);begin
    while(dut.u_timebase.counter!=100)@(negedge CLOCK_50);
    old_samples=samples;old_epoch=dut.ctrl_reset_epoch;
    SW[1:0]=value?3:0;clocks(8);
    check(dut.fast_2x==value && !dut.rst && dut.ctrl_reset_epoch==old_epoch,"00/11 hot switch must not reset control");
    check(samples==old_samples && dut.control_valid_samples==((samples<128)?samples:128),"hot switch cannot discard warm history");
  end endtask
  task wait_night;integer timeout;begin
    timeout=0;while(dut.stage!=3 && timeout<HZ*100)begin @(negedge CLOCK_50);timeout++;end
    check(dut.stage==3 && dut.active_plan==2,"night transition did not finish safely");
  end endtask
  always @(negedge KEY[3])if(reset_released)key3_low_cycle=cycles;
  always @(posedge CLOCK_50)begin : observe
    reg reset_b,sec_b,half_b,stats_b,busy_b,fast_b,manual_b,dir_b;
    reg auto_b[0:1];reg [2:0] stage_b,phase_b;reg [1:0] plan_b;
    reg [3:0] service_b;integer i,j,axis,lane,drop,expected_history;
    reset_b=dut.rst;sec_b=dut.sec_tick;half_b=dut.half_tick;stats_b=dut.stats_valid;
    busy_b=dut.predictor_busy;fast_b=dut.fast_2x;manual_b=dut.arrival_pulse;dir_b=dut.manual_direction;
    stage_b=dut.stage;phase_b=dut.phase_id;plan_b=dut.active_plan;service_b=dut.vga_service_green;pre_toggles=dut.depart_toggle;
    auto_b[0]=dut.g_vga_statistics.u_vga_stats.auto_ew;auto_b[1]=dut.g_vga_statistics.u_vga_stats.auto_ns;
    rotor[0]=dut.g_vga_statistics.u_vga_stats.route_rr_ew;rotor[1]=dut.g_vga_statistics.u_vga_stats.route_rr_ns;
    q_before[0]=dut.q_ew_str;q_before[1]=dut.q_ew_lft;q_before[2]=dut.q_ns_str;q_before[3]=dut.q_ns_lft;
    expected_depart=0;
    for(i=0;i<4;i++)begin
      expected_depart[i]=(q_before[i]>0) && ((stage_b==3 && sec_b) || (stage_b!=3 && service_b[i] && (sec_b||half_b)));
      arrivals_now[i]=0;expected_q[i]=q_before[i]-expected_depart[i];
    end
    for(axis=0;axis<2;axis++)if(auto_b[axis])begin
      lane=axis*2+((rotor[axis]==2)?1:0);arrivals_now[lane]++;rotor[axis]=(rotor[axis]+1)%3;
    end
    if(manual_b)for(i=0;i<10;i++)begin
      lane=dir_b*2+((rotor[dir_b]==2)?1:0);arrivals_now[lane]++;rotor[dir_b]=(rotor[dir_b]+1)%3;
    end
    if(reset_b)begin
      samples=0;expected_overflow=0;
      for(axis=0;axis<2;axis++)arrived[axis]=0;
      for(i=0;i<4;i++)begin served[i]=0;rejected[i]=0;end
    end else begin
      cycles++;
      check(!(sec_b&&half_b),"second and half enables overlap");
      check(sec_b==((fast_b)?(dut.base_sec_tick|dut.base_half_tick):dut.base_sec_tick) && half_b==((fast_b)?dut.base_quarter_tick:dut.base_half_tick),"derived enable mux contract");
      if(fast_b!=prev_fast)begin last_switch=cycles;prev_fast=fast_b;end
      if(dut.base_sec_tick)begin if(last_base_sec>=0)check(cycles-last_base_sec==HZ,"base second period changed");last_base_sec=cycles;end
      if(dut.base_half_tick)begin if(last_base_half>=0)check(cycles-last_base_half==HZ,"base half phase period changed");last_base_half=cycles;end
      if(dut.base_quarter_tick)begin if(last_base_quarter>=0)check(cycles-last_base_quarter==HZ/2,"base quarter phase period changed");last_base_quarter=cycles;end
      if(sec_b)begin
        if(last_sec>last_switch)begin check(cycles-last_sec==(fast_b?HZ/2:HZ),"steady second interval is not strictly 2x");if(fast_b)fast_sec_intervals++;else normal_sec_intervals++;end
        last_sec=cycles;
      end
      if(half_b)begin if(last_half>last_switch)check(cycles-last_half==(fast_b?HZ/2:HZ),"steady half enable interval is not strictly 2x");last_half=cycles;end
      if(sec_b||half_b)begin
        if(last_slot>last_switch)begin check(cycles-last_slot==(fast_b?HZ/4:HZ/2),"service slot spacing must scale exactly 2x");if(fast_b)fast_slot_intervals++;else normal_slot_intervals++;end
        last_slot=cycles;
      end
      if(stage_b==3 || plan_b==2)begin check(!auto_b[0] && !auto_b[1],"night-plan priority/pedestrian must suppress all automatic arrivals");night_auto_checks++;end
      if(manual_b)begin
        manual_events++;
        check(key3_low_cycle>=0 && cycles-key3_low_cycle>=80 && cycles-key3_low_cycle<=85,"KEY3 20ms debounce latency changed with demo speed");
        if(fast_b)fast_debounce_checks++;else normal_debounce_checks++;
      end
      for(i=0;i<4;i++)begin
        served[i]+=expected_depart[i];arrived[i/2]+=arrivals_now[i];expected_q[i]+=arrivals_now[i];
        if(expected_q[i]>63)begin rejected[i]+=expected_q[i]-63;expected_overflow+=expected_q[i]-63;expected_q[i]=63;end
      end
      if(stats_b)begin samples++;check(!busy_b,"neural pass overlapped next actual sample");end
    end
    #1;
    if(!reset_b && !complete)begin
      check(!dut.rst,"hot switching must not assert reset");
      check(video_ext[63:57]==0 && video_ext[56]==dut.fast_2x,"fast demo extension bit or reserved bits differ");
      check(dut.q_ew_str==expected_q[0] && dut.q_ew_lft==expected_q[1] && dut.q_ns_str==expected_q[2] && dut.q_ns_lft==expected_q[3],"real top per-movement event conservation");
      check((dut.depart_toggle^pre_toggles)==expected_depart,"one toggle for each actual resident service");
      check(dut.queue_ew==arrived[0]-served[0]-served[1]-rejected[0]-rejected[1] && dut.queue_ns==arrived[1]-served[2]-served[3]-rejected[2]-rejected[3],"cumulative arrival/service/capacity conservation");
      check(dut.g_vga_statistics.u_vga_stats.overflow_count==((expected_overflow>65535)?65535:expected_overflow),"capacity rejection count mismatch");
      check(dut.stats_valid==sec_b,"one publication for each real derived second");
      check(dut.ai_flow_ew==((dut.flow_ew>15)?15:dut.flow_ew) && dut.ai_flow_ns==((dut.flow_ns>15)?15:dut.flow_ns),"only AI inputs must clamp raw flow to15");
      expected_history=(samples<128)?samples:128;
      check(dut.g_ai.g_v3.u_predictor.history_count==expected_history && dut.control_valid_samples==expected_history,"all actual samples must remain in both predictor and bootstrap histories");
      if(stats_b && (dut.flow_ew==20 || dut.flow_ns==20))begin
        raw20_samples++;check((dut.flow_ew==20)?dut.ai_flow_ew==15:dut.ai_flow_ns==15,"same-second two presses expose raw20 and AI15");
      end
      if(!busy_b && dut.predictor_busy)begin
        check(samples>=128,"NN started before128 actual samples");nn_start=cycles;
        if(nn_first_sample<0)nn_first_sample=samples;
      end
      if(dut.prediction_valid && dut.prediction_ready)begin
        nn_latency=cycles-nn_start;nn_publications++;
        check(nn_latency==1054,"frozen128x256 neural inference is not exactly1054 clocks");
      end
      if(dut.stage==0 && dut.phase_id>=4)begin
        if(last_stage!=0 || last_phase!=dut.phase_id)begin
          check(dut.countdown==8 && dut.phase_total==8,"independent pedestrian green must enter at8");ped_ticks=0;night_ped_starts++;
        end
        else if(sec_b)ped_ticks++;
      end else if(last_stage==0 && last_phase>=4)check(ped_ticks+1==8,"independent pedestrian service must remain exactly8 logical seconds");
      if(dut.stage==0 && dut.service_level==2 && (last_stage!=0 || last_phase!=dut.phase_id))night_priority_starts++;
      last_stage=dut.stage;last_phase=dut.phase_id;
    end
  end
  initial begin
    scenario=1;clocks(6);KEY=15;while(dut.rst)@(negedge CLOCK_50);reset_released=1;clocks(8);
    short_key3;
    for(integer p=0;p<3;p++)begin
      old_str=dut.q_ns_str;old_left=dut.q_ns_lft;press(3);
      check(dut.q_ns_str-old_str==((p==2)?6:7) && dut.q_ns_lft-old_left==((p==2)?4:3),"real pin press +10 splits must be7:3,7:3,6:4");
      $display("TOP_BURST_SPLIT press=%0d NS=%0d:%0d",p+1,dut.q_ns_str-old_str,dut.q_ns_lft-old_left);
    end
    wait_samples(1);press(3);press(3);wait_samples(2);
    check(dut.flow_ns==20 && dut.ai_flow_ns==15 && samples==2,"same-window real double press must publish raw20 AI15");
    scenario=2;wait_samples(16);set_fast(1);short_key3;press(3);
    wait_samples(64);set_fast(0);wait_samples(100);set_fast(1);wait_samples(132);
    while(dut.predictor_busy || !dut.prediction_ready)@(negedge CLOCK_50);
    check(nn_first_sample==128 && nn_latency==1054 && nn_publications>=5,"128 real samples and frozen neural latency did not survive hot switching");
    check(normal_sec_intervals>10 && fast_sec_intervals>10 && normal_slot_intervals>10 && fast_slot_intervals>10,"both strict1x and2x second/service intervals must be observed");
    check(fast_debounce_checks>0 && normal_debounce_checks>=5,"20ms debounce must be exercised in both speeds");
    check(expected_overflow==0,"directed manual burst history must lose no residents");
    $display("TOP_BURST_NN_PASS first_sample=%0d latency=%0d publications=%0d history=%0d normal_intervals=%0d fast_intervals=%0d",nn_first_sample,nn_latency,nn_publications,dut.control_valid_samples,normal_sec_intervals,fast_sec_intervals);
    scenario=3;SW[7:4]=15;SW[1:0]=2;SW[3]=1;SW[2]=0;clocks(8);wait_night;
    press(3);press(1);
    while(!(dut.stage==0 && dut.service_level==2 && dut.phase_id==0))@(negedge CLOCK_50);
    check(dut.countdown==15 && dut.phase_total==15,"night KEY1 urgent must preserve its15s service");wait_night;
    SW[2]=1;clocks(8);press(2);
    while(!(dut.stage==0 && dut.phase_id==5))@(negedge CLOCK_50);
    check(dut.countdown==8 && dut.ped_green==2,"night KEY2 must preserve independent8s NS pedestrian green");wait_night;
    check(night_priority_starts>=1 && night_ped_starts>=1 && night_auto_checks>HZ*20,"night high-band priority and pedestrian suppression not exercised");
    check(dut.g_vga_statistics.u_vga_stats.auto_ew==0 && dut.g_vga_statistics.u_vga_stats.auto_ns==0,"night completion cannot restart daytime auto flow");
    fd=$fopen("simulation/demo_final_20261210/stats_agent/top-burst-results.json","w");
    $fwrite(fd,"{\n  \"status\":\"PASS\",\"clock_hz\":4000,\"manual_burst\":10,\"checks\":%0d,\"cycles\":%0d,\"samples\":%0d,\"first_nn_sample\":%0d,\"nn_latency_clocks\":%0d,\"nn_publications\":%0d,\"raw20_samples\":%0d,\"normal_second_intervals\":%0d,\"fast_second_intervals\":%0d,\"normal_service_intervals\":%0d,\"fast_service_intervals\":%0d,\"night_suppression_clocks\":%0d,\"manual_events\":%0d,\"overflow\":%0d\n}\n",checks,cycles,samples,nn_first_sample,nn_latency,nn_publications,raw20_samples,normal_sec_intervals,fast_sec_intervals,normal_slot_intervals,fast_slot_intervals,night_auto_checks,manual_events,expected_overflow);
    $fclose(fd);complete=1;
    $display("VGA_DEMO_BURST_PASS checks=%0d samples=%0d nn_first_sample=%0d latency=%0d raw20=%0d night_clocks=%0d manual=%0d",checks,samples,nn_first_sample,nn_latency,raw20_samples,night_auto_checks,manual_events);$finish;
  end
  initial begin #50000000;$fatal(1,"demo burst watchdog scenario=%0d samples=%0d",scenario,samples);end
endmodule
`default_nettype wire
