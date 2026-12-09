`timescale 1ns/1ps
`default_nettype none
module left_turn_arrival_tb;
  reg clk=0; always #5 clk=~clk;
  reg reset=1,sec_tick=0,half_tick=0,manual_pulse=0,manual_dir=0;
  reg [2:0] stage=2,phase=0;
  reg [3:0] green=0;
  reg [10:0] x=1399,y=1049;
  wire [5:0] qes,qel,qns,qnl;
  wire [7:0] qew,qnw,flowew,flowns;
  wire stats_valid;
  wire [3:0] depart;
  wire [1:0] manual_left,manual_toggle;
  wire [23:0] rgb;
  wire [68:0] status={~green,4'd0,green,2'd0,phase,stage,6'd1,
      2'd0,2'd0,4'd0,2'd0,qew,qnw,flowew,flowns,1'b0};
  wire [63:0] ext={10'd0,depart,manual_left,qnl,qns,qel,qes,1'b0,
      2'd0,2'd0,manual_toggle,2'd0,1'b0,2'd0,6'd0,6'd15};
  vga_queue_stats stats(.clk(clk),.rst(reset),.sec_tick(sec_tick),.half_tick(half_tick),
      .arr_rate_ew(2'd0),.arr_rate_ns(2'd0),.manual_pulse(manual_pulse),
      .manual_dir(manual_dir),.veh_green(green),.stage(stage),.q_ew_str(qes),
      .q_ew_lft(qel),.q_ns_str(qns),.q_ns_lft(qnl),.queue_ew(qew),.queue_ns(qnw),
      .flow_ew(flowew),.flow_ns(flowns),.stats_valid(stats_valid),.depart_toggle(depart),
      .manual_lane_is_left(manual_left),.manual_arrival_toggle(manual_toggle));
  traffic_scene scene(.clk(clk),.reset(reset),.x(x),.y(y),.status(status),.ext(ext),.rgb(rgb));
  integer checks=0,cases=0,axis,id,mvt,prior_d,crossings,frame;
  reg [3:0] old_depart;
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"LEFT_ARRIVAL_FAIL axis=%0d: %s",axis,label);end
  endtask
  task physics_frame;
    begin
      for(integer row=1051;row<=1053;row++)begin
        for(integer px=0;px<=((row==1051)?592:((row==1052)?291:67));px++)begin
          @(negedge clk);x=px;y=row;
        end
      end
      @(negedge clk);x=1399;y=1049;
    end
  endtask
  task reset_case(input integer direction);
    begin
      @(negedge clk);reset=1;stage=2;green=0;phase=0;manual_dir=direction;
      sec_tick=0;half_tick=0;manual_pulse=0;
      repeat(5)@(negedge clk);
      reset=0;physics_frame();physics_frame();
      check(scene.seeded,"scene did not establish a real empty epoch");
    end
  endtask
  task add_manual(input integer count);
    begin
      repeat(count)begin
        @(negedge clk);manual_pulse=1;
        @(negedge clk);manual_pulse=0;
      end
    end
  endtask
  initial begin
    for(axis=0;axis<2;axis++)begin
      reset_case(axis);id=axis*36;mvt=axis*2+1;
      // Three real counter arrivals select straight, straight, then left.
      add_manual(3);physics_frame();physics_frame();
      check((axis?qnl:qel)==1,"real rotor did not enqueue one left car");
      check(scene.car_active[id] && $signed(scene.car_d[id])==0,
          "a resident empty-queue left arrival must wait at its actual stop line");
      @(negedge clk);stage=0;phase=mvt;green=4'b1<<mvt;
      physics_frame();
      check($signed(scene.car_d[id])==0,"green without a service token moved across stop line");
      old_depart=depart;
      @(negedge clk);half_tick=1;
      @(negedge clk);half_tick=0;
      check(depart==(old_depart^(4'b1<<mvt)) && (axis?qnl:qel)==0,
          "real half-second service must retain one-to-one counter and toggle semantics");
      crossings=0;prior_d=$signed(scene.car_d[id]);
      // The next yellow is only half a logical second away (30 actual frames).
      for(frame=0;frame<30;frame++)begin
        physics_frame();
        if(prior_d<=0 && $signed(scene.car_d[id])>0)crossings++;
        prior_d=$signed(scene.car_d[id]);
      end
      check(crossings==1 && scene.dep_credit[mvt]==0,
          "last half-second left token did not produce exactly one actual crossing before yellow");
      @(negedge clk);stage=1;green=0;
      physics_frame();
      check(scene.car_active[id] && $signed(scene.car_d[id])>prior_d,
          "already admitted left actor failed to continue through yellow");
      check(stats.overflow_count==0,"late service rejected a real arrival");
      $display("LEFT_ARRIVAL_CASE_PASS axis=%0d real_half_token=1 actual_crossings=%0d remaining_credit=%0d",axis,crossings,scene.dep_credit[mvt]);
      cases++;
      reset_case(axis);id=axis*36;
      add_manual(9);physics_frame();physics_frame();
      check((axis?qnl:qel)==3,"three left queue residents missing");
      check(scene.car_active[id] && scene.car_active[id+1] && scene.car_active[id+18],
          "queued left cars were not represented on both opposing approaches");
      check($signed(scene.car_d[id])==0 && $signed(scene.car_d[id+1])==-46 &&
          $signed(scene.car_d[id+18])==0,"left queue-tail births must keep actual46-pixel spacing");
      cases++;
    end
    $display("LEFT_TURN_ARRIVAL_PASS cases=%0d checks=%0d force_count=0",cases,checks);
    $finish;
  end
  initial begin #20000000;$fatal(1,"left arrival watchdog");end
endmodule
`default_nettype wire
