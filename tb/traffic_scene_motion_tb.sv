`timescale 1ns/1ps
// Real traffic_scene RTL, real artwork ROM; accelerated idle scanlines only.
// Raster evidence frames scan every active pixel and update y=1 exactly once.
module traffic_scene_motion_tb;
  reg clk=0; always #20 clk=~clk;
  reg reset=1;
  reg [9:0] x=0,y=2;
  reg [3:0] red=15,yellow=0,green=0,priority_pending=0;
  reg [1:0] ped=0,plan=1,service=0,ped_pending=0;
  reg [2:0] phase=0,stage=2;
  reg [5:0] countdown=15;
  reg [7:0] queue_ew=0,queue_ns=0,flow_ew=0,flow_ns=0;
  reg adaptive=0;
  wire [68:0] status={red,yellow,green,ped,phase,stage,countdown,
      plan,service,priority_pending,ped_pending,queue_ew,queue_ns,flow_ew,flow_ns,adaptive};
  reg [31:0] auxiliary=0;
  wire [23:0] rgb;
  wire clearance_busy;
  wire [7:0] departed_ew,departed_ns;
  wire [1:0] ped_service_toggle;
  wire [15:0] ped_service_generation;
  traffic_scene dut(.*);
  integer fd,trace,ix,iy,frame_no,scenario,k,checks=0,images=0;
  integer last_depart_frame[0:1];
  integer batch_count[0:1];
  reg prev_active[0:31];
  integer prev_d[0:31],prev_x[0:31],prev_y[0:31];
  reg prev_walk[0:7];
  integer prev_pos[0:7];
  reg [7:0] seen_ew=0,seen_ns=0;
  reg [1:0] seen_ped=0;
  string base_name,path;
  bit raster;
  bit export_enabled;
  integer collision_pairs=0;

  task automatic reset_scene;
    begin
      @(negedge clk); reset=1; x=0; y=2;
      repeat(3) @(negedge clk);
      reset=0;
      seen_ew=0; seen_ns=0; seen_ped=0;
      last_depart_frame[0]=-100; last_depart_frame[1]=-100;
      batch_count[0]=0;batch_count[1]=0;
      for(integer j=0;j<32;j=j+1)begin
        prev_active[j]=0;prev_d[j]=0;prev_x[j]=0;prev_y[j]=0;
      end
      for(integer j=0;j<8;j=j+1)begin prev_walk[j]=0;prev_pos[j]=0;end
    end
  endtask

  // Independent collision oracle: intersect occupied car-body pixel sets.
  // Headlight beams are decorative; body and outline pixels count as occupied.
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
  task automatic check_collisions;
    integer a,b,px,py,adx,ady,bx,by;
    begin
      for(a=0;a<32;a=a+1)if(dut.car_active[a])
        for(b=a+1;b<32;b=b+1)if(dut.car_active[b])begin
          adx=$signed(dut.car_sx[a])-$signed(dut.car_sx[b]);
          ady=$signed(dut.car_sy[a])-$signed(dut.car_sy[b]);
          if(adx>=-24 && adx<=24 && ady>=-24 && ady<=24)begin
            collision_pairs++;
            for(py=-12;py<=12;py=py+1)for(px=-12;px<=12;px=px+1)begin
              bx=px+adx;by=py+ady;
              if(body_contains(dut.car_rot[a],px,py) && body_contains(dut.car_rot[b],bx,by))
                $fatal(1,"car bodies intersect scenario=%0d frame=%0d ids=%0d/%0d xy=%0d,%0d/%0d,%0d progress=%0d/%0d",scenario,frame_no,a,b,$signed(dut.car_sx[a]),$signed(dut.car_sy[a]),$signed(dut.car_sx[b]),$signed(dut.car_sy[b]),$signed(dut.car_d[a]),$signed(dut.car_d[b]));
            end
          end
        end
    end
  endtask

  task automatic check_frame;
    integer axis,delta;
    begin
      check_collisions();
      for(integer j=0;j<32;j=j+1)begin
        if(prev_active[j] && prev_d[j]>0)begin
          if(dut.car_active[j])begin
            if($signed(dut.car_d[j])!=prev_d[j]+2)
              $fatal(1,"committed car reset/stopped scenario=%0d frame=%0d id=%0d old=%0d new=%0d",scenario,frame_no,j,prev_d[j],$signed(dut.car_d[j]));
          end else if(!(prev_x[j]<-12 || prev_x[j]>491 || prev_y[j]<12 || prev_y[j]>464))
            $fatal(1,"car removed before full exit scenario=%0d frame=%0d id=%0d x=%0d y=%0d",scenario,frame_no,j,prev_x[j],prev_y[j]);
          checks++;
        end
        if(prev_active[j] && prev_d[j]<=0 && dut.car_active[j] && $signed(dut.car_d[j])>0)begin
          axis=j/16;
          if(!green[{axis[0],j[2]}] || (axis ? queue_ns : queue_ew)==0)
            $fatal(1,"unauthorized departure scenario=%0d frame=%0d id=%0d",scenario,frame_no,j);
          if(frame_no-last_depart_frame[axis]<30)
            $fatal(1,"departure rate exceeded axis=%0d frame=%0d previous=%0d",axis,frame_no,last_depart_frame[axis]);
          last_depart_frame[axis]=frame_no; checks++;
        end
        $fwrite(trace,"car,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
          scenario,frame_no,phase,stage,j,dut.car_active[j],$signed(dut.car_d[j]),
          $signed(dut.car_sx[j]),$signed(dut.car_sy[j]),dut.car_rot[j],queue_ew,queue_ns);
        prev_active[j]=dut.car_active[j];prev_d[j]=$signed(dut.car_d[j]);
        prev_x[j]=$signed(dut.car_sx[j]);prev_y[j]=$signed(dut.car_sy[j]);
      end
      for(integer j=0;j<8;j=j+1)begin
        if(prev_walk[j] && prev_pos[j]<128)begin
          if(!dut.ped_walk[j] || dut.ped_pos[j]!=prev_pos[j]+1)
            $fatal(1,"pedestrian reset/disappeared scenario=%0d frame=%0d id=%0d old=%0d new=%0d",scenario,frame_no,j,prev_pos[j],dut.ped_pos[j]);
          checks++;
        end
        if(!prev_walk[j] && dut.ped_walk[j])begin
          if(!ped[j/4] || !auxiliary[j/4] || dut.ped_pos[j]!=1)
            $fatal(1,"unauthorized pedestrian start");
          checks++;
        end
        $fwrite(trace,"ped,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",
          scenario,frame_no,phase,stage,j,dut.ped_vis[j],dut.ped_pos[j],
          dut.ped_sx[j],dut.ped_sy[j],dut.ped_walk[j],ped,ped_pending);
        prev_walk[j]=dut.ped_walk[j];prev_pos[j]=dut.ped_pos[j];
      end
      delta=(departed_ew-seen_ew)&255;
      queue_ew=(delta>queue_ew)?0:queue_ew-delta;
      delta=(departed_ns-seen_ns)&255;
      queue_ns=(delta>queue_ns)?0:queue_ns-delta;
      seen_ew=departed_ew;seen_ns=departed_ns;
      auxiliary[29:28]=departed_ew[1:0];
      auxiliary[31:30]=departed_ns[1:0];
      if(ped_service_toggle!=seen_ped)begin
        for(integer a=0;a<2;a=a+1)if(ped_service_toggle[a]!=seen_ped[a])begin
          batch_count[a]++;
          // A new request arrives after animation launch but before its feedback
          // is consumed. Its newer generation must survive the old served tag.
          if(scenario>=4 && scenario<6 && frame_no==10)begin
            if(a==0)auxiliary[19:12]=8'd2;else auxiliary[27:20]=8'd2;
          end
          if((a?ped_service_generation[15:8]:ped_service_generation[7:0]) ==
             (a?auxiliary[27:20]:auxiliary[19:12]))ped_pending[a]=0;
          else if(frame_no!=10)$fatal(1,"served generation mismatch");
        end
        seen_ped=ped_service_toggle;
      end
    end
  endtask

  task automatic frame(input bit export_pixels);
    begin
      if(export_pixels && export_enabled)begin
        path=$sformatf("evidence/revision_20261207_175328/motion/%s_f%0d.ppm",base_name,frame_no);
        fd=$fopen(path,"wb");
        if(!fd)$fatal(1,"cannot create %s",path);
        $fwrite(fd,"P6\n640 480\n255\n");
        for(iy=0;iy<480;iy=iy+1)for(ix=0;ix<640;ix=ix+1)begin
          @(negedge clk); x=ix;y=iy;
          @(posedge clk);#1;
          $fwrite(fd,"%c%c%c",rgb[23:16],rgb[15:8],rgb[7:0]);
        end
        $fclose(fd);images++;
        $display("MOTION_FRAME %s scenario=%0d frame=%0d",path,scenario,frame_no);
      end else begin
        for(ix=0;ix<=72;ix=ix+1)begin
          @(negedge clk);x=ix;y=1;@(posedge clk);#1;
        end
      end
      @(negedge clk);x=0;y=2;
      check_frame();
    end
  endtask

  initial begin
    export_enabled=!$test$plusargs("NO_RASTER");
    if($test$plusargs("UI_ONLY")) trace=$fopen("evidence/revision_20261207_175328/motion/objects_ui.csv","w");
    else if($test$plusargs("TAIL_ONLY")) trace=$fopen("evidence/revision_20261207_175328/motion/objects_ped_ui.csv","w");
    else trace=$fopen("evidence/revision_20261207_175328/motion/objects.csv","w");
    if(!trace)$fatal(1,"cannot create motion trace");
    $fwrite(trace,"kind,scenario,frame,phase,stage,id,visible,progress,x,y,orientation_or_walk,qew_or_ped,qns_or_pending\n");
    for(scenario=(($test$plusargs("TAIL_ONLY") || $test$plusargs("UI_ONLY"))?4:0);scenario<4;scenario=scenario+1)begin
      phase=scenario;stage=0;countdown=15;red=15;yellow=0;green=0;ped=0;ped_pending=0;auxiliary=(4<<2)|(2<<5)|(1<<7);
      queue_ew=(scenario<2)?8:0;queue_ns=(scenario>=2)?8:0;
      base_name=$sformatf("vehicle_phase%0d",scenario);
      reset_scene();green=4'b0001<<scenario;red=~green;
      for(frame_no=0;frame_no<270;frame_no=frame_no+1)begin
        if(frame_no==65)begin green=0;yellow=4'b0001<<scenario;stage=1;countdown=3;end
        if(frame_no==66)begin queue_ew=0;queue_ns=0;end
        if(frame_no==100)begin yellow=0;red=15;stage=2;countdown=1;end
        if(stage==0)countdown=15-(frame_no/60);
        raster=(frame_no==0 || frame_no==15 || frame_no==57 || frame_no==165 || frame_no==269 ||
                ((scenario==1 || scenario==3) && frame_no>=54 && frame_no<=60));
        frame(raster);
      end
      if(clearance_busy)$fatal(1,"vehicle phase %0d did not clear",scenario);
      if((scenario<2?departed_ew:departed_ns)<2)$fatal(1,"insufficient departures");
      $display("VEHICLE_MOTION_PASS phase=%0d departed_ew=%0d departed_ns=%0d",scenario,departed_ew,departed_ns);
    end
    for(scenario=($test$plusargs("UI_ONLY")?6:4);scenario<6;scenario=scenario+1)begin
      phase=scenario;stage=0;countdown=8;red=15;yellow=0;green=0;ped=0;ped_pending=1<<(scenario-4);
      auxiliary=(2<<2)|(2<<5)|(1<<7);queue_ew=0;queue_ns=0;base_name=$sformatf("pedestrian_axis%0d",scenario-4);
      if(scenario==4)auxiliary[19:12]=1;else auxiliary[27:20]=1;
      reset_scene();
      for(frame_no=0;frame_no<280;frame_no=frame_no+1)begin
        if(frame_no==10)begin ped=1<<(scenario-4);auxiliary[1:0]=ped;end
        if(frame_no==30)begin ped=0;auxiliary[1:0]=0;stage=2;countdown=1;end
        if(frame_no==50)begin ped=1<<(scenario-4);auxiliary[1:0]=ped;stage=0;countdown=8;end
        if(stage==0 && frame_no>=50)countdown=8-((frame_no-50)/60);
        if(frame_no==60)ped_pending=1<<(scenario-4); // next request while first batch walks
        raster=(frame_no==1 || frame_no==10 || (frame_no>=71 && frame_no<=73) || frame_no==136 || frame_no==141 || frame_no==275);
        frame(raster);
      end
      if(clearance_busy)$fatal(1,"pedestrian axis did not clear");
      if(ped_service_toggle[scenario-4]!==0)$fatal(1,"expected exactly two completed batch admissions");
      if(batch_count[scenario-4]!=2 || ped_pending!=0)$fatal(1,"pedestrian request lost/repeated");
      $display("PEDESTRIAN_MOTION_PASS axis=%0d",scenario-4);
    end
    // Night flashing cannot launch a queued vehicle, and green without a request creates no walkers.
    scenario=6;phase=0;stage=3;red=15;yellow=15;green=0;ped=3;ped_pending=0;auxiliary=3;
    queue_ew=8;queue_ns=8;reset_scene();
    for(frame_no=0;frame_no<100;frame_no=frame_no+1)frame(0);
    if(departed_ew || departed_ns || clearance_busy || ped_service_toggle)
      $fatal(1,"night/no-request start violation");
    // Command-card evidence covers every decoder group and illegal multi-select.
    for(scenario=7;scenario<13;scenario=scenario+1)begin
      phase=0;stage=2;countdown=1;red=15;yellow=0;green=0;ped=0;ped_pending=0;
      queue_ew=0;queue_ns=0;auxiliary=((scenario-7)<<2)|(2<<5)|(1<<7);
      base_name=$sformatf("ui_group%0d",scenario-7);frame_no=0;
      reset_scene();frame(1);
    end
    // A single waiting straight car keeps its identity and route when a
    // left-turn signal starts; it departs only on its own later straight green.
    if(!$test$plusargs("TAIL_ONLY") && !$test$plusargs("UI_ONLY"))begin
      scenario=13;phase=0;stage=2;countdown=1;red=15;yellow=0;green=0;ped=0;ped_pending=0;
      queue_ew=1;queue_ns=0;auxiliary=(4<<2)|(1<<5);base_name="single_waiting_route";
      reset_scene();
      for(frame_no=0;frame_no<370;frame_no=frame_no+1)begin
        if(frame_no==1)begin phase=1;stage=0;countdown=15;green=2;red=~green;end
        if(frame_no==120)begin phase=0;stage=0;countdown=15;green=1;red=~green;end
        frame(frame_no==0 || frame_no==1 || frame_no==119 || frame_no==120 || frame_no==180 || frame_no==369);
        if(frame_no<120 && (!dut.car_active[0] || $signed(dut.car_d[0])!=0 || departed_ew!=0))
          $fatal(1,"single waiting car disappeared/changed route on left green frame=%0d",frame_no);
        if(frame_no<120)begin
          for(integer j=1;j<16;j=j+1)if(dut.car_active[j])$fatal(1,"single queue duplicated/changed lanes id=%0d",j);
          checks++;
        end
      end
      if(departed_ew!=1 || clearance_busy)$fatal(1,"single straight car did not finish its route");
      $display("WAITING_ROUTE_PERSISTENCE_PASS frames=370 departures=1");
    end
    $fclose(trace);
    $display("TRAFFIC_SCENE_MOTION_PASS checks=%0d collision_pairs=%0d raster_frames=%0d continuous_frames=%0d",checks,collision_pairs,images,$test$plusargs("UI_ONLY")?106:($test$plusargs("TAIL_ONLY")?666:2116));
    $finish;
  end
  initial begin #2000000000;$fatal(1,"motion timeout");end
endmodule
