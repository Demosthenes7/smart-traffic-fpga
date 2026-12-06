`default_nettype none

// Neuron-parallel, shared-direction N -> H ReLU -> four-horizon network.
// Wide synchronous ROM: lane0 is the least-significant signed12-bit word.
// Hidden block rows0..N-1 are weights; rowN is bias. Output rows0..H-1
// begin at BLOCKS*(N+1); output bias is rowH, with only lanes0..3 used.
module smart_flow_predictor_v3 #(
    parameter integer INPUTS = 64,
    parameter integer HIDDEN = 128,
    parameter integer LANES = 32,
    parameter integer OUTPUTS = 4,
    parameter WEIGHTS_FILE = "ai/model/weights_v3.hex"
) (
    input wire clk,
    input wire rst,
    input wire stats_valid,
    input wire [7:0] flow_ew,
    input wire [7:0] flow_ns,
    output reg prediction_valid,
    output reg prediction_ready,
    output reg [31:0] forecast_ew,
    output reg [31:0] forecast_ns,
    output wire [7:0] predicted_ew,
    output wire [7:0] predicted_ns,
    output reg busy
);
    function integer width_for;
        input integer count;
        integer value;
        begin
            width_for=0;
            value=count-1;
            while(value>0)begin width_for=width_for+1;value=value>>1;end
            if(width_for<1)width_for=1;
        end
    endfunction

    localparam integer BLOCKS = (HIDDEN+LANES-1)/LANES;
    localparam integer OUTPUT_BASE = BLOCKS*(INPUTS+1);
    localparam integer ROM_DEPTH = OUTPUT_BASE+HIDDEN+1;
    localparam integer ROM_BITS = LANES*12;
    localparam integer ADDR_BITS = width_for(ROM_DEPTH);
    localparam integer COUNT_BITS = width_for(INPUTS+1);
    localparam integer BLOCK_BITS = width_for(BLOCKS);
    localparam integer MAX_FEATURES = (INPUTS>HIDDEN)?INPUTS:HIDDEN;
    localparam integer FEATURE_BITS = width_for(MAX_FEATURES+1);
    localparam [2:0] IDLE=3'd0,BIAS_PRIME=3'd1,BIAS_LOAD=3'd2,
                     FEED=3'd3,FLUSH=3'd4;

    (* ramstyle = "M10K", romstyle = "M10K" *)
    reg [ROM_BITS-1:0] weights [0:ROM_DEPTH-1];
    reg [ADDR_BITS-1:0] rom_addr;
    reg [ROM_BITS-1:0] rom_word;
    initial $readmemh(WEIGHTS_FILE,weights);
    // Keep the synchronous ROM read register free of reset for RAM inference.
    always @(posedge clk)rom_word<=weights[rom_addr];

    reg [7:0] history_ew[0:INPUTS-1];
    reg [7:0] history_ns[0:INPUTS-1];
    reg [COUNT_BITS-1:0] history_count;
    reg [11:0] hidden_activation[0:HIDDEN-1];
    reg [2:0] state;
    reg [BLOCK_BITS-1:0] block_index;
    reg [FEATURE_BITS-1:0] feature_index;
    reg output_layer,direction_ns;
    reg [1:0] flush_count;
    reg [11:0] activation_now,activation_delay;
    reg rom_valid,product_valid;
    reg signed [24:0] products[0:LANES-1];
    reg signed [31:0] accumulators[0:LANES-1];
    wire signed [24:0] multiplication[0:LANES-1];
    wire signed [31:0] signed_bias[0:LANES-1];
    reg [31:0] completed_ew;
    integer i;
    integer full_rom_addr;

    assign predicted_ew=forecast_ew[7:0];
    assign predicted_ns=forecast_ns[7:0];

    genvar lane;
    generate for(lane=0;lane<LANES;lane=lane+1)begin: mac_lane
        wire signed [11:0] coefficient=rom_word[lane*12 +: 12];
        wire signed [12:0] signed_activation={1'b0,activation_delay};
        (* multstyle = "dsp" *) wire signed [24:0] lane_product=signed_activation*coefficient;
        assign multiplication[lane]=lane_product;
        assign signed_bias[lane]={{20{coefficient[11]}},coefficient};
    end endgenerate

    function [11:0] quantize_relu;
        input signed [31:0] value;
        reg signed [31:0] scaled;
        begin
            scaled=(value+32'sd128)>>>8;
            if(scaled<0)quantize_relu=12'd0;
            else if(scaled>4095)quantize_relu=12'd4095;
            else quantize_relu=scaled[11:0];
        end
    endfunction

    function [7:0] rate_q4;
        input [11:0] value;
        reg [12:0] scaled;
        begin
            scaled=({1'b0,value}+13'd2)>>2;
            if(scaled>255)rate_q4=8'd255;
            else rate_q4=scaled[7:0];
        end
    endfunction

    always @*begin
        if(output_layer)begin
            if(state==BIAS_PRIME||state==BIAS_LOAD)full_rom_addr=OUTPUT_BASE+HIDDEN;
            else full_rom_addr=OUTPUT_BASE+feature_index;
        end else begin
            if(state==BIAS_PRIME||state==BIAS_LOAD)
                full_rom_addr=block_index*(INPUTS+1)+INPUTS;
            else full_rom_addr=block_index*(INPUTS+1)+feature_index;
        end
        rom_addr=full_rom_addr[ADDR_BITS-1:0];
        activation_now=12'd0;
        if(output_layer)begin
            if(feature_index<HIDDEN)activation_now=hidden_activation[feature_index];
        end else if(feature_index<INPUTS)begin
            if(direction_ns)activation_now={history_ns[feature_index][5:0],6'b000000};
            else activation_now={history_ew[feature_index][5:0],6'b000000};
        end
    end

    always @(posedge clk)begin
        if(rst)begin
            state<=IDLE;busy<=0;prediction_valid<=0;prediction_ready<=0;
            forecast_ew<=0;forecast_ns<=0;completed_ew<=0;
            history_count<=0;block_index<=0;feature_index<=0;
            output_layer<=0;direction_ns<=0;flush_count<=0;
            activation_delay<=0;rom_valid<=0;product_valid<=0;
            for(i=0;i<INPUTS;i=i+1)begin history_ew[i]<=0;history_ns[i]<=0;end
            for(i=0;i<HIDDEN;i=i+1)hidden_activation[i]<=0;
            for(i=0;i<LANES;i=i+1)begin products[i]<=0;accumulators[i]<=0;end
        end else begin
            prediction_valid<=0;
            // Publication takes priority even over the final output-store edge.
            if(stats_valid)begin
                prediction_ready<=0;
                rom_valid<=0;product_valid<=0;
                if(busy||flow_ew>15||flow_ns>15)begin
                    state<=IDLE;busy<=0;history_count<=0;
                    for(i=0;i<INPUTS;i=i+1)begin history_ew[i]<=0;history_ns[i]<=0;end
                    for(i=0;i<LANES;i=i+1)begin products[i]<=0;accumulators[i]<=0;end
                end else begin
                    for(i=0;i<INPUTS-1;i=i+1)begin
                        history_ew[i]<=history_ew[i+1];history_ns[i]<=history_ns[i+1];
                    end
                    history_ew[INPUTS-1]<=flow_ew;history_ns[INPUTS-1]<=flow_ns;
                    if(history_count<INPUTS)history_count<=history_count+1'b1;
                    if(history_count>=INPUTS-1)begin
                        state<=BIAS_PRIME;busy<=1;direction_ns<=0;output_layer<=0;
                        block_index<=0;feature_index<=0;flush_count<=0;
                    end
                end
            end else begin
                // FEED edge reads weight[k] and registers activation[k].
                // Next edge registers product[k]; one further edge accumulates.
                rom_valid<=(state==FEED);
                product_valid<=rom_valid;
                if(state==FEED)activation_delay<=activation_now;
                for(i=0;i<LANES;i=i+1)begin
                    if(rom_valid)products[i]<=multiplication[i];
                    if(product_valid)
                        accumulators[i]<=accumulators[i]+{{7{products[i][24]}},products[i]};
                end
                case(state)
                    BIAS_PRIME:state<=BIAS_LOAD;
                    BIAS_LOAD:begin
                        for(i=0;i<LANES;i=i+1)accumulators[i]<=signed_bias[i]<<<8;
                        feature_index<=0;state<=FEED;
                    end
                    FEED:begin
                        if((!output_layer&&feature_index==INPUTS-1)||
                           (output_layer&&feature_index==HIDDEN-1))begin
                            state<=FLUSH;flush_count<=0;
                        end else feature_index<=feature_index+1'b1;
                    end
                    FLUSH:begin
                        if(flush_count<2)flush_count<=flush_count+1'b1;
                        else begin
                            feature_index<=0;flush_count<=0;
                            if(!output_layer)begin
                                for(i=0;i<LANES;i=i+1)
                                    if(block_index*LANES+i<HIDDEN)
                                        hidden_activation[block_index*LANES+i]<=quantize_relu(accumulators[i]);
                                if(block_index==BLOCKS-1)begin
                                    output_layer<=1;block_index<=0;
                                end else block_index<=block_index+1'b1;
                                state<=BIAS_PRIME;
                            end else if(!direction_ns)begin
                                for(i=0;i<4;i=i+1)completed_ew[i*8 +: 8]<=rate_q4(quantize_relu(accumulators[i]));
                                direction_ns<=1;output_layer<=0;block_index<=0;state<=BIAS_PRIME;
                            end else begin
                                forecast_ew<=completed_ew;
                                for(i=0;i<4;i=i+1)forecast_ns[i*8 +: 8]<=rate_q4(quantize_relu(accumulators[i]));
                                prediction_valid<=1;prediction_ready<=1;busy<=0;state<=IDLE;
                            end
                        end
                    end
                    default:state<=IDLE;
                endcase
            end
        end
    end
endmodule

`default_nettype wire
