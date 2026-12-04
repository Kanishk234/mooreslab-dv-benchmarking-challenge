// tb_top.sv - top level: clock, interface, DUT, black-box SVA, UVM start-up
// White-box SVA (sva/serial_dp_wb_sva.sv) and FSM coverage (cov/serial_fsm_cov.sv)
// attach through `bind serial_dp`, so the DUT source is used unmodified.
`timescale 1ns/1ps
module tb_top;
  import uvm_pkg::*;
  import serial_pkg::*;
  import serial_test_pkg::*;

  logic clk = 1'b0;
  always #5 clk = ~clk;  // 100 MHz, single clock domain (MAS §10.1)

  serial_if sif (clk);

  serial_dp dut (
    .clk      (clk),
    .in       (sif.in),
    .reset    (sif.reset),
    .out_byte (sif.out_byte),
    .done     (sif.done)
  );

  serial_if_sva u_if_sva (
    .clk      (clk),
    .reset    (sif.reset),
    .in       (sif.in),
    .done     (sif.done),
    .out_byte (sif.out_byte)
  );

  initial begin
    sif.reset = 1'b1;   // held in reset until the driver's power-on sequence
    sif.in    = 1'b1;   // line idles high
  end

  initial begin
    string test_name = "serial_smoke_test";
    // Read +UVM_TESTNAME here: this build uses UVM_NO_DPI, where the UVM command-line
    // processor cannot see plusargs.
    void'($value$plusargs("UVM_TESTNAME=%s", test_name));
    uvm_config_db#(virtual serial_if)::set(null, "*", "vif", sif);
    run_test(test_name);
  end

  // Watchdog: a hung sequence is a failure, not a timeout of the regression script.
  initial begin
    int unsigned max_cycles = 500_000;
    void'($value$plusargs("MAX_CYCLES=%d", max_cycles));
    repeat (max_cycles) @(posedge clk);
    `uvm_fatal("WATCHDOG", $sformatf("simulation exceeded %0d cycles", max_cycles))
  end
endmodule
