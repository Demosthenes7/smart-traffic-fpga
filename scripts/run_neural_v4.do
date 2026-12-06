onerror {quit -code 1 -f}
if {![file isdirectory work]} {vlib work}
vmap work work
vlog -work work rtl/smart_flow_predictor_v3.v
vlog -work work -sv tb/smart_flow_predictor_v3_tb.sv
vsim -onfinish exit -gINPUTS=128 -gHIDDEN=256 -gLANES=128 -gWEIGHTS_FILE=ai/model/weights_v4.hex -gVECTORS_FILE=ai/data/predictor_v4_vectors.txt work.smart_flow_predictor_v3_tb
run -all
quit -code 1 -f
