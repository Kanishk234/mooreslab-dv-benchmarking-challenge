// serial_dp_wb_sva.sv - white-box assertions bound into serial_dp
//
// Checks the control FSM against the MAS §6 state diagram, and the parity checker against
// an independent XOR of the line. Bound with `bind serial_dp` at the end of this file, so
// the shipped RTL is untouched. State encodings follow the declaration order of state_t in
// serial_dp.sv (IDLE=0 ... WAIT_STOP=5).
//
// Doc template (see sva/serial_if_sva.sv): Intent / Spec / How / Fail / Cover.
// Properties tagged [RTL-derived] encode an implementation invariant of serial_dp
// (bit counter, state encoding), not a MAS sentence; they are kept because they localise
// a fault to the FSM or counter that caused it.
// Every implication has a paired WC_* cover on its antecedent; covers report hit counts
// through serial_sva_pkg (SVA-COVER table at end of run).
`timescale 1ns/1ps
`include "serial_sva_defs.svh"
module serial_dp_wb_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [2:0] state,
  input logic [3:0] bit_count,
  input logic       odd_parity,
  // Encoding contract: the bind passes the DUT's own state_t literals
  // {IDLE, START, DATA, PARITY, STOP, WAIT_STOP}; WB_ENC_CONTRACT checks they match the
  // S_* constants used below (and in cov/serial_fsm_cov.sv), so a re-ordered or re-encoded
  // state_t fails loudly instead of silently mis-reading the FSM.
  input logic [17:0] enc_ref
);
  localparam logic [2:0] S_IDLE = 3'd0, S_START = 3'd1, S_DATA = 3'd2,
                         S_PARITY = 3'd3, S_STOP = 3'd4, S_WAIT_STOP = 3'd5;
  // Reset gating for every WB_* rule: attempts are disabled only before the first reset
  // (state undefined). Reset is synchronous, so on a reset edge the sampled state is still the
  // FSM's own value, and one edge later it is the step taken from a reset-free cycle. The
  // next-state rules therefore keep !reset in the antecedent instead of disable iff (reset),
  // which would also drop the transition taken just before a reset asserts.
  bit wb_seen_rst = 0;
  always @(posedge clk) if (reset) wb_seen_rst <= 1'b1;
  bit amb04_idle = `SER_STUDY_ARG("AMB04_IDLE");   // AMB-04 alternative reading (see serial_predictor)
  // Checker-local notice, independent of the UVM layer: a run that changes a check says so.
  initial if (amb04_idle)
    $warning("%m: +AMB04_IDLE is active: WB_STOP_PERR expects parity-error frames with stop=1 to return to IDLE (alternative golden, NOT a sign-off run)");

  // WB_ENC_CONTRACT [RTL-derived encoding]
  //   Intent: the white-box checkers read the FSM with the DUT's real encoding.
  //   Spec: MAS §6.1 (six states); serial_dp.sv state_t.
  //   How: the DUT literals passed in through the bind equal the S_* constants, every edge.
  //   Fail: state_t re-ordered or re-encoded; every WB_* state check would be meaningless.
  //   Cover: unconditional (checked on every edge, including reset).
  WB_ENC_CONTRACT: assert property (@(posedge clk)
                                    enc_ref == {S_IDLE, S_START, S_DATA, S_PARITY, S_STOP, S_WAIT_STOP})
    else `SER_SVA_FAIL("WB_ENC_CONTRACT", $sformatf("DUT state_t encoding %06o differs from the checker's %06o",
                         $sampled(enc_ref), {S_IDLE, S_START, S_DATA, S_PARITY, S_STOP, S_WAIT_STOP}))

  // WB_RST_IDLE
  //   Intent: reset puts the FSM in IDLE.   Spec: MAS §10.3, REQ-RST-01
  //   How: reset |=> state == IDLE.   Fail: reset not applied to the state register.   Cover: WC_RST_ANY_STATE
  WB_RST_IDLE: assert property (@(posedge clk) reset |=> state == S_IDLE)
    else `SER_SVA_FAIL("WB_RST_IDLE", $sformatf("state=%0d after reset", $sampled(state)))

  // WB_LEGAL_STATE [RTL-derived encoding]
  //   Intent: only the six MAS §6.1 states exist.   Spec: MAS §6.1
  //   How: state <= WAIT_STOP (5) at every edge after the first reset.   Fail: corrupted state register.
  //   Cover: WC_STATE_WAIT (the highest legal encoding is reached)
  WB_LEGAL_STATE: assert property (@(posedge clk) disable iff (!wb_seen_rst) state <= S_WAIT_STOP)
    else `SER_SVA_FAIL("WB_LEGAL_STATE", $sformatf("illegal state encoding %0d", $sampled(state)))

  // WB_IDLE_HOLD
  //   Intent: IDLE never leaves while the line is high.   Spec: MAS §6 (IDLE self-loop), REQ-FRM-01
  //   How: IDLE && in |=> IDLE.   Fail: a high line taken as a start bit.   Cover: WC_IDLE_HOLD
  WB_IDLE_HOLD:  assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_IDLE && in |=> state == S_IDLE)
    else `SER_SVA_FAIL("WB_IDLE_HOLD", $sformatf("left IDLE with the line high (state=%0d)", $sampled(state)))

  // WB_IDLE_START
  //   Intent: a 0 in IDLE starts a frame.   Spec: MAS §6 (IDLE -> START on in==0), REQ-FRM-01
  //   How: IDLE && !in |=> START.   Fail: a start bit ignored.   Cover: WC_IDLE_START
  WB_IDLE_START: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_IDLE && !in |=> state == S_START)
    else `SER_SVA_FAIL("WB_IDLE_START", $sformatf("start bit not taken (state=%0d)", $sampled(state)))

  // WB_START_DATA
  //   Intent: START lasts exactly one clock.   Spec: MAS §6 (START -> DATA "next clock")
  //   How: START |=> DATA.   Fail: START held or skipped to another state.   Cover: WC_START
  WB_START_DATA: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_START |=> state == S_DATA)
    else `SER_SVA_FAIL("WB_START_DATA", $sformatf("START went to state %0d instead of DATA", $sampled(state)))

  // WB_DATA_NEXT
  //   Intent: DATA only continues or moves on to PARITY.   Spec: MAS §6 (DATA -> PARITY after 8 bits)
  //   How: DATA |=> DATA or PARITY.   Fail: an arc not in the diagram.   Cover: WC_DATA_STAY, WC_DATA_EXIT
  WB_DATA_NEXT: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_DATA |=> (state == S_DATA || state == S_PARITY))
    else `SER_SVA_FAIL("WB_DATA_NEXT", $sformatf("DATA exited to state %0d", $sampled(state)))

  // WB_FRAME_TIMING
  //   Intent: the DUT FSM samples the parity and stop bits in the same cycles as the spec FSM.
  //   Spec: MAS §5.4, §6, §9.2, §17, REQ-FRM-02, REQ-TIM-01 (AMB-01)
  //   How: the frame timing is not restated here. The single SVA golden model
  //   (sva/serial_spec_ref.sv, shared with Tier 1) is instantiated on the same clk/reset/in,
  //   and whenever it is in PARITY (or STOP) the DUT must be in PARITY (or STOP) too.
  //   Fail: the data window is shifted (the shipped RTL's extra START cycle: BUG-001), or the
  //   DUT framed a different start bit than the spec FSM.   Cover: WC_REF_PARITY, WC_REF_STOP (one per conjunct)
  logic [2:0] ref_st;
  logic       ref_exp_done;
  logic [7:0] ref_exp_byte;
  bit         ref_seen_rst;
  serial_spec_ref u_ref (.clk(clk), .reset(reset), .in(in),
                         .st(ref_st), .exp_done(ref_exp_done), .exp_byte(ref_exp_byte), .seen_rst(ref_seen_rst));
  localparam logic [2:0] R_PARITY = 3'd2, R_STOP = 3'd3;   // serial_spec_ref state codes
  WB_FRAME_TIMING: assert property (@(posedge clk) disable iff (!ref_seen_rst)
                                    (ref_st == R_PARITY |-> state == S_PARITY) and (ref_st == R_STOP |-> state == S_STOP))
    else `SER_SVA_FAIL("WB_FRAME_TIMING", $sformatf("spec FSM in %s but DUT state=%0d (parity/stop not sampled on the spec cycle)",
                         ($sampled(ref_st) == R_PARITY) ? "PARITY" : "STOP", $sampled(state)))

  // WB_BITCNT_RANGE [RTL-derived counter]
  //   Intent: the data-bit counter never passes 7 while in DATA.   Spec: MAS §7.1 (8 data bits)
  //   How: DATA |-> bit_count <= 7.   Fail: counter overrun (more than 8 data bits).   Cover: WC_BITCNT_MAX
  WB_BITCNT_RANGE: assert property (@(posedge clk) disable iff (!wb_seen_rst) state == S_DATA |-> bit_count <= 4'd7)
    else `SER_SVA_FAIL("WB_BITCNT_RANGE", $sformatf("bit_count=%0d in DATA", $sampled(bit_count)))

  // WB_PARITY_STOP
  //   Intent: PARITY lasts one clock.   Spec: MAS §6 (PARITY -> STOP)
  //   How: PARITY |=> STOP.   Fail: parity bit sampled twice or STOP skipped.   Cover: WC_PARITY
  WB_PARITY_STOP: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_PARITY |=> state == S_STOP)
    else `SER_SVA_FAIL("WB_PARITY_STOP", $sformatf("PARITY went to state %0d instead of STOP", $sampled(state)))

  // WB_PARITY_MODEL
  //   Intent: the parity checker sees exactly D0..D7 and P.   Spec: MAS §4.4, §6.3, REQ-PAR-01
  //   How: at STOP, odd_parity == XOR of the 9 preceding line samples.
  //   Fail: parity checker mis-windowed or missing the parity bit.   Cover: WC_STOP_GOOD .. WC_STOP_BOTH
  WB_PARITY_MODEL: assert property (@(posedge clk) disable iff (!wb_seen_rst) state == S_STOP |-> odd_parity == ^{$past(in, 1), $past(in, 2), $past(in, 3),
                                                                        $past(in, 4), $past(in, 5), $past(in, 6),
                                                                        $past(in, 7), $past(in, 8), $past(in, 9)})
    else `SER_SVA_FAIL("WB_PARITY_MODEL", $sformatf("odd_parity=%0b disagrees with the XOR of the 9 sampled bits", $sampled(odd_parity)))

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

  // WB_STOP_PERR [PROVISIONAL: AMB-04 decision, waiver W-03, query Q-03]
  //   Intent: a parity error with a good stop bit -> WAIT_STOP.   Spec: MAS §6 diagram only (AMB-04),
  //   REQ-ERR-01/03. Split from WB_STOP_BAD so its verdict is reported apart from the
  //   unambiguous rules (VERDICT-SPLIT line, serial_base_test::report_phase).
  //   How: STOP && in && !odd_parity |=> WAIT_STOP.
  //   Fail: WAIT_STOP skipped after a parity error (BUG-002 on the shipped RTL).
  //   Cover: WC_STOP_PERR
  // With +AMB04_IDLE (alternative reading, study build only) the arc must return to IDLE instead.
  WB_STOP_PERR: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_STOP && in && !odd_parity |=>
                                 state == (amb04_idle ? S_IDLE : S_WAIT_STOP))
    else `SER_SVA_FAIL("WB_STOP_PERR", $sformatf("parity error with a good stop bit did not go to WAIT_STOP (-> state=%0d) [provisional AMB-04]",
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

  // WB_DONE_SRC
  //   Intent: done is produced only by the STOP state.   Spec: MAS §6 (done on STOP -> IDLE), REQ-OUT-01
  //   How: done |-> previous state was STOP, with no reset in between.
  //   Fail: done from any other state or held over.   Cover: WC_DONE
  WB_DONE_SRC: assert property (@(posedge clk) disable iff (!wb_seen_rst) done |-> $past(state) == S_STOP && !$past(reset))   // same pre-reset disable as every WB_* rule; the consequent also excludes a done that follows a reset edge
    else `SER_SVA_FAIL("WB_DONE_SRC", $sformatf("done not preceded by STOP (previous state=%0d)", $past(state)))

  // ---------------------------------------------------------------- antecedent coverage
  WC_RST_ANY_STATE: cover property (@(posedge clk) reset && state != S_IDLE)                              `SER_SVA_HIT("WC_RST_ANY_STATE")
  WC_STATE_WAIT:    cover property (@(posedge clk) disable iff (reset) state == S_WAIT_STOP)              `SER_SVA_HIT("WC_STATE_WAIT")
  WC_IDLE_HOLD:     cover property (@(posedge clk) disable iff (reset) state == S_IDLE && in)             `SER_SVA_HIT("WC_IDLE_HOLD")
  WC_IDLE_START:    cover property (@(posedge clk) disable iff (reset) state == S_IDLE && !in)            `SER_SVA_HIT("WC_IDLE_START")
  WC_START:         cover property (@(posedge clk) disable iff (reset) state == S_START)                  `SER_SVA_HIT("WC_START")
  WC_DATA_STAY:     cover property (@(posedge clk) disable iff (reset) state == S_DATA ##1 state == S_DATA) `SER_SVA_HIT("WC_DATA_STAY")
  WC_DATA_EXIT:     cover property (@(posedge clk) disable iff (reset) state == S_DATA ##1 state == S_PARITY) `SER_SVA_HIT("WC_DATA_EXIT")
  WC_BITCNT_MAX:    cover property (@(posedge clk) disable iff (reset) state == S_DATA && bit_count == 4'd7) `SER_SVA_HIT("WC_BITCNT_MAX")
  WC_PARITY:        cover property (@(posedge clk) disable iff (reset) state == S_PARITY)                 `SER_SVA_HIT("WC_PARITY")
  WC_STOP_GOOD:     cover property (@(posedge clk) disable iff (reset) state == S_STOP &&  in &&  odd_parity) `SER_SVA_HIT("WC_STOP_GOOD")
  WC_STOP_PERR:     cover property (@(posedge clk) disable iff (reset) state == S_STOP &&  in && !odd_parity) `SER_SVA_HIT("WC_STOP_PERR")
  WC_STOP_SERR:     cover property (@(posedge clk) disable iff (reset) state == S_STOP && !in &&  odd_parity) `SER_SVA_HIT("WC_STOP_SERR")
  WC_STOP_BOTH:     cover property (@(posedge clk) disable iff (reset) state == S_STOP && !in && !odd_parity) `SER_SVA_HIT("WC_STOP_BOTH")
  WC_WAIT_HOLD:     cover property (@(posedge clk) disable iff (reset) state == S_WAIT_STOP && !in [*3])  `SER_SVA_HIT("WC_WAIT_HOLD")
  WC_WAIT_EXIT:     cover property (@(posedge clk) disable iff (reset) state == S_WAIT_STOP && in)        `SER_SVA_HIT("WC_WAIT_EXIT")
  WC_DONE:          cover property (@(posedge clk) disable iff (reset) done)                              `SER_SVA_HIT("WC_DONE")
  WC_RST_DATA:      cover property (@(posedge clk) state == S_DATA && reset)                              `SER_SVA_HIT("WC_RST_DATA")
  WC_REF_PARITY:    cover property (@(posedge clk) disable iff (reset || !ref_seen_rst) ref_st == R_PARITY) `SER_SVA_HIT("WC_REF_PARITY")
  WC_REF_STOP:      cover property (@(posedge clk) disable iff (reset || !ref_seen_rst) ref_st == R_STOP)   `SER_SVA_HIT("WC_REF_STOP")
endmodule

bind serial_dp serial_dp_wb_sva u_wb_sva (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .done       (done),
  .state      (state),
  .bit_count  (bit_count),
  .odd_parity (odd_parity),
  .enc_ref    ({IDLE, START, DATA, PARITY, STOP, WAIT_STOP})
);
