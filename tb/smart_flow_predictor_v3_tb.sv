`timescale 1ns/1ps
module smart_flow_predictor_v3_tb #(
    parameter integer INPUTS=128,
    parameter integer HIDDEN=256,
    parameter integer LANES=128,
    parameter integer OUTPUTS=4,
    parameter integer MIN_VECTORS=2048,
    parameter WEIGHTS_FILE="ai/model/weights_v3.hex",
    parameter VECTORS_FILE="ai/data/predictor_v3_vectors.txt"
);
    localparam integer BLOCKS=(HIDDEN+LANES-1)/LANES;
    localparam integer EXPECTED_LATENCY=2*(BLOCKS*(INPUTS+5)+(HIDDEN+5));
    reg clk=0;always #5 clk=~clk;
    reg rst=1,stats_valid=0;
    reg [7:0] flow_ew=0,flow_ns=0;
    wire prediction_valid,prediction_ready,busy;
    wire [31:0] forecast_ew,forecast_ns;
    wire [7:0] predicted_ew,predicted_ns;
    smart_flow_predictor_v3 #(.INPUTS(INPUTS),.HIDDEN(HIDDEN),.LANES(LANES),.OUTPUTS(OUTPUTS),.WEIGHTS_FILE(WEIGHTS_FILE)) dut(.*);
    integer vector_file,checks=0,scenarios=0,vector_count=0,pairs=0;
    integer cycle_count=0,accepted_cycle=0,latency,observed_latency=0;
    integer ew_features[0:INPUTS-1],ns_features[0:INPUTS-1];
    integer ew_expected[0:3],ns_expected[0:3];
    integer ew_present,ns_present,j,k,status,token,timeout;
    reg [31:0] held_ew,held_ns;
    reg [31:0] previous_ew=0,previous_ns=0;
    reg previous_valid=0,monitor_started=0;
    always @(posedge clk)cycle_count=cycle_count+1;

    task check;
        input condition;input [1023:0] message;
        begin
            checks=checks+1;
            if(condition!==1'b1)begin
                $display("PREDICTOR_V3_FAIL pair=%0d cycle=%0d state=%0d: %0s",pairs,cycle_count,dut.state,message);
                $fatal(1,"V3 predictor assertion");
            end
        end
    endtask

    always @(posedge clk)begin
        #1;
        if(rst)begin monitor_started=0;previous_valid=0;end
        else begin
            check((^{forecast_ew,forecast_ns,prediction_valid,prediction_ready,busy})!==1'bx,"unknown public output");
            check(predicted_ew==forecast_ew[7:0]&&predicted_ns==forecast_ns[7:0],"legacy output must be channel0");
            if(prediction_valid)begin
                check(!previous_valid,"valid must be a one-clock pulse");
                check(prediction_ready&&!busy,"valid requires ready and idle engine");
            end
            if(monitor_started&&(forecast_ew!=previous_ew||forecast_ns!=previous_ns))
                check(prediction_valid,"all direction/horizon results must publish atomically on valid");
            previous_ew=forecast_ew;previous_ns=forecast_ns;previous_valid=prediction_valid;monitor_started=1;
        end
    end

    task reset_design;
        begin
            @(negedge clk);rst=1;stats_valid=0;flow_ew=0;flow_ns=0;
            repeat(3)@(posedge clk);@(negedge clk);rst=0;
            @(posedge clk);#2;
            check(!busy&&!prediction_ready&&!prediction_valid&&forecast_ew==0&&forecast_ns==0,"reset state");
        end
    endtask

    task publish;
        input integer ew,ns;
        begin
            @(negedge clk);flow_ew=ew;flow_ns=ns;stats_valid=1;
            @(posedge clk);#2;accepted_cycle=cycle_count;
            @(negedge clk);stats_valid=0;@(posedge clk);#2;
        end
    endtask

    task await_result;
        begin
            timeout=0;
            while(!prediction_valid&&timeout<EXPECTED_LATENCY+8)begin
                @(posedge clk);#2;timeout=timeout+1;
            end
            check(timeout<EXPECTED_LATENCY+8,"prediction timeout");
            latency=cycle_count-accepted_cycle;
            check(latency==EXPECTED_LATENCY,"actual latency differs from block pipeline formula");
            observed_latency=latency;
            check(prediction_ready&&!busy,"result qualification");
        end
    endtask

    task read_vector;
        input integer direction;
        output integer present;
        integer n,result,value;
        begin
            present=0;
            result=$fscanf(vector_file,"%d",value);
            if(result==1)begin
                present=1;
                for(n=0;n<INPUTS;n=n+1)begin
                    if(n!=0)result=$fscanf(vector_file,"%d",value);
                    if(result!=1||value<0||value>15)$fatal(1,"malformed V3 vector feature");
                    if(direction==0)ew_features[n]=value;else ns_features[n]=value;
                end
                for(n=0;n<4;n=n+1)begin
                    result=$fscanf(vector_file,"%d",value);
                    if(result!=1||value<0||value>255)$fatal(1,"malformed V3 expected result");
                    if(direction==0)ew_expected[n]=value;else ns_expected[n]=value;
                end
                vector_count=vector_count+1;
            end else if(result!=-1)$fatal(1,"V3 vector file must contain numeric rows without headers");
        end
    endtask

    initial begin
        if(OUTPUTS!=4||LANES<4||INPUTS<1||INPUTS>128||HIDDEN<1||HIDDEN>256)
            $fatal(1,"unsupported V3 test parameters");
        vector_file=$fopen(VECTORS_FILE,"r");
        if(!vector_file)$fatal(1,"cannot open V3 vector file");
        scenarios=scenarios+1;
        while(!$feof(vector_file))begin
            read_vector(0,ew_present);
            if(ew_present)begin
                read_vector(1,ns_present);
                if(!ns_present)begin
                    for(j=0;j<INPUTS;j=j+1)ns_features[j]=ew_features[j];
                    for(j=0;j<4;j=j+1)ns_expected[j]=ew_expected[j];
                end
                pairs=pairs+1;reset_design;
                for(j=0;j<INPUTS;j=j+1)begin
                    publish(ew_features[j],ns_features[j]);
                    if(j<INPUTS-1)check(!busy&&!prediction_ready&&!prediction_valid,"cold start must collect all INPUTS windows");
                end
                await_result;
                for(j=0;j<4;j=j+1)begin
                    check(forecast_ew[j*8 +:8]==ew_expected[j],"EW horizon differs from integer reference");
                    check(forecast_ns[j*8 +:8]==ns_expected[j],"NS horizon differs from integer reference");
                end
                held_ew=forecast_ew;held_ns=forecast_ns;
                repeat(3)begin @(posedge clk);#2;check(prediction_ready&&!prediction_valid&&forecast_ew==held_ew&&forecast_ns==held_ns,"results must hold between publications");end
            end
        end
        $fclose(vector_file);
        check(vector_count>=MIN_VECTORS,"too few independent integer reference vectors");

        scenarios=scenarios+1;
        publish(16,0);
        check(!busy&&!prediction_ready&&!prediction_valid,"out-of-domain sample must invalidate both directions");
        check(forecast_ew==held_ew&&forecast_ns==held_ns,"invalid publication holds numeric outputs");
        for(j=0;j<INPUTS-1;j=j+1)begin publish(0,0);check(!busy&&!prediction_ready,"out-of-domain clears both histories");end
        publish(0,0);await_result;

        scenarios=scenarios+1;
        // A publication on the exact output-store edge must abort that result.
        held_ew=forecast_ew;held_ns=forecast_ns;
        publish(0,0);
        while(cycle_count<accepted_cycle+EXPECTED_LATENCY-1)begin @(posedge clk);#2;end
        @(negedge clk);stats_valid=1;flow_ew=0;flow_ns=0;
        @(posedge clk);#2;
        check(!busy&&!prediction_valid&&!prediction_ready,"busy completion-edge sample must abort publication");
        check(forecast_ew==held_ew&&forecast_ns==held_ns,"aborted completion changed public forecasts");
        @(negedge clk);stats_valid=0;
        repeat(EXPECTED_LATENCY+3)begin @(posedge clk);#2;check(!prediction_valid&&!busy&&!prediction_ready,"aborted pipeline leaked stale result");end
        for(j=0;j<INPUTS-1;j=j+1)begin publish(0,0);check(!busy&&!prediction_ready,"busy overrun must require full cold restart");end
        publish(0,0);await_result;

        scenarios=scenarios+1;
        publish(0,0);check(busy,"restart must be in flight");reset_design;
        repeat(EXPECTED_LATENCY+3)begin @(posedge clk);#2;check(!prediction_valid&&!busy&&!prediction_ready&&forecast_ew==0&&forecast_ns==0,"reset in flight leaked result");end
        $display("SMART_FLOW_PREDICTOR_V3_PASS checks=%0d scenarios=%0d vectors=%0d paired_inferences=%0d INPUTS=%0d HIDDEN=%0d LANES=%0d latency_cycles=%0d",checks,scenarios,vector_count,pairs,INPUTS,HIDDEN,LANES,observed_latency);
        $finish;
    end
    initial begin #2000000000;$fatal(1,"V3 predictor watchdog");end
endmodule
