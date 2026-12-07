`timescale 1ns/1ps
module pixel_pll(input refclk,rst,output reg outclk_0=0,output locked);
  always #19.841 outclk_0=~outclk_0;
  assign locked=~rst;
endmodule
module vga_v5_cdc_tb;
  reg CLOCK_50=0;always #10 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=15;reg [9:0] SW=0;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [7:0] VGA_R,VGA_G,VGA_B;
  wire VGA_CLK,VGA_BLANK_N,VGA_HS,VGA_VS,VGA_SYNC_N;
  traffic_smart_vga #(.CLK_HZ(100000),.DEMO_PEDESTRIANS(0)) dut(.*);
  reg [68:0] payload=0;
  reg [31:0] aux=0;
  reg [9:0] tx=1,ty=0;
  reg busy=0;reg [7:0] ew=250,ns=254;reg [1:0] ped=0;reg [15:0] echoed=0;
  integer checks=0,frames=0,total_ew=0,total_ns=0,total_ped0=0,total_ped1=0;
  integer ew_before,ns_before,p0_before,p1_before,i;
  task check(input bit ok,input string message);
    begin checks=checks+1;if(!ok)$fatal(1,"VGA_V5_CDC_FAIL frame=%0d: %s",frames,message);end
  endtask
  always @(negedge CLOCK_50) begin
    total_ew=total_ew+dut.departed_ew_50;
    total_ns=total_ns+dut.departed_ns_50;
    if(dut.ped_served_50[0])total_ped0=total_ped0+1;
    if(dut.ped_served_50[1])total_ped1=total_ped1+1;
  end
  task snapshot;
    begin
      @(negedge VGA_CLK);tx=0;ty=480;
      @(negedge VGA_CLK);tx=1;ty=0;
      repeat(16)@(negedge VGA_CLK);
      frames=frames+1;
      check(dut.frame_status===payload,"69-bit forward snapshot torn/stale");
      check(dut.frame_auxiliary===aux,"32-bit forward auxiliary snapshot torn/stale");
    end
  endtask
  initial begin
    force dut.live_status=payload;force dut.live_auxiliary=aux;
    force dut.pixel_x=tx;force dut.pixel_y=ty;
    force dut.scene_busy=busy;force dut.scene_departed_ew=ew;
    force dut.scene_departed_ns=ns;force dut.scene_ped_toggle=ped;
    force dut.scene_ped_generation=echoed;
    #3000;
    snapshot;
    check(total_ew==0 && total_ns==0,"first feedback seeds counters without false departure");
    for(i=0;i<20;i=i+1)begin
      payload={$random,$random,$random};aux={$random,$random};aux[11]=0;
      snapshot;
      payload=~payload;aux=~aux;aux[11]=0;
      repeat(10)@(negedge VGA_CLK);
      check(dut.frame_status!==payload && dut.frame_auxiliary!==aux,"held bus changed without a blanking request");
    end
    // Commit an ordinary consistent payload before testing return deltas.
    echoed={aux[27:20],aux[19:12]};
    snapshot;ew_before=total_ew;ns_before=total_ns;p0_before=total_ped0;p1_before=total_ped1;
    ew=255;ns=255;ped=2'b10;busy=1;snapshot;
    check(total_ew-ew_before==5 && total_ns-ns_before==1,"return counter delta5/1");
    check(total_ped0==p0_before && total_ped1-p1_before==1,"pedestrian service toggle exactly once");
    check(dut.clearance_busy_50==1,"occupancy return");
    ew_before=total_ew;ns_before=total_ns;
    ew=2;ns=3;busy=0;snapshot;
    check(total_ew-ew_before==3 && total_ns-ns_before==4,"8-bit departure counters wrap modulo256");
    check(dut.clearance_busy_50==0,"cleared occupancy return");
    ew_before=total_ew;ns_before=total_ns;p1_before=total_ped1;
    snapshot;
    check(total_ew==ew_before && total_ns==ns_before && total_ped1==p1_before,"same feedback is not consumed twice");
    // Requests that arrived after the launch snapshot must not be cleared by
    // its delayed return. Only the latest request generation is serviceable.
    p0_before=total_ped0;p1_before=total_ped1;
    aux[19:12]=1;echoed[7:0]=1;ped[0]=1;snapshot;
    check(total_ped0-p0_before==1,"matching EW generation services one batch");
    aux[19:12]=2;echoed[7:0]=1;ped[0]=0;snapshot;
    check(total_ped0-p0_before==1,"stale EW service preserves a newer request");
    echoed[7:0]=2;ped[0]=1;snapshot;
    check(total_ped0-p0_before==2,"new EW generation acknowledged only by its own launch");
    aux[27:20]=9;echoed[15:8]=8;ped[1]=0;snapshot;
    check(total_ped1==p1_before,"stale NS generation preserves newer request");
    echoed[15:8]=9;ped[1]=1;snapshot;
    check(total_ped1-p1_before==1,"matching NS generation services one batch");
    p0_before=total_ped0;p1_before=total_ped1;
    // A reset epoch is a new counter namespace. The old epoch cannot subtract
    // its large count from a reset queue; the first new-epoch report seeds it.
    aux[11]=1;snapshot;
    check(dut.clearance_busy_50==1 && !dut.feedback_valid,"stale epoch inhibits release and departures");
    ew=0;ns=0;ped=0;snapshot;
    check(total_ew==ew_before && total_ns==ns_before,"new epoch zero counters seed without spurious wrap");
    ew=3;ns=2;ped=1;snapshot;
    check(total_ew-ew_before==3 && total_ns-ns_before==2,"new epoch departures restored");
    check(total_ped0-p0_before==1,"new epoch pedestrian service restored");
    $display("VGA_V5_CDC_PASS checks=%0d coherent_frames=%0d ew_tokens=%0d ns_tokens=%0d",checks,frames,total_ew,total_ns);
    $finish;
  end
  initial begin #100000;$fatal(1,"VGA V5 CDC timeout");end
endmodule
