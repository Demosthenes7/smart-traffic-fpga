`timescale 1ns/1ps
module smart_flow_predictor_tb;
    parameter WEIGHTS_FILE = "ai/model/weights.hex";
    parameter VECTORS_FILE = "ai/data/predictor_vectors.txt";
    reg clk=0;
    always #5 clk=~clk;
    reg rst=1, stats_valid=0;
    reg [7:0] flow_ew=0, flow_ns=0;
    wire prediction_valid, prediction_ready, busy;
    wire [7:0] predicted_ew, predicted_ns;
    smart_flow_predictor #(.WEIGHTS_FILE(WEIGHTS_FILE)) dut(.*);

    integer checks=0, scenarios=0, vectors=0, cycle_count=0;
    integer fd, model_fd, fields, fields_ns, j;
    integer ew_features[0:7], ns_features[0:7];
    integer expected_ew, expected_ns, accepted_cycle;
    integer latency_min=100000, latency_max=0;
    reg old_valid=0, old_busy=0;
    reg [7:0] old_ew=0, old_ns=0;

    task check;
        input condition;
        input [1023:0] message;
        begin
            checks=checks+1;
            if (condition !== 1'b1) begin
                $display("PREDICTOR_FAIL cycle=%0d vectors=%0d state=%0d: %0s",
                         cycle_count,vectors,dut.state,message);
                $fatal(1,"smart_flow_predictor_tb assertion");
            end
        end
    endtask

    task clocks;
        input integer n;
        begin repeat(n) begin @(posedge clk); #2; end end
    endtask

    task reset_design;
        begin
            @(negedge clk); rst=1; stats_valid=0; flow_ew=0; flow_ns=0;
            clocks(3);
            @(negedge clk); rst=0;
            clocks(1);
            check(!busy&&!prediction_ready&&!prediction_valid,
                  "reset must clear all result qualifications");
            check(predicted_ew==0&&predicted_ns==0,"reset outputs");
        end
    endtask

    task publish;
        input integer ew,ns;
        begin
            @(negedge clk); flow_ew=ew; flow_ns=ns; stats_valid=1;
            @(posedge clk); #2; accepted_cycle=cycle_count;
            check(!prediction_ready&&!prediction_valid,
                  "every statistics publication must invalidate the previous prediction");
            @(negedge clk); stats_valid=0;
            @(posedge clk); #2;
        end
    endtask

    task load_cold_window;
        begin
            for (integer feature=0;feature<8;feature=feature+1) begin
                publish(ew_features[feature],ns_features[feature]);
                if (feature<7)
                    check(!busy&&!prediction_ready&&!prediction_valid,
                          "cold start must collect eight complete seconds");
            end
            check(busy&&!prediction_ready,"eighth sample must start both predictions");
        end
    endtask

    task await_result;
        input integer expected_e,expected_n;
        integer waited,latency;
        reg [7:0] saved_e,saved_n;
        begin
            waited=0;
            while (!prediction_valid && waited<990) begin
                clocks(1); waited=waited+1;
            end
            check(prediction_valid&&prediction_ready&&!busy,
                  "both-direction result did not complete before the next board second");
            latency=cycle_count-accepted_cycle;
            check(latency==932,"synchronous ROM/MAC schedule must take exactly932 clocks");
            if(latency<latency_min)latency_min=latency;
            if(latency>latency_max)latency_max=latency;
            if(predicted_ew!==expected_e[7:0] || predicted_ns!==expected_n[7:0])
                $display("PREDICTOR_VECTOR expected=%0d,%0d actual=%0d,%0d",
                         expected_e,expected_n,predicted_ew,predicted_ns);
            check(predicted_ew===expected_e[7:0]&&predicted_ns===expected_n[7:0],
                  "RTL result differs from exported integer reference");
            saved_e=predicted_ew; saved_n=predicted_ns;
            clocks(1);
            check(!prediction_valid&&prediction_ready&&!busy,"valid must be one clock;ready must remain high");
            clocks(3);
            check(prediction_ready&&predicted_ew==saved_e&&predicted_ns==saved_n,
                  "accepted result must remain stable between publications");
        end
    endtask

    always @(posedge clk) begin
        cycle_count=cycle_count+1;
        #1;
        if(rst)begin old_valid=0;old_busy=0;old_ew=0;old_ns=0;end
        else begin
            check((^{prediction_valid,prediction_ready,busy,predicted_ew,predicted_ns})!==1'bx,
                  "unknown public predictor signal");
            if(prediction_valid)begin
                check(!old_valid,"result-valid pulse wider than one clock");
                check(prediction_ready&&!busy,"valid result must be ready and idle");
            end
            if(busy&&old_busy)
                check(predicted_ew==old_ew&&predicted_ns==old_ns,
                      "directions must publish together, never halfway through inference");
            old_valid=prediction_valid;old_busy=busy;
            old_ew=predicted_ew;old_ns=predicted_ns;
        end
    end

    initial begin
        model_fd=$fopen(WEIGHTS_FILE,"r");
        if(model_fd==0)$fatal(1,"cannot open predictor ROM file %s",WEIGHTS_FILE);
        $fclose(model_fd);
        fd=$fopen(VECTORS_FILE,"r");
        if(fd==0)$fatal(1,"cannot open predictor reference vectors %s",VECTORS_FILE);

        scenarios=scenarios+1;
        $display("PREDICTOR_SCENARIO independent exported fixed-point vectors,paired directions,cold start,atomic result");
        while(!$feof(fd)) begin
            fields=$fscanf(fd,"%d %d %d %d %d %d %d %d %d\n",
                ew_features[0],ew_features[1],ew_features[2],ew_features[3],
                ew_features[4],ew_features[5],ew_features[6],ew_features[7],expected_ew);
            if(fields==-1)break;
            if(fields!=9)$fatal(1,"malformed EW reference vector after %0d vectors",vectors);
            fields_ns=$fscanf(fd,"%d %d %d %d %d %d %d %d %d\n",
                ns_features[0],ns_features[1],ns_features[2],ns_features[3],
                ns_features[4],ns_features[5],ns_features[6],ns_features[7],expected_ns);
            if(fields_ns==-1)begin
                for(j=0;j<8;j=j+1)ns_features[j]=ew_features[j];
                expected_ns=expected_ew;
                vectors=vectors+1;
            end else begin
                if(fields_ns!=9)$fatal(1,"malformed NS reference vector after %0d vectors",vectors);
                vectors=vectors+2;
            end
            for(j=0;j<8;j=j+1)
                check(ew_features[j]>=0&&ew_features[j]<=15&&ns_features[j]>=0&&ns_features[j]<=15,
                      "reference input is outside supported0..15 domain");
            check(expected_ew>=0&&expected_ew<=255&&expected_ns>=0&&expected_ns<=255,
                  "reference output outside unsignedQ4 range");
            reset_design;
            load_cold_window;
            await_result(expected_ew,expected_ns);
        end
        $fclose(fd);
        check(vectors>=2048,"reference corpus must contain at least2048 independent windows");

        scenarios=scenarios+1;
        $display("PREDICTOR_SCENARIO out-of-domain sample invalidates both directions and requires fresh8-second history");
        publish(16,ns_features[7]);
        check(!busy&&!prediction_ready&&dut.history_count==0,"EW out-of-domain sample must flush history");
        clocks(1000);check(!prediction_valid&&!prediction_ready,"invalid history produced a delayed result");
        load_cold_window;await_result(expected_ew,expected_ns);
        publish(ew_features[7],255);
        check(!busy&&!prediction_ready&&dut.history_count==0,"NS out-of-domain sample must flush history");
        load_cold_window;await_result(expected_ew,expected_ns);

        scenarios=scenarios+1;
        $display("PREDICTOR_SCENARIO busy-time statistics abort computation and flush incomplete history");
        publish(ew_features[7],ns_features[7]);
        check(busy,"warm history must start inference on the next sample");
        clocks(25);
        publish(0,0);
        check(!busy&&!prediction_ready&&dut.history_count==0,"busy overrun was not cancelled");
        clocks(1000);check(!prediction_valid&&!prediction_ready,"cancelled inference leaked a result");
        load_cold_window;await_result(expected_ew,expected_ns);

        scenarios=scenarios+1;
        $display("PREDICTOR_SCENARIO reset during inference cancels old result and restarts cold history");
        publish(ew_features[7],ns_features[7]);
        clocks(500);
        reset_design;
        clocks(1000);check(!prediction_valid&&!prediction_ready&&!busy,"reset inference leaked an old result");
        load_cold_window;await_result(expected_ew,expected_ns);

        $display("SMART_FLOW_PREDICTOR_PASS checks=%0d scenarios=%0d vectors=%0d latency_min=%0d latency_max=%0d",
                 checks,scenarios,vectors,latency_min,latency_max);
        $finish;
    end
    initial begin #100000000;$fatal(1,"predictor TB watchdog expired");end
endmodule
