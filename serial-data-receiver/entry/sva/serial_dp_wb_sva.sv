// serial_dp_wb_sva.sv - white-box FSM assertions bound into serial_dp: the frame path
//
// Checks the reset arc and the arcs a frame takes on its way in, against the MAS §6 state
// diagram: reset -> IDLE, IDLE hold / start, START -> DATA, DATA -> DATA / PARITY,
// PARITY -> STOP, plus the encoding contract and the legal-state range. The STOP verdict and
// the WAIT_STOP error recovery are a separate checker, sva/serial_dp_err_sva.sv; the datapath
// rules (spec-timed sampling, bit counter, parity model, done source) are
// sva/serial_dp_datapath_sva.sv. Bound with `bind serial_dp` at the end of this file, so the
// shipped RTL is untouched. State encodings follow the declaration order of state_t in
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
  input logic [2:0] state,
  // Encoding contract: the bind passes the DUT's own state_t literals
  // {IDLE, START, DATA, PARITY, STOP, WAIT_STOP}; WB_ENC_CONTRACT checks they match the
  // S_* constants used below (and in cov/serial_fsm_cov.sv), so a re-ordered or re-encoded
  // state_t fails loudly instead of silently mis-reading the FSM.
  // This is the single owner of the encoding contract. serial_dp_err_sva repeats it as
  // WE_ENC_CONTRACT only so that checker stays correct when compiled without this one; both
  // compare the same bind literals against the same S_* constants, so they always agree.
  // (The parity verdict lives in serial_dp_err_sva and serial_dp_datapath_sva; this frame-path
  // checker does not read odd_parity, so it takes no such port.)
  input logic [17:0] enc_ref
);
  `SER_SVA_BOUND("serial_dp_wb_sva")   // CHK-SVA-BOUND: this checker really elaborated
  `include "serial_dp_state_enc.svh"   // S_IDLE .. S_WAIT_STOP, shared with cov/serial_fsm_cov.sv
  // Reset gating for every WB_* rule: attempts are disabled only before the first reset
  // (state undefined). Reset is synchronous, so on a reset edge the sampled state is still the
  // FSM's own value, and one edge later it is the step taken from a reset-free cycle. The
  // next-state rules therefore keep !reset in the antecedent instead of disable iff (reset),
  // which would also drop the transition taken just before a reset asserts.
  bit wb_seen_rst = 0;
  always @(posedge clk) if (reset) wb_seen_rst <= 1'b1;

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
  //   Intent: DATA stays in DATA until the 8th data bit has been sampled, then moves to PARITY on
  //   exactly that edge.   Spec: MAS §6 (DATA -> PARITY after 8 bits), §7.1 (8 data bits);
  //   AMB-01: the START cycle samples D0, so DATA holds the 7 cycles D1..D7.
  //   How: wb_bits counts the data bits this frame has sampled so far, from the FSM state alone
  //   (1 after START, +1 per DATA cycle), not from the RTL's bit_count, so a counter-limit fault
  //   is localised here: DATA with fewer than 7 bits taken |=> DATA; DATA with 7 bits taken (this
  //   cycle samples the 8th) |=> PARITY.
  //   Fail: DATA left early or late (wrong data-bit count), or to a state not in the diagram.
  //   Cover: WC_DATA_STAY, WC_DATA_EXIT
  logic [3:0] wb_bits = 4'd0;   // data bits sampled before the current cycle
  always @(posedge clk)
    if (reset)                  wb_bits <= 4'd0;
    else if (state == S_START)  wb_bits <= 4'd1;
    else if (state == S_DATA)   wb_bits <= wb_bits + 4'd1;
    else                        wb_bits <= 4'd0;
  //   Decision: the cycle it checks follows the AMB-01 timing decision (W-01); its failures
  //   are counted in VERDICT-SPLIT AMB-01.
  WB_DATA_NEXT: assert property (@(posedge clk) disable iff (!wb_seen_rst)
                                 !reset && state == S_DATA |=> (state == (($past(wb_bits) == 4'd7) ? S_PARITY : S_DATA)))
    else `SER_SVA_FAIL("WB_DATA_NEXT", $sformatf("[AMB-01 decision] DATA went to state %0d after %0d data bits (expected %s)", $sampled(state),
                                                 $past(wb_bits) + 1, ($past(wb_bits) == 4'd7) ? "PARITY after the 8th bit" : "DATA, fewer than 8 bits taken"))

  // WB_PARITY_STOP
  //   Intent: PARITY lasts one clock.   Spec: MAS §6 (PARITY -> STOP)
  //   How: PARITY |=> STOP.   Fail: parity bit sampled twice or STOP skipped.   Cover: WC_PARITY
  WB_PARITY_STOP: assert property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_PARITY |=> state == S_STOP)
    else `SER_SVA_FAIL("WB_PARITY_STOP", $sformatf("PARITY went to state %0d instead of STOP", $sampled(state)))

  // ---------------------------------------------------------------- antecedent coverage
  // WC_* antecedent covers are gated exactly like their WB_* assertions (disable iff (!wb_seen_rst),
  // !reset in the antecedent), so each hit count is the assertion's antecedent count.
  WC_RST_ANY_STATE: cover property (@(posedge clk) reset && state != S_IDLE)                              `SER_SVA_HIT("WC_RST_ANY_STATE")
  WC_STATE_WAIT:    cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_WAIT_STOP)              `SER_SVA_HIT("WC_STATE_WAIT")
  WC_IDLE_HOLD:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_IDLE && in)             `SER_SVA_HIT("WC_IDLE_HOLD")
  WC_IDLE_START:    cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_IDLE && !in)            `SER_SVA_HIT("WC_IDLE_START")
  WC_START:         cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_START)                  `SER_SVA_HIT("WC_START")
  WC_DATA_STAY:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_DATA ##1 state == S_DATA) `SER_SVA_HIT("WC_DATA_STAY")
  WC_DATA_EXIT:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_DATA ##1 state == S_PARITY) `SER_SVA_HIT("WC_DATA_EXIT")
  WC_PARITY:        cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_PARITY)                 `SER_SVA_HIT("WC_PARITY")
  WC_RST_DATA:      cover property (@(posedge clk) state == S_DATA && reset)                              `SER_SVA_HIT("WC_RST_DATA")
endmodule

bind serial_dp serial_dp_wb_sva u_wb_sva (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .state      (state),
  .enc_ref    ({IDLE, START, DATA, PARITY, STOP, WAIT_STOP})
);
