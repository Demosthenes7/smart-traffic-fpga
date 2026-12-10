`timescale 1ns/1ps
`default_nettype none
// Passive comparison of identical high-band traffic in three operator modes.
// No queue, forecast, clock enable, or service signal is forced. Fixed/logic
// omit the NN hardware (ENABLE_AI=0); runtime-off equivalence is independently
// covered by vga_ai_runtime_tb and the all-AI-enabled joint regression.
module vga_mpc_steady_mode #(
  parameter integer MODE=0,
  parameter integer HZ=2000,
  parameter integer WARMUP=300,
  parameter integer OBSERVE=900,
  parameter integer PRESSURE=0
)(input wire clk,input wire [3:0] key,output reg done=0,input wire manual_direction);
  localparam [9:0] SWITCHES=(10'h0f0 | ((MODE==0)?10'h000:10'h200) |
                            ((MODE==2)?10'h100:10'h000));
  wire [9:0] selected_switches=SWITCHES | ((PRESSURE && manual_direction)?10'h004:10'h000);
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI((MODE==2)?1:0),.VGA_MODE(1)) dut(
    .CLOCK_50(clk),.KEY(key),.SW(selected_switches),.LEDR(LEDR),
    .HEX0(HEX0),.HEX1(HEX1),.HEX2(HEX2),.HEX3(HEX3),.HEX4(HEX4),.HEX5(HEX5),
    .video_status(video_status),.video_ext(video_ext));
  integer checks=0,second=0,cycles=0,stats_samples=0,last_second_cycle=0;
  integer trace_fd,summary_fd,stage_ticks=0,green_min=1000,green_max=0;
  integer steady_green_min=1000,steady_green_max=0,steady_cycles=0;
  integer warm_peak_ew=0,warm_peak_ns=0,peak_ew=0,peak_ns=0;
  integer sudden_drops=0,nn_first_second=-1,nn_first_sample=-1;
  integer nn_start_cycle=-1,nn_publications=0,nn_latency=0;
  integer proposal_publications=0,proposal_applies=0,budget_changes=0;
  integer steady_proposal_applies=0,steady_budget_changes=0;
  integer q_pre[0:3],q_now[0:3],arrivals[0:3],departures[0:3];
  integer peak_class[0:3],warm_peak_class[0:3];
  integer arrivals_axis[0:1];
  integer ticks_in_green=0,green_start_second=0;
  integer automatic_axis[0:1],manual_axis[0:1],window_flow[0:1];
  integer zero_countdown_count=0,manual_pulses=0;
  longint unsigned observation_cycles=0,queue_area_ew=0,queue_area_ns=0;
  longint unsigned green_cycles=0,empty_green_cycles=0;
  integer steady_straight_min=1000,steady_straight_max=0;
  integer steady_left_min=1000,steady_left_max=0;
  real mean_queue_ew=0,mean_queue_ns=0,mean_queue_total=0;
  real empty_green_seconds=0,empty_green_ratio=0;
  reg cycle_armed=0;
  string mode_name,case_name,base_dir,trace_path,summary_path;
  function integer phase_min(input integer phase,input integer level);
    begin phase_min=(level==1 || !phase[0])?15:((MODE==0)?15:((MODE==1)?10:5));end
  endfunction
  task check(input bit ok,input string label);
    begin
      checks++;
      if(!ok)$fatal(1,"STEADY_FAIL mode=%0d second=%0d phase=%0d stage=%0d elapsed=%0d countdown=%0d budget=%0d q=%0d/%0d/%0d/%0d: %s",
        MODE,second,dut.phase_id,dut.stage,dut.elapsed,dut.countdown,dut.u_core.green_budget,
        dut.q_ew_str,dut.q_ew_lft,dut.q_ns_str,dut.q_ns_lft,label);
    end
  endtask
  initial begin
    mode_name=(MODE==0)?"fixed":((MODE==1)?"logic":"ai");
    case_name=PRESSURE?"pressure":"steady";
    base_dir="simulation/demo_final_20261210/compare_agent/output";
    if($value$plusargs("OUTDIR=%s",base_dir))begin end
    trace_path={base_dir,"/",case_name,"_",mode_name,"_seconds.csv"};
    summary_path={base_dir,"/",case_name,"_",mode_name,"_summary.json"};
    trace_fd=$fopen(trace_path,"w");summary_fd=$fopen(summary_path,"w");
    if(!trace_fd || !summary_fd)$fatal(1,"cannot create steady comparison output");
    $fwrite(trace_fd,"second,window,SW,AIcompiled,stats_samples,phase,stage,elapsed,countdown,green_budget,phase_total,q_ew_str,q_ew_lft,q_ns_str,q_ns_lft,queue_ew,queue_ns,flow_ew,flow_ns,NNready,NNbusy,forecast_source,control_ready,mpc_valid,mpc_available,fresh_valid,proposal_applied,applies_total,budget_changes_total,depart_ew,depart_ns,arrive_ew,arrive_ns,rejected,manual_ew,manual_ns,auto_ew_total,auto_ns_total,queue_area_ew_cycles,queue_area_ns_cycles,observation_cycles,empty_green_cycles,green_cycles\n");
    for(integer j=0;j<4;j++)begin arrivals[j]=0;departures[j]=0;peak_class[j]=0;warm_peak_class[j]=0;end
    arrivals_axis[0]=0;arrivals_axis[1]=0;
    for(integer axis=0;axis<2;axis++)begin automatic_axis[axis]=0;manual_axis[axis]=0;window_flow[axis]=0;end
  end
  always @(posedge clk)begin : observer
    reg reset_before,tick_before,half_before,stats_before,busy_before;
    reg apply_before,fresh_before,applied_before,accepting_before;
    reg [2:0] stage_before,phase_before;
    reg [3:0] service_before,toggle_before,expected_depart,actual_depart;
    reg auto_ew_before,auto_ns_before,manual_before,direction_before;
    reg [1:0] rr_ew_before,rr_ns_before;
    integer elapsed_before,budget_before,count_before,active_q_before;
    integer n_arrivals[0:3],step,drop,j,manual_lane,rr_after_auto,lock_s;
    reset_before=dut.rst;tick_before=dut.sec_tick;half_before=dut.half_tick;
    stats_before=dut.stats_valid;busy_before=dut.predictor_busy;
    stage_before=dut.stage;phase_before=dut.phase_id;
    elapsed_before=dut.elapsed;budget_before=dut.u_core.green_budget;count_before=dut.countdown;
    service_before=dut.vga_service_green;toggle_before=dut.depart_toggle;
    apply_before=dut.u_core.vga_apply_mpc_now;fresh_before=dut.u_core.vga_mpc_fresh_valid;
    applied_before=dut.u_core.mpc_proposal_applied;accepting_before=dut.u_core.accepting_mpc_now;
    active_q_before=dut.u_core.vga_active_mvt_q;
    manual_before=dut.arrival_pulse;direction_before=dut.manual_direction;
    lock_s=phase_before[0]?3:6;
    auto_ew_before=dut.g_vga_statistics.u_vga_stats.auto_ew;
    auto_ns_before=dut.g_vga_statistics.u_vga_stats.auto_ns;
    rr_ew_before=dut.g_vga_statistics.u_vga_stats.route_rr_ew;
    rr_ns_before=dut.g_vga_statistics.u_vga_stats.route_rr_ns;
    q_pre[0]=dut.q_ew_str;q_pre[1]=dut.q_ew_lft;q_pre[2]=dut.q_ns_str;q_pre[3]=dut.q_ns_lft;
    expected_depart=0;
    for(j=0;j<4;j++)begin
      expected_depart[j]=(q_pre[j]!=0) && service_before[j] && (tick_before||half_before);
      n_arrivals[j]=0;
    end
    if(auto_ew_before)n_arrivals[(rr_ew_before==2)?1:0]++;
    if(auto_ns_before)n_arrivals[(rr_ns_before==2)?3:2]++;
    if(manual_before)begin
      rr_after_auto=direction_before?rr_ns_before:rr_ew_before;
      if(direction_before?auto_ns_before:auto_ew_before)rr_after_auto=(rr_after_auto+1)%3;
      manual_lane=2*direction_before+(rr_after_auto==2);
      n_arrivals[manual_lane]++;
    end
    #1;
    if(!reset_before && !done)begin
      cycles++;
      if(stats_before)stats_samples++;
      if(tick_before)begin
        second++;stage_ticks++;
        if(last_second_cycle!=0)check(cycles-last_second_cycle==HZ,"registered seconds differ from CLK_HZ");
        last_second_cycle=cycles;
        if(stage_before==0)ticks_in_green++;
      end
      q_now[0]=dut.q_ew_str;q_now[1]=dut.q_ew_lft;q_now[2]=dut.q_ns_str;q_now[3]=dut.q_ns_lft;
      actual_depart=dut.depart_toggle^toggle_before;
      check(actual_depart===expected_depart,"each actual service must produce exactly one matching departure toggle");
      check(!(tick_before&&half_before),"half and whole second enables overlap");
      check((PRESSURE || !manual_before) && dut.priority_req==0 && dut.ped_req==0 &&
            dut.pending_priority==0 && dut.pending_ped==0 && dut.service_level==0,
            "uncommanded priority/pedestrian/manual request");
      if(manual_before)begin
        check(PRESSURE && second>WARMUP && second<WARMUP+OBSERVE,"manual event outside the predetermined pressure window");
        manual_axis[direction_before]++;manual_pulses++;
      end
      if(auto_ew_before)automatic_axis[0]++;if(auto_ns_before)automatic_axis[1]++;
      window_flow[0]+=n_arrivals[0]+n_arrivals[1];window_flow[1]+=n_arrivals[2]+n_arrivals[3];
      check(dut.stage<3 && dut.phase_id<4 && (second==0 || dut.active_plan==0),"high-band peak experiment left ordinary traffic");
      check(dut.phase_total>=1 && dut.phase_total>=dut.countdown,"phase_total/countdown bounds");
      check($countones(dut.veh_green)<=1 && $countones(dut.veh_yellow)<=1,"conflicting vehicle greens/yellows");
      check((dut.veh_red & dut.veh_green)==0 && (dut.veh_yellow & dut.veh_green)==0,"lamp masks overlap");
      check(dut.queue_ew==q_now[0]+q_now[1] && dut.queue_ns==q_now[2]+q_now[3],"aggregate queues are not exact movement sums");
      check(dut.g_vga_statistics.u_vga_stats.overflow_count==0 &&
            dut.g_vga_statistics.u_vga_stats.overflow_flags==0,"actual automatic traffic was rejected");
      if(cycles>=6)check(dut.sw_sync[7:4]==4'b1111 && dut.sw_sync[1:0]==0 && dut.sw_sync[9]==(MODE!=0) &&
            dut.sw_sync[8]==(MODE==2),"mode/traffic switches changed");
      for(j=0;j<4;j++)begin
        arrivals[j]+=n_arrivals[j];if(actual_depart[j])departures[j]++;
        check(q_now[j]>=0 && q_now[j]<=63,"six-bit movement queue range");
        check(q_now[j]==q_pre[j]+n_arrivals[j]-expected_depart[j],"per-clock actual queue conservation");
        check(q_now[j]+departures[j]==arrivals[j],"cumulative arrival/service conservation");
        if(second<WARMUP)begin if(q_now[j]>warm_peak_class[j])warm_peak_class[j]=q_now[j];end
        else if(second<WARMUP+OBSERVE && q_now[j]>peak_class[j])peak_class[j]=q_now[j];
      end
      arrivals_axis[0]=arrivals[0]+arrivals[1];arrivals_axis[1]=arrivals[2]+arrivals[3];
      if(second<WARMUP)begin
        if(dut.queue_ew>warm_peak_ew)warm_peak_ew=dut.queue_ew;
        if(dut.queue_ns>warm_peak_ns)warm_peak_ns=dut.queue_ns;
      end else if(second<WARMUP+OBSERVE)begin
        if(dut.queue_ew>peak_ew)peak_ew=dut.queue_ew;
        if(dut.queue_ns>peak_ns)peak_ns=dut.queue_ns;
      end
      if(tick_before)begin
        check(automatic_axis[0]==second/2 && automatic_axis[1]==second/2,"high-band automatic stream must remain exactly one real vehicle per two seconds per axis");
        check(arrivals_axis[0]==second/2+manual_axis[0] && arrivals_axis[1]==second/2+manual_axis[1],"automatic plus manual axis arrival count");
        check(dut.flow_ew==window_flow[0] && dut.flow_ns==window_flow[1],"published actual flow does not match the complete arrival window");
        window_flow[0]=0;window_flow[1]=0;
      end
      if(dut.stage==0)begin
        if(dut.countdown==0)zero_countdown_count++;
        check(dut.countdown>0,"ordinary green countdown reached zero");
        check(dut.u_core.green_budget>=phase_min(dut.phase_id,dut.service_level) && dut.u_core.green_budget<=45,"green budget outside movement/mode bound");
        check(dut.phase_total==dut.u_core.green_budget,"phase_total differs from active latched budget");
      end
      if(stage_before==0 && dut.stage==0 && phase_before==dut.phase_id)begin
        step=$signed({1'b0,dut.u_core.green_budget})-budget_before;
        drop=count_before-dut.countdown;
        if(drop>5)sudden_drops++;
        check(drop<=5,"same-green countdown fell by more than 5s in one clock");
        check(step>=-4 && step<=4,"single accepted proposal moved budget by more than 4s");
        if(count_before<=lock_s)check(step==0,"MPC rewrote the movement-specific protected final window");
        if(step!=0)begin
          budget_changes++;if(second>=WARMUP)steady_budget_changes++;
          check(MODE==2 && apply_before,"budget changed without one qualified real MPC application");
          if(step<0)check(dut.u_core.green_budget>=elapsed_before+lock_s,"MPC shortening crossed movement-specific remaining-window floor");
          if(active_q_before==0)check(step<=0,"empty active movement was extended");
        end
        if(!apply_before)check(step==0,"held proposal was applied repeatedly");
      end
      if(apply_before)begin proposal_applies++;if(second>=WARMUP)steady_proposal_applies++;end
      if(accepting_before && applied_before && !fresh_before && !stats_before)
        check(!apply_before,"same held MPC publication generated another application");
      if(dut.mpc_budget_valid)proposal_publications++;
      if(MODE!=2)begin
        check(!dut.prediction_ready && !dut.core_mpc_budget_valid && !dut.core_mpc_budget_available &&
              !dut.u_core.mpc_phase_active && !apply_before,
              "fixed/pure-logic helper was influenced by predictive control");
      end else begin
        if(stats_samples<128)check(!dut.prediction_ready,"real NN was ready before 128 actual samples");
        if(!busy_before && dut.predictor_busy)begin
          check(stats_samples>=128,"NN started before a complete history");nn_start_cycle=cycles;
        end
        if(dut.prediction_valid && dut.prediction_ready)begin
          nn_publications++;nn_latency=cycles-nn_start_cycle;
          check(nn_start_cycle>=0 && nn_latency==1054 && nn_latency<HZ,"real frozen NN inference latency/sample rate changed");
          if(nn_first_second<0)begin nn_first_second=second;nn_first_sample=stats_samples;end
        end
        if(second>=WARMUP)check(stats_samples>=128,"steady window includes NN cold start");
        check(dut.mpc_queue_ew==((dut.phase_id==0)?{2'd0,dut.q_ew_str}:
          ((dut.phase_id==1)?{2'd0,dut.q_ew_lft}:dut.queue_ew)),"planner EW input is not active-movement/opposing-total queue");
        check(dut.mpc_queue_ns==((dut.phase_id==2)?{2'd0,dut.q_ns_str}:
          ((dut.phase_id==3)?{2'd0,dut.q_ns_lft}:dut.queue_ns)),"planner NS input is not active-movement/opposing-total queue");
      end
      if(dut.stage!=stage_before)begin
        if(stage_before==0)begin
          check(dut.stage==1 && ticks_in_green>=phase_min(phase_before,dut.service_level) && ticks_in_green<=45,"ordinary green did not exit through bounded green/yellow sequence");
          if(ticks_in_green<green_min)green_min=ticks_in_green;if(ticks_in_green>green_max)green_max=ticks_in_green;
          if(green_start_second>=WARMUP)begin
            if(ticks_in_green<steady_green_min)steady_green_min=ticks_in_green;
            if(ticks_in_green>steady_green_max)steady_green_max=ticks_in_green;
            if(phase_before[0])begin
              if(ticks_in_green<steady_left_min)steady_left_min=ticks_in_green;
              if(ticks_in_green>steady_left_max)steady_left_max=ticks_in_green;
            end else begin
              if(ticks_in_green<steady_straight_min)steady_straight_min=ticks_in_green;
              if(ticks_in_green>steady_straight_max)steady_straight_max=ticks_in_green;
            end
          end
        end
        if(stage_before==1)check(dut.stage==2 && stage_ticks==3,"yellow duration must remain exactly three real seconds");
        if(stage_before==2)check(dut.stage==0 && stage_ticks==1,"all-red duration must remain exactly one real second");
        if(dut.stage==0)begin
          green_start_second=second;ticks_in_green=0;
          if(dut.phase_id==0)begin
            if(cycle_armed)steady_cycles++;
            cycle_armed=(second>=WARMUP);
          end
        end
        stage_ticks=0;
      end
      // Uniform post-edge residence intervals, exactly900*HZ samples. No
      // phase-triggered sampling or time shifting between operator modes.
      if(second>=WARMUP && second<WARMUP+OBSERVE)begin
        observation_cycles++;queue_area_ew+=dut.queue_ew;queue_area_ns+=dut.queue_ns;
        if(dut.stage==0)begin
          green_cycles++;
          if(dut.u_core.vga_active_mvt_q==0)empty_green_cycles++;
        end
      end
      if(tick_before)$fwrite(trace_fd,"%0d,%s,%03h,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
        second,(second<WARMUP)?"warmup":"steady",selected_switches,(MODE==2),stats_samples,
        dut.phase_id,dut.stage,dut.elapsed,dut.countdown,dut.u_core.green_budget,dut.phase_total,
        q_now[0],q_now[1],q_now[2],q_now[3],dut.queue_ew,dut.queue_ns,dut.flow_ew,dut.flow_ns,
        dut.prediction_ready,dut.predictor_busy,dut.control_forecast_source,dut.control_prediction_ready,
        dut.mpc_budget_valid,dut.core_mpc_budget_available,dut.u_core.vga_mpc_fresh_valid,
        dut.u_core.mpc_proposal_applied,proposal_applies,budget_changes,
        departures[0]+departures[1],departures[2]+departures[3],arrivals_axis[0],arrivals_axis[1],
        dut.g_vga_statistics.u_vga_stats.overflow_count,manual_axis[0],manual_axis[1],automatic_axis[0],automatic_axis[1],queue_area_ew,queue_area_ns,observation_cycles,empty_green_cycles,green_cycles);
      if(tick_before && second%100==0)$display("STEADY_PROGRESS mode=%s second=%0d peak=%0d/%0d NNfirst=%0d cycles=%0d",mode_name,second,peak_ew,peak_ns,nn_first_second,steady_cycles);
      if(second==WARMUP+OBSERVE)begin
        check(observation_cycles==OBSERVE*HZ,"queue means must cover exactly900 seconds at every system clock");
        check(automatic_axis[0]==600 && automatic_axis[1]==600,"original600 automatic vehicles per axis");
        check(manual_axis[0]==(PRESSURE?23:0) && manual_axis[1]==(PRESSURE?23:0),"pressure must inject exactly23 manual vehicles per axis");
        check(arrivals_axis[0]==600+(PRESSURE?23:0) && arrivals_axis[1]==600+(PRESSURE?23:0),"all automatic and manual vehicles counted");
        mean_queue_ew=real'(queue_area_ew)/real'(observation_cycles);
        mean_queue_ns=real'(queue_area_ns)/real'(observation_cycles);
        mean_queue_total=mean_queue_ew+mean_queue_ns;
        empty_green_seconds=real'(empty_green_cycles)/real'(HZ);
        empty_green_ratio=real'(empty_green_cycles)/real'(green_cycles);
        check(steady_cycles>=5,"fewer than five complete ordinary cycles in the steady observation window");
        check(sudden_drops==0,"sudden countdown drops were observed");
        if(MODE==2)check(nn_first_sample==128 && nn_first_second==128 && nn_publications>0 &&
          steady_proposal_applies>0 && steady_budget_changes>0,"steady AI did not use the actual 128-sample NN and real MPC");
        $fwrite(summary_fd,"{\n  \"experiment\":\"%s\",\n",case_name);
        $fwrite(summary_fd,"  \"mode\":\"%s\",\"switches_hex\":\"%03h\",\"compiled_ai\":%0d,\"clock_hz\":%0d,\"warmup_seconds\":%0d,\"observation_seconds\":%0d,\"complete_steady_cycles\":%0d,\n",mode_name,SWITCHES,(MODE==2),HZ,WARMUP,OBSERVE,steady_cycles);
        $fwrite(summary_fd,"  \"warmup_peak_ew\":%0d,\"warmup_peak_ns\":%0d,\"steady_peak_ew\":%0d,\"steady_peak_ns\":%0d,\"steady_single_axis_peak\":%0d,\"steady_class_peak\":[%0d,%0d,%0d,%0d],\n",warm_peak_ew,warm_peak_ns,peak_ew,peak_ns,(peak_ew>peak_ns)?peak_ew:peak_ns,peak_class[0],peak_class[1],peak_class[2],peak_class[3]);
        $fwrite(summary_fd,"  \"sudden_drop_count\":%0d,\"rejected\":%0d,\"green_min\":%0d,\"green_max\":%0d,\"steady_green_min\":%0d,\"steady_green_max\":%0d,\n",sudden_drops,dut.g_vga_statistics.u_vga_stats.overflow_count,green_min,green_max,steady_green_min,steady_green_max);
        $fwrite(summary_fd,"  \"nn_first_sample\":%0d,\"nn_first_second\":%0d,\"nn_latency_cycles\":%0d,\"nn_publications\":%0d,\"proposal_publications\":%0d,\"proposal_applies\":%0d,\"budget_changes\":%0d,\"steady_proposal_applies\":%0d,\"steady_budget_changes\":%0d,\n",nn_first_sample,nn_first_second,nn_latency,nn_publications,proposal_publications,proposal_applies,budget_changes,steady_proposal_applies,steady_budget_changes);
        $fwrite(summary_fd,"  \"time_weighted_mean_queue_ew\":%.9f,\"time_weighted_mean_queue_ns\":%.9f,\"time_weighted_mean_queue_total\":%.9f,\"queue_area_ew_cycles\":%0d,\"queue_area_ns_cycles\":%0d,\"observation_cycles\":%0d,\n",mean_queue_ew,mean_queue_ns,mean_queue_total,queue_area_ew,queue_area_ns,observation_cycles);
        $fwrite(summary_fd,"  \"steady_straight_green_range\":[%0d,%0d],\"steady_left_green_range\":[%0d,%0d],\"empty_green_seconds\":%.9f,\"empty_green_ratio\":%.9f,\"empty_green_cycles\":%0d,\"green_cycles\":%0d,\n",steady_straight_min,steady_straight_max,steady_left_min,steady_left_max,empty_green_seconds,empty_green_ratio,empty_green_cycles,green_cycles);
        $fwrite(summary_fd,"  \"automatic_axis\":[%0d,%0d],\"manual_axis\":[%0d,%0d],\"manual_pulses\":%0d,\"zero_countdown_count\":%0d,\n",automatic_axis[0],automatic_axis[1],manual_axis[0],manual_axis[1],manual_pulses,zero_countdown_count);
        $fwrite(summary_fd,"  \"arrivals_axis\":[%0d,%0d],\"departures_movement\":[%0d,%0d,%0d,%0d],\"end_queues\":[%0d,%0d,%0d,%0d],\"checks\":%0d,\"passed\":true\n}\n",arrivals_axis[0],arrivals_axis[1],departures[0],departures[1],departures[2],departures[3],q_now[0],q_now[1],q_now[2],q_now[3],checks);
        $fclose(trace_fd);$fclose(summary_fd);done=1;
        $display("STEADY_MODE_PASS case=%s mode=%s mean_total=%.9f empty_seconds=%.9f empty_ratio=%.9f straight=%0d..%0d left=%0d..%0d warmup=%0d observe=%0d cycles=%0d peak=%0d/%0d single_axis=%0d drop=%0d reject=%0d green=%0d..%0d NNsample=%0d latency=%0d checks=%0d",
          case_name,mode_name,mean_queue_total,empty_green_seconds,empty_green_ratio,steady_straight_min,steady_straight_max,steady_left_min,steady_left_max,WARMUP,OBSERVE,steady_cycles,peak_ew,peak_ns,(peak_ew>peak_ns)?peak_ew:peak_ns,sudden_drops,
          dut.g_vga_statistics.u_vga_stats.overflow_count,steady_green_min,steady_green_max,nn_first_sample,nn_latency,checks);
      end
    end
  end
endmodule

module vga_mpc_steady_tb;
  reg clk=0;always #10 clk=~clk;
  reg [3:0] key=14;
  wire fixed_done,logic_done,ai_done;
  reg completed=0;
  vga_mpc_steady_mode #(.MODE(0)) fixed_mode(clk,key,fixed_done,1'b0);
  vga_mpc_steady_mode #(.MODE(1)) logic_mode(clk,key,logic_done,1'b0);
  vga_mpc_steady_mode #(.MODE(2)) ai_mode(clk,key,ai_done,1'b0);
  initial begin repeat(6)@(negedge clk);key=15;end
  initial begin wait(fixed_done && logic_done && ai_done);completed=1;
    $display("STEADY_MEAN_GRADIENT fixed=%.9f logic=%.9f ai=%.9f",fixed_mode.mean_queue_total,logic_mode.mean_queue_total,ai_mode.mean_queue_total);
    if(!(fixed_mode.mean_queue_total>logic_mode.mean_queue_total && logic_mode.mean_queue_total>ai_mode.mean_queue_total))
      $fatal(1,"steady mean total queue does not satisfy fixed>logic>AI");
    $display("VGA_MPC_STEADY_PASS three_modes=3 warmup_seconds=300 observation_seconds=900");$finish;end
  initial begin #50000000;$fatal(1,"steady comparison watchdog");end
endmodule
`default_nettype wire
