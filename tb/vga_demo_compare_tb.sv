`timescale 1ns/1ps
`default_nettype none
// Both experiments share one clock and reset epoch. The46 manual KEY3 events
// use one absolute-time schedule, independent of every controller's phase.
module vga_demo_compare_tb;
  localparam integer HZ=2000,WARMUP=300,OBSERVE=900;
  reg clk=0;always #10 clk=~clk;
  reg [3:0] key=14,pressure_key=14;
  reg direction=0;
  wire [2:0] steady_done,pressure_done;
  reg completed=0;
  integer absolute_cycle=0,stimulus_fd,presses=0;
  string base_dir,stimulus_path;
  vga_mpc_steady_mode #(.MODE(0)) steady_fixed(clk,key,steady_done[0],1'b0);
  vga_mpc_steady_mode #(.MODE(1)) steady_logic(clk,key,steady_done[1],1'b0);
  vga_mpc_steady_mode #(.MODE(2)) steady_ai(clk,key,steady_done[2],1'b0);
  vga_mpc_steady_mode #(.MODE(0),.PRESSURE(1)) pressure_fixed(clk,pressure_key,pressure_done[0],direction);
  vga_mpc_steady_mode #(.MODE(1),.PRESSURE(1)) pressure_logic(clk,pressure_key,pressure_done[1],direction);
  vga_mpc_steady_mode #(.MODE(2),.PRESSURE(1)) pressure_ai(clk,pressure_key,pressure_done[2],direction);
  always @(posedge clk)begin
    absolute_cycle++;
    #2;
    if(key==15)begin
      if({pressure_fixed.dut.arrival_pulse,pressure_fixed.dut.manual_direction} !==
         {pressure_logic.dut.arrival_pulse,pressure_logic.dut.manual_direction} ||
         {pressure_fixed.dut.arrival_pulse,pressure_fixed.dut.manual_direction} !==
         {pressure_ai.dut.arrival_pulse,pressure_ai.dut.manual_direction})
        $fatal(1,"pressure controls differ between modes at absolute cycle%0d",absolute_cycle);
      if(pressure_fixed.dut.arrival_pulse)begin
        presses++;
        $fwrite(stimulus_fd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",presses,absolute_cycle,pressure_fixed.second,
          pressure_fixed.dut.manual_direction,pressure_fixed.dut.phase_id,pressure_logic.dut.phase_id,pressure_ai.dut.phase_id);
      end
    end
  end
  initial begin : stimulus
    base_dir="simulation/demo_final_20261210/compare_agent/output";
    if($value$plusargs("OUTDIR=%s",base_dir))begin end
    stimulus_path={base_dir,"/pressure_manual_events.csv"};stimulus_fd=$fopen(stimulus_path,"w");
    if(!stimulus_fd)$fatal(1,"cannot create common pressure event ledger");
    $fwrite(stimulus_fd,"event,absolute_cycle,logical_second,axis,phase_fixed,phase_logic,phase_ai\n");
    repeat(6)@(negedge clk);key=15;pressure_key=15;
    // Begin at one predetermined time after warmup:310 logical seconds plus
    //200 clocks from reset release.46 presses, one each1000 clocks (0.5s),
    // alternate EW/NS. Eight clocks settle SW2 before each100-clock press;
    // the remaining892 clocks exceed the unchanged40-clock debounce release.
    repeat(310*HZ+200)@(negedge clk);
    for(integer event_index=0;event_index<46;event_index++)begin
      direction=event_index%2;
      repeat(8)@(negedge clk);pressure_key=7;
      repeat(100)@(negedge clk);pressure_key=15;
      repeat(HZ/2-108)@(negedge clk);
    end
    direction=0;
  end
  initial begin
    wait((&steady_done) && (&pressure_done));
    $fclose(stimulus_fd);
    if(presses!=46)$fatal(1,"common pressure event ledger count is%0d rather than46",presses);
    $display("DEMO_COMPARE_MEANS case=steady fixed=%.9f logic=%.9f ai=%.9f",steady_fixed.mean_queue_total,steady_logic.mean_queue_total,steady_ai.mean_queue_total);
    $display("DEMO_COMPARE_MEANS case=pressure fixed=%.9f logic=%.9f ai=%.9f",pressure_fixed.mean_queue_total,pressure_logic.mean_queue_total,pressure_ai.mean_queue_total);
    if(!(steady_fixed.mean_queue_total>steady_logic.mean_queue_total && steady_logic.mean_queue_total>steady_ai.mean_queue_total))
      $fatal(1,"steady average total queue does not satisfy fixed>logic>AI");
    if(!(pressure_fixed.mean_queue_total>pressure_logic.mean_queue_total && pressure_logic.mean_queue_total>pressure_ai.mean_queue_total))
      $fatal(1,"pressure average total queue does not satisfy fixed>logic>AI");
    completed=1;
    $display("VGA_DEMO_COMPARE_PASS experiments=2 modes_each=3 warmup_seconds=300 observation_seconds=900 manual_events=46 identical_absolute_schedule=PASS");
    $finish;
  end
  initial begin #50000000;$fatal(1,"demo comparison watchdog");end
endmodule
`default_nettype wire
