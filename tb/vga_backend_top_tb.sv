`timescale 1ns/1ps
module vga_backend_top_tb;
  reg CLOCK_50=0;always #5 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=15;reg [9:0] SW=1;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] video_status;wire [63:0] video_ext;
  localparam integer HZ=2000;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(0),.VGA_MODE(1)) dut(.*);
  wire [9:0] old_led;wire [6:0] old_hex0,old_hex1,old_hex2,old_hex3,old_hex4,old_hex5;
  wire [68:0] old_status;wire [63:0] old_ext;
  traffic_smart #(.CLK_HZ(HZ),.ENABLE_AI(0),.VGA_MODE(0)) legacy(
    .CLOCK_50(CLOCK_50),.KEY(KEY),.SW(SW),.LEDR(old_led),
    .HEX0(old_hex0),.HEX1(old_hex1),.HEX2(old_hex2),.HEX3(old_hex3),.HEX4(old_hex4),.HEX5(old_hex5),
    .video_status(old_status),.video_ext(old_ext));
  integer checks=0,scenarios=0,manual_events=0,ped_events=0,priority_events=0;
  integer seconds_seen=0,limit,secs,ew_total,ns_total,which_bit;
  reg packing=0;
  reg [53:0] payload=0;
  reg before_epoch;
  reg [7:0] hex_ew=0,hex_ns=0;
  integer hex_case,hex_axis;
  reg [7:0] selected_hex_queue;
  function [6:0] expected_hex;
    input [3:0] n;
    begin case(n)
      0:expected_hex=7'h40;1:expected_hex=7'h79;2:expected_hex=7'h24;3:expected_hex=7'h30;
      4:expected_hex=7'h19;5:expected_hex=7'h12;6:expected_hex=7'h02;7:expected_hex=7'h78;
      8:expected_hex=7'h00;9:expected_hex=7'h10;10:expected_hex=7'h08;11:expected_hex=7'h03;
      12:expected_hex=7'h46;13:expected_hex=7'h21;14:expected_hex=7'h06;15:expected_hex=7'h0e;
    endcase end
  endfunction

  task check;input condition;input [1023:0] message;
    begin checks=checks+1;if(condition!==1'b1)begin
      $display("BACKEND_TOP_FAIL t=%0t phase=%0d stage=%0d ext=%h %0s",$time,dut.phase_id,dut.stage,video_ext,message);
      $fatal(1,"top assertion");end end
  endtask
  task clocks;input integer n;begin repeat(n)@(posedge CLOCK_50);#2;end endtask
  task reset_board;input [9:0] switches;
    begin
      before_epoch=dut.ctrl_reset_epoch;
      @(negedge CLOCK_50);KEY=14;SW=switches;SW[8]=0;
      clocks(2);check(dut.ctrl_reset_epoch===~before_epoch,"reset assertion must flip epoch once");
      clocks(30);check(dut.ctrl_reset_epoch===~before_epoch,"held reset repeated epoch");
      @(negedge CLOCK_50);KEY=15;
      clocks(6);check(!dut.rst,"reset release did not synchronize");
      check(dut.ctrl_reset_epoch===~before_epoch,"reset release must not flip epoch again");
    end
  endtask
  task wait_publication;
    begin
      limit=0;
      @(negedge CLOCK_50);
      while(!dut.stats_valid && limit<HZ+20)begin @(negedge CLOCK_50);limit=limit+1;end
      check(limit<HZ+20,"missing one-second statistics publication");seconds_seen=seconds_seen+1;
    end
  endtask
  task manual_car;input integer direction,left_expected,hold_cycles;
    integer old_events,old_total,old_str,old_left;
    reg old_toggle;
    begin
      @(negedge CLOCK_50);SW[2]=direction;SW[8]=0;clocks(6);
      old_events=manual_events;
      old_total=direction?dut.queue_ns:dut.queue_ew;
      old_str=direction?dut.q_ns_str:dut.q_ew_str;
      old_left=direction?dut.q_ns_lft:dut.q_ew_lft;
      old_toggle=dut.manual_arrival_toggle[direction];
      @(negedge CLOCK_50);KEY[3]=0;
      limit=0;while(!dut.arrival_pulse && limit<70)begin @(negedge CLOCK_50);limit=limit+1;end
      check(limit<70,"KEY3 debounce pulse missing");
      check((direction?dut.queue_ns:dut.queue_ew)==old_total,"queue changed before KEY3 pulse consumption");
      @(posedge CLOCK_50);#2;
      check((direction?dut.queue_ns:dut.queue_ew)==old_total+1,"manual queue must update on pulse clock, not sec_tick");
      check(dut.manual_arrival_toggle[direction]===~old_toggle,"manual arrival toggle did not flip immediately");
      check(dut.manual_lane_is_left[direction]===left_expected[0],"manual lane metadata wrong 2:1 rotation");
      check((direction?dut.q_ns_str:dut.q_ew_str)==old_str+(left_expected?0:1),"manual straight-lane accounting");
      check((direction?dut.q_ns_lft:dut.q_ew_lft)==old_left+(left_expected?1:0),"manual left-lane accounting");
      clocks(hold_cycles);
      check(manual_events==old_events+1,"held KEY3 generated extra arrivals");
      check(dut.manual_arrival_toggle[direction]===~old_toggle,"held KEY3 flipped toggle repeatedly");
      @(negedge CLOCK_50);KEY[3]=1;clocks(50);
    end
  endtask
  task request_ped;input integer direction,hold_cycles;
    integer old_events;
    begin
      @(negedge CLOCK_50);SW[2]=direction;clocks(6);old_events=ped_events;
      @(negedge CLOCK_50);KEY[2]=0;
      limit=0;while(!dut.ped_pulse && limit<70)begin @(negedge CLOCK_50);limit=limit+1;end
      check(limit<70,"KEY2 debounce pulse missing");
      check(dut.ped_req==(direction?2'b10:2'b01),"SW2 KEY2 direction mapping");
      @(posedge CLOCK_50);#2;
      check(dut.pending_ped[direction],"unserved direction request not retained during all-red");
      clocks(hold_cycles);check(ped_events==old_events+1,"held KEY2 generated repeated requests");
      @(negedge CLOCK_50);KEY[2]=1;clocks(50);
    end
  endtask

  // Cross-check exact bit positions independently of the field source logic.
  task packing_test;
    begin
      packing=1;
      force dut.phase_total=payload[5:0];force dut.ped_countdown=payload[11:6];
      force dut.ped_flash=payload[13:12];force dut.ped_cd_valid=payload[14];
      force dut.veh_cd_valid=payload[16:15];force dut.manual_arrival_toggle=payload[18:17];
      force dut.arr_rate_ew=payload[20:19];force dut.arr_rate_ns=payload[22:21];
      force dut.ctrl_reset_epoch=payload[23];force dut.q_ew_str=payload[29:24];
      force dut.q_ew_lft=payload[35:30];force dut.q_ns_str=payload[41:36];
      force dut.q_ns_lft=payload[47:42];force dut.manual_lane_is_left=payload[49:48];
      force dut.depart_toggle=payload[53:50];
      for(which_bit=0;which_bit<54;which_bit=which_bit+1)begin
        payload=54'd1<<which_bit;clocks(1);
        check(video_ext=={10'd0,payload},"frozen video_ext walking-bit order/reserved field");
      end
      payload=0;clocks(1);
      release dut.phase_total;release dut.ped_countdown;release dut.ped_flash;
      release dut.ped_cd_valid;release dut.veh_cd_valid;release dut.manual_arrival_toggle;
      release dut.arr_rate_ew;release dut.arr_rate_ns;release dut.ctrl_reset_epoch;
      release dut.q_ew_str;release dut.q_ew_lft;release dut.q_ns_str;release dut.q_ns_lft;
      release dut.manual_lane_is_left;release dut.depart_toggle;
      clocks(2);packing=0;
    end
  endtask

  // A pair of tiny odd/even enable generators proves the boundary alignment
  // without relying on the production counter's hierarchy or implementation.
  reg helper_reset=1;
  wire even_half,even_sec,odd_half,odd_sec;
  vga_half_second_enable #(.CLK_HZ(8)) helper_even(.clk(CLOCK_50),.rst(helper_reset),.half_tick(even_half),.quarter_tick());
  smart_timebase #(.CLK_HZ(8)) reference_even(.clk(CLOCK_50),.rst(helper_reset),.sec_tick(even_sec));
  vga_half_second_enable #(.CLK_HZ(7)) helper_odd(.clk(CLOCK_50),.rst(helper_reset),.half_tick(odd_half),.quarter_tick());
  smart_timebase #(.CLK_HZ(7)) reference_odd(.clk(CLOCK_50),.rst(helper_reset),.sec_tick(odd_sec));
  integer e_count=0,o_count=0;
  reg e_half_expected,e_sec_expected,o_half_expected,o_sec_expected;
  always @(posedge CLOCK_50)begin
    if(helper_reset)begin
      e_count=0;o_count=0;e_half_expected=0;e_sec_expected=0;o_half_expected=0;o_sec_expected=0;
    end else begin
      e_half_expected=(e_count==3);e_sec_expected=(e_count==7);
      o_half_expected=(o_count==2);o_sec_expected=(o_count==6);
      e_count=(e_count==7)?0:e_count+1;o_count=(o_count==6)?0:o_count+1;
    end
    #1;
    check(even_half===e_half_expected && even_sec===e_sec_expected,"even half/sec phase alignment");
    check(odd_half===o_half_expected && odd_sec===o_sec_expected,"odd half/sec phase alignment");
    check(!(even_half&&even_sec)&&!(odd_half&&odd_sec),"half and second enables overlap");
  end

  always @(posedge CLOCK_50)begin
    if(!dut.rst)begin
      if(dut.arrival_pulse)manual_events=manual_events+1;
      if(dut.ped_pulse)ped_events=ped_events+1;
      if(dut.priority_pulse)priority_events=priority_events+1;
    end
    #1;
    check(old_ext===64'd0,"VGA_MODE0 extension must remain inactive");
    if(!packing && !dut.rst)begin
      check(video_ext[63:54]==0,"reserved extension bits not zero");
      check(video_ext[5:0]>=1 && dut.countdown<=video_ext[5:0],"phase_total/countdown contract");
      check(video_status[32:25]==video_ext[29:24]+{2'd0,video_ext[35:30]},"EW aggregate queue contract");
      check(video_status[24:17]==video_ext[41:36]+{2'd0,video_ext[47:42]},"NS aggregate queue contract");
      check(video_ext[23]===dut.ctrl_reset_epoch,"epoch packing");
      check(video_ext[22:21]===dut.sw_sync[7:6] && video_ext[20:19]===dut.sw_sync[5:4],"arrival-rate packing");
      check(!video_ext[14] ? video_ext[11:6]==0 && video_ext[13:12]==0 : video_ext[11:6]>0,"pedestrian valid/flash/count consistency");
      check((video_ext[13:12]&~dut.ped_green)==0,"pedestrian flash outside green");
      if(dut.stage==2 || dut.stage==3)check(video_ext[16:15]==0,"all-red/night fabricated vehicle countdown");
      if(dut.stage==0 && (dut.phase_id==1 || dut.phase_id==3))check(dut.ped_green==0 && !video_ext[14],"left-turn/pedestrian conflict");
      if(dut.stage==0 && (dut.phase_id==0 || dut.phase_id==2))begin
        if(dut.countdown>2)check(dut.ped_green==(dut.phase_id==0?2'b01:2'b10),"straight parallel pedestrian mapping");
        else check(dut.ped_green==0 && !video_ext[14],"last two seconds must clear pedestrians");
      end
      check(!(dut.half_tick&&dut.sec_tick),"production half/sec overlap");
    end
  end

  initial begin
    SW[8]=0; // VGA pure-logic suite; SW8 selects the runtime AI layer.
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO power-up and frozen extension bit layout");
    clocks(8);check(!dut.rst&&dut.ctrl_reset_epoch==0,"initial power-up epoch must stay zero");
    @(negedge CLOCK_50);helper_reset=0;
    packing_test();
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO KEY3 immediate lane/toggle metadata and long hold");
    manual_car(0,0,5);manual_car(0,0,5);manual_car(0,1,160);
    manual_car(1,0,5);manual_car(1,0,5);manual_car(1,1,5);
    check(dut.queue_ew==3&&dut.queue_ns==3,"manual axis totals");
    check(video_ext[49:48]==3 && video_ext[18:17]==3,"manual metadata field packing");
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO KEY2 direction debounce and held input");
    check(dut.stage==2,"KEY2 mapping case requires initial all-red");
    request_ped(1,120);request_ped(0,5);
    check(dut.pending_ped==3,"both unserved KEY2 directions must remain pending");
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO VGA priority mapping and switch roles");
    @(negedge CLOCK_50);SW[2]=0;SW[3]=1;KEY[1]=0;
    clocks(55);check(priority_events==1&&dut.pending_priority[2],"KEY1 SW3 urgent/SW2 EW mapping");
    @(negedge CLOCK_50);KEY[1]=1;clocks(50);
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO reset epoch once per held, two-cycle and brief reset");
    reset_board(1);
    before_epoch=dut.ctrl_reset_epoch;
    @(negedge CLOCK_50);KEY[0]=0;#1;KEY[0]=1;clocks(5);
    check(dut.ctrl_reset_epoch===~before_epoch,"brief asynchronous KEY0 reset lost by epoch detector");
    check(dut.queue_ew==0&&dut.queue_ns==0,"reset did not clear queues");
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO low and medium slow rates, 2 straight to 1 left");
    // Hold the core in all-red only for isolated arrival-period wiring checks.
    // NIGHT_FLASH now suppresses automatic arrivals and has its own real-FSM TB.
    force dut.u_core.stage=3'd2;
    reset_board(10'd1 | (10'd1<<4) | (10'd2<<6));seconds_seen=0;
    for(secs=1;secs<=18;secs=secs+1)begin
      wait_publication();ew_total=secs/6;ns_total=secs/3;
      check(dut.queue_ew==ew_total&&dut.queue_ns==ns_total,"slow arrival period totals");
      check(dut.q_ew_lft==ew_total/3&&dut.q_ew_str==ew_total-ew_total/3,"EW low-rate lane round-robin");
      check(dut.q_ns_lft==ns_total/3&&dut.q_ns_str==ns_total-ns_total/3,"NS medium-rate lane round-robin");
      check(dut.flow_ew==(secs%6==0)&&dut.flow_ns==(secs%3==0),"clean one-second slow-rate flow windows");
    end
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO high rate and auto-off direction");
    reset_board(10'd1 | (10'd3<<4));
    for(secs=1;secs<=12;secs=secs+1)begin
      wait_publication();check(dut.queue_ew==secs/2&&dut.queue_ns==0,"high/off rate totals");
      check(dut.flow_ew==(secs%2==0)&&dut.flow_ns==0,"high/off flow windows");
    end
    check(dut.q_ew_str==4 && dut.q_ew_lft==2,"high-rate 2:1 distribution");
    release dut.u_core.stage;
    scenarios=scenarios+1;$display("BACKEND_TOP_SCENARIO full selected-axis queue byte and frozen legacy queue HEX");
    packing=1;
    force dut.queue_ew=hex_ew;force dut.queue_ns=hex_ns;
    force legacy.queue_ew=hex_ew;force legacy.queue_ns=hex_ns;
    for(hex_case=0;hex_case<4;hex_case=hex_case+1)begin
      case(hex_case)
        0:begin hex_ew=16;hex_ns=36;end
        1:begin hex_ew=36;hex_ns=126;end
        2:begin hex_ew=126;hex_ns=16;end
        default:begin hex_ew=5;hex_ns=11;end
      endcase
      for(hex_axis=0;hex_axis<2;hex_axis=hex_axis+1)begin
        @(negedge CLOCK_50);SW[2]=hex_axis[0];SW[8]=0;clocks(6);
        selected_hex_queue=hex_axis?hex_ns:hex_ew;
        check(HEX4===expected_hex(selected_hex_queue[3:0]) && HEX5===expected_hex(selected_hex_queue[7:4]),"VGA HEX5:4 must show full SW2-selected 8-bit queue");
        check(video_status[32:25]===hex_ew && video_status[24:17]===hex_ns,"screen status must retain both full queue values");
        check(old_hex4===expected_hex(hex_ew>15?15:hex_ew[3:0]) && old_hex5===expected_hex(hex_ns>15?15:hex_ns[3:0]),"legacy HEX4/5 per-axis saturation must remain unchanged");
        $display("BACKEND_QUEUE_HEX_PASS selector=%0d EW=%0d NS=%0d displayed=%h",hex_axis,hex_ew,hex_ns,selected_hex_queue);
      end
    end
    release dut.queue_ew;release dut.queue_ns;release legacy.queue_ew;release legacy.queue_ns;
    clocks(2);packing=0;
    $display("VGA_BACKEND_TOP_PASS checks=%0d scenarios=%0d manual_events=%0d ped_events=%0d",checks,scenarios,manual_events,ped_events);
    $finish;
  end
  initial begin #2000000;$fatal(1,"backend top watchdog");end
endmodule
