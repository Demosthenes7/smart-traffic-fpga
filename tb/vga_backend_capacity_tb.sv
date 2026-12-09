`timescale 1ns/1ps
// Full 50MHz-domain backend; only CLK_HZ is scaled, no internal tick is forced.
module vga_backend_capacity_tb;
  localparam integer HZ=100,CASE_SECONDS=3600;
  reg CLOCK_50=0;always #10 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=14;reg [9:0] SW=0;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(0),.VGA_MODE(1)) dut(.*);
  reg monitoring=0,pressure_case=0,completed=0;
  integer case_id=0,normal_cases=0,pressure_cases=0,checks=0,total_ticks=0;
  integer plan_case=0,rate_ew_case=0,rate_ns_case=0,adaptive_case=0;
  integer case_seconds=0,case_cycles=0,last_second_cycle=0,max_green_budget=0;
  integer peaks[0:3],live_q[0:3],departures[0:3],axis_peak[0:1];
  real axis_sum[0:1];
  integer pre_q[0:3],fd,trace,k,p,r,a,m;
  reg [3:0] pre_green,pre_toggle,expected_flip,actual_flip;
  reg pre_second,pre_half;
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"CAPACITY_FAIL case=%0d plan=%0d rates=%0d/%0d adaptive=%0d second=%0d q=%0d/%0d/%0d/%0d: %s",case_id,plan_case,rate_ew_case,rate_ns_case,adaptive_case,case_seconds,live_q[0],live_q[1],live_q[2],live_q[3],label);end
  endtask
  always @(posedge CLOCK_50)begin
    pre_second=dut.sec_tick;pre_half=dut.half_tick;
    pre_green=dut.veh_green;pre_toggle=dut.depart_toggle;
    if(dut.stage==0 && !(dut.u_core.stage_n==0 && dut.u_core.phase_n==dut.phase_id))pre_green=0;
    pre_q[0]=dut.q_ew_str;pre_q[1]=dut.q_ew_lft;pre_q[2]=dut.q_ns_str;pre_q[3]=dut.q_ns_lft;
    expected_flip=0;
    for(integer j=0;j<4;j++)
      expected_flip[j]=pre_q[j]>0 && ((dut.stage==3 && pre_second) ||
          (dut.stage!=3 && pre_green[j] && (pre_second || pre_half)));
    #1;
    if(monitoring && !dut.rst)begin
      case_cycles++;
      live_q[0]=dut.q_ew_str;live_q[1]=dut.q_ew_lft;live_q[2]=dut.q_ns_str;live_q[3]=dut.q_ns_lft;
      actual_flip=dut.depart_toggle^pre_toggle;
      check(actual_flip===expected_flip,"departure event must match pre-edge green, queue and service enable");
      check(!(pre_second && pre_half),"real timebase second/half enables overlap");
      check(dut.queue_ew==live_q[0]+live_q[1] && dut.queue_ns==live_q[2]+live_q[3],"aggregate equality");
      check(video_ext[29:24]==live_q[0] && video_ext[35:30]==live_q[1] && video_ext[41:36]==live_q[2] && video_ext[47:42]==live_q[3],"four movement extension packing");
      check(video_status[32:25]==dut.queue_ew && video_status[24:17]==dut.queue_ns,"original queue status packing");
      check(video_ext[63:54]==0,"reserved extension must remain zero");
      check(video_ext[5:0]>=1 && dut.countdown<=video_ext[5:0],"phase_total must be positive and bound actual countdown");
      check(dut.manual_arrival_toggle==0 && dut.manual_lane_is_left==0,"unpressed manual key must remain inactive");
      for(integer j=0;j<4;j++)begin
        check(live_q[j]>=0 && live_q[j]<=63,"six-bit real queue bounds");
        if(live_q[j]>peaks[j])peaks[j]=live_q[j];
        if(actual_flip[j])departures[j]++;
      end
      if(dut.queue_ew>axis_peak[0])axis_peak[0]=dut.queue_ew;
      if(dut.queue_ns>axis_peak[1])axis_peak[1]=dut.queue_ns;
      axis_sum[0]=axis_sum[0]+dut.queue_ew;axis_sum[1]=axis_sum[1]+dut.queue_ns;
      if(dut.stage==0 && dut.phase_id<4 && video_ext[5:0]>max_green_budget)
        max_green_budget=video_ext[5:0];
      if(!pressure_case)begin
        check(dut.queue_ew<=36 && dut.queue_ns<=36,"ordinary-cycle axis exceeds physical36-car capacity");
        check(live_q[0]<=24 && live_q[2]<=24 && live_q[1]<=12 && live_q[3]<=12,"ordinary-cycle class exceeds physical24 straight/12 left capacity");
        check(dut.g_vga_statistics.u_vga_stats.overflow_count==0,"ordinary operation rejected a real arrival");
      end
      if(pre_second)begin
        case_seconds++;total_ticks++;
        if(last_second_cycle!=0)check(case_cycles-last_second_cycle==HZ,"actual registered sec_tick period differs from CLK_HZ");
        last_second_cycle=case_cycles;
        $fwrite(trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
          case_id,case_seconds,plan_case,rate_ew_case,rate_ns_case,adaptive_case,dut.phase_id,dut.stage,
          dut.countdown,video_ext[5:0],live_q[0],live_q[1],live_q[2],live_q[3],dut.queue_ew,dut.queue_ns,
          dut.flow_ew,dut.flow_ns,departures[0]+departures[1],departures[2]+departures[3]);
      end
    end
  end
  task run_case(input integer plan,rate_ew,rate_ns,adaptive,input bit pressure);
    integer period_ew,period_ns,expected_ew,expected_ns;
    begin
      monitoring=0;
      @(negedge CLOCK_50);KEY=14;SW=0;
      SW[1:0]=plan;SW[6:5]=rate_ew;SW[8:7]=rate_ns;SW[9]=adaptive;
      repeat(5)@(negedge CLOCK_50);KEY=15;
      while(dut.rst!==0)@(negedge CLOCK_50);
      case_id++;plan_case=plan;rate_ew_case=rate_ew;rate_ns_case=rate_ns;adaptive_case=adaptive;
      pressure_case=pressure;case_seconds=0;case_cycles=0;last_second_cycle=0;max_green_budget=0;
      axis_sum[0]=0.0;axis_sum[1]=0.0;axis_peak[0]=0;axis_peak[1]=0;
      for(integer j=0;j<4;j++)begin peaks[j]=0;departures[j]=0;live_q[j]=0;end
      monitoring=1;
      while(case_seconds<CASE_SECONDS)@(negedge CLOCK_50);
      monitoring=0;
      check(dut.pending_ped==0 && dut.pending_priority==0,"ordinary/no-command case generated a request");
      period_ew=(rate_ew==0)?0:((rate_ew==1)?6:((rate_ew==2)?3:2));
      period_ns=(rate_ns==0)?0:((rate_ns==1)?6:((rate_ns==2)?3:2));
      expected_ew=(period_ew==0)?0:CASE_SECONDS/period_ew;
      expected_ns=(period_ns==0)?0:CASE_SECONDS/period_ns;
      // Independent closed-form arrival count plus counted event toggles.
      if(!pressure)begin
        check(dut.queue_ew+departures[0]+departures[1]==expected_ew,"one-hour EW conservation with exact programmed arrival period");
        check(dut.queue_ns+departures[2]+departures[3]==expected_ns,"one-hour NS conservation with exact programmed arrival period");
        normal_cases++;
      end else begin
        check(dut.stage==3 && departures[0]+departures[1]+departures[2]+departures[3]==0,"night entered empty and must not fabricate departures");
        check(axis_peak[0]==0 && axis_peak[1]==0 && dut.queue_ew==0 && dut.queue_ns==0,"long night high-band setting must not inject automatic cars");
        check(dut.flow_ew==0 && dut.flow_ns==0 && dut.g_vga_statistics.u_vga_stats.overflow_count==0,"night flow and overflow must remain zero");
        pressure_cases++;
      end
      $fwrite(fd,"%0d,%s,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%.6f,%.6f,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
        case_id,pressure?"night_idle":"normal",plan,rate_ew,rate_ns,adaptive,case_seconds,case_cycles,
        peaks[0],peaks[1],peaks[2],peaks[3],axis_peak[0],axis_peak[1],axis_sum[0]/case_cycles,axis_sum[1]/case_cycles,
        live_q[0],live_q[1],live_q[2],live_q[3],dut.queue_ew,dut.queue_ns,max_green_budget,
        departures[0],departures[1],departures[2],departures[3],dut.g_vga_statistics.u_vga_stats.overflow_count);
      $display("CAPACITY_CASE_PASS id=%0d pressure=%0d plan=%0d rates=%0d/%0d adapt=%0d seconds=%0d axis_peak=%0d/%0d class_peak=%0d/%0d/%0d/%0d end=%0d/%0d budget_max=%0d overflow=%0d",
        case_id,pressure,plan,rate_ew,rate_ns,adaptive,case_seconds,axis_peak[0],axis_peak[1],peaks[0],peaks[1],peaks[2],peaks[3],dut.queue_ew,dut.queue_ns,max_green_budget,dut.g_vga_statistics.u_vga_stats.overflow_count);
    end
  endtask
  initial begin
    fd=$fopen("logs/vga_backend_capacity.csv","w");
    trace=$fopen("logs/vga_backend_capacity_seconds.csv","w");
    if(!fd || !trace)$fatal(1,"cannot create capacity machine-readable logs");
    $fwrite(fd,"case,kind,plan,rate_ew,rate_ns,adaptive,seconds,clock_cycles,peak_ew_str,peak_ew_lft,peak_ns_str,peak_ns_lft,peak_ew,peak_ns,mean_ew,mean_ns,end_ew_str,end_ew_lft,end_ns_str,end_ns_lft,end_ew,end_ns,max_green_budget,depart_ew_str,depart_ew_lft,depart_ns_str,depart_ns_lft,overflow\n");
    $fwrite(trace,"case,second,plan,rate_ew,rate_ns,adaptive,phase,stage,countdown,phase_total,q_ew_str,q_ew_lft,q_ns_str,q_ns_lft,queue_ew,queue_ns,flow_ew,flow_ns,depart_ew,depart_ns\n");
    for(p=0;p<2;p++)for(r=0;r<4;r++)for(a=0;a<2;a++)run_case(p,r,r,a,0);
    for(p=0;p<2;p++)begin
      run_case(p,1,3,1,0);run_case(p,3,1,1,0);
      run_case(p,0,3,1,0);run_case(p,3,0,1,0);
    end
    run_case(2,3,3,1,1);
    $fclose(fd);$fclose(trace);completed=1;
    $display("VGA_BACKEND_CAPACITY_PASS normal_cases=%0d pressure_cases=%0d logical_seconds_each=%0d total_seconds=%0d checks=%0d CLK_HZ=%0d",normal_cases,pressure_cases,CASE_SECONDS,total_ticks,checks,HZ);
    $finish;
  end
  initial begin #500000000;$fatal(1,"capacity TB watchdog case=%0d sec=%0d",case_id,case_seconds);end
endmodule
