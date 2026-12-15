// serial_dp_err_sva.sv - white-box FSM assertions bound into serial_dp: STOP verdict and
// error recovery
//
// Checks the arcs that decide a frame and recover from a bad one, against the MAS §6 state
// diagram: STOP -> IDLE on a valid frame, STOP -> WAIT_STOP on a bad stop bit or (DV decision,
// AMB-04) a parity error with a good stop bit, and the WAIT_STOP self-loop and exit. The frame
// path into STOP is sva/serial_dp_wb_sva.sv, which also owns the encoding contract
// (WB_ENC_CONTRACT) that this checker relies on; this checker repeats the contract as a local
// guard (WE_ENC_CONTRACT) so it never reads the FSM with a wrong encoding even when compiled
// on its own. Bound with `bind serial_dp` at the end of this file.
//
// Doc template (see sva/serial_if_sva.sv): Intent / Spec / How / Fail / Cover.
// Every implication has a paired WC_* cover on its antecedent; covers report hit counts
// through serial_sva_pkg (SVA-COVER table at end of run).
`timescale 1ns/1ps
`include "serial_sva_defs.svh"
module serial_dp_err_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic [2:0] state,
  input logic       odd_parity,
  input logic [17:0] enc_ref      // the DUT's state_t literals, as for serial_dp_wb_sva
);
  `SER_SVA_BOUND("serial_dp_err_sva")   // CHK-SVA-BOUND: this checker really elaborated
  `include "serial_dp_state_enc.svh"   // S_IDLE .. S_WAIT_STOP, shared with cov/serial_fsm_cov.sv
  // Reset gating as in serial_dp_wb_sva: attempts are disabled only before the first reset;
  // the next-state rules keep !reset in the antecedent (reset is synchronous).
  bit wb_seen_rst = 0;
  always @(posedge clk) if (reset) wb_seen_rst <= 1'b1;
  bit amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");   // AMB-04 alternative reading (see serial_predictor)
  // Checker-local notice, independent of the UVM layer: a run that changes a check says so.
  initial if (amb04_idle)
    $warning("%m: +AMB04_IDLE is active: WB_STOP_PERR expects parity-error frames with stop=1 to return to IDLE (alternative golden, NOT a sign-off run)");

  // WE_ENC_CONTRACT [RTL-derived encoding]
  //   Intent: this checker reads the FSM with the DUT's real encoding.   Spec: MAS §6.1; serial_dp.sv state_t.
  //   How: the DUT literals passed in through the bind equal the S_* constants, every edge.
  //   Fail: state_t re-ordered or re-encoded.   Cover: unconditional (every edge).
  WE_ENC_CONTRACT: assert property (@(posedge clk)
                                    enc_ref == {S_IDLE, S_START, S_DATA, S_PARITY, S_STOP, S_WAIT_STOP})
    else `SER_SVA_FAIL("WE_ENC_CONTRACT", $sformatf("DUT state_t encoding %06o differs from the checker's %06o",
                         $sampled(enc_ref), {S_IDLE, S_START, S_DATA, S_PARITY, S_STOP, S_WAIT_STOP}))

  // WB_STOP_GOOD
  //   Intent: stop==1 with odd parity -> back to IDLE (the STOP -> IDLE arc).   Spec: MAS §6, REQ-OUT-01
  //   How: STOP && in && odd_parity |=> IDLE.   Fail: wrong state after a valid frame.   Cover: WC_STOP_GOOD
  //   Only the state transition is checked here. Whether done fires is owned by the black-box
  //   rules A_VALID_FRAME_DONE / A_DONE_ONLY_VALID (serial_if_sva.sv), so the two tiers do not overlap.
  WB_STOP_GOOD: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP && in && odd_parity |=> state == S_IDLE)
    else `SER_SVA_FAIL("WB_STOP_GOOD", $sformatf("valid frame: STOP did not return to IDLE (state=%0d)", $sampled(state)))

  // WB_STOP_BAD
  //   Intent: a bad stop bit (stop==0, parity good or bad) -> WAIT_STOP.
  //   Spec: MAS §6 diagram, §8.3, REQ-ERR-02/03. Not dependent on any ambiguity decision.
  //   How: STOP && !in |=> WAIT_STOP. (No done is owned by A_DONE_ONLY_VALID.)
  //   Fail: a frame with a bad stop bit accepted, or WAIT_STOP skipped.
  //   Cover: WC_STOP_SERR, WC_STOP_BOTH
  WB_STOP_BAD: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP && !in |=> state == S_WAIT_STOP)
    else `SER_SVA_FAIL("WB_STOP_BAD", $sformatf("bad stop bit did not go to WAIT_STOP (in=%0b odd=%0b -> state=%0d)",
                         $past(in), $past(odd_parity), $sampled(state)))

  // WB_STOP_PERR [AMB-04 decision, W-03; erratum request Q-03]
  //   Intent: a parity error with a good stop bit -> WAIT_STOP.   Spec: MAS §6 diagram only (AMB-04),
  //   REQ-ERR-01/03. Split from WB_STOP_BAD so its verdict is reported apart from the
  //   unambiguous rules (VERDICT-SPLIT line, serial_base_test::report_phase).
  //   How: STOP && in && !odd_parity |=> WAIT_STOP.
  //   Fail: WAIT_STOP skipped after a parity error (BUG-002 on the shipped RTL).
  //   Cover: WC_STOP_PERR
  // With +AMB04_IDLE (alternative reading, study build only) the arc must return to IDLE instead.
  WB_STOP_PERR: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP && in && !odd_parity |=>
                                 state == (amb04_idle ? S_IDLE : S_WAIT_STOP))
    else `SER_SVA_FAIL("WB_STOP_PERR", $sformatf("parity error with a good stop bit did not go to WAIT_STOP (-> state=%0d) [AMB-04 decision]",
                         $sampled(state)))

  // WB_WAIT_HOLD
  //   Intent: WAIT_STOP holds while the line is low.   Spec: MAS §6 (WAIT_STOP self-loop), REQ-ERR-04
  //   How: WAIT_STOP && !in |=> WAIT_STOP.   Fail: a line break taken as a new start bit.   Cover: WC_WAIT_HOLD
  WB_WAIT_HOLD: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_WAIT_STOP && !in |=> state == S_WAIT_STOP)
    else `SER_SVA_FAIL("WB_WAIT_HOLD", $sformatf("left WAIT_STOP with the line low (state=%0d)", $sampled(state)))

  // WB_WAIT_EXIT
  //   Intent: WAIT_STOP returns to IDLE once the line is high.   Spec: MAS §6 (WAIT_STOP -> IDLE), REQ-ERR-04
  //   How: WAIT_STOP && in |=> IDLE.   Fail: receiver stuck after an error.   Cover: WC_WAIT_EXIT
  WB_WAIT_EXIT: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_WAIT_STOP && in |=> state == S_IDLE)
    else `SER_SVA_FAIL("WB_WAIT_EXIT", $sformatf("stuck in WAIT_STOP with the line high (state=%0d)", $sampled(state)))

  // ---------------------------------------------------------------- antecedent coverage
  // Gated exactly like WB_STOP_* / WB_WAIT_* (disable iff (!wb_seen_rst), !reset in the antecedent).
  WC_STOP_GOOD:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP &&  in &&  odd_parity) `SER_SVA_HIT("WC_STOP_GOOD")
  WC_STOP_PERR:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP &&  in && !odd_parity) `SER_SVA_HIT("WC_STOP_PERR")
  WC_STOP_SERR:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP && !in &&  odd_parity) `SER_SVA_HIT("WC_STOP_SERR")
  WC_STOP_BOTH:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP && !in && !odd_parity) `SER_SVA_HIT("WC_STOP_BOTH")
  WC_WAIT_HOLD:     cover property (@(posedge clk) disable iff (!wb_seen_rst) (!reset && state == S_WAIT_STOP && !in) [*3])  `SER_SVA_HIT("WC_WAIT_HOLD")
  WC_WAIT_EXIT:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_WAIT_STOP && in)        `SER_SVA_HIT("WC_WAIT_EXIT")
endmodule

bind serial_dp serial_dp_err_sva u_err_sva (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .state      (state),
  .odd_parity (odd_parity),
  .enc_ref    ({IDLE, START, DATA, PARITY, STOP, WAIT_STOP})
);
