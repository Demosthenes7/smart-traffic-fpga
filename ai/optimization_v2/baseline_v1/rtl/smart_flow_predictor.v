`default_nettype none

// Shared 8 -> 16 ReLU -> 1 network for EW and NS.  All coefficients
// are signed 12-bit integers with eight fractional bits.  Input features
// are oldest first; input_q = flow * 64 represents flow / 4 in Q8.
// A synchronous ROM and one registered multiplier serve both directions.
module smart_flow_predictor #(
    parameter WEIGHTS_FILE = "ai/model/weights.hex"
) (
    input  wire clk,
    input  wire rst,
    input  wire stats_valid,
    input  wire [7:0] flow_ew,
    input  wire [7:0] flow_ns,
    output reg  prediction_valid,
    output reg  prediction_ready,
    output reg  [7:0] predicted_ew,
    output reg  [7:0] predicted_ns,
    output reg  busy
);
    localparam [2:0] IDLE=3'd0, BIAS_WAIT=3'd1, BIAS_LOAD=3'd2,
                     WEIGHT_WAIT=3'd3, MULTIPLY=3'd4, ACCUMULATE=3'd5;

    // Words 9*j + [0..7] are hidden weights; 9*j+8 is its bias.
    // Words 144..159 are output weights; word 160 is the output bias.
    (* ramstyle = "M10K", romstyle = "M10K" *)
    reg signed [11:0] weights [0:160];
    reg [7:0] rom_addr;
    reg signed [11:0] rom_word;
    initial begin
        $readmemh(WEIGHTS_FILE, weights);
    end
    // No reset on this read register: preserve synchronous ROM inference.
    always @(posedge clk) rom_word <= weights[rom_addr];

    reg [7:0] history_ew [0:7];
    reg [7:0] history_ns [0:7];
    reg [3:0] history_count;
    reg [11:0] hidden [0:15];
    reg [2:0] state;
    reg direction_ns;
    reg output_layer;
    reg [3:0] neuron_index;
    reg [3:0] feature_index;
    reg signed [31:0] accumulator;
    reg [7:0] completed_ew;
    integer i;

    wire [7:0] history_value = direction_ns ?
        history_ns[feature_index[2:0]] : history_ew[feature_index[2:0]];
    wire [11:0] activation = output_layer ? hidden[feature_index] :
        {history_value[5:0], 6'b000000};
    // ReLU uses all 12 unsigned bits.  Prepend zero before signed multiply.
    wire signed [12:0] signed_activation = {1'b0, activation};
    (* multstyle = "dsp" *) wire signed [24:0] multiplication =
        signed_activation * rom_word;
    reg signed [24:0] product;
    wire signed [31:0] extended_product = {{7{product[24]}}, product};
    wire signed [31:0] mac_sum = accumulator + extended_product;
    wire signed [31:0] extended_bias = {{20{rom_word[11]}}, rom_word};

    // Round half toward +infinity, then saturate.  Accumulator has 16
    // fractional bits; activations have eight.  No intermediate wrapping.
    function [11:0] quantize_relu;
        input signed [31:0] value;
        reg signed [31:0] scaled;
        begin
            scaled = (value + 32'sd128) >>> 8;
            if (scaled < 0) quantize_relu = 12'd0;
            else if (scaled > 4095) quantize_relu = 12'd4095;
            else quantize_relu = scaled[11:0];
        end
    endfunction

    // Network output is future mean(flow)/4 in Q8.  The public output is
    // vehicles/second in unsigned Q4: round(output_q/4), saturating at 255.
    function [7:0] output_rate_q4;
        input [11:0] value;
        reg [12:0] scaled;
        begin
            scaled = ({1'b0, value} + 13'd2) >> 2;
            if (scaled > 255) output_rate_q4 = 8'd255;
            else output_rate_q4 = scaled[7:0];
        end
    endfunction

    always @* begin
        rom_addr = 8'd0;
        if (output_layer) begin
            if (state == BIAS_WAIT || state == BIAS_LOAD)
                rom_addr = 8'd160;
            else rom_addr = 8'd144 + {4'd0, feature_index};
        end else begin
            rom_addr = {1'b0, neuron_index, 3'b000}
                       + {4'd0, neuron_index};
            if (state == BIAS_WAIT || state == BIAS_LOAD)
                rom_addr = rom_addr + 8'd8;
            else rom_addr = rom_addr + {4'd0, feature_index};
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            busy <= 1'b0;
            prediction_valid <= 1'b0;
            prediction_ready <= 1'b0;
            predicted_ew <= 8'd0;
            predicted_ns <= 8'd0;
            completed_ew <= 8'd0;
            history_count <= 4'd0;
            direction_ns <= 1'b0;
            output_layer <= 1'b0;
            neuron_index <= 4'd0;
            feature_index <= 4'd0;
            accumulator <= 32'sd0;
            product <= 25'sd0;
            for (i=0; i<8; i=i+1) begin
                history_ew[i] <= 8'd0;
                history_ns[i] <= 8'd0;
            end
            for (i=0; i<16; i=i+1) hidden[i] <= 12'd0;
        end else begin
            prediction_valid <= 1'b0;
            // Statistics take precedence even on a would-be completion edge.
            // Busy-time publication is a protocol overrun: discard both the
            // unfinished result and history; do not silently skip a second.
            if (stats_valid) begin
                prediction_ready <= 1'b0;
                if (busy || flow_ew > 8'd15 || flow_ns > 8'd15) begin
                    state <= IDLE;
                    busy <= 1'b0;
                    history_count <= 4'd0;
                    accumulator <= 32'sd0;
                    product <= 25'sd0;
                    for (i=0; i<8; i=i+1) begin
                        history_ew[i] <= 8'd0;
                        history_ns[i] <= 8'd0;
                    end
                end else begin
                    for (i=0; i<7; i=i+1) begin
                        history_ew[i] <= history_ew[i+1];
                        history_ns[i] <= history_ns[i+1];
                    end
                    history_ew[7] <= flow_ew;
                    history_ns[7] <= flow_ns;
                    if (history_count < 4'd8)
                        history_count <= history_count + 1'b1;
                    if (history_count >= 4'd7) begin
                        state <= BIAS_WAIT;
                        busy <= 1'b1;
                        direction_ns <= 1'b0;
                        output_layer <= 1'b0;
                        neuron_index <= 4'd0;
                        feature_index <= 4'd0;
                        accumulator <= 32'sd0;
                        product <= 25'sd0;
                    end
                end
            end else begin
                case (state)
                    BIAS_WAIT: state <= BIAS_LOAD;
                    BIAS_LOAD: begin
                        accumulator <= extended_bias <<< 8;
                        feature_index <= 4'd0;
                        state <= WEIGHT_WAIT;
                    end
                    WEIGHT_WAIT: state <= MULTIPLY;
                    MULTIPLY: begin
                        product <= multiplication;
                        state <= ACCUMULATE;
                    end
                    ACCUMULATE: begin
                        accumulator <= mac_sum;
                        if ((!output_layer && feature_index == 4'd7) ||
                            (output_layer && feature_index == 4'd15)) begin
                            feature_index <= 4'd0;
                            state <= BIAS_WAIT;
                            if (!output_layer) begin
                                hidden[neuron_index] <= quantize_relu(mac_sum);
                                if (neuron_index == 4'd15) begin
                                    output_layer <= 1'b1;
                                end else neuron_index <= neuron_index + 1'b1;
                            end else if (!direction_ns) begin
                                completed_ew <= output_rate_q4(quantize_relu(mac_sum));
                                direction_ns <= 1'b1;
                                output_layer <= 1'b0;
                                neuron_index <= 4'd0;
                            end else begin
                                predicted_ew <= completed_ew;
                                predicted_ns <= output_rate_q4(quantize_relu(mac_sum));
                                prediction_valid <= 1'b1;
                                prediction_ready <= 1'b1;
                                busy <= 1'b0;
                                state <= IDLE;
                            end
                        end else begin
                            feature_index <= feature_index + 1'b1;
                            state <= WEIGHT_WAIT;
                        end
                    end
                    default: state <= IDLE;
                endcase
            end
        end
    end
endmodule

`default_nettype wire
