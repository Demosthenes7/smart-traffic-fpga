`timescale 1ns/1ps
// Exhaustive physical-switch decoding plus real debounced command tests.
// The decoder sweep injects pulses only between clock edges; the separate
// KEY tests exercise synchronization, debounce and actual pending/queue state.
module vga_switch_map_tb;
  localparam integer HZ=2000;
  reg CLOCK_50=0;always #5 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=14;reg [9:0] SW=0;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(1),.VGA_MODE(1)) dut(.*);
  wire [9:0] old_led;wire [6:0] old_h0,old_h1,old_h2,old_h3,old_h4,old_h5;
  wire [68:0] old_status;wire [63:0] old_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(1),.VGA_MODE(0)) legacy(
    .CLOCK_50(CLOCK_50),.KEY(KEY),.SW(SW),.LEDR(old_led),
    .HEX0(old_h0),.HEX1(old_h1),.HEX2(old_h2),.HEX3(old_h3),.HEX4(old_h4),.HEX5(old_h5),
    .video_status(old_status),.video_ext(old_ext));
  reg completed=0,decoder_pulse=0;
  integer checks=0,physical_cases=0,real_priority_cases=0,real_direction_cases=0;
  integer mode_coverage[0:3],rate_coverage[0:15],priority_coverage[0:3];
  integer word_index,combo,ew_band,ns_band,direction,urgent,request_index,legacy_index;
  integer limit,priority_pulses=0,ped_pulses=0,manual_pulses=0,prior_mark,ped_mark,manual_mark,fd;
  reg [3:0] expected_priority,expected_old_priority;
  reg [1:0] expected_ped;
  reg [7:0] display_byte;
  function [6:0] hex7(input [3:0] value);
    begin case(value)
      0:hex7=7'h40;1:hex7=7'h79;2:hex7=7'h24;3:hex7=7'h30;
      4:hex7=7'h19;5:hex7=7'h12;6:hex7=7'h02;7:hex7=7'h78;
      8:hex7=7'h00;9:hex7=7'h10;10:hex7=7'h08;11:hex7=7'h03;
      12:hex7=7'h46;13:hex7=7'h21;14:hex7=7'h06;default:hex7=7'h0e;
    endcase end
  endfunction
  task check(input bit ok,input string message);
    begin checks++;if(!ok)$fatal(1,"SWITCH_MAP_FAIL SW=%010b t=%0t: %s",SW,$time,message);end
  endtask
  task clocks(input integer count);
    begin repeat(count)@(negedge CLOCK_50);end
  endtask
  task reset_board(input [9:0] switches);
    begin
      @(negedge CLOCK_50);KEY=14;SW=switches;clocks(5);
      KEY=15;clocks(8);
      check(!dut.rst && !legacy.rst,"KEY0 reset release must synchronize in both modes");
      check(dut.pending_priority==0 && dut.pending_ped==0 && dut.queue_ew==0 && dut.queue_ns==0,
        "reset must clear real VGA requests and queues");
    end
  endtask
  task real_priority(input integer axis,severity);
    reg [9:0] switches;
    integer expected_index,old_index;
    begin
      // Deliberately give SW4 the opposite value: new urgency is SW3, while
      // the simultaneously running legacy instance must still use SW4.
      switches=0;switches[2]=axis;switches[3]=severity;switches[4]=!severity;
      reset_board(switches);
      expected_index=2*severity+axis;old_index=2*(!severity)+axis;
      prior_mark=priority_pulses;
      @(negedge CLOCK_50);KEY[1]=0;
      limit=0;while(!dut.priority_pulse && limit<70)begin @(negedge CLOCK_50);limit++;end
      check(limit<70,"real KEY1 debounce pulse missing");
      check(dut.priority_req===(4'b1<<expected_index),"KEY1 must use SW2 direction and SW3 urgency");
      check(legacy.priority_req===(4'b1<<old_index),"legacy KEY1 must retain SW2 direction and SW4 urgency");
      clocks(60);
      check(priority_pulses==prior_mark+1,"held KEY1 must execute exactly one command");
      check(dut.pending_priority===(4'b1<<expected_index),"real VGA priority request did not reach pending state");
      check(legacy.pending_priority===(4'b1<<old_index),"real legacy priority request mapping changed");
      KEY[1]=1;clocks(60);
      check(priority_pulses==prior_mark+1,"KEY1 release must not generate an extra request");
      real_priority_cases++;
      $display("SWITCH_REAL_PRIORITY_PASS direction=%0d urgent=%0d VGA_bit=%0d legacy_bit=%0d",axis,severity,expected_index,old_index);
    end
  endtask
  task real_direction(input integer axis);
    reg [9:0] switches;
    begin
      switches=0;switches[2]=axis;switches[3]=!axis;
      reset_board(switches);ped_mark=ped_pulses;manual_mark=manual_pulses;
      @(negedge CLOCK_50);KEY[2]=0;clocks(60);KEY[2]=1;clocks(60);
      check(ped_pulses==ped_mark+1 && dut.pending_ped===(2'b1<<axis),"KEY2 must issue one SW2-directed pedestrian request");
      check(legacy.pending_ped===(2'b1<<axis),"legacy KEY2 must retain SW2 direction");
      KEY[3]=0;clocks(60);KEY[3]=1;clocks(60);
      check(manual_pulses==manual_mark+1,"held KEY3 must issue exactly one manual arrival");
      check(dut.queue_ew==(axis?0:1) && dut.queue_ns==(axis?1:0),"VGA KEY3 must use SW2 independently of SW3");
      check(legacy.u_stats.queued_ew==(axis?1:0) && legacy.u_stats.queued_ns==(axis?0:1),
        "legacy immediate internal accounting must retain SW3 independently of SW2");
      // Legacy public queues intentionally update at the next sec_tick;
      // VGA queues update on the command clock. Verify each real contract.
      limit=0;while(!legacy.stats_valid && limit<HZ+10)begin @(negedge CLOCK_50);limit++;end
      check(limit<HZ+10 && legacy.queue_ew==(axis?1:0) && legacy.queue_ns==(axis?0:1),
        "legacy next-second queue publication must retain the original SW3 direction");
      display_byte=axis?dut.queue_ns:dut.queue_ew;
      check(HEX4===hex7(display_byte[3:0]) && HEX5===hex7(display_byte[7:4]),"released KEY3 queue HEX must use the same SW2 direction");
      real_direction_cases++;
      $display("SWITCH_REAL_DIRECTION_PASS direction=%0d pedestrian=%0d manual=%0d queue_hex=%h",axis,dut.pending_ped,dut.manual_arrival_toggle,display_byte);
    end
  endtask
  always @(posedge CLOCK_50)begin
    if(!dut.rst)begin
      if(dut.priority_pulse)priority_pulses++;
      if(dut.ped_pulse)ped_pulses++;
      if(dut.arrival_pulse)manual_pulses++;
    end
  end
  initial begin
    for(integer i=0;i<4;i++)begin mode_coverage[i]=0;priority_coverage[i]=0;end
    for(integer i=0;i<16;i++)rate_coverage[i]=0;
    fd=$fopen("logs/vga_switch_map.csv","w");
    if(!fd)$fatal(1,"cannot create switch-map evidence CSV");
    $fwrite(fd,"switch_decimal,switch_bits,adapt,runtime,ai_active,ew_band,ns_band,direction,urgent,vga_priority,legacy_priority,legacy_ew,legacy_ns,legacy_manual_direction\n");
    reset_board(0);
    force dut.priority_pulse=decoder_pulse;force legacy.priority_pulse=decoder_pulse;
    force dut.ped_pulse=decoder_pulse;force legacy.ped_pulse=decoder_pulse;
    // There is no clock edge while decoder_pulse is high. The sweep checks
    // the complete combinational decoder without enqueueing 1024 commands.
    for(word_index=0;word_index<1024;word_index++)begin
      @(negedge CLOCK_50);SW=word_index[9:0];clocks(6);
      combo=word_index>>8;ew_band=(word_index>>4)&3;ns_band=(word_index>>6)&3;
      direction=(word_index>>2)&1;urgent=(word_index>>3)&1;
      request_index=2*urgent+direction;legacy_index=2*((word_index>>4)&1)+direction;
      expected_priority=4'b1<<request_index;expected_old_priority=4'b1<<legacy_index;expected_ped=2'b1<<direction;
      check(dut.sw_sync===SW && legacy.sw_sync===SW,"both switch synchronizers must settle before decode checks");
      check(dut.arr_rate_ew===ew_band[1:0] && dut.arr_rate_ns===ns_band[1:0],"VGA independent EW SW5:4 and NS SW7:6 rate fields");
      check(dut.g_vga_statistics.u_vga_stats.arr_rate_ew===ew_band[1:0] &&
        dut.g_vga_statistics.u_vga_stats.arr_rate_ns===ns_band[1:0],"real VGA queue engine rate ports must use the new fields");
      check(dut.u_core.arr_rate_ew===ew_band[1:0] && dut.u_core.arr_rate_ns===ns_band[1:0],"capacity planner must use the same independently decoded rates");
      check(video_ext[20:19]===ew_band[1:0] && video_ext[22:21]===ns_band[1:0],"frozen extension positions must publish the newly decoded rates");
      check(dut.ai_runtime_en===SW[8],"VGA runtime AI must use SW8 only");
      check(video_ext[54]===(SW[9]&&SW[8]),"ai_active must be zero for both SW9=0 fixed combinations, including runtime SW8=1");
      check(video_ext[55]===(SW[9]&&SW[8]&&dut.prediction_ready) && video_ext[63:57]==0 && video_ext[56]===(SW[1:0]==3),"AI ready and reserved extension bits");
      check(dut.u_core.adapt_enable===SW[9] && dut.u_core.plan_req===SW[1:0],"SW9 adaptive and SW1:0 plan are independent of all remapped fields");
      check(dut.manual_direction===SW[2],"VGA manual/HEX event direction must use SW2 only");
      display_byte=SW[2]?dut.queue_ns:dut.queue_ew;
      check(dut.vga_display_queue===display_byte && HEX4===hex7(display_byte[3:0]) && HEX5===hex7(display_byte[7:4]),"VGA selected queue and full-byte HEX must use SW2");
      check(dut.priority_req==0 && dut.ped_req==0,"switch changes alone must not fabricate commands");
      check(legacy.arr_rate_ew===SW[6:5] && legacy.arr_rate_ns===SW[8:7],"legacy arrival rate fields must remain EW SW6:5 and NS SW8:7");
      check(legacy.manual_direction===SW[3] && legacy.ai_runtime_en===1'b1,"legacy manual SW3 and compile-time AI enable must remain unchanged");
      check(legacy.u_core.adapt_enable===SW[9] && legacy.u_core.plan_req===SW[1:0] && old_ext===64'd0,"legacy plan/adaptive and inactive extension must remain unchanged");
      decoder_pulse=1;#1;
      check(dut.priority_req===expected_priority && legacy.priority_req===expected_old_priority,"exhaustive VGA SW3 / legacy SW4 urgency decoding with SW2 direction");
      check(dut.ped_req===expected_ped && legacy.ped_req===expected_ped,"exhaustive SW2 pedestrian direction decoding");
      $fwrite(fd,"%0d,%010b,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",word_index,SW,SW[9],SW[8],video_ext[54],ew_band,ns_band,direction,urgent,dut.priority_req,legacy.priority_req,legacy.arr_rate_ew,legacy.arr_rate_ns,legacy.manual_direction);
      decoder_pulse=0;#1;
      mode_coverage[combo]++;rate_coverage[4*ns_band+ew_band]++;priority_coverage[request_index]++;physical_cases++;
      check($countones(dut.veh_green)<=1 && $countones(legacy.veh_green)<=1,"new and legacy mode vehicle lamp interlock");
    end
    release dut.priority_pulse;release legacy.priority_pulse;
    release dut.ped_pulse;release legacy.ped_pulse;
    for(integer i=0;i<4;i++)begin
      check(mode_coverage[i]==256 && priority_coverage[i]==256,"each SW9:8 mode and direction/urgency combination needs complete coverage");
      $display("SWITCH_MODE_PASS SW9:8=%02b combinations=%0d layer=%0s",i[1:0],mode_coverage[i],(i<2)?"fixed":((i==2)?"logic":"AI"));
    end
    for(integer i=0;i<16;i++)check(rate_coverage[i]==64,"all16 independent EW/NS four-band pairs must each cover64 physical switch settings");
    for(integer axis=0;axis<2;axis++)for(integer severity=0;severity<2;severity++)real_priority(axis,severity);
    for(integer axis=0;axis<2;axis++)real_direction(axis);
    $fclose(fd);completed=1;
    $display("VGA_SWITCH_MAP_PASS physical_cases=%0d mode_pairs=4 independent_rate_pairs=16 real_priority_cases=%0d real_direction_cases=%0d checks=%0d",physical_cases,real_priority_cases,real_direction_cases,checks);
    $finish;
  end
  initial begin #3000000;$fatal(1,"switch mapping watchdog");end
endmodule
