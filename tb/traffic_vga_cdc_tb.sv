`timescale 1ns/1ps
// Functional clock stub only; silicon PLL is checked by Quartus/TimeQuest.
module pixel_pll(input refclk,rst,output reg outclk_0=0,output locked);
 always #19.841 outclk_0=~outclk_0;
 assign locked=~rst;
endmodule
module traffic_vga_cdc_tb;
 reg CLOCK_50=0;always #10 CLOCK_50=~CLOCK_50;
 reg [3:0] KEY=15;reg [9:0] SW=1;
 wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
 wire [7:0] VGA_R,VGA_G,VGA_B;
 wire VGA_CLK,VGA_BLANK_N,VGA_HS,VGA_VS,VGA_SYNC_N;
 traffic_smart_vga dut(.*);
 reg [68:0] payload=0;reg [9:0] tx=0,ty=0;
 integer i;
 initial begin
   force dut.live_status=payload;
   force dut.pixel_x=tx;force dut.pixel_y=ty;
   #2000;
   for(i=0;i<20;i++)begin
     @(negedge VGA_CLK);payload={$random,$random,$random};
     repeat(5)@(negedge VGA_CLK);
     ty=480;
     @(negedge VGA_CLK);ty=0;
     repeat(10)@(negedge VGA_CLK);
     if(dut.frame_status!==payload)$fatal(1,"torn/stale snapshot iteration %0d",i);
     payload=~payload;
     repeat(5)@(negedge VGA_CLK);
     if(dut.frame_status===payload)$fatal(1,"snapshot changed outside vertical blank");
   end
   $display("TRAFFIC_VGA_CDC_PASS coherent_snapshots=20");$finish;
 end
 initial begin #100000;$fatal(1,"CDC timeout");end
endmodule
