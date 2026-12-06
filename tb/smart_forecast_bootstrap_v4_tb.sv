`timescale 1ns/1ps
module smart_forecast_bootstrap_v4_tb;
    reg clk=0;always #5 clk=~clk;
    reg rst=1,stats_valid=0,neural_busy=0,neural_valid=0,neural_ready=0;
    reg [7:0] flow_ew=0,flow_ns=0;
    reg [31:0] neural_forecast_ew=0,neural_forecast_ns=0;
    wire forecast_valid,forecast_ready;
    wire [31:0] forecast_ew,forecast_ns;
    wire [1:0] forecast_source;
    wire [7:0] valid_samples;
    smart_forecast_bootstrap_v4 dut(.*);

    integer checks=0,scenarios=0,cycles=0,frame_vectors=0;
    integer ref_total=0,ref_count=0,ref_source=3;
    integer history_e[0:16383],history_n[0:16383];
    reg ref_valid=0,ref_ready=0;
    reg [31:0] ref_e=0,ref_n=0;
    reg [7:0] ref_mean_e,ref_mean_n;
    integer k,se,sn,n,vector_file,status;
    integer ve,vn,vbusy,vpublish,vcount,vready,vsource;
    reg [31:0] vne,vnn,vexpe,vexpn;
    reg [31:0] random_state=32'h4a31b567;
    integer rs,re,rn,rb,rv,rr,previous_s=0,previous_v=0;

    task check;
        input condition;input [1023:0] message;
        begin
            checks=checks+1;
            if(!condition)$fatal(1,"BOOTSTRAP_FAIL scenario=%0d cycle=%0d check=%0d %0s got(v/r/c/s/e/n)=%0d/%0d/%0d/%0d/%h/%h exp=%0d/%0d/%0d/%0d/%h/%h",
                scenarios,cycles,checks,message,forecast_valid,forecast_ready,valid_samples,forecast_source,forecast_ew,forecast_ns,
                ref_valid,ref_ready,ref_count,ref_source,ref_e,ref_n);
        end
    endtask

    task scenario;
        input [1023:0] name;
        begin scenarios=scenarios+1;$display("BOOTSTRAP_SCENARIO %0d %0s",scenarios,name);end
    endtask

    // Independent reference keeps the entire accepted record. MA8 is obtained
    // by summing its last8 entries; it does not duplicate RTL running sums.
    task tick;
        input integer sv,ew,ns,nb,nv,nr;
        input [31:0] ne,nn;
        begin
            @(negedge clk);stats_valid=sv;flow_ew=ew;flow_ns=ns;
            neural_busy=nb;neural_valid=nv;neural_ready=nr;
            neural_forecast_ew=ne;neural_forecast_ns=nn;
            @(posedge clk);cycles=cycles+1;
            if(rst)begin ref_total=0;ref_count=0;ref_valid=0;ref_ready=0;ref_e=0;ref_n=0;ref_source=3;end
            else begin
                ref_valid=0;
                if(sv)begin
                    ref_ready=0;
                    if(nb||ew>15||ns>15)begin ref_total=0;ref_count=0;end
                    else begin
                        check(ref_total<16384,"reference record capacity");
                        history_e[ref_total]=ew;history_n[ref_total]=ns;ref_total=ref_total+1;
                        ref_count=(ref_total<128)?ref_total:128;
                        if(ref_total>=8&&ref_total<128)begin
                            se=0;sn=0;
                            for(k=ref_total-8;k<ref_total;k=k+1)begin se=se+history_e[k];sn=sn+history_n[k];end
                            ref_mean_e=2*se;ref_mean_n=2*sn;
                            ref_e={4{ref_mean_e}};ref_n={4{ref_mean_n}};
                            ref_valid=1;ref_ready=1;ref_source=2;
                        end
                    end
                end else if(nv&&nr&&ref_count>=128)begin
                    ref_valid=1;ref_ready=1;ref_e=ne;ref_n=nn;ref_source=0;
                end else if(ref_count>=128&&!nr)ref_ready=0;
            end
            #2;
            check((^{forecast_valid,forecast_ready,forecast_ew,forecast_ns,forecast_source,valid_samples})!==1'bx,"no unknown public output");
            check(forecast_valid===ref_valid,"valid edge");check(forecast_ready===ref_ready,"ready qualification");
            check(valid_samples==ref_count,"accepted count saturates128");check(forecast_source==ref_source,"source hold/selection");
            check(forecast_ew===ref_e,"EW full4-head numerical output");check(forecast_ns===ref_n,"NS full4-head numerical output");
            if(forecast_valid)check(forecast_ready,"publication requires ready");
        end
    endtask

    task idle;
        input integer ready;
        begin tick(0,0,0,0,0,ready,32'h87654321,32'hfedcba90);end
    endtask
    task reset_design;
        begin
            @(negedge clk);rst=1;
            tick(0,255,255,1,1,1,32'hffffffff,32'hffffffff);
            tick(1,15,15,0,1,1,32'hffffffff,32'hffffffff);
            @(negedge clk);rst=0;stats_valid=0;neural_busy=0;neural_valid=0;neural_ready=0;idle(0);
        end
    endtask
    task sample;
        input integer ew,ns;
        begin tick(1,ew,ns,0,0,0,0,0);idle(0);end
    endtask

    function [31:0] next_random;
        input [31:0] value;
        reg [31:0] x;
        begin x=value^(value<<13);x=x^(x>>17);x=x^(x<<5);next_random=x;end
    endfunction

    initial begin
        scenario("reset wins over statistics/neural inputs");reset_design();
        scenario("valid samples1..7 remain unavailable");
        for(n=1;n<=7;n=n+1)begin sample(n,15-n);check(!forecast_ready&&!forecast_valid&&forecast_source==3,"cold1..7 no publication");end
        scenario("sample8..127 MA8 from accepted history");
        for(n=8;n<=127;n=n+1)begin sample(n%16,(3*n)%16);check(forecast_ready&&forecast_source==2,"warm MA8 qualification");end
        scenario("sample128 waits for actual neural valid");
        sample(8,9);check(valid_samples==128&&!forecast_ready,"128 not a speculative NN publication");
        idle(1);idle(1);check(!forecast_ready,"ready level alone cannot restore qualification");
        scenario("four horizons and both directions pass atomically");
        tick(0,0,0,0,1,1,32'hff070201,32'ha0801000);idle(1);
        check(forecast_ew==32'hff070201&&forecast_ns==32'ha0801000&&forecast_source==0,"all NN bytes remain distinct and unmodified");
        scenario("neural ready revocation needs a fresh valid pulse to restore");
        idle(0);idle(1);check(!forecast_ready,"revoked NN ready not restored by level");
        tick(0,0,0,0,1,1,32'h0102f0a5,32'hff80aa55);idle(1);
        scenario("premature neural pulse ignored while MA8 is qualified");reset_design();
        for(n=0;n<8;n=n+1)sample(15,15);
        tick(0,0,0,0,1,1,32'h12345678,32'habcdef01);idle(0);
        check(forecast_ew==32'hf0f0f0f0&&forecast_ns==32'hf0f0f0f0&&forecast_source==2,"premature neural must not replace MA8");
        scenario("either direction outside0..15 flushes BOTH histories");
        tick(1,16,1,0,0,1,0,0);idle(0);check(valid_samples==0&&!forecast_ready,"EW OOD clears qualification");
        for(n=0;n<8;n=n+1)sample(0,1);
        check(forecast_ew==0&&forecast_ns==32'h10101010,"EW OOD clears NS history too");
        tick(1,1,255,0,0,0,0,0);idle(0);check(valid_samples==0&&!forecast_ready,"NS OOD clears qualification");
        for(n=0;n<8;n=n+1)sample(1,0);
        check(forecast_ew==32'h10101010&&forecast_ns==0,"NS OOD clears EW history too");
        scenario("busy statistics reentry drops that row and clears history");
        tick(1,15,15,1,0,0,0,0);idle(0);check(valid_samples==0&&!forecast_ready,"busy reentry clear");
        for(n=0;n<8;n=n+1)sample(1,2);
        check(forecast_ew==32'h10101010&&forecast_ns==32'h20202020,"busy15 row must not seed next history");
        scenario("statistics priority over neural valid at warm and full boundaries");reset_design();
        for(n=0;n<7;n=n+1)sample(1,2);
        tick(1,3,4,0,1,1,32'hffeeddcc,32'habcdef01);idle(0);
        check(forecast_source==2&&forecast_ew!=32'hffeeddcc,"sample8 statistics wins over neural");
        for(n=8;n<127;n=n+1)sample(n%16,(n+1)%16);
        tick(1,4,5,0,1,1,32'hffffffff,32'hffffffff);idle(1);
        check(valid_samples==128&&!forecast_ready&&forecast_source==2,"sample128 stats suppresses simultaneous NN");
        tick(1,6,7,0,1,1,32'hffffffff,32'hffffffff);idle(1);
        check(!forecast_ready&&forecast_source==2,"full-history stats still wins NN same edge");
        tick(0,0,0,0,1,1,32'h11223344,32'h55667788);idle(1);
        scenario("maximum15 and rolling window arithmetic");reset_design();
        for(n=0;n<8;n=n+1)sample(15,15);
        check(forecast_ew==32'hf0f0f0f0&&forecast_ns==32'hf0f0f0f0,"maximum MA8 Q4=240");
        for(n=0;n<4;n=n+1)sample(0,15);
        check(forecast_ew==32'h78787878&&forecast_ns==32'hf0f0f0f0,"rolling8 excludes exactly4 old EW values");
        for(n=0;n<4;n=n+1)sample(0,0);
        check(forecast_ew==0&&forecast_ns==32'h78787878,"full8 EW decay; NS half window");
        scenario("fixed-seed long per-clock randomized protocol");reset_design();
        for(n=0;n<12000;n=n+1)begin
            random_state=next_random(random_state);rs=(random_state%5==0)&&!previous_s;
            random_state=next_random(random_state);re=random_state%16;
            random_state=next_random(random_state);rn=random_state%16;
            random_state=next_random(random_state);rb=rs&&(random_state%401==0);
            random_state=next_random(random_state);if(rs&&random_state%503==0)re=16;
            random_state=next_random(random_state);rr=(random_state%5!=0);
            random_state=next_random(random_state);rv=!rs&&!previous_v&&(random_state%11==0);
            random_state=next_random(random_state);vne=random_state;
            random_state=next_random(random_state);vnn=random_state;
            tick(rs,re,rn,rb,rv,rr,vne,vnn);previous_s=rs;previous_v=rv;
        end
        scenario("Python stream API end-of-frame vectors with OOD and overrun");reset_design();
        vector_file=$fopen("ai/data/bootstrap_v4_vectors.txt","r");if(!vector_file)$fatal(1,"Cannot open bootstrap vectors");
        while(!$feof(vector_file))begin
            status=$fscanf(vector_file,"%d %d %d %d %d %d %d %d %d %d %d",ve,vn,vbusy,vpublish,vne,vnn,vcount,vready,vsource,vexpe,vexpn);
            if(status==11)begin
                tick(1,ve,vn,vbusy,0,0,0,0);idle(0);
                if(vpublish)begin tick(0,0,0,0,1,1,vne,vnn);idle(1);end
                check(valid_samples==vcount&&forecast_ready==vready&&forecast_source==vsource,"independent Python endpoint qualification/source/count");
                check(forecast_ew==vexpe&&forecast_ns==vexpn,"independent Python endpoint four-head values");
                frame_vectors=frame_vectors+1;
            end else if(status!=-1)$fatal(1,"Malformed Python bootstrap vector row");
        end
        $fclose(vector_file);check(frame_vectors==1024,"all Python frame vectors consumed");
        $display("SMART_FORECAST_BOOTSTRAP_V4_PASS scenarios=%0d checks=%0d cycles=%0d python_frame_vectors=%0d random_seed=4a31b567",scenarios,checks,cycles,frame_vectors);
        $finish;
    end

    initial begin #5000000;$fatal(1,"Bootstrap TB watchdog");end
endmodule
