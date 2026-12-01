`timescale 1ns/1ps
module smart_support_tb;
  reg clk=0;always #5 clk=~clk;
  reg rst=1,button_n=1,stats_tick=0,serve_ew=0,serve_ns=0;
  reg [3:0] arrival_ew=0,arrival_ns=0,hex_value=0;
  wire button_pulse,pressed,sec_tick,stats_valid;
  wire [7:0] flow_ew,flow_ns,queue_ew,queue_ns;
  wire [6:0] segments_n;
  integer checks=0,scenarios=0,presses=0,cycles=0,seconds_seen=0,last_second_cycle=0,j;
  smart_timebase #(.CLK_HZ(1000)) tb_timebase(.clk(clk),.rst(rst),.sec_tick(sec_tick));
  smart_button #(.CLK_HZ(1000),.DEBOUNCE_MS(20)) tb_button(.clk(clk),.rst(rst),.button_n(button_n),.pulse(button_pulse),.pressed(pressed));
  smart_flow_stats tb_stats(.clk(clk),.rst(rst),.sec_tick(stats_tick),.arrival_ew(arrival_ew),.arrival_ns(arrival_ns),.serve_ew(serve_ew),.serve_ns(serve_ns),.flow_ew(flow_ew),.flow_ns(flow_ns),.queue_ew(queue_ew),.queue_ns(queue_ns),.stats_valid(stats_valid));
  smart_hex7 tb_hex(.value(hex_value),.segments_n(segments_n));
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
    begin checks=checks+1;if(condition!==1'b1)begin $display("SUPPORT_FAIL t=%0t %0s",$time,message);$fatal(1,"support assertion");end end
  endtask
  task wait_clocks;input integer n;begin repeat(n)@(posedge clk);#2;end endtask
  task reset_all;
    begin @(negedge clk);rst=1;button_n=1;stats_tick=0;arrival_ew=0;arrival_ns=0;serve_ew=0;serve_ns=0;
      wait_clocks(3);@(negedge clk);rst=0;wait_clocks(2);
      check(!stats_valid&&queue_ew==0&&queue_ns==0&&flow_ew==0&&flow_ns==0,"reset statistics");end
  endtask
  task step;input [3:0] ae,an;input publish;
    begin @(negedge clk);arrival_ew=ae;arrival_ns=an;stats_tick=publish;@(posedge clk);#2;end
  endtask
  always @(posedge clk)begin
    #1;
    if(rst)begin presses=0;cycles=0;seconds_seen=0;last_second_cycle=0;end
    else begin
      cycles=cycles+1;if(button_pulse)presses=presses+1;
      if(sec_tick)begin
        check(cycles-last_second_cycle==1000,"one-second enable spacing must equal CLK_HZ clocks");
        seconds_seen=seconds_seen+1;last_second_cycle=cycles;
      end
    end
  end
  initial begin
    $dumpfile("smart_support.vcd");$dumpvars(0,smart_support_tb);
    scenarios=scenarios+1;$display("SUPPORT_SCENARIO debounce20ms rejects bounce and held key emits once");
    reset_all;
    @(negedge clk);button_n=0;wait_clocks(7);@(negedge clk);button_n=1;wait_clocks(5);
    @(negedge clk);button_n=0;wait_clocks(10);@(negedge clk);button_n=1;wait_clocks(30);
    check(presses==0&&!pressed,"sub20ms bounce generated request");
    @(negedge clk);button_n=0;wait_clocks(19);check(presses==0&&!pressed,"press accepted before20 stable synchronized samples");
    wait_clocks(10);check(presses==1&&pressed,"valid20ms press missing");wait_clocks(100);
    check(presses==1&&pressed,"held key repeated request");
    @(negedge clk);button_n=1;wait_clocks(30);check(!pressed,"debounced release missing");
    @(negedge clk);button_n=0;wait_clocks(30);check(presses==2,"second released/repressed key not recognized");

    scenarios=scenarios+1;$display("SUPPORT_SCENARIO exact one-second clock enable");
    reset_all;wait_clocks(3005);check(seconds_seen==3,"timebase must generate exactly3 ticks within3007 clocks");

    scenarios=scenarios+1;$display("SUPPORT_SCENARIO publication-edge arrival, stable data valid, queue departure model");
    reset_all;step(3,1,0);check(!stats_valid&&queue_ew==0,"statistics must not publish midwindow");
    step(2,4,1);check(stats_valid&&flow_ew==5&&flow_ns==5&&queue_ew==5&&queue_ns==5,"publication-edge arrivals lost or wrong token count");
    step(0,0,0);check(!stats_valid&&flow_ew==5&&queue_ns==5,"valid must pulse once while published data remains stable");
    serve_ew=1;serve_ns=1;step(1,2,0);check(flow_ew==5&&queue_ew==5,"published queue changed before valid");
    step(0,0,1);check(stats_valid&&flow_ew==1&&flow_ns==2&&queue_ew==4&&queue_ns==5,"queue must add arrivals and remove2 per green direction per second");
    step(0,0,0);

    scenarios=scenarios+1;$display("SUPPORT_SCENARIO saturating flow/queue and underflow-safe drain");
    reset_all;for(j=0;j<20;j=j+1)step(15,15,0);
    step(15,15,1);check(flow_ew==255&&flow_ns==255&&queue_ew==255&&queue_ns==255,"flow/queue overflow must saturate255");
    step(0,0,0);serve_ew=1;serve_ns=1;
    for(j=0;j<130;j=j+1)begin step(0,0,1);step(0,0,0);end
    check(queue_ew==0&&queue_ns==0&&flow_ew==0&&flow_ns==0,"departures must drain queues without unsigned underflow");
    scenarios=scenarios+1;$display("SUPPORT_SCENARIO all16 active-low hexadecimal segment encodings");
    for(j=0;j<16;j=j+1)begin hex_value=j;#2;check(segments_n===expected_hex(j),"HEX segment polarity or encoding wrong");end
    $display("SMART_SUPPORT_PASS checks=%0d scenarios=%0d",checks,scenarios);$finish;
  end
  initial begin #500000;$fatal(1,"support TB watchdog expired");end
endmodule
