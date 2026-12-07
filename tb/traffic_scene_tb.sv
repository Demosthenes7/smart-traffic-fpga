`timescale 1ns/1ps
module traffic_scene_tb;
 reg clk=0;always #20 clk=~clk;
 reg reset=1;reg [9:0] x=0,y=0;
 reg tick=0;reg [1:0] plan_req=1;
 wire [3:0] r,g,w,pr;wire [1:0] pg,plan,service,pp;
 wire [2:0] phase,stage;wire [5:0] count,elapsed;
 wire [68:0] status={r,w,g,pg,phase,stage,count,plan,service,pr,pp,
                     8'd2,8'd2,8'd1,8'd1,1'b0};
 wire [23:0] rgb;
 wire [31:0] auxiliary=0;
 wire clearance_busy;
 wire [7:0] departed_ew,departed_ns;
 wire [1:0] ped_service_toggle;
 wire [15:0] ped_service_generation;
 wire [1:0] ped_admit;
 smart_traffic_core core(.clk(clk),.rst(reset),.sec_tick(tick),
   .clearance_busy(1'b0),.ped_served(2'b00),
   .plan_req(plan_req),.adapt_enable(1'b0),.priority_req(4'd0),.ped_req(2'd0),
   .queue_ew(8'd0),.queue_ns(8'd0),.flow_ew(8'd0),.flow_ns(8'd0),
   .stats_valid(1'b0),.prediction_valid(1'b0),.prediction_available(1'b0),
   .predicted_ew(8'd0),.predicted_ns(8'd0),.forecast_ew(32'd0),.forecast_ns(32'd0),
   .adaptive_budget_valid(1'b0),.adaptive_budget_available(1'b0),
   .adaptive_budget(6'd0),.adaptive_budget_phase(2'd0),.ped_admit(ped_admit),
   .veh_red(r),.veh_yellow(w),.veh_green(g),.ped_green(pg),.phase_id(phase),
   .stage(stage),.countdown(count),.active_plan(plan),.service_level(service),
   .pending_priority(pr),.pending_ped(pp),.elapsed(elapsed));
 traffic_scene dut(.*);
 integer checks=0,sec=0,fd,ix,iy;
 task step;
   begin @(negedge clk);tick=1;@(negedge clk);tick=0;sec++;end
 endtask
 task pixel(input integer px,py,input [23:0] expected);
   begin @(negedge clk);x=px;y=py;@(posedge clk);#1;
     if(rgb!==expected)$fatal(1,"pixel %0d,%0d got %h expected %h phase %0d stage %0d",px,py,rgb,expected,phase,stage);
     checks++;
   end
 endtask
 task dump;
   begin
     if($test$plusargs("VENDOR_DUMP"))
       fd=$fopen("evidence/revision_20261207_175328/motion/scene_smoke_vendor.ppm","w");
     else fd=$fopen("evidence/revision_20261207_175328/motion/scene_smoke.ppm","w");
     $fwrite(fd,"P3\n640 480\n255\n");
     for(iy=0;iy<480;iy++)for(ix=0;ix<640;ix++)begin
       @(negedge clk);x=ix;y=iy;@(posedge clk);#1;
       $fwrite(fd,"%0d %0d %0d\n",rgb[23:16],rgb[15:8],rgb[7:0]);
     end
     $fclose(fd);
   end
 endtask
 initial begin
   repeat(3)@(negedge clk);reset=0;
   while(stage!=0)step();
   if(phase!=0)$fatal(1,"expected EW straight");
   pixel(134,224,24'h55ee99); // east incoming green centre
   pixel(250,129,24'hff6666); // north-side far signal red
   while(stage==0)step();
   pixel(134,208,24'hffcc44); // yellow is circular
   while(stage!=0)step();
   if(phase!=1)$fatal(1,"expected EW left");
   pixel(134,229,24'h55ee99); // east incoming arrow points down
   pixel(342,279,24'h55ee99); // west incoming arrow points up
   pixel(131,220,24'h35464e); // green circle excluded during left turn
   dump();
   while(phase!=2 || stage!=0)step();
   pixel(282,129,24'h55ee99); // north-side signal is over right half
   while(phase!=3 || stage!=0)step();
   pixel(276,129,24'h55ee99);
   plan_req=2;
   while(stage!=3)step();
   pixel(134,224,24'h35464e);
   $display("TRAFFIC_SCENE_PASS checks=%0d logical_seconds=%0d",checks,sec);
   $finish;
 end
 initial begin #100000000;$fatal(1,"timeout");end
endmodule
