`timescale 1ns/1ps
module smart_green_mpc_tb #(
    parameter integer HORIZON=32,
    parameter integer TERMINAL_WEIGHT=8,
    parameter integer LANES=8,
    parameter integer MIN_VECTORS=2048,
    parameter integer CHECK_COSTS=1,
    parameter VECTORS_FILE="ai/data/mpc_vectors.txt"
);
    localparam integer EXPECTED_LATENCY=2*(1+HORIZON+LANES)+1;
    reg clk=0;always #5 clk=~clk;
    reg rst=1,invalidate=0,start=0;
    reg [1:0] phase=0;
    reg [5:0] elapsed=0;
    reg [7:0] queue_ew=0,queue_ns=0;
    reg [31:0] forecast_ew=0,forecast_ns=0;
    wire budget_valid,budget_ready,busy;
    wire [5:0] budget;
    wire [1:0] budget_phase;
    smart_green_mpc #(.HORIZON(HORIZON),.TERMINAL_WEIGHT(TERMINAL_WEIGHT),.LANES(LANES)) dut(.*);
    integer vector_file,checks=0,scenarios=0,vectors=0,cycle_count=0,accepted_cycle=0,timeout;
    integer present,status,j,k,observed_latency=0;
    longint unsigned token;
    reg [1:0] vector_phase;
    reg [5:0] vector_elapsed,expected_budget;
    reg [7:0] vector_queue_ew,vector_queue_ns;
    reg [31:0] vector_forecast_ew,vector_forecast_ns,expected_costs[0:15];
    reg [5:0] held_budget,previous_budget;
    reg [1:0] held_phase,previous_phase;
    reg previous_valid=0,monitor_initialized=0;
    always @(posedge clk)cycle_count=cycle_count+1;

    task check;
        input condition;input [1023:0] message;
        begin
            checks=checks+1;
            if(condition!==1'b1)begin
                $display("GREEN_MPC_FAIL vector=%0d cycle=%0d state=%0d: %0s",vectors,cycle_count,dut.state,message);
                $fatal(1,"green MPC assertion");
            end
        end
    endtask

    always @(posedge clk)begin
        #1;
        if(rst)begin monitor_initialized=0;previous_valid=0;end
        else begin
            check((^{budget_valid,budget_ready,budget,budget_phase,busy})!==1'bx,"unknown output");
            check(budget>=15&&budget<=45&&budget[0],"budget outside odd15..45 candidates");
            if(budget_valid)begin check(!previous_valid,"valid longer than one cycle");check(budget_ready&&!busy,"invalid result qualification");end
            if(monitor_initialized&&(budget!=previous_budget||budget_phase!=previous_phase))check(budget_valid,"budget/phase changed without valid");
            previous_budget=budget;previous_phase=budget_phase;previous_valid=budget_valid;monitor_initialized=1;
        end
    end

    task reset_design;
        begin
            @(negedge clk);rst=1;start=0;invalidate=0;
            repeat(3)@(posedge clk);@(negedge clk);rst=0;@(posedge clk);#2;
            check(!busy&&!budget_ready&&!budget_valid&&budget==15,"reset must invalidate result");
        end
    endtask

    task launch;
        begin
            @(negedge clk);phase=vector_phase;elapsed=vector_elapsed;queue_ew=vector_queue_ew;queue_ns=vector_queue_ns;
            forecast_ew=vector_forecast_ew;forecast_ns=vector_forecast_ns;start=1;
            @(posedge clk);#2;accepted_cycle=cycle_count;
            check(busy&&!budget_ready&&!budget_valid,"start did not snapshot/withdraw old qualification");
            @(negedge clk);start=0;
            // The in-flight engine must not depend on live changing inputs.
            phase=~vector_phase;elapsed=63;queue_ew=255;queue_ns=255;
            forecast_ew=~vector_forecast_ew;forecast_ns=~vector_forecast_ns;
        end
    endtask

    task await_result;
        begin
            timeout=0;
            while(!budget_valid&&timeout<120)begin @(posedge clk);#2;timeout=timeout+1;end
            check(timeout<120,"latency exceeds120 clocks");
            observed_latency=cycle_count-accepted_cycle;
            check(observed_latency==EXPECTED_LATENCY,"latency differs from two-group schedule");
            check(budget_phase==vector_phase&&budget==expected_budget,"selected budget/phase differs from reference");
            if(CHECK_COSTS)for(k=0;k<16;k=k+1)check(dut.candidate_costs[k]==expected_costs[k],"per-candidate queue cost differs from integer reference");
        end
    endtask

    task read_vector;
        output integer available;
        integer result,n;
        begin
            available=0;result=$fscanf(vector_file,"%d",token);
            if(result==1)begin
                available=1;check(token<=3,"bad vector phase");vector_phase=token;
                result=$fscanf(vector_file,"%d",token);if(result!=1||token>63)$fatal(1,"bad elapsed");vector_elapsed=token;
                result=$fscanf(vector_file,"%d",token);if(result!=1||token>255)$fatal(1,"bad EW queue");vector_queue_ew=token;
                result=$fscanf(vector_file,"%d",token);if(result!=1||token>255)$fatal(1,"bad NS queue");vector_queue_ns=token;
                result=$fscanf(vector_file,"%d",token);if(result!=1||token>64'd4294967295)$fatal(1,"bad EW forecast");vector_forecast_ew=token;
                result=$fscanf(vector_file,"%d",token);if(result!=1||token>64'd4294967295)$fatal(1,"bad NS forecast");vector_forecast_ns=token;
                result=$fscanf(vector_file,"%d",token);if(result!=1||token<15||token>45)$fatal(1,"bad expected budget");expected_budget=token;
                if(CHECK_COSTS)for(n=0;n<16;n=n+1)begin
                    result=$fscanf(vector_file,"%d",token);if(result!=1||token>64'd4294967295)$fatal(1,"bad reference cost");expected_costs[n]=token;
                end
            end else if(result!=-1)$fatal(1,"malformed vector row");
        end
    endtask

    task zero_snapshot;
        begin
            vector_phase=3;vector_elapsed=44;vector_queue_ew=0;vector_queue_ns=0;
            vector_forecast_ew=0;vector_forecast_ns=0;expected_budget=15;
            for(j=0;j<16;j=j+1)expected_costs[j]=0;
        end
    endtask

    task no_stale_result;
        begin repeat(EXPECTED_LATENCY+3)begin @(posedge clk);#2;check(!budget_valid&&!budget_ready&&!busy,"canceled work leaked a stale result");end end
    endtask

    initial begin
        if(LANES!=8||HORIZON<1||HORIZON>48)$fatal(1,"this TB requires8 lanes and a horizon fitting120-cycle contract");
        vector_file=$fopen(VECTORS_FILE,"r");if(!vector_file)$fatal(1,"cannot open MPC vectors");
        scenarios=scenarios+1;reset_design;
        while(!$feof(vector_file))begin
            read_vector(present);
            if(present)begin
                vectors=vectors+1;launch;await_result;
                held_budget=budget;held_phase=budget_phase;
                repeat(2)begin @(posedge clk);#2;check(budget_ready&&!budget_valid&&budget==held_budget&&budget_phase==held_phase,"ready result must hold");end
            end
        end
        $fclose(vector_file);check(vectors>=MIN_VECTORS,"too few reference states");

        scenarios=scenarios+1;zero_snapshot;
        @(negedge clk);invalidate=1;@(posedge clk);#2;
        check(!budget_ready&&!busy&&!budget_valid,"invalidate must withdraw an idle result");
        @(negedge clk);start=1; // invalidate still1: it must beat simultaneous start.
        @(posedge clk);#2;check(!budget_ready&&!busy&&!budget_valid,"invalidate/start priority");
        @(negedge clk);start=0;invalidate=0;launch;await_result;

        scenarios=scenarios+1;launch;
        repeat(4)@(posedge clk);@(negedge clk);start=1;
        @(posedge clk);#2;check(!busy&&!budget_ready&&!budget_valid,"busy reentry must cancel and require fresh start");
        @(negedge clk);start=0;no_stale_result;launch;await_result;

        scenarios=scenarios+1;launch;
        while(cycle_count<accepted_cycle+EXPECTED_LATENCY-1)begin @(posedge clk);#2;end
        held_budget=budget;held_phase=budget_phase;
        @(negedge clk);invalidate=1;@(posedge clk);#2;
        check(!busy&&!budget_ready&&!budget_valid&&budget==held_budget&&budget_phase==held_phase,"completion-edge invalidation must cancel publication");
        @(negedge clk);invalidate=0;no_stale_result;launch;await_result;

        scenarios=scenarios+1;launch;repeat(5)@(posedge clk);reset_design;no_stale_result;
        zero_snapshot;launch;await_result;
        $display("SMART_GREEN_MPC_PASS checks=%0d scenarios=%0d states=%0d candidate_costs=%0d HORIZON=%0d ETA=%0d latency_cycles=%0d",checks,scenarios,vectors,vectors*16,HORIZON,TERMINAL_WEIGHT,observed_latency);
        $finish;
    end
    initial begin #2000000000;$fatal(1,"MPC TB watchdog");end
endmodule
