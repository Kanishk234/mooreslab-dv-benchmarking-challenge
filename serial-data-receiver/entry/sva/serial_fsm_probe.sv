// serial_fsm_probe.sv - white-box probe: the STOP-state decisions the DUT's own FSM took.
//
// Source of the scoreboard's CHK-SB-FRAMING cross-check. It lives here, not in the coverage
// module, so cov/serial_fsm_cov.sv only samples covergroups and writes no checker state.
// With +define+SER_SVA_COUNT (tb/files.f) every STOP-state edge adds one to
// serial_sva_pkg::fsm_stop_dec[{stop bit, odd parity}] (3 valid, 2 parity error, 1 stop error,
// 0 both) and fsm_probe_bound is set at time 0, so the scoreboard knows the counts are real
// (a bench without this bind gets a CHK-SB-FRAMING skip notice, not a false mismatch).
// Without SER_SVA_COUNT the module has no package dependency and does nothing.
`include "serial_study.svh"
`timescale 1ns/1ps
module serial_fsm_probe (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic [2:0] state,        // serial_dp state_t; S_STOP = 4 (WB_ENC_CONTRACT checks the encoding)
  input logic       odd_parity
);
`ifdef SER_SVA_COUNT
  initial serial_sva_pkg::fsm_probe_bound = 1'b1;
  always @(posedge clk)
    if (!reset && state == 3'd4 && !serial_sva_pkg::sb_only)
      serial_sva_pkg::fsm_stop_dec[{in, odd_parity}]++;
`endif
endmodule

bind serial_dp serial_fsm_probe u_fsm_probe (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .state      (state),
  .odd_parity (odd_parity)
);
