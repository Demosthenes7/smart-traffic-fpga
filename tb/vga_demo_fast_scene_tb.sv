`timescale 1ns/1ps
`default_nettype none
// Directed frontend-only contract bench. The complete real serial RTL physics,
// R160 projection, 72 independent cars and all 32 pedestrians execute unchanged.
// Backend end-to-end timing/CDC is covered separately by the joint benches.
module vga_demo_fast_scene_tb;
  reg clk=0, reset=1;
  reg [10:0] x=0,y=0;
  reg [68:0] status=0;
  reg [63:0] ext=0;
  wire [23:0] rgb;
  always #5 clk=~clk;
  traffic_scene dut(.clk(clk),.reset(reset),.x(x),.y(y),.status(status),.ext(ext),.rgb(rgb));
  integer errors=0,checks=0,frames=0,case_id=0;
  integer crossings=0,credit_consumptions=0,negative_crossings=0;
  integer total_crossings=0,total_completions=0,pair_checks=0,min_d2=2147483647;
  integer crossings_at_green_end=0,frames_with_both_on_arc=0;
  integer ped_starts=0,ped_completions=0,ped_approach_steps=0,ped_walk_steps=0,ped_clear_steps=0;
  integer ped_actor_seen=0;
  integer trace,summary,pedtrace;
  reg [31:0] all_approached=0,all_crossed=0,all_completed=0;
  integer ped_prev_state[0:31],ped_prev_prog[0:31];
  reg previous_active[0:71],launched[0:71];
  integer previous_d[0:71],previous_x[0:71],previous_y[0:71];
  reg [5:0] milestones[0:71];
  function [68:0] make_status;
    input [3:0] vr,vy,vg;
    input [1:0] pg;
    input [2:0] pid,stg;
    input [5:0] cd;
    input [1:0] plan,svc;
    input [3:0] pp;
    input [1:0] ped;
    input [7:0] qew,qns,few,fns;
    input adaptive;
    begin make_status={vr,vy,vg,pg,pid,stg,cd,plan,svc,pp,ped,qew,qns,few,fns,adaptive};end
  endfunction
  task check(input bit ok,input string what);
    begin checks++;if(!ok)begin errors++;$display("FAST_SCENE_FAIL case=%0d frame=%0d: %s",case_id,frames,what);$fatal(1,"frontend fast assertion");end end
  endtask
  function integer movement(input integer id);
    integer lane;
    begin lane=id/6;if(lane<6)movement=(lane==0||lane==3)?1:0;
      else movement=(lane==6||lane==9)?3:2;end
  endfunction
  // Observe the real commit beat, not a separately reconstructed trajectory.
  // A consumed credit must coincide with a strictly-positive new stop-line d.
  always @(posedge clk)begin : commit_observer
    integer id,old_d,old_credit,m;
    reg act,release_now;
    if(!reset && dut.seeded && y==1051 && x>=16 && x<592 && x[2:0]==7)begin
      id=dut.u_idx_r;old_d=$signed(dut.cur_d_r);act=dut.cur_act_r;
      m=dut.u_mvt_r;old_credit=dut.dep_credit[m];release_now=dut.u_release_now;
      #1;
      if(act && dut.car_active[id] && old_d<=0 && $signed(dut.car_d[id])>0)begin
        crossings++;total_crossings++;
        check(release_now,"actual stop-line crossing without release condition");
        check(old_credit>0 && dut.dep_credit[m]==old_credit-1,"actual stop-line crossing did not consume exactly one credit");
        if(old_d<0)negative_crossings++;
      end
      if(release_now && act)begin
        credit_consumptions++;
        check(dut.car_active[id] && old_d<=0 && $signed(dut.car_d[id])>0,"credit consumed without actual positive crossing");
      end
    end
  end
  task step_frame;
    integer k;
    begin
      for(k=0;k<=592;k++)begin @(negedge clk);y=1051;x=k;end
      for(k=0;k<=291;k++)begin @(negedge clk);y=1052;x=k;end
      for(k=0;k<=67;k++)begin @(negedge clk);y=1053;x=k;end
      @(negedge clk);y=0;x=0;
      @(posedge clk);#2;frames++;
    end
  endtask
  task reset_scene;
    begin
      @(negedge clk);reset=1;x=0;y=0;status=0;ext=0;ext[56]=1;
      repeat(4)@(negedge clk);reset=0;
      crossings=0;credit_consumptions=0;
      for(integer i=0;i<72;i++)begin
        previous_active[i]=0;launched[i]=0;previous_d[i]=0;previous_x[i]=0;previous_y[i]=0;milestones[i]=0;
      end
    end
  endtask
  task observe_cars(input integer axis,input integer f,input bit green,input integer tokens);
    integer i,j,a,b,dd,dx,dy,d2,base,done_now,waiters;
    bit off_map,both_arc;
    begin
      base=axis*36;both_arc=0;waiters=0;
      check(dut.inbox_cnt<=16,"16-entry inbox capacity");
      for(i=0;i<16;i++)if(dut.inbox_v[i])begin
        a=dut.inbox_lane[i]*6+dut.inbox_slot[i];
        check(a<72 && dut.car_active[a] && dut.car_in_box[a],"inbox actor valid and in box");
        check(dut.inbox_sx[i]===dut.car_sx[a] && dut.inbox_sy[i]===dut.car_sy[a] && dut.inbox_rot[i]===dut.car_rot[a],"cached projection exact");
      end
      // Keep the baseline 50px centre distance requirement, including full
      // +/-200px box. Opposing R160 traffic must coexist on the actual arc.
      for(i=0;i<6;i++)for(j=0;j<6;j++)begin
        a=base+i;b=base+18+j;
        if(dut.car_active[a] && dut.car_active[b] && dut.car_in_box[a] && dut.car_in_box[b])begin
          dx=$signed(dut.car_sx[a])-$signed(dut.car_sx[b]);dy=$signed(dut.car_sy[a])-$signed(dut.car_sy[b]);d2=dx*dx+dy*dy;
          pair_checks++;if(d2<min_d2)min_d2=d2;
          check(d2>=2500,$sformatf("R160 opposing distance2=%0d ids=%0d/%0d d=%0d/%0d credit=%0d",d2,a,b,$signed(dut.car_d[a]),$signed(dut.car_d[b]),dut.dep_credit[axis?3:1]));
          if($signed(dut.car_d[a])>85 && $signed(dut.car_d[a])<=336 && $signed(dut.car_d[b])>85 && $signed(dut.car_d[b])<=336)both_arc=1;
        end
      end
      if(both_arc)frames_with_both_on_arc++;
      for(i=0;i<72;i++)begin
        dd=$signed(dut.car_d[i]);
        if(dut.car_active[i])begin
          check(dd<760,"active car lifetime bound");
          if(dd<=0)waiters++;
          if(previous_active[i] && previous_d[i]<=0 && dd>0)begin
            check(green,"new vehicle launched after green");launched[i]=1;milestones[i]=1;
          end
          if(launched[i])begin
            if(dd>0 && dd<=85)milestones[i][1]=1;
            if(dd>85 && dd<=101)milestones[i][2]=1;
            if(dd>=202 && dd<=218)milestones[i][3]=1;
            if(dd>=320 && dd<=336)milestones[i][4]=1;
            if(dd>336)milestones[i][5]=1;
            if(previous_active[i] && previous_d[i]>0)begin
              dx=$signed(dut.car_sx[i])-previous_x[i];dy=$signed(dut.car_sy[i])-previous_y[i];
              check(dd>=previous_d[i] && dd<=previous_d[i]+8,"2x car monotonic independent progress");
              check(dx>=-13 && dx<=13 && dy>=-13 && dy<=13,"2x R160 continuous tangent projection");
            end
          end
          // The existing same-lane 46px headway stays in force at 2x.
          for(j=i+1;j<(i/6+1)*6;j++)if(dut.car_active[j])begin
            dx=dd-$signed(dut.car_d[j]);if(dx<0)dx=-dx;
            check(dx>=46,"same-lane headway below46px");
          end
        end else if(launched[i])begin
          case(i/6)
            0:off_map=(previous_y[i]+18<28);
            3:off_map=(previous_y[i]-18>=1050);
            6:off_map=(previous_x[i]-18>=1050);
            default:off_map=(previous_x[i]+18<0);
          endcase
          check(previous_d[i]>=752 && milestones[i]==6'b111111 && off_map,"whole vehicle must finish trajectory and leave map before retirement");
          total_completions++;launched[i]=0;
        end
        if((i/6==axis*6 || i/6==axis*6+3) && (dut.car_active[i] || previous_active[i]))
          $fwrite(trace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%b\n",case_id,frames,f,axis,i,dut.car_active[i],dd,$signed(dut.car_sx[i]),$signed(dut.car_sy[i]),dut.dep_credit[axis?3:1],tokens,crossings,milestones[i]);
        previous_active[i]=dut.car_active[i];previous_d[i]=dd;previous_x[i]=$signed(dut.car_sx[i]);previous_y[i]=$signed(dut.car_sy[i]);
      end
      if(green)check(tokens==crossings+dut.dep_credit[axis?3:1],"strict token/crossing/credit ledger");
      check(crossings==credit_consumptions,"credit consumption count differs from positive crossing count");
    end
  endtask
  task run_left(input integer axis,input integer green_seconds);
    integer f,remaining,tokens,depbit,completed_before,arc_before,pairs_before;
    reg[3:0] vg,vy;
    begin
      case_id++;reset_scene();tokens=0;remaining=24;depbit=axis?53:51;
      vg=axis?4'b1000:4'b0010;
      status=make_status(15,0,0,0,axis?3:1,2,1,0,0,0,0,axis?0:remaining,axis?remaining:0,0,0,0);
      ext[axis?47:35 -:6]=remaining;
      step_frame();observe_cars(axis,0,0,0);
      step_frame();observe_cars(axis,0,0,0);
      completed_before=total_completions;arc_before=frames_with_both_on_arc;pairs_before=pair_checks;
      for(f=1;f<=green_seconds*30+150;f++)begin
        if(f<=green_seconds*30)begin
          if(f%15==0)begin ext[depbit]=~ext[depbit];remaining--;tokens++;end
          status=make_status(~vg,0,vg,0,axis?3:1,0,green_seconds-(f-1)/30,0,0,0,0,axis?0:remaining,axis?remaining:0,0,0,1);
        end else begin
          vy=(f<=green_seconds*30+90)?vg:0;
          status=make_status(~vy,vy,0,0,axis?3:1,(vy!=0)?1:2,1,0,0,0,0,axis?0:remaining,axis?remaining:0,0,0,1);
        end
        ext[axis?47:35 -:6]=remaining;ext[5:0]=green_seconds;
        step_frame();observe_cars(axis,f,f<=green_seconds*30,tokens);
        if(f==green_seconds*30)begin
          check(crossings==tokens && tokens==green_seconds*2,"2x left green must service exactly2 vehicles per logical second");
          crossings_at_green_end=crossings;
        end
        if(f>green_seconds*30)check(crossings==crossings_at_green_end,"yellow/all-red new-launch inhibit");
      end
      check(total_completions-completed_before==tokens,"all granted left vehicles must complete after signal transition");
      check(frames_with_both_on_arc>arc_before && pair_checks>pairs_before,"opposing R160 simultaneous arc coverage");
      $display("FAST_LEFT_PASS axis=%0d green_s=%0d tokens=%0d crossings=%0d completed=%0d min_d2=%0d",axis,green_seconds,tokens,crossings,total_completions-completed_before,min_d2);
    end
  endtask
  // A sparse straight arrival starts at the real upstream spawn point -332.
  // With a queued credit it reaches d=-4 at2x, exercising the newly required
  // negative crossing window without forcing any actor or physics register.
  task run_negative_window;
    integer f,neg_before,cross_before,fd,id,prev_d,last_d;
    bit seen,retired;
    begin
      case_id++;reset_scene();neg_before=negative_crossings;cross_before=total_crossings;
      fd=$fopen("fast-negative-window.csv","w");
      check(fd!=0,"open negative-window trace");
      $fwrite(fd,"frame,id,active,d,credit,crossings\n");
      status=make_status(15,0,0,0,0,2,1,0,0,0,0,0,0,0,0,1);
      step_frame();step_frame();
      status=make_status(14,0,1,0,0,0,15,0,0,0,0,1,0,0,0,1);
      ext[29:24]=1;step_frame(); // real arrival creates actor at upstream spawn
      check(dut.car_active[6] && $signed(dut.car_d[6])==-332,"sparse arrival must use actual upstream spawn");
      status=make_status(14,0,1,0,0,0,15,0,0,0,0,0,0,0,0,1);
      ext[29:24]=0;ext[50]=1;seen=0;retired=0;prev_d=-332;
      for(f=1;f<=145;f++)begin
        step_frame();
        $fwrite(fd,"%0d,6,%0d,%0d,%0d,%0d\n",f,dut.car_active[6],$signed(dut.car_d[6]),dut.dep_credit[0],crossings);
        check(crossings+dut.dep_credit[0]==1,"sparse token ledger remains1:1 while approaching stop line");
        if(dut.car_active[6] && prev_d<=0 && $signed(dut.car_d[6])>0)begin
          check(prev_d==-4 && $signed(dut.car_d[6])==4,"2x negative window must cross d=-4 to+4");seen=1;
        end
        if(seen && !dut.car_active[6] && !retired)begin
          check(prev_d>=752,"sparse admitted vehicle keeps own progress through completion");retired=1;total_completions++;
        end
        if(dut.car_active[6])prev_d=$signed(dut.car_d[6]);
      end
      check(seen && retired && negative_crossings==neg_before+1 && total_crossings==cross_before+1,"negative window must launch and complete exactly one actual actor");
      $fclose(fd);$display("FAST_NEGATIVE_WINDOW_PASS actual_d=-4->4 credits=1 crossings=1 completed=1");
    end
  endtask
  task observe_peds(input integer axis,input integer f,input integer section);
    integer i,s,p,delta,target,go,fl;
    begin
      for(i=0;i<32;i++)begin
        s=dut.ped_state[i];p=$signed(dut.ped_prog[i]);target=(i<16)?372:324;
        go=dut.ped_green[i/16];fl=dut.ped_flash[i/16];delta=p-ped_prev_prog[i];
        if(s==1)all_approached[i]=1;
        if(ped_prev_state[i]==1 && ped_prev_prog[i]<0 && s==1)begin
          check(delta==2,"2x pedestrian approach must advance2px");ped_approach_steps++;
        end
        if(ped_prev_state[i]==2 && s==3)begin
          check(go && !fl && section==1,"pedestrian start forbidden during flash/red");
          check(p==4,"2x first crossing stride must be4px");ped_starts++;all_crossed[i]=1;
        end
        if(ped_prev_state[i]==3 && s==3)begin
          check(delta==((go&&!fl)?4:6),"2x pedestrian walk/clearance stride");
          if(go&&!fl)ped_walk_steps++;else ped_clear_steps++;
        end
        if(ped_prev_state[i]==3 && s==0)begin
          check(ped_prev_prog[i]>=target,"pedestrian disappeared before opposite sidewalk exit");
          ped_completions++;all_completed[i]=1;
        end
        $fwrite(pedtrace,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",case_id,frames,axis,f,section,i,s,p,dut.ped_sx[i],dut.ped_sy[i]);
        ped_prev_state[i]=s;ped_prev_prog[i]=p;
      end
    end
  endtask
  task run_peds(input integer axis);
    integer f,starts_before,completed_before,i;
    reg[1:0] pg;
    begin
      case_id++;reset_scene();starts_before=ped_starts;completed_before=ped_completions;
      for(i=0;i<32;i++)begin ped_prev_state[i]=0;ped_prev_prog[i]=0;end
      status=make_status(15,0,0,0,0,2,1,0,0,0,3,0,0,0,0,1);
      for(f=0;f<76;f++)begin step_frame();observe_peds(axis,f,0);end
      for(i=0;i<32;i++)check(dut.ped_state[i]==2,"all32 actors gathered at actual waiting positions");
      pg=axis?2'b10:2'b01;
      for(f=1;f<=150;f++)begin
        status=make_status(15,0,0,(f<=120)?pg:0,axis?5:4,(f<=120)?0:2,1,0,0,0,0,0,0,0,0,1);
        ext[13:12]=(f>30 && f<=120)?pg:0;
        step_frame();observe_peds(axis,f,(f<=30)?1:((f<=120)?2:3));
      end
      check(ped_starts-starts_before==16,"all16 pedestrians on enabled crosswalk pair started");
      check(ped_completions-completed_before==16,"all16 pedestrians completed across flash and red");
      for(i=axis*16;i<axis*16+16;i++)check(dut.ped_state[i]!=3,"no unfinished actor after complete clearance");
      $display("FAST_PED_PASS axis=%0d starts=%0d completed=%0d actor_count=32",axis,ped_starts-starts_before,ped_completions-completed_before);
    end
  endtask
  initial begin
    trace=$fopen("fast-left-actors.csv","w");pedtrace=$fopen("fast-ped-actors.csv","w");
    check(trace!=0 && pedtrace!=0,"open evidence traces");
    $fwrite(trace,"case,frame,sequence_frame,axis,id,active,d,x,y,credit,tokens,crossings,milestones\n");
    $fwrite(pedtrace,"case,frame,axis,sequence_frame,section,id,state,progress,x,y\n");
    for(integer a=0;a<2;a++)for(integer s=5;s<=10;s++)run_left(a,s);
    run_negative_window();run_peds(0);run_peds(1);
    check(negative_crossings>0,"negative fast crossing window exercised");
    check(all_crossed==32'hffffffff && all_completed==32'hffffffff,"all32 independent pedestrian identities crossed and retired");
    check(ped_approach_steps>0 && ped_walk_steps>0 && ped_clear_steps>0,"all pedestrian speed branches exercised");
    $fclose(trace);$fclose(pedtrace);
    summary=$fopen("fast-scene-result.json","w");
    $fwrite(summary,"{\"errors\":%0d,\"checks\":%0d,\"frames\":%0d,\"left_cases\":12,\"total_crossings\":%0d,\"total_completions\":%0d,\"negative_crossings\":%0d,\"opposing_pair_checks\":%0d,\"min_distance2\":%0d,\"simultaneous_arc_frames\":%0d,\"ped_starts\":%0d,\"ped_completions\":%0d,\"ped_approach_steps\":%0d,\"ped_walk_steps\":%0d,\"ped_clear_steps\":%0d}\n",errors,checks,frames,total_crossings,total_completions,negative_crossings,pair_checks,min_d2,frames_with_both_on_arc,ped_starts,ped_completions,ped_approach_steps,ped_walk_steps,ped_clear_steps);
    $fclose(summary);$display("PASS: vga_demo_fast_scene_tb checks=%0d frames=%0d crossings=%0d completed=%0d min_d2=%0d peds=%0d/%0d",checks,frames,total_crossings,total_completions,min_d2,ped_starts,ped_completions);$finish;
  end
endmodule
`default_nettype wire
