`default_nettype none

// Causal MA8 bootstrap for the independently validated V4 predictor.
// Valid samples8..127 publish MA8; sample128 onward waits for actual NN valid.
// A new sample while NN busy or an input>15 flushes both qualifications.
module smart_forecast_bootstrap_v4 (
    input wire clk, input wire rst,
    input wire stats_valid,
    input wire [7:0] flow_ew, input wire [7:0] flow_ns,
    input wire neural_busy, input wire neural_valid, input wire neural_ready,
    input wire [31:0] neural_forecast_ew, input wire [31:0] neural_forecast_ns,
    output reg forecast_valid, output reg forecast_ready,
    output reg [31:0] forecast_ew, output reg [31:0] forecast_ns,
    output reg [1:0] forecast_source,
    output reg [7:0] valid_samples
);
    reg [3:0] history_ew [0:7];
    reg [3:0] history_ns [0:7];
    reg [6:0] sum_ew, sum_ns;
    wire [8:0] next_sum_ew={2'b00,sum_ew}+{1'b0,flow_ew}-{5'b00000,history_ew[0]};
    wire [8:0] next_sum_ns={2'b00,sum_ns}+{1'b0,flow_ns}-{5'b00000,history_ns[0]};
    wire [7:0] mean_ew_q4={next_sum_ew[6:0],1'b0};
    wire [7:0] mean_ns_q4={next_sum_ns[6:0],1'b0};
    integer i;
    always @(posedge clk) begin
        if(rst) begin
            forecast_valid<=0;forecast_ready<=0;forecast_ew<=0;forecast_ns<=0;
            forecast_source<=3;valid_samples<=0;sum_ew<=0;sum_ns<=0;
            for(i=0;i<8;i=i+1)begin history_ew[i]<=0;history_ns[i]<=0;end
        end else begin
            forecast_valid<=0;
            if(stats_valid) begin
                forecast_ready<=0;
                if(neural_busy || flow_ew>15 || flow_ns>15) begin
                    valid_samples<=0;sum_ew<=0;sum_ns<=0;
                    for(i=0;i<8;i=i+1)begin history_ew[i]<=0;history_ns[i]<=0;end
                end else begin
                    for(i=0;i<7;i=i+1)begin history_ew[i]<=history_ew[i+1];history_ns[i]<=history_ns[i+1];end
                    history_ew[7]<=flow_ew[3:0];history_ns[7]<=flow_ns[3:0];
                    sum_ew<=next_sum_ew[6:0];sum_ns<=next_sum_ns[6:0];
                    if(valid_samples<128)valid_samples<=valid_samples+1'b1;
                    if(valid_samples>=7 && valid_samples<127) begin
                        forecast_valid<=1;forecast_ready<=1;
                        forecast_ew<={4{mean_ew_q4}};forecast_ns<={4{mean_ns_q4}};
                        forecast_source<=2;
                    end
                end
            end else if(neural_valid && neural_ready && valid_samples>=128) begin
                forecast_valid<=1;forecast_ready<=1;
                forecast_ew<=neural_forecast_ew;forecast_ns<=neural_forecast_ns;
                forecast_source<=0;
            end else if(valid_samples>=128 && !neural_ready)forecast_ready<=0;
        end
    end
endmodule

`default_nettype wire
