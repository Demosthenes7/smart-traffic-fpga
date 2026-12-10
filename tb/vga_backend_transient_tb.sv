`timescale 1ns/1ps
// Transient requests are a separate observation workload, not part of the
// no-request 36/24/12 ordinary-capacity guarantee.
module vga_backend_transient_tb;
  localparam integer HZ=100,WARMUP_SECONDS=300,OBSERVE_SECONDS=600;
  reg CLOCK_50=0;always #10 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=14;reg [9:0] SW=0;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(0),.VGA_MODE(1)) dut(.*);
  reg monitoring=0,completed=0;
  integer case_id=0,request_type=0,adaptive_case=0,case_seconds=0,event_second=-1,event_phase;
  integer checks=0,post_cycles=0,first_exceed=-1,priority_events=0,ped_events=0;
  integer live_q[0:3],peak_q[0:3],peak_axis[0:1],warm_peak[0:1],departures[0:3];
  real post_sum[0:1];
  reg exceeded_axis=0,exceeded_str=0,exceeded_left=0;
  reg urgent_seen=0,general_seen=0;reg [1:0] ped_served=0;
  integer pre_q[0:3],green_started=0,stage_started=0;
  reg [3:0] pre_green,pre_toggle,expected_flip,actual_flip;
  reg [1:0] pre_pending;
  reg pre_tick,pre_half,pre_can_preempt;
  reg [1:0] pre_level;integer exit_min;
  reg [2:0] previous_stage=2,previous_phase=0;
  integer fd,trace,phases,r,a,k;
  string request_name;
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"TRANSIENT_FAIL case=%0d type=%0d adapt=%0d second=%0d: %s",case_id,request_type,adaptive_case,case_seconds,label);end
  endtask
  always @(posedge CLOCK_50)begin
    pre_green=dut.veh_green;pre_toggle=dut.depart_toggle;pre_tick=dut.sec_tick;pre_half=dut.half_tick;
    if(dut.stage==0 && !(dut.u_core.stage_n==0 && dut.u_core.phase_n==dut.phase_id))pre_green=0;
    pre_pending=dut.pending_ped;pre_level=dut.service_level;
    pre_can_preempt=(|dut.pending_priority)||(|dut.priority_req)||(|dut.pending_ped)||(|dut.ped_req);
    pre_q[0]=dut.q_ew_str;pre_q[1]=dut.q_ew_lft;pre_q[2]=dut.q_ns_str;pre_q[3]=dut.q_ns_lft;
    expected_flip=0;
    for(integer j=0;j<4;j++)expected_flip[j]=pre_green[j] && pre_q[j]>0 && (pre_tick || pre_half);
    if(monitoring && !dut.rst)begin
      if(dut.priority_pulse)priority_events++;
      if(dut.ped_pulse)ped_events++;
    end
    #1;
    if(monitoring && !dut.rst)begin
      if(pre_tick)case_seconds++;
      live_q[0]=dut.q_ew_str;live_q[1]=dut.q_ew_lft;live_q[2]=dut.q_ns_str;live_q[3]=dut.q_ns_lft;
      check(dut.queue_ew==live_q[0]+live_q[1] && dut.queue_ns==live_q[2]+live_q[3],"real queue aggregate identity");
      // Zero rejected arrivals is mandatory for the entire monitored run,
      // including warmup before event_second is set, not just the final CSV.
      check(dut.g_vga_statistics.u_vga_stats.overflow_count===16'd0,
        "single-shot priority/pedestrian transient must not reject any arrival, including warmup");
      check(video_ext[63:54]==0 && video_ext[5:0]>=1 && dut.countdown<=video_ext[5:0],"reserved bits and phase-total contract");
      check($countones(dut.veh_green)<=1 && (dut.ped_flash & ~dut.ped_green)==0,"interlocked lamp/flash outputs");
      if(dut.stage==0 && dut.phase_id<4)begin
        check(dut.veh_green==(4'b1<<dut.phase_id),"vehicle phase and actual green disagree");
        if(dut.phase_id[0])check(dut.ped_green==0,"left movement may not run with pedestrians");
        else begin
          if(dut.countdown>2)check(dut.ped_green==(dut.phase_id==0?1:2),"straight must pair with parallel pedestrians");
          else check(dut.ped_green==0 && !dut.ped_cd_valid,"last2s pedestrian clearance");
        end
      end
      actual_flip=dut.depart_toggle^pre_toggle;
      check(actual_flip===expected_flip,"departure must use pre-edge green and actual resident queue");
      for(integer j=0;j<4;j++)begin
        check(live_q[j]>=0 && live_q[j]<=63,"true counters cannot wrap");
        if(event_second>=0)begin
          if(live_q[j]>peak_q[j])peak_q[j]=live_q[j];
          if(actual_flip[j])departures[j]++;
        end
      end
      if(event_second<0)begin
        if(dut.queue_ew>warm_peak[0])warm_peak[0]=dut.queue_ew;
        if(dut.queue_ns>warm_peak[1])warm_peak[1]=dut.queue_ns;
      end else begin
        post_cycles++;
        if(dut.queue_ew>peak_axis[0])peak_axis[0]=dut.queue_ew;
        if(dut.queue_ns>peak_axis[1])peak_axis[1]=dut.queue_ns;
        post_sum[0]=post_sum[0]+dut.queue_ew;post_sum[1]=post_sum[1]+dut.queue_ns;
        if(dut.queue_ew>36 || dut.queue_ns>36)exceeded_axis=1;
        if(live_q[0]>24 || live_q[2]>24)exceeded_str=1;
        if(live_q[1]>12 || live_q[3]>12)exceeded_left=1;
        if(first_exceed<0 && (exceeded_axis || exceeded_str || exceeded_left))first_exceed=case_seconds-event_second;
        if(dut.stage==0 && dut.phase_id==0 && dut.service_level==2)urgent_seen=1;
        if(dut.stage==0 && dut.phase_id==2 && dut.service_level==1)general_seen=1;
        for(integer j=0;j<2;j++)if(pre_pending[j] && !dut.pending_ped[j])begin
          check(dut.ped_green[j] && !dut.ped_flash[j],"pending pedestrian request cleared without active non-tail parallel service");
          ped_served[j]=1;
        end
      end
      if(dut.stage!=previous_stage || dut.phase_id!=previous_phase)begin
        if(previous_stage==0 && previous_phase<4)begin
          exit_min=15;
          if(previous_phase[0] && pre_level==0)begin
            if(pre_can_preempt)exit_min=5;else if(adaptive_case)exit_min=10;
          end
          check(case_seconds-green_started>=exit_min && case_seconds-green_started<=45,"actual green violates phase/service-specific minimum or45s maximum");
        end
        if(previous_stage==1)check(case_seconds-stage_started==3,"yellow safety transition must last3s");
        if(previous_stage==2)check(case_seconds-stage_started>=1,"all-red safety clearance shorter than1s");
        if(dut.stage==0)green_started=case_seconds;
        stage_started=case_seconds;
        $fwrite(phases,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",case_id,case_seconds,event_second,dut.phase_id,dut.stage,dut.service_level,dut.countdown,dut.queue_ew,dut.queue_ns,dut.pending_priority,dut.pending_ped);
      end
      previous_stage=dut.stage;previous_phase=dut.phase_id;
      if(pre_tick)$fwrite(trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",case_id,case_seconds,event_second,request_type,adaptive_case,dut.phase_id,dut.stage,dut.service_level,dut.countdown,live_q[0],live_q[1],live_q[2],live_q[3],dut.queue_ew,dut.queue_ns,dut.g_vga_statistics.u_vga_stats.overflow_count);
    end
  end
  task press(input integer key);
    begin @(negedge CLOCK_50);KEY[key]=0;repeat(7)@(negedge CLOCK_50);KEY[key]=1;repeat(7)@(negedge CLOCK_50);end
  endtask
  task run_case(input integer kind,adaptive);
    begin
      monitoring=0;
      @(negedge CLOCK_50);KEY=14;SW=0;SW[5:4]=3;SW[7:6]=3;SW[9]=adaptive;
      repeat(5)@(negedge CLOCK_50);KEY=15;
      while(dut.rst!==0)@(negedge CLOCK_50);
      case_id++;request_type=kind;adaptive_case=adaptive;case_seconds=0;event_second=-1;
      priority_events=0;ped_events=0;warm_peak[0]=0;warm_peak[1]=0;
      previous_stage=2;previous_phase=0;green_started=0;stage_started=0;
      exceeded_axis=0;exceeded_str=0;exceeded_left=0;first_exceed=-1;
      urgent_seen=0;general_seen=0;ped_served=0;post_cycles=0;
      peak_axis[0]=0;peak_axis[1]=0;post_sum[0]=0.0;post_sum[1]=0.0;
      for(integer j=0;j<4;j++)begin peak_q[j]=0;departures[j]=0;end
      monitoring=1;
      while(case_seconds<WARMUP_SECONDS)@(negedge CLOCK_50);
      // A left slot lets both pedestrian directions queue before any service;
      // the NS general command is injected at the start of EW straight.
      while((dut.stage==0 && dut.phase_id==((kind==1)?0:3) && dut.elapsed==0)!==1'b1)@(negedge CLOCK_50);
      event_second=case_seconds;event_phase=dut.phase_id;
      case(kind)
        0:begin
          request_name="ew_urgent";SW[3]=1;SW[2]=0;repeat(4)@(negedge CLOCK_50);press(1);
        end
        1:begin
          request_name="ns_general";SW[3]=0;SW[2]=1;repeat(4)@(negedge CLOCK_50);press(1);
        end
        2:begin
          request_name="dual_ped";SW[2]=0;repeat(4)@(negedge CLOCK_50);press(2);
          SW[2]=1;repeat(4)@(negedge CLOCK_50);press(2);
          check(dut.pending_ped==3,"both real KEY2 direction requests must queue in the left phase");
        end
      endcase
      while(case_seconds<event_second+OBSERVE_SECONDS)@(negedge CLOCK_50);
      monitoring=0;
      if(kind==0)check(priority_events==1 && urgent_seen,"single EW urgent command was not actually served");
      if(kind==1)check(priority_events==1 && general_seen,"single NS general command was not actually served");
      if(kind==2)check(ped_events==2 && ped_served==3,"both pedestrian directions did not get actual service");
      check(dut.pending_priority==0 && dut.pending_ped==0,"single-shot requests did not complete within observation window");
      $fwrite(fd,"%0d,%0s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%.6f,%.6f,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
        case_id,request_name,adaptive,event_second,event_phase,OBSERVE_SECONDS,post_cycles,warm_peak[0],warm_peak[1],peak_q[0],peak_q[1],peak_q[2],peak_q[3],post_sum[0]/post_cycles,post_sum[1]/post_cycles,peak_axis[0],peak_axis[1],live_q[0],live_q[1],live_q[2],live_q[3],dut.queue_ew,dut.queue_ns,exceeded_axis,exceeded_str,exceeded_left,first_exceed,departures[0],departures[1],departures[2],departures[3],dut.g_vga_statistics.u_vga_stats.overflow_count);
      $display("TRANSIENT_CASE_PASS id=%0d request=%s adaptive=%0d event_s=%0d phase=%0d post600s axis_peak=%0d/%0d class_peak=%0d/%0d/%0d/%0d exceed_axis/str/left=%0d/%0d/%0d overflow=%0d",case_id,request_name,adaptive,event_second,event_phase,peak_axis[0],peak_axis[1],peak_q[0],peak_q[1],peak_q[2],peak_q[3],exceeded_axis,exceeded_str,exceeded_left,dut.g_vga_statistics.u_vga_stats.overflow_count);
    end
  endtask
  initial begin
    fd=$fopen("logs/vga_backend_transient.csv","w");trace=$fopen("logs/vga_backend_transient_seconds.csv","w");phases=$fopen("logs/vga_backend_transient_phases.csv","w");
    $fwrite(fd,"case,request,adaptive,event_second,event_phase,post_seconds,post_cycles,warm_peak_ew,warm_peak_ns,peak_ew_str,peak_ew_lft,peak_ns_str,peak_ns_lft,mean_ew,mean_ns,peak_ew,peak_ns,end_ew_str,end_ew_lft,end_ns_str,end_ns_lft,end_ew,end_ns,exceeds_axis36,exceeds_str24,exceeds_lft12,first_exceed_post_second,depart_ew_str,depart_ew_lft,depart_ns_str,depart_ns_lft,overflow\n");
    $fwrite(trace,"case,second,event_second,request_type,adaptive,phase,stage,service,countdown,q_ew_str,q_ew_lft,q_ns_str,q_ns_lft,queue_ew,queue_ns,overflow\n");
    $fwrite(phases,"case,second,event_second,phase,stage,service,countdown,queue_ew,queue_ns,pending_priority,pending_ped\n");
    for(a=0;a<2;a++)for(r=0;r<3;r++)run_case(r,a);
    $fclose(fd);$fclose(trace);$fclose(phases);completed=1;
    $display("VGA_BACKEND_TRANSIENT_PASS cases=%0d warmup_at_least=%0d post_seconds_each=%0d checks=%0d; capacity limits reported as observations",case_id,WARMUP_SECONDS,OBSERVE_SECONDS,checks);
    $finish;
  end
  initial begin #100000000;$fatal(1,"transient watchdog");end
endmodule
