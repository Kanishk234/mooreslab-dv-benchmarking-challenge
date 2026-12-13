// serial_out_sva.sv - port assertions: the output contract between frames (done pulse, out_byte hold)
//
// Pure port-level checker (clk/reset/in/done/out_byte only), so it holds for any implementation of
// MAS-SERIAL-RX-001; it binds itself to every serial_dp instance. One of three port checkers, each
// owning one part of the port contract:
//   sva/serial_if_sva.sv   frame validity and the accepted byte at done, forward (must-accept) rules
//   sva/serial_rst_sva.sv  synchronous reset: done cleared, no done from an interrupted frame
//   sva/serial_out_sva.sv  output contract between frames: single-cycle done, out_byte hold
// The spec-FSM view of the line comes from sva/serial_spec_ref.sv (MAS §6, written from the spec
// only); each checker that needs it instantiates its own copy of that one model.
// Every assertion is reset-aware and has a paired cover property on its antecedent (C_*), so a
// vacuous pass shows up as a zero hit count in the SVA-COVER report. Failures go through
// `SER_SVA_FAIL (%Error with %m and the sampled operands, counted into the UVM verdict).
//
// Doc template for every property:
//   Intent  what the rule guarantees      Spec  MAS section / REQ ID
//   How     how the property encodes it   Fail  what a failure means
//   Cover   the antecedent cover that proves the property was exercised
//
// Frame timing (MAS §5.4, §9.2, §17; AMB-01): if done is high at sample k, the stop bit was
// sampled at k-1, the parity bit at k-2, D7..D0 at k-3..k-10 and the start bit at k-11.
// Reset style: reset is synchronous (MAS §10.2), so a done sampled at an edge where reset is high
// was produced in the previous, reset-free cycle and is still checked; done-qualified rules gate
// their antecedent with !$past(reset) and only the cycles before the first reset (!seen_rst,
// undefined state) are disabled.
`timescale 1ns/1ps
`include "serial_sva_defs.svh"
module serial_out_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [7:0] out_byte
);
  `SER_SVA_BOUND("serial_out_sva")   // CHK-SVA-BOUND: this checker really elaborated
  // seen_rst gates the undefined pre-reset cycles (the reset value of out_byte is not specified).
  bit seen_rst = 0;   // first reset seen (the cycle count since reset lives in serial_rst_sva)
  always @(posedge clk) if (reset) seen_rst <= 1;

  // Spec-FSM reference: lets C_OUT_HELD_INVALID see an invalid frame end (WAIT_STOP).
  localparam logic [2:0] T_IDLE = 3'd0, T_DATA = 3'd1, T_PARITY = 3'd2, T_STOP = 3'd3, T_WAIT = 3'd4;   // serial_spec_ref codes
  logic [2:0] t_st;
  logic       exp_done;
  logic [7:0] exp_byte;
  bit         ref_seen_rst;
  serial_spec_ref u_ref (.clk(clk), .reset(reset), .in(in),
                         .st(t_st), .exp_done(exp_done), .exp_byte(exp_byte), .seen_rst(ref_seen_rst));

  // A_DONE_PULSE
  //   Intent: done is a single-cycle pulse, at most one per frame time.   Spec: MAS §3.2, §5.4, REQ-OUT-02
  //   How: done |=> !done for the next 10 cycles (a frame is 11 bit times, AMB-02).
  //   Fail: stretched or duplicated done.   Cover: C_OUT_DONE (the antecedent itself, local to this
  //   checker), C_DONE_B2B (the boundary: two dones exactly 11 apart)
  A_DONE_PULSE: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |=> !done [*10])
    else `SER_SVA_FAIL("A_DONE_PULSE", $sformatf("done re-asserted within 10 cycles (out_byte=%02h)", $sampled(out_byte)))

  // A_OUT_STABLE (REQ-OUT-04, AMB-05 decision)
  //   Intent: out_byte is latched when the stop bit is verified and holds that value until the
  //   next valid byte: it may change only on the edge that raises done.
  //   Spec: MAS §7.1 "out_byte latched when STOP bit is verified", §5.2 "Parallel byte output
  //   after successful reception"; §17 hatches out_byte outside done, which a held value meets.
  //   How: $changed(out_byte) |-> done, after the first reset; the first cycle after a reset is
  //   excluded (the reset value itself is not specified, AMB-05). Not disabled while reset is
  //   high: reset is synchronous, so a change seen on a reset edge was made by the edge before it
  //   and is still checked (disable iff (reset) would drop it). +AMB05_DONTCARE switches the
  //   rule off (the §17-only reading, scripts/amb_check.sh case F); without +AMB05_ACK that run
  //   fails (AMB05-ALT error in the out monitor), so it can never pass as sign-off.
  //   Fail: out_byte shows a partial frame or changes after an invalid frame (BUG-003).
  //   Cover: C_OUT_CHANGED (antecedent), C_OUT_HELD_INVALID (hold across an invalid frame)
  bit amb05_dontcare = `SER_STUDY_ARG("AMB05_DONTCARE");
  initial if (amb05_dontcare)
    $warning("%m: +AMB05_DONTCARE is active: A_OUT_STABLE and its covers are OFF (ambiguity study, NOT a sign-off run)");
  A_OUT_STABLE: assert property (@(posedge clk) disable iff (!seen_rst || amb05_dontcare)
                                 !$past(reset) && $changed(out_byte) |-> done)
    else `SER_SVA_FAIL("A_OUT_STABLE", $sformatf("out_byte changed %02h -> %02h without done (MAS §7.1: latched on a verified stop bit)",
                                                 $past(out_byte), $sampled(out_byte)))

  // ---------------------------------------------------------------- antecedent coverage
  // C_OUT_DONE: antecedent of A_DONE_PULSE under the same gating (done out of reset).
  // Same expression as C_DONE in serial_if_sva, on purpose: each checker module carries the
  // witness for its own antecedents, so it stays self-checking when bound alone (CHK-SVA-BOUND
  // counts the modules separately). Both hit counts are listed in results/evidence/sva_covers.txt.
  C_OUT_DONE:            cover property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset)) `SER_SVA_HIT("C_OUT_DONE")
  C_DONE_B2B:            cover property (@(posedge clk) disable iff (reset) done ##11 done)    `SER_SVA_HIT("C_DONE_B2B")
  // C_OUT_CHANGED: antecedent of A_OUT_STABLE under the same disable iff (out_byte loaded
  // with a new byte; on a correct receiver only on a done edge).
  C_OUT_CHANGED:         cover property (@(posedge clk) disable iff (!seen_rst || amb05_dontcare)
                                         !$past(reset) && $changed(out_byte)) `SER_SVA_HIT("C_OUT_CHANGED")
  // C_OUT_HELD_INVALID: an invalid frame ended (serial_spec_ref in WAIT_STOP) while out_byte kept the
  // last valid byte: the hold rule exercised across an error, not just between good frames.
  C_OUT_HELD_INVALID:    cover property (@(posedge clk) disable iff (reset || !seen_rst || amb05_dontcare)
                                         t_st == T_WAIT && $stable(out_byte))   `SER_SVA_HIT("C_OUT_HELD_INVALID")
endmodule

// Self-bind on the DUT type: one checker per serial_dp instance, connected by port name.
bind serial_dp serial_out_sva u_out_sva (
  .clk      (clk),
  .reset    (reset),
  .in       (in),
  .done     (done),
  .out_byte (out_byte)
);
