// serial_dp_datapath_sva.sv - white-box datapath assertions bound into serial_dp
//
// The receive datapath around the FSM: the cycles in which the DUT samples the parity and stop
// bits (against the shared SVA golden model, sva/serial_spec_ref.sv), the data-bit counter,
// the parity checker (against an independent XOR of the line) and the source of done. The FSM
// arcs themselves are checked by serial_dp_wb_sva and serial_dp_err_sva. Bound with `bind serial_dp` at the end of
// this file, so the shipped RTL is untouched; state codes follow state_t in serial_dp.sv
// (IDLE=0 ... WAIT_STOP=5; WB_ENC_CONTRACT in serial_dp_wb_sva checks the encoding).
//
// Doc template (see sva/serial_if_sva.sv): Intent / Spec / How / Fail / Cover.
// [RTL-derived] marks an implementation invariant (bit counter), not a MAS sentence.
// Every implication has a paired WC_* cover on its antecedent (SVA-COVER table at end of run).
`timescale 1ns/1ps
`include "serial_sva_defs.svh"
module serial_dp_datapath_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [2:0] state,
  input logic [3:0] bit_count,
  input logic       odd_parity
);
  `SER_SVA_BOUND("serial_dp_datapath_sva")   // CHK-SVA-BOUND: this checker really elaborated
  `include "serial_dp_state_enc.svh"   // S_IDLE .. S_WAIT_STOP, shared with cov/serial_fsm_cov.sv
  // Reset gating as in serial_dp_wb_sva: attempts are disabled only before the first reset
  // (state undefined before it).
  bit wb_seen_rst = 0;
  always @(posedge clk) if (reset) wb_seen_rst <= 1'b1;

  // WB_FRAME_TIMING
  //   Intent: the DUT FSM samples the parity and stop bits in the same cycles as the spec FSM.
  //   Spec: MAS §5.4, §6, §9.2, §17, REQ-FRM-02, REQ-TIM-01 (AMB-01)
  //   How: the frame timing is not restated here. The single SVA golden model
  //   (sva/serial_spec_ref.sv, shared with Tier 1) is instantiated on the same clk/reset/in,
  //   and the two FSMs must agree on PARITY and STOP in both directions: the spec FSM in
  //   PARITY (STOP) implies the DUT in PARITY (STOP), and the DUT in PARITY (STOP) implies the
  //   spec FSM in PARITY (STOP). The converse localises a spurious DUT entry (a frame the spec
  //   never started, a second pass through PARITY) on the cycle it happens.
  //   Fail: the data window is shifted (the shipped RTL's extra START cycle: BUG-001), the
  //   DUT framed a different start bit than the spec FSM, or the DUT entered PARITY/STOP on
  //   its own.   Cover: WC_REF_PARITY, WC_REF_STOP, WC_DUT_PARITY, WC_DUT_STOP (one per conjunct)
  logic [2:0] ref_st;
  logic       ref_exp_done;
  logic [7:0] ref_exp_byte;
  bit         ref_seen_rst;
  serial_spec_ref u_ref (.clk(clk), .reset(reset), .in(in),
                         .st(ref_st), .exp_done(ref_exp_done), .exp_byte(ref_exp_byte), .seen_rst(ref_seen_rst));
  localparam logic [2:0] R_PARITY = 3'd2, R_STOP = 3'd3;   // serial_spec_ref state codes
  WB_FRAME_TIMING: assert property (@(posedge clk) disable iff (!ref_seen_rst)
                                    (ref_st == R_PARITY |-> state == S_PARITY) and (ref_st == R_STOP |-> state == S_STOP) and
                                    (state == S_PARITY |-> ref_st == R_PARITY) and (state == S_STOP |-> ref_st == R_STOP))
    else `SER_SVA_FAIL("WB_FRAME_TIMING", $sformatf("spec FSM state=%0d, DUT state=%0d: the two FSMs disagree on PARITY/STOP (parity/stop not sampled on the spec cycle)",
                         $sampled(ref_st), $sampled(state)))

  // WB_BITCNT_RANGE [RTL-derived counter]
  //   Intent: the data-bit counter steps by exactly one per DATA cycle and never passes 7.
  //   Spec: MAS §7.1 (8 data bits, one per clock)
  //   How: DATA |-> bit_count <= 7, and after a DATA cycle with no reset bit_count == $past(bit_count) + 1.
  //   Fail: counter overrun, a stalled or skipping counter.   Cover: WC_BITCNT_MAX
  WB_BITCNT_RANGE: assert property (@(posedge clk) disable iff (!wb_seen_rst)
                                    !reset && state == S_DATA |-> bit_count <= 4'd7 &&
                                    (!($past(state) == S_DATA && !$past(reset)) || bit_count == $past(bit_count) + 4'd1))
    else `SER_SVA_FAIL("WB_BITCNT_RANGE", $sformatf("bit_count=%0d in DATA (previous cycle %0d)", $sampled(bit_count), $past(bit_count)))

  // WB_PARITY_MODEL
  //   Intent: the parity checker sees exactly D0..D7 and P.   Spec: MAS §4.4, §6.3, REQ-PAR-01
  //   How: at STOP, odd_parity == XOR of the 9 preceding line samples.
  //   Fail: parity checker mis-windowed or missing the parity bit.   Cover: WC_PARITY_CHECK (the antecedent,
  //   same disable iff, local to this checker; the four STOP verdicts are WC_STOP_* in serial_dp_err_sva)
  WB_PARITY_MODEL: assert property (@(posedge clk) disable iff (!wb_seen_rst) state == S_STOP |-> odd_parity == ^{$past(in, 1), $past(in, 2), $past(in, 3),
                                                                        $past(in, 4), $past(in, 5), $past(in, 6),
                                                                        $past(in, 7), $past(in, 8), $past(in, 9)})
    else `SER_SVA_FAIL("WB_PARITY_MODEL", $sformatf("odd_parity=%0b disagrees with the XOR of the 9 sampled bits", $sampled(odd_parity)))
  WC_PARITY_CHECK: cover property (@(posedge clk) disable iff (!wb_seen_rst) state == S_STOP) `SER_SVA_HIT("WC_PARITY_CHECK")

  // WB_DONE_SRC
  //   Intent: done is produced only by the STOP state.   Spec: MAS §6 (done on STOP -> IDLE), REQ-OUT-01
  //   How: done |-> previous state was STOP, with no reset in between.
  //   Fail: done from any other state or held over.   Cover: WC_DONE
  WB_DONE_SRC: assert property (@(posedge clk) disable iff (!wb_seen_rst) done |-> $past(state) == S_STOP && !$past(reset))   // same pre-reset disable as every WB_* rule; the consequent also excludes a done that follows a reset edge
    else `SER_SVA_FAIL("WB_DONE_SRC", $sformatf("done not preceded by STOP (previous state=%0d)", $past(state)))

  // ---------------------------------------------------------------- antecedent coverage
  WC_DATA_ANTE:     cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_DATA) `SER_SVA_HIT("WC_DATA_ANTE")   // WB_BITCNT_RANGE antecedent, one for one
  WC_BITCNT_MAX:    cover property (@(posedge clk) disable iff (!wb_seen_rst) !reset && state == S_DATA && bit_count == 4'd7) `SER_SVA_HIT("WC_BITCNT_MAX")
  WC_DONE:          cover property (@(posedge clk) disable iff (!wb_seen_rst) done)                              `SER_SVA_HIT("WC_DONE")
  WC_REF_PARITY:    cover property (@(posedge clk) disable iff (reset || !ref_seen_rst) ref_st == R_PARITY) `SER_SVA_HIT("WC_REF_PARITY")
  WC_REF_STOP:      cover property (@(posedge clk) disable iff (reset || !ref_seen_rst) ref_st == R_STOP)   `SER_SVA_HIT("WC_REF_STOP")
  WC_DUT_PARITY:    cover property (@(posedge clk) disable iff (reset || !ref_seen_rst) state == S_PARITY)  `SER_SVA_HIT("WC_DUT_PARITY")
  WC_DUT_STOP:      cover property (@(posedge clk) disable iff (reset || !ref_seen_rst) state == S_STOP)    `SER_SVA_HIT("WC_DUT_STOP")
endmodule

bind serial_dp serial_dp_datapath_sva u_dp_sva (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .done       (done),
  .state      (state),
  .bit_count  (bit_count),
  .odd_parity (odd_parity)
);
