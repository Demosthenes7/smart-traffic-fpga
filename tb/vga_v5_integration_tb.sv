`timescale 1ns/1ps
module pixel_pll(input refclk,rst,output reg outclk_0=0,output locked);
  always #19.841 outclk_0=~outclk_0;
  assign locked=~rst;
endmodule
// The raster idle time is shortened with the same 60 updates per logical
// second. Every vehicle/person update and every forward/return CDC is real RTL.
module vga_v5_integration_tb;
  localparam integer LOGICAL_CLK_HZ=12000;
  reg CLOCK_50=0;always #10 CLOCK_50=~CLOCK_50;
  reg [3:0] KEY=15;reg [9:0] SW=0;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [7:0] VGA_R,VGA_G,VGA_B;
  wire VGA_CLK,VGA_BLANK_N,VGA_HS,VGA_VS,VGA_SYNC_N;
  traffic_smart_vga #(.CLK_HZ(LOGICAL_CLK_HZ),.DEMO_PEDESTRIANS(0)) dut(.*);
  reg [9:0] tx=1,ty=0;
  integer frames=0,seconds=0,checks=0,queue_cycles=0,collision_pairs=0;
  integer departures_ew=0,departures_ns=0,served_ew=0,served_ns=0,reset_commands=0;
  integer ref_qew=0,ref_qns=0,i,trace;
  integer before_ew,before_ns,before_seconds,before_reset,before_count;
  reg [3:0] vehicle_phase_seen=0;
  reg [1:0] pedestrian_seen=0,independent_seen=0;
  reg night_seen=0,illegal_seen=0,generation_boundary_complete=0;
  reg [2:0] old_phase=0,old_stage=2;
  reg old_reset=1;
  reg previous_scene_epoch=0;
  reg [7:0] frame_depart_ew,frame_depart_ns;
  reg [1:0] frame_toggle;
  reg previous_active[0:31];integer previous_d[0:31];
  reg previous_walk[0:7];integer previous_pos[0:7];
  reg [68:0] frame_payload;
  reg [3:0] fr,fy,fg,fpr;
  reg [1:0] fp,fpl,fs,fpp;
  reg [2:0] fphase,fstage;
  reg [5:0] fcount;
  reg [7:0] fqew,fqns,ffew,ffns;reg fa;
  task check(input bit ok,input string message);
    begin checks++;if(!ok)$fatal(1,"VGA_V5_INTEGRATION_FAIL s=%0d frame=%0d: %s",seconds,frames,message);end
  endtask
  task wait_phase(input integer p,input integer minimum_elapsed);
    begin
      while((dut.u_traffic.stage==0 && dut.u_traffic.phase_id==p && dut.u_traffic.elapsed>=minimum_elapsed)!==1'b1)
        @(negedge CLOCK_50);
    end
  endtask
  task select_group(input [3:0] mask);
    begin SW[3:0]=mask;repeat(600)@(negedge CLOCK_50);end
  endtask
  task press(input integer key);
    begin KEY[key]=0;repeat(420)@(negedge CLOCK_50);KEY[key]=1;repeat(480)@(negedge CLOCK_50);end
  endtask
  task request_ped(input integer axis);
    begin select_group(2);press(axis?2:1);end
  endtask
  // Queue reference consumes exactly the feedback tokens delivered to statistics.
  // This is independent of the scene's aggregate queue representation.
  always @(posedge CLOCK_50) begin : queue_reference
    integer next_ew,next_ns;
    if(dut.u_traffic.rst)begin ref_qew=0;ref_qns=0;end
    else begin
      next_ew=ref_qew+dut.u_traffic.arrival_ew-dut.departed_ew_50;
      next_ns=ref_qns+dut.u_traffic.arrival_ns-dut.departed_ns_50;
      ref_qew=(next_ew<0)?0:((next_ew>255)?255:next_ew);
      ref_qns=(next_ns<0)?0:((next_ns>255)?255:next_ns);
      departures_ew+=dut.departed_ew_50;departures_ns+=dut.departed_ns_50;
      served_ew+=dut.ped_served_50[0];served_ns+=dut.ped_served_50[1];
    end
    if(dut.u_traffic.control_reset)reset_commands++;
    #1;
    if(dut.u_traffic.queue_ew!==ref_qew[7:0] || dut.u_traffic.queue_ns!==ref_qns[7:0])
      $fatal(1,"queue differs from true departures EW=%0d/%0d NS=%0d/%0d",dut.u_traffic.queue_ew,ref_qew,dut.u_traffic.queue_ns,ref_qns);
    queue_cycles++;
  end
  always @(posedge CLOCK_50)begin : second_checks
    reg [2:0] p,s;reg [5:0] c;reg tick,rst;
    p=dut.u_traffic.phase_id;s=dut.u_traffic.stage;c=dut.u_traffic.countdown;
    tick=dut.u_traffic.sec_tick;rst=dut.u_traffic.rst;
    #2;
    if(tick&&!rst)begin
      seconds++;
      if(p==dut.u_traffic.phase_id && s==dut.u_traffic.stage && c>1 && s!=3)
        check(dut.u_traffic.countdown==c-1,"same phase decreases exactly one per true second");
      $fwrite(trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
        seconds,dut.u_traffic.phase_id,dut.u_traffic.stage,dut.u_traffic.elapsed,dut.u_traffic.countdown,
        dut.u_traffic.queue_ew,dut.u_traffic.queue_ns,dut.u_traffic.flow_ew,dut.u_traffic.flow_ns,
        dut.u_traffic.u_core.green_budget,dut.scene_departed_ew,dut.scene_departed_ns,
        dut.scene_busy,dut.clearance_busy_50,dut.u_traffic.pending_ped);
      if(seconds%20==0)$display("INTEGRATION_PROGRESS s=%0d frames=%0d phase=%0d stage=%0d queue=%0d/%0d departures=%0d/%0d",seconds,frames,dut.u_traffic.phase_id,dut.u_traffic.stage,dut.u_traffic.queue_ew,dut.u_traffic.queue_ns,departures_ew,departures_ns);
    end
    if(!rst)begin
      if(old_stage==2 && dut.u_traffic.stage==0)
        check(!dut.scene_busy,"conflicting phase starts only after actual old objects clear");
      if(dut.u_traffic.veh_green!=0 && dut.u_traffic.phase_id<4)
        vehicle_phase_seen[dut.u_traffic.phase_id]=1;
      if(dut.u_traffic.stage==0 && dut.u_traffic.phase_id==4)independent_seen[0]=1;
      if(dut.u_traffic.stage==0 && dut.u_traffic.phase_id==5)independent_seen[1]=1;
      if(dut.u_traffic.stage==3)night_seen=1;
      if(dut.u_traffic.control_group==5)illegal_seen=1;
    end
    old_phase=dut.u_traffic.phase_id;old_stage=dut.u_traffic.stage;old_reset=rst;
  end
  function automatic bit body_contains(input integer rot,dx,dy);
    integer lx,ly,ax,ay;
    begin
      case(rot)
        0:begin lx=dx;ly=dy;end
        1:begin lx=-dx;ly=-dy;end
        2:begin lx=dy;ly=-dx;end
        3:begin lx=-dy;ly=dx;end
        4:begin lx=dx-dy;ly=dx+dy;end
        5:begin lx=-dx+dy;ly=-dx-dy;end
        6:begin lx=dx+dy;ly=dy-dx;end
        default:begin lx=-dx-dy;ly=dx-dy;end
      endcase
      ax=(lx<0)?-lx:lx;ay=(ly<0)?-ly:ly;
      if(rot<4)body_contains=ax<=8 && ay<=4 && !(ax==8 && ay==4);
      else body_contains=ax<=11 && ay<=6 && ax+ay<=15;
    end
  endfunction
  task automatic check_occupied_pixels;
    integer a,b,px,py,adx,ady,bx,by,ahx,ahy,bhx,bhy;
    begin
      for(a=0;a<32;a++)if(dut.u_scene.car_active[a])begin
        ahx=(dut.u_scene.car_rot[a]<2)?8:((dut.u_scene.car_rot[a]<4)?4:9);
        ahy=(dut.u_scene.car_rot[a]<2)?4:((dut.u_scene.car_rot[a]<4)?8:9);
        for(b=a+1;b<32;b++)if(dut.u_scene.car_active[b])begin
          bhx=(dut.u_scene.car_rot[b]<2)?8:((dut.u_scene.car_rot[b]<4)?4:9);
          bhy=(dut.u_scene.car_rot[b]<2)?4:((dut.u_scene.car_rot[b]<4)?8:9);
          adx=$signed(dut.u_scene.car_sx[a])-$signed(dut.u_scene.car_sx[b]);
          ady=$signed(dut.u_scene.car_sy[a])-$signed(dut.u_scene.car_sy[b]);
          if(adx>=-(ahx+bhx) && adx<=ahx+bhx && ady>=-(ahy+bhy) && ady<=ahy+bhy)begin
            collision_pairs++;
            for(py=-ahy;py<=ahy;py++)for(px=-ahx;px<=ahx;px++)
              if(body_contains(dut.u_scene.car_rot[a],px,py) && body_contains(dut.u_scene.car_rot[b],px+adx,py+ady))
                $fatal(1,"car occupied pixels intersect s=%0d frame=%0d ids=%0d/%0d xy=%0d,%0d/%0d,%0d progress=%0d/%0d",seconds,frames,a,b,$signed(dut.u_scene.car_sx[a]),$signed(dut.u_scene.car_sy[a]),$signed(dut.u_scene.car_sx[b]),$signed(dut.u_scene.car_sy[b]),$signed(dut.u_scene.car_d[a]),$signed(dut.u_scene.car_d[b]));
          end
        end
        for(b=0;b<8;b++)if(dut.u_scene.ped_vis[b])begin
          adx=$signed(dut.u_scene.car_sx[a])-dut.u_scene.ped_sx[b];
          ady=$signed(dut.u_scene.car_sy[a])-dut.u_scene.ped_sy[b];
          if(adx>=-(ahx+4) && adx<=ahx+4 && ady>=-(ahy+5) && ady<=ahy+5)begin
            for(py=-ahy;py<=ahy;py++)for(px=-ahx;px<=ahx;px++)begin
              bx=px+adx;by=py+ady;
              if(body_contains(dut.u_scene.car_rot[a],px,py) && bx>=-4 && bx<=4 && by>=-5 && by<=5)
                $fatal(1,"car overlaps pedestrian body envelope s=%0d frame=%0d car=%0d ped=%0d",seconds,frames,a,b);
            end
          end
        end
      end
    end
  endtask

  task frame_checks;
    integer lane,route_phase,axis;
    begin
      {fr,fy,fg,fp,fphase,fstage,fcount,fpl,fs,fpr,fpp,fqew,fqns,ffew,ffns,fa}=frame_payload;
      if(dut.scene_reset)return;
      if(dut.scene_epoch!==previous_scene_epoch)begin
        for(integer j=0;j<32;j++)begin previous_active[j]=0;previous_d[j]=0;end
        for(integer j=0;j<8;j++)begin previous_walk[j]=0;previous_pos[j]=0;end
        previous_scene_epoch=dut.scene_epoch;
      end
      check_occupied_pixels();
      for(integer j=0;j<32;j++)begin
        lane=j/4;axis=j/16;route_phase=axis*2+(lane%2);
        if(previous_active[j] && previous_d[j]<=0)begin
          check(dut.u_scene.car_active[j],"waiting object cannot disappear when aggregate queue or phase changes");
          check($signed(dut.u_scene.car_d[j])>=previous_d[j],"waiting object keeps its fixed route and never jumps backward");
        end
        if(previous_active[j] && previous_d[j]>0 && dut.u_scene.car_active[j])
          check($signed(dut.u_scene.car_d[j])==previous_d[j]+2,"committed car preserves progress through queue/light change");
        if(previous_active[j] && previous_d[j]<=0 && dut.u_scene.car_active[j] && $signed(dut.u_scene.car_d[j])>0)begin
          check(fstage==0 && fg[route_phase] && (axis?fqns:fqew)>0,"car launch uses actual frame permission and queue");
          check(!dut.u_scene.ped_axis_busy[axis?0:1] || !(route_phase%2),"left departure cannot overlap its crosswalk pedestrians");
        end
        previous_active[j]=dut.u_scene.car_active[j];previous_d[j]=$signed(dut.u_scene.car_d[j]);
      end
      for(integer j=0;j<8;j++)begin
        if(previous_walk[j] && previous_pos[j]<128)
          check(dut.u_scene.ped_walk[j] && dut.u_scene.ped_pos[j]==previous_pos[j]+1,"admitted pedestrian completes without restart");
        if(!previous_walk[j] && dut.u_scene.ped_walk[j])begin
          check(fstage==0 && fp[j/4] && dut.frame_auxiliary[j/4],"pedestrian launch uses actual frame permission");
          pedestrian_seen[j/4]=1;
        end
        previous_walk[j]=dut.u_scene.ped_walk[j];previous_pos[j]=dut.u_scene.ped_pos[j];
      end
      if(fstage!=0)begin
        check(dut.scene_departed_ew==frame_depart_ew && dut.scene_departed_ns==frame_depart_ns,"yellow/all-red/night prevent new car admission");
        check(dut.scene_ped_toggle==frame_toggle,"yellow/all-red/night prevent new pedestrian admission");
      end
      check(((dut.scene_departed_ew-frame_depart_ew)&255)<=1 && ((dut.scene_departed_ns-frame_depart_ns)&255)<=1,"at most one departure per axis in a frame");
    end
  endtask
  // 101 pixel clocks/frame at a 12k logical seconds divider =59.88Hz.
  // A real frame is 420000 pixels; only inactive/unchanged scan time is skipped.
  initial begin : frame_driver
    force dut.pixel_x=tx;force dut.pixel_y=ty;
    for(integer j=0;j<32;j++)begin previous_active[j]=0;previous_d[j]=0;end
    for(integer j=0;j<8;j++)begin previous_walk[j]=0;previous_pos[j]=0;end
    #3000;
    forever begin
      frame_payload=dut.frame_status;
      frame_depart_ew=dut.scene_departed_ew;frame_depart_ns=dut.scene_departed_ns;frame_toggle=dut.scene_ped_toggle;
      for(i=0;i<=72;i++)begin @(negedge VGA_CLK);tx=i;ty=1;end
      @(posedge VGA_CLK);#1;frame_checks();frames++;
      @(negedge VGA_CLK);tx=0;ty=480;
      @(negedge VGA_CLK);tx=1;ty=0;
      repeat(26)@(negedge VGA_CLK);
    end
  end
  // Inject an already-debounced command immediately after the first real
  // NS batch launch and before its vertical-blank return acknowledgement.
  // This boundary is narrower than an ordinary human key gesture.
  initial begin : launch_before_feedback_request
    wait(dut.u_scene.ped_walk[4]===1'b1);
    @(negedge CLOCK_50);force dut.u_traffic.g_vga_commands.manual_ped=2'b10;
    @(negedge CLOCK_50);release dut.u_traffic.g_vga_commands.manual_ped;
    repeat(100)@(negedge CLOCK_50);
    check(dut.u_traffic.pedestrian_generation_ns==2 && dut.u_traffic.pending_ped[1],
      "request after actual launch survives the older feedback generation");
    while(served_ns==0)@(negedge CLOCK_50);
    repeat(2)@(negedge CLOCK_50);
    check(!dut.u_traffic.pending_ped[1] && dut.scene_ped_generation[15:8]==2,
      "new request clears only after its own real batch launches");
    generation_boundary_complete=1;
  end
  initial begin : scenario
    trace=$fopen("evidence/revision_20261207_175328/vga_v5_integration_seconds.csv","w");
    $fwrite(trace,"second,phase,stage,elapsed,countdown,qew,qns,flowew,flowns,budget,departedew,departedns,scene_busy,feedback_busy,ped_pending\n");
    // A full normal cycle with both parallel pedestrian directions and both
    // left prefixes. Requests use the real board decoder and all CDC feedback.
    wait_phase(0,2);request_ped(1);
    wait_phase(1,1);request_ped(1);
    wait_phase(2,2);request_ped(0);
    wait_phase(3,1);request_ped(0);
    wait_phase(0,1);
    check(vehicle_phase_seen==15,"four actual vehicle phases observed");
    check(generation_boundary_complete,"launch/feedback new-request boundary exercised in real integrated RTL");
    check(pedestrian_seen==3 && served_ew>=2 && served_ns>=2,"both pedestrian directions start and receive actual service");
    check(departures_ew>10 && departures_ns>10,"actual scene departure feedback serviced both axes");
    // Illegal multi-select blocks new KEY0 while traffic/clock/arrivals continue.
    select_group(3);before_reset=reset_commands;before_seconds=seconds;
    KEY[0]=0;repeat(36000)@(negedge CLOCK_50);KEY[0]=1;
    check(reset_commands==before_reset && seconds>=before_seconds+2 && illegal_seen,"illegal multi-selection ignores KEY0 and traffic continues");
    // Request the crossing conflicting with the active EW straight service,
    // obtaining the standalone 8-second pedestrian phase after min vehicle green.
    request_ped(0);wait_phase(4,1);
    // A night plan creates the documented cool-down for the other independent
    // direction; no ordinary vehicle green is created while night is selected.
    select_group(4);press(3);request_ped(1);wait_phase(5,1);
    while(dut.u_traffic.stage!=3)@(negedge CLOCK_50);
    before_ew=departures_ew;before_ns=departures_ns;before_seconds=seconds;
    while(seconds<before_seconds+3)@(negedge CLOCK_50);
    check(departures_ew==before_ew && departures_ns==before_ns,"night flash launches no new vehicles");
    check(independent_seen==3 && night_seen,"both independent 8-second phases and night reached");
    // Default KEY0 resets only controller/object epoch, with pixel PLL alive.
    select_group(0);before_reset=reset_commands;
    press(0);repeat(6000)@(negedge CLOCK_50);
    check(reset_commands==before_reset+1 && dut.pll_locked && !dut.video_reset_sync[1],"one default KEY0 reset preserves PLL/video lock");
    check(dut.frame_auxiliary[11]==dut.live_auxiliary[11] && dut.feedback_valid,"reset epoch completes both CDC directions");
    wait_phase(0,4);select_group(1);press(3);
    wait_phase(2,0);
    check(dut.u_traffic.service_level==2 && dut.u_traffic.countdown==15,"real urgent request reaches NS15 after safe clearance");
    check(!dut.scene_busy,"urgent service starts with old objects cleared");
    $fclose(trace);
    $display("VGA_V5_INTEGRATION_PASS checks=%0d frames=%0d logical_seconds=%0d queue_cycles=%0d departure_tokens=%0d/%0d served=%0d/%0d masks=%b/%b/%b collision_bbox_pairs=%0d",checks,frames,seconds,queue_cycles,departures_ew,departures_ns,served_ew,served_ns,vehicle_phase_seen,pedestrian_seen,independent_seen,collision_pairs);
    $finish;
  end
  initial begin #100000000;$fatal(1,"integration timeout s=%0d phase=%0d stage=%0d",seconds,dut.u_traffic.phase_id,dut.u_traffic.stage);end
endmodule
