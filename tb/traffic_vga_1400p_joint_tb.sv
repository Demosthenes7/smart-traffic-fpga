`timescale 1ns/1fs
`default_nettype none
// Actual backend + actual frontend, asynchronous physical clock periods.
// Only FE scan coordinates are accelerated. No backend/status/CDC bus is forced.
module traffic_vga_1400p_joint_tb;
  reg sys_clk=0,pixel_clk=0,video_reset=1;
  always #10 sys_clk=~sys_clk;
  always #4.950495 pixel_clk=~pixel_clk;
  reg [3:0] KEY=14;reg [9:0] SW=0;
  wire [9:0] LEDR;wire [6:0] HEX0,HEX1,HEX2,HEX3,HEX4,HEX5;
  wire [68:0] live_status;wire [63:0] live_ext;
  wire [23:0] dac_rgb;wire dac_blank_n,hsync,vsync_n;
  // One fast physics frame is235 pixel clocks =2326.732650ns.
  // round(60 * frame_period /20ns) =6980 system clocks/logical second.
  // This preserves about60 animation frames/logic-second with the real
  //50MHz/101MHz clocks and the DUT's own timebase (no forced clock enables).
  localparam integer SIM_CLK_HZ=6980;
  localparam integer KEY_STABLE_CLOCKS=(35*SIM_CLK_HZ+999)/1000;
  traffic_smart #(.CLK_HZ(SIM_CLK_HZ),.ENABLE_AI(0),.VGA_MODE(1)) backend(
    .CLOCK_50(sys_clk),.KEY(KEY),.SW(SW),.LEDR(LEDR),
    .HEX0(HEX0),.HEX1(HEX1),.HEX2(HEX2),.HEX3(HEX3),.HEX4(HEX4),.HEX5(HEX5),
    .video_status(live_status),.video_ext(live_ext));
  vga_frontend_1400p fe(.sys_clk(sys_clk),.pixel_clk(pixel_clk),.video_reset(video_reset),
    .live_status(live_status),.live_ext(live_ext),.dac_rgb(dac_rgb),
    .dac_blank_n(dac_blank_n),.hsync(hsync),.vsync_n(vsync_n));
  reg [10:0] tx=1399,ty=1049;
  reg pause_request=0,pause_ack=0,render_only=0,completed=0;
  reg one_ew_mode=0,one_ew_mismatch_seen=0;
  integer checks=0,frames=0,captures=0,backend_seconds=0,manual_commands=0;
  integer trace,events,fd,i,j,ix,iy,guard;
  reg first_green_checked=0,yellow_seen=0,allred_after_green=0,left_seen=0,ns_seen=0;
  reg [3:0] backend_queue_seen=0,frontend_class_seen=0;
  reg [5:0] night_steps_seen=0;reg night_wrap_seen=0,night_clean=0;
  reg [2:0] previous_night_step=0;
  integer maximum_night_entities=0;
  integer backend_tokens[0:3],held_tokens[0:3],seen_tokens[0:3],crossed[0:3],baseline[0:3];
  integer crossing_this_frame[0:3];
  reg ledger_valid=0,ledger_epoch=0;
  reg [3:0] seen_depart=0;
  reg previous_active[0:71];integer previous_d[0:71],prior_frame_d[0:71];
  reg [132:0] packet;
  reg [3:0] fr,fy,fg,fprio;
  reg [1:0] fp,fplan,fservice,fpped;
  reg [2:0] fphase,fstage;
  reg [5:0] fcount;
  reg [7:0] fqew,fqns,ffew,ffns;reg fadapt;
  reg [63:0] frame_ext;
  function integer movement(input integer id);
    integer lane;
    begin lane=id/6;if(lane<6)movement=(lane==0||lane==3)?1:0;
      else movement=(lane==6||lane==9)?3:2;end
  endfunction
  function integer active_cars;
    integer n;
    begin active_cars=0;for(n=0;n<72;n++)if(fe.u_scene.car_active[n])active_cars++;end
  endfunction
  function integer active_peds;
    integer n;
    begin active_peds=0;for(n=0;n<32;n++)if(fe.u_scene.ped_state[n]!=0)active_peds++;end
  endfunction
  task check(input bit ok,input string message);
    begin checks++;if(!ok)begin
      $display("JOINT_FAIL frame=%0d backend_second=%0d snapshot=%034h: %s",frames,backend_seconds,fe.frame_snapshot,message);
      $fatal(1,"joint backend/frontend assertion");
    end end
  endtask
  // Capture the exact pre-edge bus that the real source handshake samples.
  // Token totals are observation metadata; they never drive the design.
  always @(posedge sys_clk)begin : source_observer
    reg [132:0] source_bus;
    reg taking,old_rst,old_tick;
    reg [3:0] old_dep;
    reg [2:0] old_stage;
    integer source_counts[0:3];
    source_bus={live_ext,live_status};taking=(fe.request_sync[1]!=fe.ack);
    old_rst=backend.rst;old_tick=backend.sec_tick;old_dep=backend.depart_toggle;old_stage=backend.stage;
    for(integer n=0;n<4;n++)source_counts[n]=backend_tokens[n];
    #0.001;
    if(taking)begin
      check(fe.held_snapshot===source_bus,"133-bit source capture differs from actual complete backend bus");
      for(integer n=0;n<4;n++)held_tokens[n]=source_counts[n];
      captures++;
    end
    if(old_rst)begin
      backend_seconds=0;for(integer n=0;n<4;n++)backend_tokens[n]=0;
    end else begin
      if(old_tick)backend_seconds++;
      if(backend.arrival_pulse)manual_commands++;
      for(integer n=0;n<4;n++)if(backend.depart_toggle[n]!=old_dep[n] && old_stage!=3)begin
        backend_tokens[n]++;
        $fwrite(events,"backend,%0t,%0d,%0d,%0d,%0d,%0d\n",$time,backend_seconds,n,backend_tokens[n],backend.phase_id,backend.stage);
      end
      check(backend.queue_ew=={2'd0,backend.q_ew_str}+{2'd0,backend.q_ew_lft} &&
            backend.queue_ns=={2'd0,backend.q_ns_str}+{2'd0,backend.q_ns_lft},"actual backend aggregate count");
      if(backend.q_ew_str>0)backend_queue_seen[0]=1;
      if(backend.q_ew_lft>0)backend_queue_seen[1]=1;
      if(backend.q_ns_str>0)backend_queue_seen[2]=1;
      if(backend.q_ns_lft>0)backend_queue_seen[3]=1;
    end
  end
  // Every pixel-domain update must be exactly the real held source bus, or
  // retain the previous whole frame while its ack is pending.
  always @(posedge pixel_clk)begin : frame_observer
    reg [132:0] before_frame,before_held;
    reg take_frame,reset_before;
    before_frame=fe.frame_snapshot;before_held=fe.held_snapshot;
    take_frame=(fe.ack_sync[1]==fe.request);reset_before=video_reset;
    #0.001;
    if(reset_before)check(fe.frame_snapshot===133'd0,"video reset frame state");
    else if(take_frame)check(fe.frame_snapshot===before_held,"133-bit destination snapshot torn/stale");
    else check(fe.frame_snapshot===before_frame,"frame changed without its complete ack");
  end
  // Independent grant trace records both sides of the actual stop-line update.
  always @(posedge pixel_clk)begin : grant_observer
    integer object_id,old_d,old_credit,m;
    reg grant;
    object_id=0;old_d=0;old_credit=0;m=0;grant=0;
    if(!video_reset && ty==1 && tx>=16 && tx<88)begin
      object_id=tx-16;m=movement(object_id);
      old_d=$signed(fe.u_scene.car_d[object_id]);old_credit=fe.u_scene.dep_credit[m];
      grant=fe.u_scene.car_active[object_id] && fe.u_scene.u_release_now;
    end
    #0.001;
    if(grant)begin
      $display("JOINT_REAL_GRANT frame=%0d second=%0d id=%0d movement=%0d old_d=%0d new_d=%0d credit_before=%0d credit_after=%0d actual_cross=%0d",frames,backend_seconds,object_id,m,old_d,$signed(fe.u_scene.car_d[object_id]),old_credit,fe.u_scene.dep_credit[m],old_d<=0 && $signed(fe.u_scene.car_d[object_id])>0);
      $fwrite(events,"grant,%0t,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",$time,backend_seconds,m,object_id,old_d,$signed(fe.u_scene.car_d[object_id]),old_credit,fe.u_scene.dep_credit[m]);
    end
  end
  task decode_packet;
    begin
      packet=fe.frame_snapshot;frame_ext=packet[132:69];
      {fr,fy,fg,fp,fphase,fstage,fcount,fplan,fservice,fprio,fpped,fqew,fqns,ffew,ffns,fadapt}=packet[68:0];
      check(frame_ext[63:54]==0 && frame_ext[5:0]>=1 && fcount<=frame_ext[5:0],"real frame phase_total/reserved fields");
      check(fqew=={2'd0,frame_ext[29:24]}+{2'd0,frame_ext[35:30]} &&
            fqns=={2'd0,frame_ext[41:36]}+{2'd0,frame_ext[47:42]},"four-class frame aggregates remain exact");
      if(!ledger_valid || frame_ext[23]!=ledger_epoch)begin
        ledger_valid=1;ledger_epoch=frame_ext[23];seen_depart=frame_ext[53:50];
        for(integer n=0;n<4;n++)begin seen_tokens[n]=0;crossed[n]=0;baseline[n]=held_tokens[n];end
        for(integer n=0;n<72;n++)begin previous_active[n]=0;previous_d[n]=0;end
      end else if(!render_only)begin
        if(fstage==3)begin
          for(integer n=0;n<4;n++)check(seen_tokens[n]==crossed[n],"entering night discarded an unmatched actual daytime departure");
          for(integer n=0;n<4;n++)begin baseline[n]=held_tokens[n];seen_tokens[n]=0;crossed[n]=0;end
        end else begin
          for(integer n=0;n<4;n++)begin
            if(frame_ext[50+n]!=seen_depart[n])seen_tokens[n]++;
            check(held_tokens[n]-baseline[n]==seen_tokens[n],"real source departure events aliased before scene consumption");
          end
        end
        seen_depart=frame_ext[53:50];
      end
      for(integer n=0;n<4;n++)crossing_this_frame[n]=0;
    end
  endtask
  task check_physics;
    integer m,population,expected_credit;
    begin
      check(fe.frame_snapshot===packet,"frame changed in active physics scan without VBLANK");
      for(integer n=0;n<72;n++)begin
        m=movement(n);prior_frame_d[n]=previous_d[n];
        if(fe.u_scene.car_active[n])frontend_class_seen[m]=1;
        if(previous_active[n] && previous_d[n]<=0 && fe.u_scene.car_active[n] && $signed(fe.u_scene.car_d[n])>0)begin
          crossing_this_frame[m]++;crossed[m]++;
          check(fg[m] && fstage!=3,"real car crossed its stop line without the frame's green");
          $fwrite(events,"crossing,%0t,%0d,%0d,%0d,%0d,%0d\n",$time,backend_seconds,m,crossed[m],n,$signed(fe.u_scene.car_d[n]));
        end
        previous_active[n]=fe.u_scene.car_active[n];previous_d[n]=$signed(fe.u_scene.car_d[n]);
      end
      if(!render_only && fstage!=3)for(integer n=0;n<4;n++)begin
        expected_credit=seen_tokens[n]-crossed[n];
        if((expected_credit!=fe.u_scene.dep_credit[n] || crossed[n]>seen_tokens[n]) && (!one_ew_mode || !one_ew_mismatch_seen))begin
          $display("JOINT_CREDIT_MISMATCH frame=%0d second=%0d mvt=%0d seen_backend=%0d true_crossings=%0d expected_credit=%0d actual_credit=%0d packet_phase=%0d stage=%0d green=%b dep=%b",frames,backend_seconds,n,seen_tokens[n],crossed[n],expected_credit,fe.u_scene.dep_credit[n],fphase,fstage,fg,frame_ext[53:50]);
          for(integer c=0;c<72;c++)if(movement(c)==n && fe.u_scene.car_active[c])
            $display("CREDIT_OBJECT id=%0d prior_d=%0d d=%0d xy=%0d,%0d",c,prior_frame_d[c],$signed(fe.u_scene.car_d[c]),$signed(fe.u_scene.car_sx[c]),$signed(fe.u_scene.car_sy[c]));
          if(one_ew_mode)one_ew_mismatch_seen=1;
        end
        if(!one_ew_mode)check(expected_credit==fe.u_scene.dep_credit[n] && crossed[n]<=seen_tokens[n],"departure credit was lost/consumed without an actual stopline crossing");
      end
      if(fstage==0 && fphase==0 && fcount==frame_ext[5:0] && !first_green_checked)begin
        check(fg==1 && fp==1,"initial EW straight and real ped0 must run together");
        check(fe.u_scene.bar_fill_w==1000,"first real phase second must show a 100 percent bar");
        first_green_checked=1;
        $display("JOINT_INITIAL_PASS count=%0d total=%0d bar=%0d",fcount,frame_ext[5:0],fe.u_scene.bar_fill_w);
      end
      if(first_green_checked && fstage==1)yellow_seen=1;
      if(yellow_seen && fstage==2)allred_after_green=1;
      if(fstage==0 && fphase==1)left_seen=1;
      if(fstage==0 && fphase==2)ns_seen=1;
      if(fstage==3)begin
        population=active_cars()+active_peds()+fe.u_scene.night_active;
        if(active_cars()+active_peds()==0)night_clean=1;
        if(night_clean)begin
          if(population>maximum_night_entities)maximum_night_entities=population;
          check(population<=1,"night lone-actor loop has multiple active entities");
          if(fe.u_scene.night_active)night_steps_seen[fe.u_scene.night_step]=1;
          if(previous_night_step==5 && fe.u_scene.night_step==0)night_wrap_seen=1;
        end
        previous_night_step=fe.u_scene.night_step;
        check(fe.u_scene.manual_pending==0,"night real KEY3 toggle left a daytime manual pending object");
      end
      $fwrite(trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%034h\n",frames,backend_seconds,fphase,fstage,fcount,frame_ext[5:0],fqew,fqns,active_cars(),active_peds(),seen_tokens[0],crossed[0],fe.u_scene.dep_credit[0],seen_tokens[1],crossed[1],fe.u_scene.dep_credit[1],fe.u_scene.night_step,fe.u_scene.night_active,packet);
    end
  endtask
  task fast_frame;
    begin
      @(negedge pixel_clk);tx=0;ty=1050;
      @(negedge pixel_clk);tx=1399;ty=1049;
      repeat(16)@(negedge pixel_clk);
      check(fe.ack_sync[1]==fe.request,"real VBLANK request did not complete");
      decode_packet();
      for(integer px=0;px<216;px++)begin @(negedge pixel_clk);tx=px;ty=1;end
      @(posedge pixel_clk);#0.001;check_physics();frames++;
      @(negedge pixel_clk);tx=1399;ty=1049;
    end
  endtask
  initial begin : coordinate_driver
    force fe.pixel_x=tx;force fe.pixel_y=ty;
    wait(!video_reset);
    forever begin
      if(pause_request)begin pause_ack=1;wait(!pause_request);pause_ack=0;end
      fast_frame();
    end
  end
  task sys_clocks(input integer n);begin repeat(n)@(negedge sys_clk);end endtask
  task manual_car(input integer direction);
    integer target_frame;
    begin
      @(negedge sys_clk);SW[3]=direction;sys_clocks(4);KEY[3]=0;sys_clocks(KEY_STABLE_CLOCKS);KEY[3]=1;sys_clocks(KEY_STABLE_CLOCKS);
      target_frame=frames+2;while(frames<target_frame)@(negedge pixel_clk);
    end
  endtask
  task dump_frame(input string path);
    reg [132:0] captured;
    integer image;
    begin
      captured=fe.frame_snapshot;image=$fopen(path,"wb");check(image!=0,"cannot open joint P6 output");
      $fwrite(image,"P6\n1400 1050\n255\n");
      for(integer ry=0;ry<1050;ry++)begin
        for(integer rx=0;rx<1403;rx++)begin
          @(negedge pixel_clk);tx=(rx<1400)?rx:1399;ty=ry;
          @(posedge pixel_clk);#0.001;
          if(rx>=3)$fwrite(image,"%c%c%c",fe.u_scene.rgb[23:16],fe.u_scene.rgb[15:8],fe.u_scene.rgb[7:0]);
        end
        check(fe.frame_snapshot===captured,"visible-only raster altered its real captured frame");
      end
      $fclose(image);$display("JOINT_P6 %s snapshot=%034h",path,captured);
    end
  endtask
  initial begin : scenario
    one_ew_mode=$test$plusargs("ONE_EW");
    trace=$fopen(one_ew_mode?"joint-one-ew-frames.csv":"joint-frames.csv","w");
    events=$fopen(one_ew_mode?"joint-one-ew-events.csv":"joint-events.csv","w");
    for(integer n=0;n<4;n++)begin backend_tokens[n]=0;held_tokens[n]=0;seen_tokens[n]=0;crossed[n]=0;baseline[n]=0;end
    for(integer n=0;n<72;n++)begin previous_active[n]=0;previous_d[n]=0;end
    sys_clocks(5);KEY=15;repeat(5)@(negedge pixel_clk);video_reset=0;
    wait(first_green_checked);
    if(one_ew_mode)begin
      // One real manual straight arrival, no automatic arrivals. Permit readiness
      // latency through the complete current green, then require one actual crossing.
      manual_car(0);
      while(!yellow_seen)@(negedge pixel_clk);
      $display("JOINT_ONE_EW_FINAL manual_commands=%0d real_backend_tokens=%0d captured_tokens=%0d actual_crossings=%0d credit=%0d mismatch_seen=%0d",manual_commands,backend_tokens[0],seen_tokens[0],crossed[0],fe.u_scene.dep_credit[0],one_ew_mismatch_seen);
      check(manual_commands==1 && backend_tokens[0]==1 && seen_tokens[0]==1 && crossed[0]==1 && fe.u_scene.dep_credit[0]==0 && !one_ew_mismatch_seen,"one actual EW departure token failed to produce one crossing during the entire green");
      completed=1;$display("JOINT_ONE_EW_PASS");$finish;
    end
    @(negedge sys_clk);SW[6:5]=1;SW[8:7]=1;
    repeat(3)manual_car(0);repeat(3)manual_car(1);
    while(backend_queue_seen!=15 || frontend_class_seen!=15)@(negedge pixel_clk);
    check(manual_commands>=6,"real debounced KEY3 commands missing");
    while(!(yellow_seen && allred_after_green && left_seen && ns_seen))@(negedge pixel_clk);
    @(negedge sys_clk);SW[1:0]=2;
    while(!(night_steps_seen==63 && night_wrap_seen))@(negedge pixel_clk);
    manual_car(0);manual_car(1);
    repeat(3)begin integer target;target=frames+1;while(frames<target)@(negedge pixel_clk);end
    check(maximum_night_entities<=1 && captures>100,"full real night loop and coherent handshakes missing");
    // Evidence is last. Clocks keep running while visible-only coordinates hold
    // the naturally captured real frame; no backend or CDC payload is forced.
    render_only=1;
    while(!(fe.u_scene.night_active && fe.u_scene.night_sx>100 && fe.u_scene.night_sx<950 && fe.u_scene.night_sy>80 && fe.u_scene.night_sy<1000))@(negedge pixel_clk);
    pause_request=1;wait(pause_ack);dump_frame("evidence/1400p/joint-night-showcase.ppm");pause_request=0;wait(!pause_ack);
    @(negedge sys_clk);KEY=14;SW=0;sys_clocks(50);KEY=15;
    while(backend.rst!==0)@(negedge sys_clk);
    repeat(3)manual_car(1);
    while(!(fe.u_scene.stage==0 && fe.u_scene.phase_id==0 && fe.u_scene.ped_green[0] && fe.u_scene.countdown==fe.u_scene.phase_total && active_cars()>0))@(negedge pixel_clk);
    pause_request=1;wait(pause_ack);dump_frame("evidence/1400p/joint-day-concurrent.ppm");
    $fclose(trace);$fclose(events);completed=1;
    $display("TRAFFIC_VGA_1400P_JOINT_PASS checks=%0d frames=%0d captures=%0d night_steps=%b max_night_entities=%0d",checks,frames,captures,night_steps_seen,maximum_night_entities);
    $finish;
  end
  initial begin #100000000;$fatal(1,"joint watchdog frame=%0d backend_second=%0d",frames,backend_seconds);end
endmodule
`default_nettype wire
