`timescale 1ns/1fs
`default_nettype none
// Actual AI-enabled backend + actual frontend. Only scan coordinates are
// accelerated; backend state, timebase enables and both CDC payloads are real.
// The system period is scaled to keep CLK_HZ=2000 and 60 fast physics frames
// per logical second. Dedicated video/CDC benches retain physical 101/50MHz.
// No raster dump is allowed until real MA8/128-sample NN and budget adoption
// have already been observed on the business trace in one reset epoch.
module traffic_vga_1400p_joint_tb #(parameter integer FAST_DEMO=0);
  reg sys_clk=0,pixel_clk=0,video_reset=1;
  localparam integer SIM_CLK_HZ=(FAST_DEMO?4000:2000),FAST_FRAME_CYCLES=1136,VBLANK_WAIT_CYCLES=180;
  localparam realtime PIXEL_HALF_NS=4.950495;
  localparam realtime SYS_HALF_NS=FAST_FRAME_CYCLES*(2.0*PIXEL_HALF_NS)*60.0/(2.0*SIM_CLK_HZ);
  always #(SYS_HALF_NS) sys_clk=~sys_clk;
  always #(PIXEL_HALF_NS) pixel_clk=~pixel_clk;
  reg [3:0] KEY=14;reg [9:0] SW=(FAST_DEMO?3:0);
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] live_status;wire [63:0] live_ext;
  wire [23:0] dac_rgb;wire dac_blank_n,hsync,vsync_n;
  // 267 pixels *9.900990ns =2643.564330ns per fast frame.
  // 2000 system cycles *79.3069299ns =60 fast frames/logical second.
  // 48 VBLANK pixels cover the two system synchronizers + source capture and
  // two pixel ack stages at every asynchronous phase. Physics is still216 clocks.
  localparam integer KEY_STABLE_CLOCKS=(35*SIM_CLK_HZ+999)/1000;
  traffic_smart #(.CLK_HZ(SIM_CLK_HZ),.ENABLE_AI(1),.VGA_MODE(1)) backend(
    .CLOCK_50(sys_clk),.KEY(KEY),.SW(SW),.LEDR(LEDR),
    .HEX0(HEX0),.HEX1(HEX1),.HEX2(HEX2),.HEX3(HEX3),.HEX4(HEX4),.HEX5(HEX5),
    .video_status(live_status),.video_ext(live_ext));
  vga_frontend_1400p fe(.sys_clk(sys_clk),.pixel_clk(pixel_clk),.video_reset(video_reset),
    .live_status(live_status),.live_ext(live_ext),.dac_rgb(dac_rgb),
    .dac_blank_n(dac_blank_n),.hsync(hsync),.vsync_n(vsync_n));
  reg [10:0] tx=1399,ty=1049;
  reg pause_request=0,pause_ack=0,render_only=0,completed=0;
  reg one_ew_mode=0,one_ew_mismatch_seen=0;
  integer checks=0,frames=0,captures=0,backend_seconds=0,manual_commands=0;
  integer trace,events,fd,i,j,ix,iy,guard;
  reg first_green_checked=0,yellow_seen=0,allred_after_green=0,left_seen=0,ns_seen=0;
  reg [3:0] backend_queue_seen=0,frontend_class_seen=0;
  reg [5:0] night_steps_seen=0;reg night_wrap_seen=0,night_clean=0;
  reg [2:0] previous_night_step=0;
  integer maximum_night_entities=0;
  integer left_pair_checks[0:1],left_arc_frames[0:1],left_min_distance2[0:1];
  integer backend_tokens[0:3],held_tokens[0:3],seen_tokens[0:3],crossed[0:3],baseline[0:3];
  integer crossing_this_frame[0:3];
  reg ledger_valid=0,ledger_epoch=0;
  integer ai_trace,sys_cycles=0,stats_samples=0,ma8_first_sample=-1,nn_first_sample=-1;
  integer nn_first_second=-1,nn_start_cycle=-1,nn_publications=0,nn_latency_cycles=0;
  integer ma8_budget_changes=0,nn_budget_changes=0,mpc_publications=0;
  integer fixed_entries=0,logic_entries=0,ai_entries=0,timing_samples=0;
  integer frames_at_last_second=0,min_frames_per_second=1000,max_frames_per_second=0;
  reg ma8_seen=0,nn_seen=0,logic_seen=0,evidence_allowed=0;

  reg [3:0] seen_depart=0;
  reg previous_active[0:71];integer previous_d[0:71],prior_frame_d[0:71];
  reg [132:0] packet;
  reg [3:0] fr,fy,fg,fprio;
  reg [1:0] fp,fplan,fservice,fpped;
  reg [2:0] fphase,fstage;
  reg [5:0] fcount;
  reg [7:0] fqew,fqns,ffew,ffns;reg fadapt;
  reg [63:0] frame_ext;
  function integer movement(input integer id);
    integer lane;
    begin lane=id/6;if(lane<6)movement=(lane==0||lane==3)?1:0;
      else movement=(lane==6||lane==9)?3:2;end
  endfunction
  function integer active_cars;
    integer n;
    begin active_cars=0;for(n=0;n<72;n++)if(fe.u_scene.car_active[n])active_cars++;end
  endfunction
  function integer active_peds;
    integer n;
    begin active_peds=0;for(n=0;n<32;n++)if(fe.u_scene.ped_state[n]!=0)active_peds++;end
  endfunction
  // Test-side arithmetic reference, independent of all DUT guard functions.
  function integer guarded_budget(input integer cur,spent,raw,active_q,is_left);
    integer target,minimum,maximum,min_b,lock_s;
    begin
      min_b=is_left?5:15;lock_s=is_left?3:6;
      target=raw;minimum=(spent+lock_s>min_b)?spent+lock_s:min_b;if(minimum>45)minimum=45;
      maximum=(active_q==0)?cur:45;
      if(target<min_b)target=min_b;if(target>45)target=45;
      if(target<minimum)target=minimum;if(target>maximum)target=maximum;
      if(target<cur-4)target=cur-4;if(target>cur+4)target=cur+4;
      if(target<minimum)target=minimum;if(target<min_b)target=min_b;if(target>45)target=45;
      guarded_budget=(cur-spent<=lock_s)?cur:target;
    end
  endfunction
  task check(input bit ok,input string message);
    begin checks++;if(!ok)begin
      $display("JOINT_FAIL frame=%0d backend_second=%0d snapshot=%034h: %s",frames,backend_seconds,fe.frame_snapshot,message);
      $fatal(1,"joint backend/frontend assertion");
    end end
  endtask
  // Capture the exact pre-edge bus that the real source handshake samples.
  // Token totals are observation metadata; they never drive the design.
  always @(posedge sys_clk)begin : source_observer
    reg [132:0] source_bus;
    reg taking,old_rst,old_tick;
    reg [3:0] old_dep;
    reg [2:0] old_stage;
    integer source_counts[0:3];
    source_bus={live_ext,live_status};taking=(fe.request_sync[1]!=fe.ack);
    old_rst=backend.rst;old_tick=backend.sec_tick;old_dep=backend.depart_toggle;old_stage=backend.stage;
    for(integer n=0;n<4;n++)source_counts[n]=backend_tokens[n];
    #0.001;
    if(taking)begin
      check(fe.held_snapshot===source_bus,"133-bit source capture differs from actual complete backend bus");
      for(integer n=0;n<4;n++)held_tokens[n]=source_counts[n];
      captures++;
    end
    if(old_rst)begin
      backend_seconds=0;for(integer n=0;n<4;n++)backend_tokens[n]=0;
    end else begin
      if(old_tick)backend_seconds++;
      if(backend.arrival_pulse)manual_commands++;
      for(integer n=0;n<4;n++)if(backend.depart_toggle[n]!=old_dep[n] && old_stage!=3)begin
        backend_tokens[n]++;
        $fwrite(events,"backend,%0t,%0d,%0d,%0d,%0d,%0d\n",$time,backend_seconds,n,backend_tokens[n],backend.phase_id,backend.stage);
      end
      check(backend.queue_ew=={2'd0,backend.q_ew_str}+{2'd0,backend.q_ew_lft} &&
            backend.queue_ns=={2'd0,backend.q_ns_str}+{2'd0,backend.q_ns_lft},"actual backend aggregate count");
      if(backend.q_ew_str>0)backend_queue_seen[0]=1;
      if(backend.q_ew_lft>0)backend_queue_seen[1]=1;
      if(backend.q_ns_str>0)backend_queue_seen[2]=1;
      if(backend.q_ns_lft>0)backend_queue_seen[3]=1;
    end
  end
  // Observe all three runtime layers and actual sequential budget changes.
  // These counters are passive metadata; they never drive DUT enables/state.
  always @(posedge sys_clk)begin : ai_observer
    reg rst_before,tick_before,stats_before,busy_before,runtime_before,adapt_before;
    reg use_budget_before,apply_before,normal_unrequested_before;
    reg [2:0] stage_before,phase_before;
    reg [1:0] level_before,source_before,use_phase_before;
    reg [5:0] budget_before,use_value_before;
    reg ready_before;
    integer frame_delta,expected_budget,elapsed_before,countdown_before,active_q_before;
    rst_before=backend.rst;tick_before=backend.sec_tick;stats_before=backend.stats_valid;
    busy_before=backend.predictor_busy;runtime_before=backend.ai_runtime_en;
    adapt_before=backend.sw_sync[9];stage_before=backend.stage;phase_before=backend.phase_id;
    level_before=backend.service_level;source_before=backend.control_forecast_source;
    ready_before=backend.prediction_ready;budget_before=backend.u_core.green_budget;
    use_budget_before=backend.u_core.use_adaptive_budget;
    use_phase_before=backend.u_core.use_budget_phase;use_value_before=backend.u_core.use_budget_value;
    apply_before=backend.u_core.vga_apply_mpc_now;
    elapsed_before=backend.elapsed;countdown_before=backend.countdown;
    case(phase_before[1:0])
      0:active_q_before=backend.q_ew_str;1:active_q_before=backend.q_ew_lft;
      2:active_q_before=backend.q_ns_str;default:active_q_before=backend.q_ns_lft;
    endcase
    expected_budget=guarded_budget(budget_before,elapsed_before,use_value_before,active_q_before,phase_before[0]);
    normal_unrequested_before=stage_before==0 && phase_before<4 && level_before==0 &&
      backend.pending_priority==0 && backend.priority_req==0 && backend.pending_ped==0 && backend.ped_req==0;
    #0.002;
    if(rst_before)begin
      sys_cycles=0;stats_samples=0;ma8_first_sample=-1;nn_first_sample=-1;
      nn_first_second=-1;nn_start_cycle=-1;nn_publications=0;nn_latency_cycles=0;
      ma8_budget_changes=0;nn_budget_changes=0;mpc_publications=0;
      fixed_entries=0;logic_entries=0;ai_entries=0;timing_samples=0;
      frames_at_last_second=0;min_frames_per_second=1000;max_frames_per_second=0;
      ma8_seen=0;nn_seen=0;logic_seen=0;
    end else begin
      sys_cycles++;
      if(stats_before)stats_samples++;
      check(live_ext[63:57]==0 && live_ext[56]===backend.fast_2x,"new interface reserved high eight bits");
      check(live_ext[54]===(backend.ai_runtime_en && backend.sw_sync[9]),"runtime AI active bit54");
      check(live_ext[55]===(backend.ai_runtime_en && backend.sw_sync[9] && backend.prediction_ready),"qualified NN-ready bit55");
      check(LEDR[9]===((backend.ai_runtime_en && backend.sw_sync[9] && backend.prediction_ready)?1'b1:backend.heartbeat),"NN-ready/heartbeat LED9 mapping");
      check(live_ext[23]==0,"three runtime layers must use one reset epoch");
      check(backend.phase_total>=1 && backend.countdown<=backend.phase_total,"real backend phase_total bound");
      check($countones(backend.veh_green)<=1 && (backend.ped_flash & ~backend.ped_green)==0,"three-layer safety lamps and pedestrian flash");
      if(backend.stage==0 && backend.phase_id<4)begin
        check(backend.phase_total==backend.u_core.green_budget,"phase_total must follow accepted budget in the same cycle");
        check(backend.countdown>0,"ordinary GREEN cannot publish zero countdown");
      end
      if(!backend.ai_runtime_en)begin
        check(!backend.core_mpc_budget_valid && !backend.core_mpc_budget_available,"runtime-off planner qualification leaked to core");
        check(!backend.g_mpc.u_planner.start,"runtime-off planner was started");
      end
      if(stats_samples<128)check(!backend.prediction_ready,"NN became ready before128 real published samples");
      if(backend.control_prediction_ready && backend.control_forecast_source==2)begin
        check(stats_samples>=8 && stats_samples<128 && !backend.prediction_ready,"MA8 qualification must precede actual NN");
        if(!ma8_seen)begin
          ma8_seen=1;ma8_first_sample=stats_samples;
          check(ma8_first_sample==8,"MA8 did not qualify on actual eighth sample");
          $display("JOINT_REAL_MA8_PASS samples=%0d backend_second=%0d",stats_samples,backend_seconds);
        end
      end
      if(!busy_before && backend.predictor_busy)begin
        check(stats_samples>=128,"NN inference started before its128-sample history");nn_start_cycle=sys_cycles;
      end
      if(backend.prediction_valid && backend.prediction_ready)begin
        nn_publications++;nn_latency_cycles=sys_cycles-nn_start_cycle;
        check(nn_start_cycle>=0 && nn_latency_cycles==1054 && nn_latency_cycles<(SIM_CLK_HZ/(backend.fast_2x?2:1)),"real NN inference must take1054 clocks and finish before next second");
        if(!nn_seen)begin
          nn_seen=1;nn_first_sample=stats_samples;nn_first_second=backend_seconds;
          check(nn_first_sample==128 && nn_first_second>=128,"first NN qualification did not follow real128s history");
          $display("JOINT_REAL_NN_PASS samples=%0d backend_second=%0d inference_clocks=%0d",stats_samples,backend_seconds,nn_latency_cycles);
        end
      end
      if(backend.mpc_budget_valid)mpc_publications++;
      if(stage_before==0 && backend.stage==0 && phase_before==backend.phase_id && phase_before<4 && level_before==0 && backend.service_level==0)begin
        if(apply_before)begin
          check(runtime_before && adapt_before && use_budget_before && use_phase_before==phase_before[1:0],"actual MPC application lacks runtime-qualified matching planner result");
          check(backend.u_core.green_budget==expected_budget,"actual planner adoption differs from independent four-guard reference");
          if(budget_before!=backend.u_core.green_budget)begin
            if(source_before==2 && !ready_before)ma8_budget_changes++;
            if(source_before==0 && ready_before)nn_budget_changes++;
            $display("JOINT_REAL_MPC_ADOPT second=%0d phase=%0d elapsed=%0d old=%0d new=%0d raw=%0d own_q=%0d source=%0d NNready=%0d",backend_seconds,backend.phase_id,backend.elapsed,budget_before,backend.u_core.green_budget,use_value_before,active_q_before,source_before,ready_before);
          end
        end else check(backend.u_core.green_budget==budget_before,"cached accepting level cannot repeat a budget step");
        if(normal_unrequested_before)begin
          if(countdown_before<=(phase_before[0]?3:6))check(backend.u_core.green_budget==budget_before,"MPC rewrote normal green during the phase-specific final lock");
          check(backend.countdown+5>=countdown_before,"normal green countdown dropped more than four budget seconds plus one true second");
          check(backend.countdown>0,"normal GREEN countdown abruptly became zero");
        end
      end
      if(backend.stage==0 && backend.phase_id<4 && backend.service_level==0 && (stage_before!=0 || phase_before!=backend.phase_id))begin
        if(!backend.sw_sync[9])begin
          fixed_entries++;expected_budget=backend.phase_id[0]?15:20;
          check(backend.u_core.green_budget==expected_budget,"fixed peak phase differs from selected fixed table");
        end else if(!backend.ai_runtime_en)begin
          logic_entries++;
          if(backend.phase_id==2 && backend.arr_rate_ns==2)begin
            check(backend.u_core.green_budget==17,"controlled mid-flow logic phase did not use its17s floor");logic_seen=1;
          end
        end else ai_entries++;
      end
      if(tick_before && !render_only)begin
        if(backend_seconds>=2 && backend.sw_sync[1:0]==(FAST_DEMO?3:0))begin
          frame_delta=frames-frames_at_last_second;
          check(frame_delta>=(FAST_DEMO?29:59) && frame_delta<=(FAST_DEMO?31:61),"simulation scale must preserve60 physical frames/real second: 60 normal or30 fast frames/logical second");
          if(frame_delta<min_frames_per_second)min_frames_per_second=frame_delta;
          if(frame_delta>max_frames_per_second)max_frames_per_second=frame_delta;
          timing_samples++;
        end
        frames_at_last_second=frames;
      end
      if(tick_before)$fwrite(ai_trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",backend_seconds,stats_samples,backend.sw_sync[9],backend.ai_runtime_en,live_ext[54],live_ext[55],backend.prediction_ready,backend.predictor_busy,backend.control_forecast_source,backend.control_prediction_ready,backend.control_valid_samples,backend.mpc_budget_valid,backend.core_mpc_budget_available,backend.mpc_budget,backend.mpc_budget_phase,backend.phase_id,backend.stage,backend.elapsed,backend.countdown,backend.phase_total,ma8_budget_changes,nn_budget_changes);
    end
  end
  // Every pixel-domain update must be exactly the real held source bus, or
  // retain the previous whole frame while its ack is pending.
  always @(posedge pixel_clk)begin : frame_observer
    reg [132:0] before_frame,before_held;
    reg take_frame,reset_before;
    before_frame=fe.frame_snapshot;before_held=fe.held_snapshot;
    take_frame=(fe.ack_sync[1]==fe.request);reset_before=video_reset;
    #0.001;
    if(reset_before)check(fe.frame_snapshot===133'd0,"video reset frame state");
    else if(take_frame)check(fe.frame_snapshot===before_held,"133-bit destination snapshot torn/stale");
    else check(fe.frame_snapshot===before_frame,"frame changed without its complete ack");
  end
  // Independent grant trace records both sides of the actual stop-line update.
  always @(posedge pixel_clk)begin : grant_observer
    integer object_id,old_d,old_credit,m;
    reg grant;
    object_id=0;old_d=0;old_credit=0;m=0;grant=0;
    if(!video_reset && ty==1051 && tx>=16 && tx<592 && tx[2:0]==3'd7)begin
      object_id=fe.u_scene.u_idx_r;m=movement(object_id);
      old_d=$signed(fe.u_scene.cur_d_r);old_credit=fe.u_scene.dep_credit[m];
      grant=fe.u_scene.cur_act_r && fe.u_scene.u_release_now;
    end
    #0.001;
    if(grant)begin
      $display("JOINT_REAL_GRANT frame=%0d second=%0d id=%0d movement=%0d old_d=%0d new_d=%0d credit_before=%0d credit_after=%0d actual_cross=%0d",frames,backend_seconds,object_id,m,old_d,$signed(fe.u_scene.car_d[object_id]),old_credit,fe.u_scene.dep_credit[m],old_d<=0 && $signed(fe.u_scene.car_d[object_id])>0);
      $fwrite(events,"grant,%0t,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",$time,backend_seconds,m,object_id,old_d,$signed(fe.u_scene.car_d[object_id]),old_credit,fe.u_scene.dep_credit[m]);
    end
  end
  task decode_packet;
    begin
      packet=fe.frame_snapshot;frame_ext=packet[132:69];
      {fr,fy,fg,fp,fphase,fstage,fcount,fplan,fservice,fprio,fpped,fqew,fqns,ffew,ffns,fadapt}=packet[68:0];
      check(frame_ext[63:57]==0 && frame_ext[5:0]>=1 && fcount<=frame_ext[5:0],"real frame phase_total/reserved fields");
      check(!frame_ext[55] || frame_ext[54],"captured NN-ready cannot exist outside active AI layer");
      if(!fadapt)check(!frame_ext[54] && !frame_ext[55],"fixed frame carries AI-layer flags");
      check(fqew=={2'd0,frame_ext[29:24]}+{2'd0,frame_ext[35:30]} &&
            fqns=={2'd0,frame_ext[41:36]}+{2'd0,frame_ext[47:42]},"four-class frame aggregates remain exact");
      if(!ledger_valid || frame_ext[23]!=ledger_epoch)begin
        ledger_valid=1;ledger_epoch=frame_ext[23];seen_depart=frame_ext[53:50];
        for(integer n=0;n<4;n++)begin seen_tokens[n]=0;crossed[n]=0;baseline[n]=held_tokens[n];end
        for(integer n=0;n<72;n++)begin previous_active[n]=0;previous_d[n]=0;end
      end else if(!render_only)begin
        if(fstage==3)begin
          for(integer n=0;n<4;n++)check(seen_tokens[n]==crossed[n],"entering night discarded an unmatched actual daytime departure");
          for(integer n=0;n<4;n++)begin baseline[n]=held_tokens[n];seen_tokens[n]=0;crossed[n]=0;end
        end else begin
          for(integer n=0;n<4;n++)begin
            if(frame_ext[50+n]!=seen_depart[n])seen_tokens[n]++;
            check(held_tokens[n]-baseline[n]==seen_tokens[n],"real source departure events aliased before scene consumption");
          end
        end
        seen_depart=frame_ext[53:50];
      end
      for(integer n=0;n<4;n++)crossing_this_frame[n]=0;
    end
  endtask
  // Passive geometry observation from the actual scene projection cache.
  // Check every lane0-vs3 / lane6-vs9 slot pair in the full car_in_box
  // window, including asynchronously spaced real backend departure tokens.
  task check_opposing_left_geometry;
    integer axis,a,b,dx,dy,distance2;
    reg simultaneous_arc;
    begin
      for(integer axis=0;axis<2;axis++)begin
        simultaneous_arc=0;
        for(integer sa=0;sa<6;sa++)begin
          a=axis*36+sa;
          for(integer sb=0;sb<6;sb++)begin
            b=axis*36+18+sb;
            if(fe.u_scene.car_active[a] && fe.u_scene.car_active[b] &&
               fe.u_scene.car_in_box[a] && fe.u_scene.car_in_box[b])begin
              dx=$signed(fe.u_scene.car_sx[a])-$signed(fe.u_scene.car_sx[b]);
              dy=$signed(fe.u_scene.car_sy[a])-$signed(fe.u_scene.car_sy[b]);
              distance2=dx*dx+dy*dy;
              left_pair_checks[axis]++;
              if(distance2<left_min_distance2[axis])left_min_distance2[axis]=distance2;
              check(distance2>=2500,"actual opposing left-turn centers are less than50 pixels apart");
              if($signed(fe.u_scene.car_d[a])>85 && $signed(fe.u_scene.car_d[a])<=336 &&
                 $signed(fe.u_scene.car_d[b])>85 && $signed(fe.u_scene.car_d[b])<=336)
                simultaneous_arc=1;
            end
          end
        end
        if(simultaneous_arc)left_arc_frames[axis]++;
      end
    end
  endtask
  task check_physics;
    integer m,population,expected_credit;
    begin
      check(fe.frame_snapshot===packet,"frame changed in active physics scan without VBLANK");
      check_opposing_left_geometry();
      check(fe.u_scene.bar_fill_w>=0 && fe.u_scene.bar_fill_w<=1000,"three-layer frame progress bar is out of range");
      if(fstage==0 && fcount==frame_ext[5:0])check(fe.u_scene.bar_fill_w==1000,"three-layer full phase must show100 percent bar");
      for(integer n=0;n<72;n++)begin
        m=movement(n);prior_frame_d[n]=previous_d[n];
        if(fe.u_scene.car_active[n])frontend_class_seen[m]=1;
        if(previous_active[n] && previous_d[n]<=0 && fe.u_scene.car_active[n] && $signed(fe.u_scene.car_d[n])>0)begin
          crossing_this_frame[m]++;crossed[m]++;
          check(fg[m] && fstage!=3,"real car crossed its stop line without the frame's green");
          $fwrite(events,"crossing,%0t,%0d,%0d,%0d,%0d,%0d\n",$time,backend_seconds,m,crossed[m],n,$signed(fe.u_scene.car_d[n]));
        end
        previous_active[n]=fe.u_scene.car_active[n];previous_d[n]=$signed(fe.u_scene.car_d[n]);
      end
      if(!render_only && fstage!=3)for(integer n=0;n<4;n++)begin
        expected_credit=seen_tokens[n]-crossed[n];
        if((expected_credit!=fe.u_scene.dep_credit[n] || crossed[n]>seen_tokens[n]) && (!one_ew_mode || !one_ew_mismatch_seen))begin
          $display("JOINT_CREDIT_MISMATCH frame=%0d second=%0d mvt=%0d seen_backend=%0d true_crossings=%0d expected_credit=%0d actual_credit=%0d packet_phase=%0d stage=%0d green=%b dep=%b",frames,backend_seconds,n,seen_tokens[n],crossed[n],expected_credit,fe.u_scene.dep_credit[n],fphase,fstage,fg,frame_ext[53:50]);
          for(integer c=0;c<72;c++)if(movement(c)==n && fe.u_scene.car_active[c])
            $display("CREDIT_OBJECT id=%0d prior_d=%0d d=%0d xy=%0d,%0d",c,prior_frame_d[c],$signed(fe.u_scene.car_d[c]),$signed(fe.u_scene.car_sx[c]),$signed(fe.u_scene.car_sy[c]));
          if(one_ew_mode)one_ew_mismatch_seen=1;
        end
        if(!one_ew_mode)check(expected_credit==fe.u_scene.dep_credit[n] && crossed[n]<=seen_tokens[n],"departure credit was lost/consumed without an actual stopline crossing");
      end
      if(fstage==0 && fphase==0 && fcount==frame_ext[5:0] && !first_green_checked)begin
        check(fg==1 && fp==1,"initial EW straight and real ped0 must run together");
        check(fe.u_scene.bar_fill_w==1000,"first real phase second must show a 100 percent bar");
        first_green_checked=1;
        $display("JOINT_INITIAL_PASS count=%0d total=%0d bar=%0d",fcount,frame_ext[5:0],fe.u_scene.bar_fill_w);
      end
      if(first_green_checked && fstage==1)yellow_seen=1;
      if(yellow_seen && fstage==2)allred_after_green=1;
      if(fstage==0 && fphase==1)left_seen=1;
      if(fstage==0 && fphase==2)ns_seen=1;
      if(fstage==3)begin
        population=active_cars()+active_peds()+fe.u_scene.night_active;
        if(active_cars()+active_peds()==0)night_clean=1;
        if(night_clean)begin
          if(population>maximum_night_entities)maximum_night_entities=population;
          check(population<=1,"night lone-actor loop has multiple active entities");
          if(fe.u_scene.night_active)night_steps_seen[fe.u_scene.night_step]=1;
          if(previous_night_step==5 && fe.u_scene.night_step==0)night_wrap_seen=1;
        end
        previous_night_step=fe.u_scene.night_step;
        check(fe.u_scene.manual_pending==0,"night real KEY3 toggle left a daytime manual pending object");
      end
      $fwrite(trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%034h\n",frames,backend_seconds,fphase,fstage,fcount,frame_ext[5:0],fqew,fqns,active_cars(),active_peds(),seen_tokens[0],crossed[0],fe.u_scene.dep_credit[0],seen_tokens[1],crossed[1],fe.u_scene.dep_credit[1],fe.u_scene.night_step,fe.u_scene.night_active,packet);
    end
  endtask
  task fast_frame;
    begin
      @(negedge pixel_clk);tx=0;ty=1050;
      @(negedge pixel_clk);tx=1399;ty=1049;
      repeat(VBLANK_WAIT_CYCLES)@(negedge pixel_clk);
      check(fe.ack_sync[1]==fe.request,"real VBLANK request did not complete");
      decode_packet();
      for(integer px=0;px<=592;px++)begin @(negedge pixel_clk);tx=px;ty=1051;end
      for(integer px=0;px<=291;px++)begin @(negedge pixel_clk);tx=px;ty=1052;end
      for(integer px=0;px<=67;px++)begin @(negedge pixel_clk);tx=px;ty=1053;end
      @(posedge pixel_clk);#0.001;check_physics();frames++;
      @(negedge pixel_clk);tx=1399;ty=1049;
    end
  endtask
  initial begin : coordinate_driver
    force fe.pixel_x=tx;force fe.pixel_y=ty;
    wait(!video_reset);
    forever begin
      if(pause_request)begin pause_ack=1;wait(!pause_request);pause_ack=0;end
      fast_frame();
    end
  end
  task sys_clocks(input integer n);begin repeat(n)@(negedge sys_clk);end endtask
  task manual_car(input integer direction);
    integer target_frame;
    begin
      @(negedge sys_clk);SW[2]=direction;sys_clocks(4);KEY[3]=0;sys_clocks(KEY_STABLE_CLOCKS);KEY[3]=1;sys_clocks(KEY_STABLE_CLOCKS);
      target_frame=frames+2;while(frames<target_frame)@(negedge pixel_clk);
    end
  endtask
  task dump_frame(input string path);
    reg [132:0] captured;
    integer image;
    begin
      check(evidence_allowed && nn_seen && nn_first_sample==128 && nn_budget_changes>0,"raster export cannot substitute for real128s observation and NN planner adoption");
      captured=fe.frame_snapshot;image=$fopen(path,"wb");check(image!=0,"cannot open joint P6 output");
      $fwrite(image,"P6\n1400 1050\n255\n");
      for(integer ry=0;ry<1050;ry++)begin
        for(integer rx=0;rx<1406;rx++)begin
          @(negedge pixel_clk);tx=(rx<1400)?rx:1399;ty=ry;
          @(posedge pixel_clk);#0.001;
          if(rx>=6)$fwrite(image,"%c%c%c",fe.u_scene.rgb[23:16],fe.u_scene.rgb[15:8],fe.u_scene.rgb[7:0]);
        end
        check(fe.frame_snapshot===captured,"visible-only raster altered its real captured frame");
      end
      $fclose(image);$display("JOINT_P6 %s snapshot=%034h",path,captured);
    end
  endtask
  initial begin : scenario
    one_ew_mode=$test$plusargs("ONE_EW");
    trace=$fopen(one_ew_mode?"joint-one-ew-frames.csv":"joint-frames.csv","w");
    events=$fopen(one_ew_mode?"joint-one-ew-events.csv":"joint-events.csv","w");
    ai_trace=$fopen(one_ew_mode?"joint-one-ew-ai-seconds.csv":"joint-ai-seconds.csv","w");
    check(ai_trace!=0,"cannot open three-layer machine-readable trace");
    $fwrite(ai_trace,"second,samples,SW9,SW8_runtime,ext54_active,ext55_nn_ready,raw_nn_ready,nn_busy,forecast_source,forecast_ready,valid_samples,mpc_valid,core_mpc_available,mpc_budget,mpc_phase,phase,stage,elapsed,countdown,phase_total,ma8_budget_changes,nn_budget_changes\n");
    $display("JOINT_TIME_SCALE CLK_HZ=%0d sys_period_ns=%0.9f pixel_period_ns=%0.9f fastframe_pixels=%0d nominal_frames_per_second=60",SIM_CLK_HZ,2.0*SYS_HALF_NS,2.0*PIXEL_HALF_NS,FAST_FRAME_CYCLES);
    for(integer axis=0;axis<2;axis++)begin
      left_pair_checks[axis]=0;left_arc_frames[axis]=0;left_min_distance2[axis]=2147483647;
    end
    for(integer n=0;n<4;n++)begin backend_tokens[n]=0;held_tokens[n]=0;seen_tokens[n]=0;crossed[n]=0;baseline[n]=0;end
    for(integer n=0;n<72;n++)begin previous_active[n]=0;previous_d[n]=0;end
    sys_clocks(5);KEY=15;repeat(5)@(negedge pixel_clk);video_reset=0;
    wait(first_green_checked);
    if(one_ew_mode)begin
      // One real manual straight arrival, no automatic arrivals. Permit readiness
      // latency through the complete current green, then require one actual crossing.
      manual_car(0);
      while(!yellow_seen)@(negedge pixel_clk);
      $display("JOINT_ONE_EW_FINAL manual_commands=%0d real_backend_tokens=%0d captured_tokens=%0d actual_crossings=%0d credit=%0d mismatch_seen=%0d",manual_commands,backend_tokens[0],seen_tokens[0],crossed[0],fe.u_scene.dep_credit[0],one_ew_mismatch_seen);
      check(manual_commands==1 && backend_tokens[0]==1 && seen_tokens[0]==1 && crossed[0]==1 && fe.u_scene.dep_credit[0]==0 && !one_ew_mismatch_seen,"one actual EW departure token failed to produce one crossing during the entire green");
      completed=1;$display("JOINT_ONE_EW_PASS");$finish;
    end
    @(negedge sys_clk);SW[5:4]=3;SW[7:6]=2;
    repeat(3)manual_car(0);repeat(3)manual_car(1);
    while(backend_queue_seen!=15 || frontend_class_seen!=15)@(negedge pixel_clk);
    check(manual_commands>=6,"real debounced SW2-selected KEY3 commands missing");
    while(backend_seconds<10 || !ma8_seen)@(negedge sys_clk);
    check(!SW[9] && !SW[8] && fixed_entries>=1 && !live_ext[54] && !live_ext[55],"layer1 fixed and real MA8 qualification");
    @(negedge sys_clk);SW[9]=1;SW[8]=0;
    while(!logic_seen)@(negedge sys_clk);
    check(!backend.ai_runtime_en && !live_ext[54] && !live_ext[55],"layer2 is logic-only despite real model history");
    $display("JOINT_LAYER2_PASS second=%0d phase=%0d actual_budget=%0d",backend_seconds,backend.phase_id,backend.u_core.green_budget);
    @(negedge sys_clk);SW[8]=1;
    while(ma8_budget_changes==0)@(negedge sys_clk);
    check(!nn_seen,"bootstrap budget-change case must occur before first NN publication");
    while(!nn_seen)@(negedge sys_clk);
    check(ma8_first_sample==8 && nn_first_sample==128 && nn_latency_cycles==1054,"real model qualification sequence");
    // Switching runtime off preserves history. Wait for the next logic straight
    // budget, then demand a real NN-sourced planner change in this same epoch.
    @(negedge sys_clk);SW[8]=0;
    while(backend.ai_runtime_en)@(negedge sys_clk);
    while(!(backend.stage==0 && backend.service_level==0 && !backend.phase_id[0] && backend.elapsed==0 && backend.u_core.green_budget>15))@(negedge sys_clk);
    sys_clocks(10);
    check(!backend.core_mpc_budget_available,"logic re-entry retained a qualified AI budget");
    @(negedge sys_clk);SW[8]=1;
    while(nn_budget_changes==0)@(negedge sys_clk);
    while(!(live_ext[54] && live_ext[55] && LEDR[9]))@(negedge sys_clk);
    check(timing_samples>128 && min_frames_per_second>=(FAST_DEMO?29:59) && max_frames_per_second<=(FAST_DEMO?31:61),"logical-second animation cadence not proven");
    check(yellow_seen && allred_after_green && left_seen && ns_seen,"three-layer run omitted real safety transitions/four movements");
    $display("JOINT_THREE_LAYER_BUSINESS_PASS first_MA8_sample=%0d first_NN_sample=%0d first_NN_second=%0d NN_cycles=%0d MA8_budget_changes=%0d NN_budget_changes=%0d FPS_min=%0d FPS_max=%0d epoch=%0d",ma8_first_sample,nn_first_sample,nn_first_second,nn_latency_cycles,ma8_budget_changes,nn_budget_changes,min_frames_per_second,max_frames_per_second,live_ext[23]);
    @(negedge sys_clk);SW[1:0]=2;
    while(!(night_steps_seen==63 && night_wrap_seen))@(negedge pixel_clk);
    manual_car(0);manual_car(1);
    repeat(3)begin integer target;target=frames+1;while(frames<target)@(negedge pixel_clk);end
    check(maximum_night_entities<=1 && captures>100,"full real night loop and coherent handshakes missing");
    // Business verification is complete before ALL raster exports. A visible
    // raster is a frozen, naturally captured real frame; clocks keep running.
    evidence_allowed=1;render_only=1;
    while(!(fe.u_scene.night_active && fe.u_scene.night_sx>100 && fe.u_scene.night_sx<950 && fe.u_scene.night_sy>80 && fe.u_scene.night_sy<1000))@(negedge pixel_clk);
    pause_request=1;wait(pause_ack);dump_frame("evidence/1400p/joint-night-showcase.ppm");pause_request=0;wait(!pause_ack);
    @(negedge sys_clk);SW[1:0]=1;SW[9]=1;SW[8]=1;
    while(!(fe.u_scene.stage==0 && !fe.u_scene.phase_id[0] && fe.frame_ext[54] && fe.frame_ext[55] && active_cars()>0))@(negedge pixel_clk);
    pause_request=1;wait(pause_ack);dump_frame("evidence/1400p/joint-ai-layer3.ppm");pause_request=0;wait(!pause_ack);
    @(negedge sys_clk);SW[8]=0;
    while(!(fe.u_scene.stage==0 && !fe.u_scene.phase_id[0] && fe.u_scene.ped_green!=0 && fe.u_scene.countdown==fe.u_scene.phase_total && !fe.frame_ext[54] && !fe.frame_ext[55] && active_cars()>0))@(negedge pixel_clk);
    pause_request=1;wait(pause_ack);dump_frame("evidence/1400p/joint-day-concurrent.ppm");
    for(integer axis=0;axis<2;axis++)begin
      check(left_pair_checks[axis]>0 && left_arc_frames[axis]>=20,"actual backend run omitted sustained simultaneous opposing left-turn arcs");
      $display("JOINT_LEFT_GEOMETRY_PASS axis=%0d pair_checks=%0d simultaneous_arc_frames=%0d min_distance2=%0d min_distance_px=%0.6f",axis,left_pair_checks[axis],left_arc_frames[axis],left_min_distance2[axis],$sqrt(1.0*left_min_distance2[axis]));
    end
    $fclose(trace);$fclose(events);$fclose(ai_trace);completed=1;
    $display("TRAFFIC_VGA_1400P_JOINT_PASS checks=%0d frames=%0d captures=%0d night_steps=%b max_night_entities=%0d layers=3 MA8_sample=%0d NN_sample=%0d NN_cycles=%0d actual_MA8_changes=%0d actual_NN_changes=%0d",checks,frames,captures,night_steps_seen,maximum_night_entities,ma8_first_sample,nn_first_sample,nn_latency_cycles,ma8_budget_changes,nn_budget_changes);
    $finish;
  end
  initial begin #400000000;$fatal(1,"joint watchdog frame=%0d backend_second=%0d",frames,backend_seconds);end
endmodule
`default_nettype wire
