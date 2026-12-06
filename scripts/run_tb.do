onerror {quit -f -code 1}
onbreak {quit -f -code 1}
transcript on
if {![file isdirectory work]} {vlib work}
vmap work work
vlog -work work rtl/smart_support.v rtl/smart_flow_predictor.v rtl/smart_flow_predictor_v3.v rtl/smart_forecast_bootstrap_v4.v rtl/smart_green_mpc.v rtl/smart_traffic_core.v rtl/traffic_smart.v
vlog -work work -sv tb/smart_support_tb.sv tb/smart_traffic_core_tb.sv tb/traffic_smart_board_tb.sv tb/smart_flow_predictor_tb.sv tb/smart_flow_predictor_v3_tb.sv tb/smart_green_mpc_tb.sv tb/smart_ai_comparison_tb.sv tb/smart_ai_contract_tb.sv tb/smart_ai_optimization_tb.sv tb/smart_ai_v3_comparison_tb.sv tb/smart_ai_policy_boundary_tb.sv tb/smart_mpc_integration_tb.sv
if {![info exists SIM_OPTIONS]} {set SIM_OPTIONS {}}
if {$TB in {smart_ai_optimization_tb smart_ai_v3_comparison_tb smart_flow_predictor_v3_tb smart_green_mpc_tb traffic_smart_board_tb}} {
    vsim -wlf waves/$TB.wlf -onfinish exit {*}$SIM_OPTIONS work.$TB
} else {
    vsim -wlf waves/$TB.wlf -onfinish exit -voptargs=+acc {*}$SIM_OPTIONS work.$TB
}
if {$TB ni {smart_ai_comparison_tb smart_flow_predictor_tb smart_flow_predictor_v3_tb smart_green_mpc_tb smart_ai_optimization_tb smart_ai_v3_comparison_tb traffic_smart_board_tb}} {log -r /*}
run -all
quit -f -code 1
