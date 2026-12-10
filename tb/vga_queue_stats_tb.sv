`timescale 1ns/1ps
module queue_stats_case #(
  parameter integer CASE_ID=0,LOW=6,MID=3,HIGH=2,QMAX=63
)(output reg done=0);
  reg clk=0;always #5 clk=~clk;
  reg rst=1,sec_tick=0,half_tick=0,manual_pulse=0,manual_dir=0;
  reg [1:0] arr_rate_ew=0,arr_rate_ns=0,active_plan=0;
  reg [3:0] veh_green=0;reg [2:0] stage=0;
  wire [5:0] q_ew_str,q_ew_lft,q_ns_str,q_ns_lft;
  wire [7:0] queue_ew,queue_ns,flow_ew,flow_ns;
  wire stats_valid;
  wire [3:0] depart_toggle;
  wire [1:0] manual_lane_is_left,manual_arrival_toggle;
  vga_queue_stats #(.LOW_PERIOD_SEC(LOW),.MID_PERIOD_SEC(MID),.HIGH_PERIOD_SEC(HIGH),.QUEUE_MAX(QMAX)) dut(.*);
  integer q[0:3],rotor[0:1],age[0:1],saved_rate[0:1],window_count[0:1],published[0:1];
  integer received[0:1],serviced[0:3],lost[0:3],lost_total=0;
  reg [3:0] expected_depart=0,expected_overflow_flags=0;
  reg [1:0] expected_manual_toggle=0,expected_manual_lane=0;
  integer checks=0,cycles=0,scenarios=0,random_steps=0;
  integer a,b,t,rate,p,n,old_overflow,old_total,old_q0,old_q1;
  integer random_rate_ew=0,random_rate_ns=0,random_g;
  reg [3:0] old_depart;
  function integer period;
    input integer rate;
    begin case(rate)1:period=LOW;2:period=MID;3:period=HIGH;default:period=0;endcase end
  endfunction
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"QUEUE_STATS_FAIL case=%0d scenario=%0d cycle=%0d %s q=%0d/%0d/%0d/%0d",CASE_ID,scenarios,cycles,label,q_ew_str,q_ew_lft,q_ns_str,q_ns_lft);end
  endtask
  task model_arrival(input integer axis,input bit is_manual);
    integer lane;
    begin
      lane=axis*2+((rotor[axis]==2)?1:0);
      received[axis]++;
      if(q[lane]<QMAX)q[lane]++;
      else begin lost[lane]++;lost_total++;expected_overflow_flags[lane]=1;end
      if(is_manual)begin
        expected_manual_lane[axis]=(rotor[axis]==2);
        expected_manual_toggle[axis]=~expected_manual_toggle[axis];
      end
      rotor[axis]=(rotor[axis]+1)%3;
      window_count[axis]++;
      if(window_count[axis]>255)window_count[axis]=255;
    end
  endtask
  task model_clock;
    integer lane,axis,current_rate,limit;
    begin
      if(rst)begin
        for(lane=0;lane<4;lane++)begin q[lane]=0;serviced[lane]=0;lost[lane]=0;end
        for(axis=0;axis<2;axis++)begin
          rotor[axis]=0;age[axis]=0;window_count[axis]=0;published[axis]=0;received[axis]=0;
          saved_rate[axis]=axis?arr_rate_ns:arr_rate_ew;
        end
        expected_depart=0;expected_manual_lane=0;expected_manual_toggle=0;
        lost_total=0;expected_overflow_flags=0;
      end else begin
        // Service only cars already resident before this clock's arrivals.
        for(lane=0;lane<4;lane++)if(q[lane]>0 &&
          ((stage==3 && sec_tick) || (stage!=3 && veh_green[lane] &&
           (sec_tick||half_tick))))begin
            q[lane]--;serviced[lane]++;expected_depart[lane]=~expected_depart[lane];
        end
        for(axis=0;axis<2;axis++)begin
          current_rate=axis?arr_rate_ns:arr_rate_ew;
          limit=period(current_rate);
          if(stage==3 || active_plan==2 || current_rate!=saved_rate[axis])age[axis]=0;
          else if(sec_tick)begin
            if(current_rate==0)age[axis]=0;
            else begin
              age[axis]++;
              if(age[axis]==limit)begin model_arrival(axis,0);age[axis]=0;end
            end
          end
          saved_rate[axis]=current_rate;
        end
        if(manual_pulse)model_arrival(manual_dir,1);
        if(stage==3)for(axis=0;axis<2;axis++)begin published[axis]=0;window_count[axis]=0;end
        else if(sec_tick)for(axis=0;axis<2;axis++)begin published[axis]=window_count[axis];window_count[axis]=0;end
      end
    end
  endtask
  task step(input bit second_enable,half_enable,manual_event,direction,
            input [1:0] rate_ew,rate_ns,input [3:0] green);
    begin
      @(negedge clk);
      sec_tick=second_enable;half_tick=half_enable;manual_pulse=manual_event;manual_dir=direction;
      arr_rate_ew=rate_ew;arr_rate_ns=rate_ns;veh_green=green;
      model_clock();
      @(posedge clk);#1;cycles++;
      check(q_ew_str==q[0] && q_ew_lft==q[1] && q_ns_str==q[2] && q_ns_lft==q[3],"four real movement counts differ from event reference");
      check(queue_ew==q[0]+q[1] && queue_ns==q[2]+q[3],"axis sums must expose immediate complete queues");
      check(flow_ew==published[0] && flow_ns==published[1],"arrival window publication differs from reference");
      check(depart_toggle===expected_depart,"one depart toggle per actually served car");
      check(manual_arrival_toggle===expected_manual_toggle && manual_lane_is_left===expected_manual_lane,"manual metadata must update on the command clock");
      check(stats_valid==(!rst && second_enable),"stats_valid must be exactly one publication enable");
      check(dut.overflow_count==((lost_total>65535)?65535:lost_total) && dut.overflow_flags==expected_overflow_flags,"capacity rejection diagnostics differ from real lost arrivals");
      check(q_ew_str<=QMAX && q_ew_lft<=QMAX && q_ns_str<=QMAX && q_ns_lft<=QMAX,"saturation cannot wrap");
      check(queue_ew==received[0]-serviced[0]-serviced[1]-lost[0]-lost[1] &&
            queue_ns==received[1]-serviced[2]-serviced[3]-lost[2]-lost[3],"arrival/service/rejection conservation");
    end
  endtask
  task reset_case(input [1:0] re,rn);
    begin
      @(negedge clk);rst=1;stage=0;active_plan=0;
      step(1,1,1,0,re,rn,15);
      @(negedge clk);rst=0;sec_tick=0;half_tick=0;manual_pulse=0;veh_green=0;
      step(0,0,0,0,re,rn,0);
      scenarios++;
    end
  endtask
  task tick(input [1:0] re,rn,input [3:0] green);
    begin step(1,0,0,0,re,rn,green);step(0,0,0,0,re,rn,green);end
  endtask
  initial begin
    // 1. Empty queues do not emit departure events even with all permits.
    reset_case(0,0);
    repeat(20)begin step(1,1,0,0,0,0,15);step(0,0,0,0,0,0,15);end
    check(depart_toggle==0 && queue_ew==0 && queue_ns==0,"empty service cannot fabricate a car");

    // 2. Every manual command is immediate, independent per axis and 2:1.
    reset_case(0,0);
    for(t=0;t<9;t++)begin
      step(0,0,1,0,0,0,0);
      check(manual_lane_is_left[0]==(t%3==2),"EW manual rotor must be straight,straight,left");
      step(0,0,1,1,0,0,0);
      check(manual_lane_is_left[1]==(t%3==2),"NS manual rotor independent of EW");
    end
    check(q_ew_str==6 && q_ew_lft==3 && q_ns_str==6 && q_ns_lft==3,"nine manual events per axis produce six straight and three left");
    check(flow_ew==0 && flow_ns==0,"no second edge means arrival window is not prematurely published");
    tick(0,0,0);check(flow_ew==9 && flow_ns==9,"manual-only flow window publishes nine arrivals");

    // 3. All four rates, both axes, including parameterised counter widths.
    for(rate=0;rate<4;rate++)begin
      reset_case(rate,3-rate);
      n=6*((LOW>MID)?((LOW>HIGH)?LOW:HIGH):((MID>HIGH)?MID:HIGH));
      for(t=1;t<=n;t++)begin step(0,1,0,0,rate,3-rate,0);tick(rate,3-rate,0);end
      p=period(rate);a=(p==0)?0:(n/p);
      check(q_ew_str==((a-a/3>QMAX)?QMAX:a-a/3) && q_ew_lft==((a/3>QMAX)?QMAX:a/3),"EW period count and 2:1 split match closed-form event count");
      p=period(3-rate);b=(p==0)?0:(n/p);
      check(q_ns_str==((b-b/3>QMAX)?QMAX:b-b/3) && q_ns_lft==((b/3>QMAX)?QMAX:b/3),"NS period count and 2:1 split match closed-form event count");
    end

    // 4. A change at an arrival boundary cancels the old divider and starts anew.
    reset_case(1,0);
    for(t=0;t<LOW-1;t++)tick(1,0,0);
    step(1,0,0,0,3,0,0);check(queue_ew==0,"rate-change edge must not emit old or new rate token");
    step(0,0,0,0,3,0,0);
    for(t=0;t<HIGH-1;t++)tick(3,0,0);
    check(queue_ew==0,"new rate cannot arrive before its whole interval");
    tick(3,0,0);check(queue_ew==1,"new rate first complete interval");
    step(0,0,0,0,0,0,0);repeat(5)tick(0,0,0);
    check(queue_ew==1,"OFF stops automatic arrivals and clears divider");
    step(0,0,0,0,1,0,0);
    for(t=0;t<LOW;t++)tick(1,0,0);
    check(queue_ew==2,"re-enable restarts full low-rate interval");

    // 5. A due automatic event and manual command share the rotor in that order.
    reset_case(3,3);
    step(0,0,1,0,3,3,0); // EW rotor now1; the simultaneous auto takes straight1.
    for(t=0;t<HIGH-1;t++)tick(3,3,0);
    step(1,0,1,0,3,3,0);
    check(q_ew_str==2 && q_ew_lft==1 && manual_lane_is_left[0]==1,"coincident auto then manual must allocate manual to left rotor2");
    check(flow_ew==(2+((HIGH==1)?1:0)) && flow_ns==1,"publication edge includes both automatic and manual arrivals in its own window");

    // 6. Four independent daytime service flows all use second and half-second
    // slots, with one separately observable event flip for each resident car.
    reset_case(0,0);
    repeat(9)begin step(0,0,1,0,0,0,0);step(0,0,1,1,0,0,0);end
    old_depart=depart_toggle;
    step(1,0,0,0,0,0,1);check(q_ew_str==5 && q_ew_lft==3 && q_ns_str==6,"EW straight second does not touch other movements");
    check(depart_toggle==(old_depart^1),"first straight car flips its event bit");
    step(0,1,0,0,0,0,1);check(q_ew_str==4 && depart_toggle==old_depart,"half-second releases the second car as a second distinct flip");
    old_depart=depart_toggle;
    step(0,1,0,0,0,0,2);check(q_ew_lft==2 && depart_toggle==(old_depart^2),"EW left half-second releases one resident and flips only its own event bit");
    step(1,0,0,0,0,0,2);check(q_ew_lft==1 && q_ew_str==4 && depart_toggle==old_depart,"EW left second releases a second distinct resident and event flip");
    step(0,1,0,0,0,0,4);check(q_ns_str==5 && q_ns_lft==3,"NS straight half slot isolated");
    step(1,0,0,0,0,0,8);check(q_ns_lft==2 && q_ns_str==5,"NS left second isolated");
    old_depart=depart_toggle;
    step(0,1,0,0,0,0,8);check(q_ns_lft==1 && q_ns_str==5 && depart_toggle==(old_depart^8),"NS left half slot releases its own second resident and event flip");
    old_q0=q_ew_str;old_q1=q_ns_str;old_depart=depart_toggle;
    step(1,1,0,0,0,0,15);
    check(q_ew_str==old_q0-1 && q_ns_str==old_q1-1 && depart_toggle==(old_depart^15),"coincident sec/half coalesces into at most one departure per movement");
    repeat(20)begin step(1,0,0,0,0,0,15);step(0,1,0,0,0,0,15);end
    check(queue_ew==0 && queue_ns==0,"all services stop cleanly at zero");

    // 7. Arrivals after service give correct empty/full simultaneous boundaries.
    reset_case(0,0);
    step(1,0,1,0,0,0,1);
    check(q_ew_str==1 && depart_toggle==0,"newly arriving empty-lane car is not served before it existed");
    reset_case(0,0);
    repeat(3*QMAX)step(0,0,1,0,0,0,0);
    check(q_ew_str==QMAX && q_ew_lft==QMAX,"both true six-bit queues saturate independently");
    old_overflow=dut.overflow_count;old_total=queue_ew;
    step(1,0,1,0,0,0,1);
    check(queue_ew==old_total && dut.overflow_count==old_overflow,"full queue concurrent departure makes room for a new car");
    step(0,0,1,0,0,0,0);step(0,0,1,0,0,0,0);
    check(dut.overflow_count==old_overflow+2 && manual_lane_is_left[0]==1,"true refused arrivals are recorded and manual metadata stays exact");

    // 8. Flow is arrivals only, saturates255, includes current-second events,
    // and is unaffected by departure pulses.
    reset_case(0,0);
    repeat(300)begin step(0,0,1,0,0,0,0);step(0,0,1,1,0,0,0);end
    tick(0,0,0);check(flow_ew==255 && flow_ns==255,"one-second arrival counters saturate at255");
    tick(0,0,15);check(flow_ew==0 && flow_ns==0,"departures are never counted as new arrival flow");
    step(1,0,1,0,0,0,15);check(flow_ew==1 && flow_ns==0,"same publication edge manual arrival belongs to that window");

    // Night stops automatic injection, clears published/window history,
    // and drains each resident movement once on second edges only.
    reset_case(3,3);
    repeat(6)begin step(0,0,1,0,3,3,0);step(0,0,1,1,3,3,0);end
    tick(3,3,0);check(flow_ew>0 && flow_ns>0,"daytime publication seeds nonzero flow before night");
    old_total=queue_ew+queue_ns;
    @(negedge clk);stage=3;#1;
    check(flow_ew==0 && flow_ns==0,"night combinational mask must zero nonzero published flow before another clock");
    step(0,1,0,0,3,3,0);check(queue_ew+queue_ns==old_total,"half-second night edge cannot drain queues");
    repeat(6)tick(3,3,0);
    check(queue_ew==0 && queue_ns==0,"each nonempty night movement drains one per second to zero");
    old_depart=depart_toggle;
    repeat(20)begin step(0,1,0,0,3,3,15);tick(3,3,15);end
    check(queue_ew==0 && queue_ns==0 && flow_ew==0 && flow_ns==0 && depart_toggle==old_depart,"long night high rates cannot refill empty queues");
    step(0,0,1,0,3,3,0);check(queue_ew==1 && flow_ew==0,"night manual remains immediate but contributes no external flow");
    step(0,1,0,0,3,3,0);check(queue_ew==1,"manual night car waits for full second drain");
    tick(3,3,0);check(queue_ew==0,"manual night car drains on the next actual second");
    step(1,0,1,1,3,3,0);check(queue_ns==1 && flow_ns==0,"same-edge new night manual car follows old-resident drain");
    tick(3,3,0);check(queue_ns==0,"new night car subsequently drains");
    step(0,0,0,0,1,2,0);repeat(10)tick(1,2,0);
    check(queue_ew==0 && queue_ns==0,"night band changes remain non-injecting");
    @(negedge clk);stage=1;#1;check(flow_ew==0 && flow_ns==0,"leaving night cannot leak a stale publication");
    step(0,0,0,0,1,2,0);
    n=(LOW>MID)?LOW:MID;
    for(t=1;t<=n;t++)begin
      tick(1,2,0);
      check(queue_ew==t/LOW && queue_ns==t/MID,"non-night yellow resumes each full programmed arrival interval");
    end

    // A night plan interrupted by priority or pedestrian service suppresses
    // automatic arrivals without treating the temporary stage as night drain.
    reset_case(3,3);
    repeat(9)begin step(0,0,1,0,3,3,0);step(0,0,1,1,3,3,0);end
    active_plan=2;stage=1;old_total=queue_ew+queue_ns;old_depart=depart_toggle;
    repeat(12)begin step(0,1,0,0,3,3,0);tick(3,3,0);end
    check(queue_ew+queue_ns==old_total && depart_toggle==old_depart,"night-plan clearance holds every resident and blocks all automatic arrivals");
    stage=0;old_q0=q_ew_str;old_q1=q_ew_lft;
    step(0,1,0,0,3,3,1);step(1,0,0,0,3,3,1);
    check(q_ew_str==old_q0-2 && q_ew_lft==old_q1,"night-plan priority only services its permitted lane at two per logical second");
    old_total=queue_ew+queue_ns;old_depart=depart_toggle;
    repeat(12)begin step(0,1,0,0,3,3,0);tick(3,3,0);end
    check(queue_ew+queue_ns==old_total && depart_toggle==old_depart,"night-plan pedestrian phase cannot clear vehicle queues");
    check(flow_ew==0 && flow_ns==0,"night-plan temporary service contains no automatic flow");

    // 9. Independent event reference under mixed rates/manual/green/enables.
    reset_case(0,0);
    for(random_steps=0;random_steps<2500;random_steps++)begin
      if($urandom_range(0,18)==0)random_rate_ew=$urandom_range(0,3);
      if($urandom_range(0,18)==0)random_rate_ns=$urandom_range(0,3);
      random_g=$urandom_range(0,4);random_g=(random_g==4)?0:(1<<random_g);
      step($urandom_range(0,3)==0,$urandom_range(0,4)==0,$urandom_range(0,3)==0,
        $urandom_range(0,1),random_rate_ew,random_rate_ns,random_g);
    end
    reset_case(3,1);check(queue_ew==0 && queue_ns==0 && depart_toggle==0 && manual_arrival_toggle==0 && dut.overflow_count==0,"reset clears all queues, event history, windows and overflow");
    done=1;
    $display("QUEUE_STATS_CASE_PASS id=%0d periods=%0d/%0d/%0d capacity=%0d scenarios=%0d checks=%0d cycles=%0d randomized_cycles=2500",CASE_ID,LOW,MID,HIGH,QMAX,scenarios,checks,cycles);
  end
endmodule
// An event-by-event reference deliberately consumes each batch one resident
// at a time, independently of the constant triplet implementation in RTL.
module queue_burst_case #(parameter integer N=10,CASE_ID=10)(output reg done=0);
  reg clk=0;always #5 clk=~clk;
  reg rst=1,sec_tick=0,half_tick=0,manual_pulse=0,manual_dir=0;
  reg [2:0] stage=0;reg [1:0] active_plan=0,arr_rate_ew=0,arr_rate_ns=0;
  reg [3:0] veh_green=0;
  wire [5:0] q_ew_str,q_ew_lft,q_ns_str,q_ns_lft;
  wire [7:0] queue_ew,queue_ns,flow_ew,flow_ns;wire stats_valid;
  wire [3:0] depart_toggle;wire [1:0] manual_lane_is_left,manual_arrival_toggle;
  vga_queue_stats #(.VGA_MANUAL_BURST(N)) dut(.*);
  integer q[0:3],rotor[0:1],age[0:1],saved[0:1],window_count[0:1],published[0:1];
  integer arrived[0:1],served[0:3],lost[0:3],lost_total,checks=0,cycles=0;
  reg [3:0] toggles=0,flags=0;reg [1:0] manual_toggles=0,manual_lanes=0;
  integer i,j,k,lane,period,old_str,old_left,old_total;
  task check(input bit ok,input string label);
    begin checks++;if(!ok)$fatal(1,"BURST_STATS_FAIL N=%0d cycle=%0d %s actual=%0d/%0d/%0d/%0d overflow=%0d expected=%0d",N,cycles,label,q_ew_str,q_ew_lft,q_ns_str,q_ns_lft,dut.overflow_count,lost_total);end
  endtask
  task add_one(input integer axis);
    integer movement;
    begin
      movement=2*axis+((rotor[axis]==2)?1:0);arrived[axis]++;window_count[axis]++;
      if(window_count[axis]>255)window_count[axis]=255;
      if(q[movement]<63)q[movement]++;
      else begin lost[movement]++;lost_total++;flags[movement]=1;end
      rotor[axis]=(rotor[axis]+1)%3;
    end
  endtask
  task cycle;
    integer a,m,rate;
    begin
      @(negedge clk);
      if(rst)begin
        for(m=0;m<4;m++)begin q[m]=0;served[m]=0;lost[m]=0;end
        for(a=0;a<2;a++)begin rotor[a]=0;age[a]=0;window_count[a]=0;published[a]=0;arrived[a]=0;saved[a]=a?arr_rate_ns:arr_rate_ew;end
        toggles=0;flags=0;manual_toggles=0;manual_lanes=0;lost_total=0;
      end else begin
        for(m=0;m<4;m++)if(q[m]>0 && ((stage==3 && sec_tick) || (stage!=3 && veh_green[m] && (sec_tick||half_tick))))begin
          q[m]--;served[m]++;toggles[m]=~toggles[m];
        end
        for(a=0;a<2;a++)begin
          rate=a?arr_rate_ns:arr_rate_ew;case(rate)1:period=6;2:period=3;3:period=2;default:period=0;endcase
          if(stage==3 || active_plan==2 || rate!=saved[a])age[a]=0;
          else if(sec_tick)begin
            if(period==0)age[a]=0;
            else begin age[a]++;if(age[a]==period)begin add_one(a);age[a]=0;end end
          end
          saved[a]=rate;
        end
        if(manual_pulse)begin
          manual_toggles[manual_dir]=~manual_toggles[manual_dir];manual_lanes[manual_dir]=(rotor[manual_dir]==2);
          for(m=0;m<N;m++)add_one(manual_dir);
        end
        for(a=0;a<2;a++)begin
          if(stage==3)begin window_count[a]=0;published[a]=0;end
          else if(sec_tick)begin published[a]=window_count[a];window_count[a]=0;end
        end
      end
      @(posedge clk);#1;cycles++;
      check(q_ew_str==q[0] && q_ew_lft==q[1] && q_ns_str==q[2] && q_ns_lft==q[3],"batch routes/capacity/service differ from individual event reference");
      check(dut.route_rr_ew==rotor[0] && dut.route_rr_ns==rotor[1],"shared rotor advances for accepted and rejected residents");
      check(queue_ew==arrived[0]-served[0]-served[1]-lost[0]-lost[1] && queue_ns==arrived[1]-served[2]-served[3]-lost[2]-lost[3],"every arrival is queued, served or rejected exactly once");
      check(dut.overflow_count==((lost_total>65535)?65535:lost_total) && dut.overflow_flags==flags,"every rejected resident contributes one to saturated diagnostics");
      check(flow_ew==published[0] && flow_ns==published[1],"raw arrival window counts all batch residents");
      check(depart_toggle==toggles && manual_arrival_toggle==manual_toggles && manual_lane_is_left==manual_lanes,"each manual event toggles once and identifies its first route");
      check(stats_valid==(!rst && sec_tick),"publication cadence unchanged");
    end
  endtask
  task reset_case;
    begin rst=1;sec_tick=0;half_tick=0;manual_pulse=0;manual_dir=0;stage=0;active_plan=0;arr_rate_ew=0;arr_rate_ns=0;veh_green=0;cycle;rst=0;cycle;end
  endtask
  initial begin
    reset_case;
    for(i=0;i<3;i++)begin
      old_str=q_ew_str;old_left=q_ew_lft;manual_pulse=1;cycle;manual_pulse=0;cycle;
      if(N==10)begin
        check(q_ew_str-old_str==((i==2)?6:7) && q_ew_lft-old_left==((i==2)?4:3),"three +10 presses must split 7:3 / 7:3 / 6:4");
        $display("BURST_SPLIT press=%0d EW=%0d:%0d rotor=%0d",i+1,q_ew_str-old_str,q_ew_lft-old_left,dut.route_rr_ew);
      end
    end
    manual_dir=1;manual_pulse=1;cycle;manual_pulse=0;cycle;sec_tick=1;cycle;sec_tick=0;cycle;
    check(flow_ew==((3*N>255)?255:3*N) && flow_ns==((N>255)?255:N),"unclipped published flow includes all residents including capacity rejection");
    reset_case;arr_rate_ew=3;arr_rate_ns=3;cycle;
    sec_tick=1;cycle;sec_tick=0;cycle;manual_pulse=1;sec_tick=1;cycle;manual_pulse=0;sec_tick=0;cycle;
    check(arrived[0]==N+1 && arrived[1]==1,"coincident automatic arrival precedes one whole manual batch");
    for(i=0;i<1500;i++)begin
      sec_tick=$urandom_range(0,4)==0;half_tick=$urandom_range(0,5)==0;
      manual_pulse=$urandom_range(0,3)==0;manual_dir=$urandom_range(0,1);
      veh_green=1<<$urandom_range(0,3);stage=(i%97==0)?3:0;active_plan=(i%43<15)?2:0;
      if(i%71==0)begin arr_rate_ew=$urandom_range(0,3);arr_rate_ns=$urandom_range(0,3);end
      cycle;
    end
    if(N==10)begin
      reset_case;manual_pulse=1;
      for(i=0;i<6600;i++)begin manual_dir=i%2;cycle;end
      check(dut.overflow_count==65535,"overflow diagnostics reach 65535 without wrapping");
      old_total=queue_ew+queue_ns;repeat(3)cycle;
      check(dut.overflow_count==65535 && queue_ew+queue_ns==old_total,"further rejection leaves saturated count and queues stable");
    end
    done=1;$display("BURST_STATS_CASE_PASS N=%0d checks=%0d cycles=%0d rejected=%0d",N,checks,cycles,lost_total);
  end
endmodule
module vga_queue_stats_tb;
  wire default_done,param_done,burst10_done,burst2_done,burst3_done,burst4_done;
  queue_stats_case normal_case(.done(default_done));
  queue_stats_case #(.CASE_ID(1),.LOW(2),.MID(4),.HIGH(1),.QMAX(7)) parameter_case(.done(param_done));
  queue_burst_case burst10(.done(burst10_done));
  queue_burst_case #(.N(2)) burst2(.done(burst2_done));
  queue_burst_case #(.N(3)) burst3(.done(burst3_done));
  queue_burst_case #(.N(4)) burst4(.done(burst4_done));
  initial begin wait(default_done && param_done && burst10_done && burst2_done && burst3_done && burst4_done);$display("VGA_QUEUE_STATS_PASS default_and_parameterized_cases=2");$finish;end
  initial begin #1000000;$fatal(1,"queue statistics watchdog");end
endmodule
