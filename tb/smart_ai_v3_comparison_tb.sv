`timescale 1ns/1ps
// Five-arm comparison, each with independent real statistics/core RTL.
// 0 pure logic;1 V3/MPC;2 same/current;3 same/MA8;
// 4 frozen V2 MLP+pressure(-8,8,0,16,12), separate8-window cold start.
// Arms1..3 share the actual V3 MAC publication qualification and latency.
module smart_ai_v3_comparison_tb #(
  parameter integer INPUTS = 128,
  parameter integer HIDDEN = 256,
  parameter integer LANES = 128,
  parameter integer CLK_PER_SECOND = 2000,
  parameter integer CONTROL_MPC = 1,
  parameter integer MPC_HORIZON = 32,
  parameter integer MPC_TERMINAL_WEIGHT = 8,
  parameter integer PREDICTION_OWN_HEAD = 0,
  parameter integer PREDICTION_OTHER_EVEN_HEAD = 2,
  parameter integer PREDICTION_OTHER_ODD_HEAD = 0,
  parameter integer PRESSURE_BASE_DELTA = -8,
  parameter integer PRESSURE_OWN_QUEUE_Q4 = 8,
  parameter integer PRESSURE_OTHER_QUEUE_Q4 = 0,
  parameter integer PRESSURE_OWN_FORECAST = 16,
  parameter integer PRESSURE_OTHER_FORECAST = 12
);
  localparam integer CLOCKS_PER_SECOND = CLK_PER_SECOND;
  reg clk=0; always #5 clk=~clk;
  reg rst=1,sec_tick=0;
  reg [3:0] arrival_ew=0,arrival_ns=0,priority_req=0;
  reg [1:0] ped_req=0;
  wire [3:0] veh_red[0:4],veh_yellow[0:4],veh_green[0:4],pending_priority[0:4];
  wire [1:0] ped_green[0:4],active_plan[0:4],service_level[0:4],pending_ped[0:4];
  wire [2:0] phase_id[0:4],stage[0:4];
  wire [5:0] countdown[0:4],elapsed[0:4];
  wire [7:0] queue_ew[0:4],queue_ns[0:4],flow_ew[0:4],flow_ns[0:4];
  wire stats_valid[0:4];
  wire prediction_valid,prediction_ready,busy;
  wire [7:0] predicted_ew,predicted_ns;
  wire [31:0] forecast_ew_v3,forecast_ns_v3;
  wire old_prediction_valid,old_prediction_ready,old_busy;
  wire [7:0] old_predicted_ew,old_predicted_ns;
  wire [31:0] arm_forecast_ew[0:4],arm_forecast_ns[0:4];
  wire arm_valid[0:4],arm_ready[0:4];
  wire adaptive_valid[0:4],adaptive_ready[0:4],adaptive_busy[0:4];
  wire [5:0] adaptive_value[0:4],actual_green_budget[0:4];
  wire [1:0] adaptive_phase[0:4];
  assign arm_valid[0]=0;assign arm_ready[0]=0;
  assign arm_valid[1]=prediction_valid;assign arm_ready[1]=prediction_ready;
  assign arm_valid[2]=prediction_valid;assign arm_ready[2]=prediction_ready;
  assign arm_valid[3]=prediction_valid;assign arm_ready[3]=prediction_ready;
  assign arm_valid[4]=old_prediction_valid;assign arm_ready[4]=old_prediction_ready;
  wire [7:0] arm_prediction_ew[0:4],arm_prediction_ns[0:4];
  reg [7:0] naive_ew_q4=0,naive_ns_q4=0,mean_ew_q4=0,mean_ns_q4=0;
  reg [7:0] history_ew[0:7],history_ns[0:7];
  integer history_count=0,history_index,history_sum_ew,history_sum_ns;
  assign arm_prediction_ew[0]=0;
  assign arm_prediction_ns[0]=0;
  assign arm_prediction_ew[1]=predicted_ew;
  assign arm_prediction_ns[1]=predicted_ns;
  assign arm_prediction_ew[2]=naive_ew_q4;
  assign arm_prediction_ns[2]=naive_ns_q4;
  assign arm_prediction_ew[3]=mean_ew_q4;
  assign arm_prediction_ns[3]=mean_ns_q4;
  assign arm_prediction_ew[4]=old_predicted_ew;
  assign arm_prediction_ns[4]=old_predicted_ns;
  assign arm_forecast_ew[0]=0;assign arm_forecast_ns[0]=0;
  assign arm_forecast_ew[1]=forecast_ew_v3;assign arm_forecast_ns[1]=forecast_ns_v3;
  assign arm_forecast_ew[2]={4{naive_ew_q4}};assign arm_forecast_ns[2]={4{naive_ns_q4}};
  assign arm_forecast_ew[3]={4{mean_ew_q4}};assign arm_forecast_ns[3]={4{mean_ns_q4}};
  assign arm_forecast_ew[4]={4{old_predicted_ew}};assign arm_forecast_ns[4]={4{old_predicted_ns}};

  // The three candidate arms share the real V3 predictor's valid/ready timing.
  // Baseline values are staged on stats_valid, but the core can accept them
  // only on the real MAC completion pulse, after the configured V3 delay.
  // A whole-direction reset mirrors the real predictor on out-of-domain data.
  always @(posedge clk)begin
    if(rst)begin
      naive_ew_q4<=0;naive_ns_q4<=0;mean_ew_q4<=0;mean_ns_q4<=0;history_count<=0;
      for(history_index=0;history_index<8;history_index=history_index+1)begin
        history_ew[history_index]<=0;history_ns[history_index]<=0;
      end
    end else if(stats_valid[0])begin
      if(busy||flow_ew[0]>15||flow_ns[0]>15)begin
        history_count<=0;
        for(history_index=0;history_index<8;history_index=history_index+1)begin
          history_ew[history_index]<=0;history_ns[history_index]<=0;
        end
      end else begin
        history_sum_ew=flow_ew[0];history_sum_ns=flow_ns[0];
        for(history_index=0;history_index<7;history_index=history_index+1)begin
          history_ew[history_index]<=history_ew[history_index+1];
          history_ns[history_index]<=history_ns[history_index+1];
          history_sum_ew=history_sum_ew+history_ew[history_index+1];
          history_sum_ns=history_sum_ns+history_ns[history_index+1];
        end
        history_ew[7]<=flow_ew[0];history_ns[7]<=flow_ns[0];
        if(history_count<8)history_count<=history_count+1;
        naive_ew_q4<=flow_ew[0]<<4;naive_ns_q4<=flow_ns[0]<<4;
        // mean8*16 = sum8*2, exact for integer input tokens, no rounding error.
        mean_ew_q4<=history_sum_ew<<1;mean_ns_q4<=history_sum_ns<<1;
      end
    end
  end

  genvar g;
  generate for(g=0;g<5;g=g+1)begin: side
    smart_flow_stats statistics (
      .clk(clk),.rst(rst),.sec_tick(sec_tick),
      .arrival_ew(arrival_ew),.arrival_ns(arrival_ns),
      .serve_ew(|veh_green[g][1:0]),.serve_ns(|veh_green[g][3:2]),
      .flow_ew(flow_ew[g]),.flow_ns(flow_ns[g]),
      .queue_ew(queue_ew[g]),.queue_ns(queue_ns[g]),.stats_valid(stats_valid[g])
    );
    if(g>=1&&g<=3&&CONTROL_MPC!=0)begin: actual_mpc
      // MPC lane count is8, independent of the neural predictor's128 lanes.
      smart_green_mpc #(.HORIZON(MPC_HORIZON),.TERMINAL_WEIGHT(MPC_TERMINAL_WEIGHT),.LANES(8)) planner (
        .clk(clk),.rst(rst),.invalidate(stats_valid[g]||!arm_ready[g]),
        .start(arm_valid[g]&&arm_ready[g]&&stage[g]==0&&service_level[g]==0&&phase_id[g]<4),
        .phase(phase_id[g][1:0]),.elapsed(elapsed[g]),.queue_ew(queue_ew[g]),.queue_ns(queue_ns[g]),
        .forecast_ew(arm_forecast_ew[g]),.forecast_ns(arm_forecast_ns[g]),
        .budget_valid(adaptive_valid[g]),.budget_ready(adaptive_ready[g]),
        .budget(adaptive_value[g]),.budget_phase(adaptive_phase[g]),.busy(adaptive_busy[g])
      );
    end else begin: no_mpc
      assign adaptive_valid[g]=0;assign adaptive_ready[g]=0;assign adaptive_busy[g]=0;
      assign adaptive_value[g]=0;assign adaptive_phase[g]=0;
    end
    smart_traffic_core #(.PREDICTION_FRAC_BITS(4),.PREDICTION_MODE((g==0)?0:((g==4)?3:((CONTROL_MPC!=0)?5:4))),
      .PREDICTION_OWN_HEAD(PREDICTION_OWN_HEAD),
      .PREDICTION_OTHER_EVEN_HEAD(PREDICTION_OTHER_EVEN_HEAD),
      .PREDICTION_OTHER_ODD_HEAD(PREDICTION_OTHER_ODD_HEAD),
      .PRESSURE_BASE_DELTA((g==4)?-8:PRESSURE_BASE_DELTA),
      .PRESSURE_OWN_QUEUE_Q4((g==4)?8:PRESSURE_OWN_QUEUE_Q4),
      .PRESSURE_OTHER_QUEUE_Q4((g==4)?0:PRESSURE_OTHER_QUEUE_Q4),
      .PRESSURE_OWN_FORECAST((g==4)?16:PRESSURE_OWN_FORECAST),
      .PRESSURE_OTHER_FORECAST((g==4)?12:PRESSURE_OTHER_FORECAST)) controller (
      .clk(clk),.rst(rst),.sec_tick(sec_tick),.plan_req(2'd1),.adapt_enable(1'b1),
      .priority_req(priority_req),.ped_req(ped_req),
      .queue_ew(queue_ew[g]),.queue_ns(queue_ns[g]),
      .flow_ew(flow_ew[g]),.flow_ns(flow_ns[g]),.stats_valid(stats_valid[g]),
      .prediction_valid(arm_valid[g]),
      .prediction_available(arm_ready[g]),
      .predicted_ew(arm_prediction_ew[g]),
      .predicted_ns(arm_prediction_ns[g]),
      .forecast_ew(arm_forecast_ew[g]),.forecast_ns(arm_forecast_ns[g]),
      .adaptive_budget_valid(adaptive_valid[g]),.adaptive_budget_available(adaptive_ready[g]),
      .adaptive_budget(adaptive_value[g]),.adaptive_budget_phase(adaptive_phase[g]),
      .veh_red(veh_red[g]),.veh_yellow(veh_yellow[g]),.veh_green(veh_green[g]),
      .ped_green(ped_green[g]),.phase_id(phase_id[g]),.stage(stage[g]),
      .countdown(countdown[g]),.active_plan(active_plan[g]),
      .service_level(service_level[g]),.pending_priority(pending_priority[g]),
      .pending_ped(pending_ped[g]),.elapsed(elapsed[g])
    );
    assign actual_green_budget[g]=controller.green_budget;
  end endgenerate

  smart_flow_predictor_v3 #(.INPUTS(INPUTS),.HIDDEN(HIDDEN),.LANES(LANES),
    .WEIGHTS_FILE("ai/model/weights_v3.hex")) predictor (
    .clk(clk),.rst(rst),.stats_valid(stats_valid[0]),
    .flow_ew(flow_ew[0]),.flow_ns(flow_ns[0]),
    .prediction_valid(prediction_valid),.prediction_ready(prediction_ready),
    .predicted_ew(predicted_ew),.predicted_ns(predicted_ns),.busy(busy),
    .forecast_ew(forecast_ew_v3),.forecast_ns(forecast_ns_v3)
  );
  smart_flow_predictor #(.WEIGHTS_FILE("ai/model/weights_v2.hex")) old_predictor (
    .clk(clk),.rst(rst),.stats_valid(stats_valid[0]),
    .flow_ew(flow_ew[0]),.flow_ns(flow_ns[0]),
    .prediction_valid(old_prediction_valid),.prediction_ready(old_prediction_ready),
    .predicted_ew(old_predicted_ew),.predicted_ns(old_predicted_ns),.busy(old_busy)
  );

  integer input_file,metrics_file,trace_file,read_count;
  integer scenario_id=-1,row_scenario,ae,an,pr,pe;
  integer logical_second=0,total_seconds=0,scenario_count=0;
  integer previous_stage[0:4],previous_phase[0:4],previous_level[0:4],entry_second[0:4];
  integer checks[0:4],errors[0:4];
  integer internal_shadow[0:4][0:1];
  longint true_queue[0:4][0:1],arrivals[0:4][0:1],departures[0:4][0:1];
  longint queue_area[0:4][0:1],max_queue[0:4][0:1],overflow[0:4][0:1];
  integer prediction_count[0:4],ready_seconds[0:4];
  reg prediction_was_valid[0:4];
  string input_path="ai/optimization_v3/data/final_holdout_traces.txt";
  string metrics_path="logs/ai_v3_metrics.csv";
  string trace_path="logs/ai_v3_trace.csv";

  task check;
    input integer s;
    input condition;
    input [1023:0] message;
    begin
      checks[s]=checks[s]+1;
      if(condition!==1'b1)begin
        errors[s]=errors[s]+1;
        $display("AI_V3_COMPARISON_FAIL scenario=%0d second=%0d side=%0d: %0s",scenario_id,logical_second,s,message);
        $fatal(1,"closed-loop safety assertion");
      end
    end
  endtask

  // Public state/lamp checks are independent of the controller's internals.
  task monitor;
    input integer s;
    integer bitno,duration;
    begin
      check(s,(^{veh_red[s],veh_yellow[s],veh_green[s],ped_green[s],stage[s],phase_id[s],countdown[s]})!==1'bx,"unknown state or lamp");
      check(s,$countones(veh_green[s])<=1,"conflicting vehicle greens");
      check(s,$countones(ped_green[s])<=1,"conflicting pedestrian greens");
      check(s,(veh_green[s]&veh_yellow[s])==0,"green/yellow overlap");
      if(stage[s]==0&&phase_id[s]<4)
        check(s,veh_green[s]==(4'b1<<phase_id[s]),"green lamp differs from vehicle phase");
      if(stage[s]==0&&phase_id[s]>=4)
        check(s,ped_green[s]==(2'b1<<(phase_id[s]-4)),"pedestrian lamp differs from crossing phase");
      for(bitno=0;bitno<4;bitno=bitno+1)
        check(s,(veh_red[s][bitno]+veh_yellow[s][bitno]+veh_green[s][bitno])==1,"vehicle head is not one-hot");
      if(ped_green[s]!=0)
        check(s,veh_red[s]==15&&veh_green[s]==0&&veh_yellow[s]==0,"pedestrian conflicts with vehicle light");
      if(stage[s]==2)
        check(s,veh_red[s]==15&&veh_green[s]==0&&veh_yellow[s]==0&&ped_green[s]==0,"all-red output");
      check(s,active_plan[s]==1,"comparison must use the same plan1");
      if(stage[s]!=previous_stage[s]||phase_id[s]!=previous_phase[s]||service_level[s]!=previous_level[s])begin
        duration=logical_second-entry_second[s];
        case(previous_stage[s])
          0: if(previous_phase[s]<4)begin
            check(s,duration>=15&&duration<=45,"vehicle green outside15..45s");
            check(s,stage[s]==1,"vehicle green must enter yellow");
            if(previous_level[s]==2)check(s,duration==15,"urgent green not15s");
          end else begin
            check(s,duration==8,"pedestrian green not8s");
            check(s,stage[s]==2,"pedestrian must enter all-red");
          end
          1:begin
            check(s,duration==3,"yellow not3s");
            check(s,stage[s]==2,"yellow must enter all-red");
          end
          2:begin
            check(s,duration==1,"all-red not1s");
            check(s,stage[s]==0,"plan1 must leave all-red for service");
          end
          default:check(s,0,"unexpected comparison stage");
        endcase
        entry_second[s]=logical_second;
      end
      previous_stage[s]=stage[s];previous_phase[s]=phase_id[s];previous_level[s]=service_level[s];
    end
  endtask

  // Checks only state changes between second enables, avoiding millions of
  // redundant checks. The independent directed core TB also runs separately.
  reg [9:0] last_control[0:4];
  reg control_initialized=0;
  reg sampled_tick;
  integer off_tick_side;
  always @(posedge clk)begin
    sampled_tick=sec_tick;
    #1;
    if(rst)begin
      control_initialized=0;
      for(off_tick_side=0;off_tick_side<5;off_tick_side=off_tick_side+1)prediction_was_valid[off_tick_side]=0;
    end
    else begin
      if(control_initialized&&!sampled_tick)begin
        for(off_tick_side=0;off_tick_side<5;off_tick_side=off_tick_side+1)
          if({stage[off_tick_side],phase_id[off_tick_side],service_level[off_tick_side],active_plan[off_tick_side]}!==last_control[off_tick_side])
            check(off_tick_side,0,"control changed without sec_tick");
      end
      for(off_tick_side=0;off_tick_side<5;off_tick_side=off_tick_side+1)
        last_control[off_tick_side]={stage[off_tick_side],phase_id[off_tick_side],service_level[off_tick_side],active_plan[off_tick_side]};
      control_initialized=1;
      for(off_tick_side=1;off_tick_side<5;off_tick_side=off_tick_side+1)begin
        if(arm_valid[off_tick_side])begin
          check(off_tick_side,!prediction_was_valid[off_tick_side],"prediction_valid must be a single pulse");
          check(off_tick_side,arm_ready[off_tick_side],"valid without ready");
          prediction_count[off_tick_side]=prediction_count[off_tick_side]+1;
        end
        prediction_was_valid[off_tick_side]=arm_valid[off_tick_side];
      end
      if(prediction_valid)begin
        check(2,history_count==8,"current/MA8 arms lack full MA8 history");
        check(2,naive_ew_q4==(flow_ew[0]<<4)&&naive_ns_q4==(flow_ns[0]<<4),"persistence Q4 differs from current flow");
      end
    end
  end

  task reset_case;
    input integer new_scenario;
    integer s,d;
    begin
      @(negedge clk);rst=1;sec_tick=0;arrival_ew=0;arrival_ns=0;priority_req=0;ped_req=0;
      repeat(4)@(posedge clk);
      @(negedge clk);
      scenario_id=new_scenario;logical_second=0;
      for(s=0;s<5;s=s+1)begin
        previous_stage[s]=2;previous_phase[s]=0;previous_level[s]=0;entry_second[s]=0;
        checks[s]=0;errors[s]=0;prediction_count[s]=0;ready_seconds[s]=0;
        for(d=0;d<2;d=d+1)begin
          true_queue[s][d]=0;arrivals[s][d]=0;departures[s][d]=0;
          queue_area[s][d]=0;max_queue[s][d]=0;overflow[s][d]=0;
          internal_shadow[s][d]=0;
        end
      end
      rst=0;repeat(2)@(posedge clk);
      scenario_count=scenario_count+1;
      $display("AI_V3_COMPARISON_SCENARIO %0d",scenario_id);
    end
  endtask

  task run_second;
    input integer ew,ns,prio,ped;
    integer s,d,incoming,service,internal_sum,slot,remaining_ew,remaining_ns,token_ew,token_ns;
    longint available,actual_departures;
    begin
      @(negedge clk);
      // Each input row is a SECOND total (0..255), whereas the actual arrival
      // interface accepts at most 15 tokens per clock. Reserve 16 clocks in
      // every CLK_PER_SECOND frame, even for small arrivals, so second-edge
      // spacing is fixed. Publish the final <=15 tokens at sec_tick.
      remaining_ew=ew;remaining_ns=ns;
      for(slot=0;slot<16;slot=slot+1)begin
        token_ew=(remaining_ew>15)?(((remaining_ew-15)>15)?15:(remaining_ew-15)):0;
        token_ns=(remaining_ns>15)?(((remaining_ns-15)>15)?15:(remaining_ns-15)):0;
        remaining_ew=remaining_ew-token_ew;remaining_ns=remaining_ns-token_ns;
        arrival_ew=token_ew;arrival_ns=token_ns;
        for(s=0;s<5;s=s+1)for(d=0;d<2;d=d+1)begin
          internal_sum=internal_shadow[s][d]+((d==0)?token_ew:token_ns);
          if(internal_sum>255)begin
            overflow[s][d]=overflow[s][d]+internal_sum-255;
            internal_shadow[s][d]=255;
          end else internal_shadow[s][d]=internal_sum;
        end
        @(posedge clk);#2;@(negedge clk);
      end
      // Use the OLD green outputs for service on this sec_tick edge, exactly
      // matching smart_flow_stats. Unsaturated observer queues are independent.
      for(s=0;s<5;s=s+1)for(d=0;d<2;d=d+1)begin
        incoming=(d==0)?ew:ns;
        service=(d==0)?((|veh_green[s][1:0])?2:0):((|veh_green[s][3:2])?2:0);
        available=true_queue[s][d]+incoming;
        actual_departures=(available<service)?available:service;
        true_queue[s][d]=available-actual_departures;
        arrivals[s][d]=arrivals[s][d]+incoming;
        departures[s][d]=departures[s][d]+actual_departures;
        queue_area[s][d]=queue_area[s][d]+true_queue[s][d];
        if(true_queue[s][d]>max_queue[s][d])max_queue[s][d]=true_queue[s][d];
        internal_sum=internal_shadow[s][d]+((d==0)?remaining_ew:remaining_ns)-service;
        if(internal_sum>255)begin
          overflow[s][d]=overflow[s][d]+internal_sum-255;
          internal_shadow[s][d]=255;
        end else if(internal_sum<0)internal_shadow[s][d]=0;
        else internal_shadow[s][d]=internal_sum;
      end
      arrival_ew=remaining_ew;arrival_ns=remaining_ns;priority_req=prio;ped_req=ped;sec_tick=1;
      @(posedge clk);#2;
      logical_second=logical_second+1;total_seconds=total_seconds+1;
      for(s=0;s<5;s=s+1)begin
        monitor(s);
        check(s,queue_ew[s]==internal_shadow[s][0]&&queue_ns[s]==internal_shadow[s][1],"internal queue shadow mismatch");
        check(s,flow_ew[s]==ew&&flow_ns[s]==ns,"published flow differs from full-second input");
      end
      @(negedge clk);sec_tick=0;arrival_ew=0;arrival_ns=0;priority_req=0;ped_req=0;
      repeat(CLOCKS_PER_SECOND-17)@(posedge clk);
      #2;
      for(s=1;s<5;s=s+1)if(arm_ready[s])ready_seconds[s]=ready_seconds[s]+1;
      if(busy)check(1,0,"V3 predictor did not finish within one logical second");
      if(old_busy)check(4,0,"V2 predictor did not finish within one logical second");
      for(s=1;s<4;s=s+1)if(adaptive_busy[s])check(s,0,"MPC did not finish within one logical second");
      for(s=0;s<5;s=s+1)
        $fdisplay(trace_file,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
          scenario_id,logical_second,s,ew,ns,true_queue[s][0],true_queue[s][1],queue_ew[s],queue_ns[s],
          stage[s],phase_id[s],service_level[s],countdown[s],veh_green[s],ped_green[s],
          arm_prediction_ew[s],arm_prediction_ns[s],arm_ready[s],prio,ped,departures[s][0],departures[s][1],
          arm_forecast_ew[s],arm_forecast_ns[s],((s==0)?-1:((s==4)?0:((CONTROL_MPC!=0)?-1:PREDICTION_OWN_HEAD))),
          ((s==0)?-1:((s==4)?0:((CONTROL_MPC!=0)?-1:(phase_id[s][0]?PREDICTION_OTHER_ODD_HEAD:PREDICTION_OTHER_EVEN_HEAD)))),
          adaptive_value[s],adaptive_ready[s],adaptive_phase[s]);
    end
  endtask

  task finish_case;
    integer s;
    begin
      for(s=0;s<5;s=s+1)begin
        check(s,arrivals[s][0]+arrivals[s][1]==departures[s][0]+departures[s][1]+true_queue[s][0]+true_queue[s][1],"observer vehicle conservation");
        $fdisplay(metrics_file,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
          scenario_id,s,logical_second,arrivals[s][0]+arrivals[s][1],departures[s][0]+departures[s][1],
          queue_area[s][0]+queue_area[s][1],(max_queue[s][0]>max_queue[s][1])?max_queue[s][0]:max_queue[s][1],
          overflow[s][0]+overflow[s][1],checks[s],errors[s],
          arrivals[s][0],arrivals[s][1],departures[s][0],departures[s][1],
          queue_area[s][0],queue_area[s][1],max_queue[s][0],max_queue[s][1],overflow[s][0],overflow[s][1],
          true_queue[s][0],true_queue[s][1],prediction_count[s],ready_seconds[s],
          queue_ew[s],queue_ns[s]);
      end
    end
  endtask

  initial begin
    if($value$plusargs("INPUT=%s",input_path))begin end
    if($value$plusargs("METRICS=%s",metrics_path))begin end
    if($value$plusargs("TRACE=%s",trace_path))begin end
    input_file=$fopen(input_path,"r");metrics_file=$fopen(metrics_path,"w");trace_file=$fopen(trace_path,"w");
    if(!input_file||!metrics_file||!trace_file)$fatal(1,"cannot open comparison input/output files; run from project root with logs directory");
    $fdisplay(metrics_file,"scenario,side,seconds,arrivals,departures,queue_area,maxq,overflow,safety_checks,safety_errors,arrivals_ew,arrivals_ns,departures_ew,departures_ns,queue_area_ew,queue_area_ns,maxq_ew,maxq_ns,overflow_ew,overflow_ns,final_queue_ew,final_queue_ns,ai_predictions,ai_ready_seconds,internal_queue_ew,internal_queue_ns");
    $fdisplay(trace_file,"scenario,second,side,arrival_ew,arrival_ns,true_queue_ew,true_queue_ns,internal_queue_ew,internal_queue_ns,stage,phase,service,countdown,green,ped_green,predicted_ew_q4,predicted_ns_q4,prediction_ready,priority_req,ped_req,departures_ew,departures_ns,forecast_ew_all,forecast_ns_all,own_head,opponent_head,adaptive_budget,budget_ready,budget_phase");
    while(!$feof(input_file))begin
      read_count=$fscanf(input_file,"%d %d %d %d %d",row_scenario,ae,an,pr,pe);
      if(read_count==5)begin
        if(ae<0||ae>255||an<0||an>255||pr<0||pr>15||pe<0||pe>3)$fatal(1,"invalid control trace value");
        if(row_scenario!=scenario_id)begin
          if(scenario_id!=-1)finish_case;
          reset_case(row_scenario);
        end
        run_second(ae,an,pr,pe);
      end else if(read_count!=-1&&read_count!=0)$fatal(1,"malformed control trace row");
      else if(read_count==0)$fatal(1,"control trace must contain numeric rows without headers");
    end
    if(scenario_id==-1)$fatal(1,"comparison input is empty");
    finish_case;
    $fclose(input_file);$fclose(metrics_file);$fclose(trace_file);
    $display("SMART_AI_V3_COMPARISON_PASS scenarios=%0d logical_seconds=%0d",scenario_count,total_seconds);
    $finish;
  end
  initial begin #4000000000.0;$fatal(1,"closed-loop comparison watchdog");end
endmodule
