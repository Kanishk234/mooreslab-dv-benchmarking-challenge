// tb_top.sv - top level: clock, interface, DUT, UVM start-up
// All checkers attach through `bind serial_dp`, so the DUT source is used unmodified:
// the black-box port checkers (sva/serial_if_sva.sv frame rules, sva/serial_rst_sva.sv reset
// rules, sva/serial_out_sva.sv output-port rules, sva/serial_x_sva.sv X/Z rules), the white-box
// SVA (sva/serial_dp_wb_sva.sv FSM frame-path arcs, sva/serial_dp_err_sva.sv STOP verdict and WAIT_STOP recovery, sva/serial_dp_datapath_sva.sv datapath), the STOP-decision
// probe (sva/serial_fsm_probe.sv) and the FSM coverage (cov/serial_fsm_cov.sv).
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

  // reset and in start at 1 from their declarations in serial_if; the driver is their only writer.

`ifndef SER_STUDY
  // SIGNOFF-GUARD: this is not a study build (no +define+SER_STUDY), so the study switches are
  // compiled out (sva/serial_study.svh); a run that asks for one stops here instead of passing
  // with the switch silently ignored.
  initial begin
    if ($test$plusargs("SB_ONLY") || $test$plusargs("AMB01_START") || $test$plusargs("AMB01_ACK") || $test$plusargs("AMB04_IDLE") || $test$plusargs("AMB04_ACK") ||
        $test$plusargs("AMB05_DONTCARE") || $test$plusargs("AMB05_ACK") || $test$plusargs("TPUT10_ASWRITTEN"))
      $fatal(1, "SIGNOFF-GUARD: a study switch (+SB_ONLY / +AMB01_* / +AMB04_* / +AMB05_* / +TPUT10_ASWRITTEN) was given to a sign-off build; rebuild with DEFINES=+define+SER_STUDY (scripts/mutate.sh, scripts/amb_check.sh)");
  end
`endif

  initial begin
    string test_name = "serial_smoke_test";
    // Read +UVM_TESTNAME here: this build uses UVM_NO_DPI, where the UVM command-line
    // processor cannot see plusargs.
    void'($value$plusargs("UVM_TESTNAME=%s", test_name));
    uvm_config_db#(virtual serial_if)::set(null, "*", "vif", sif);
    run_test(test_name);
  end

  // FCOV record for a run that ends in UVM_FATAL (report_phase never runs): every class-based
  // coverage component whose FCOV line was not printed prints it here as FCOV-FINAL.
  final serial_pkg::serial_fcov_registry::flush();

  // Watchdog: a hung sequence is a failure, not a timeout of the regression script.
  initial begin
    int unsigned max_cycles = 500_000;
    void'($value$plusargs("MAX_CYCLES=%d", max_cycles));
    repeat (max_cycles) @(posedge clk);
    `uvm_fatal("WATCHDOG", $sformatf("simulation exceeded %0d cycles", max_cycles))
  end
endmodule
