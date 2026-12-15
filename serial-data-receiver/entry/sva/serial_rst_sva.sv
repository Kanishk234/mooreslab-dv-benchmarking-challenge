// serial_rst_sva.sv - port assertions: synchronous reset (MAS §10.2, §10.3)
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
module serial_rst_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [7:0] out_byte
);
  `SER_SVA_BOUND("serial_rst_sva")   // CHK-SVA-BOUND: this checker really elaborated
  // Samples since the last reset edge (saturating). A done needs 11 reset-free samples.
  int unsigned since_rst = 0;
  bit          seen_rst  = 0;
  always @(posedge clk) begin
    if (reset) begin since_rst <= 0; seen_rst <= 1; end
    else if (since_rst < 1000) since_rst <= since_rst + 1;
  end

  // Spec-FSM reference: which phase of a frame the reset interrupted (covers only).
  localparam logic [2:0] T_IDLE = 3'd0, T_DATA = 3'd1, T_PARITY = 3'd2, T_STOP = 3'd3, T_WAIT = 3'd4;   // serial_spec_ref codes
  logic [2:0] t_st;
  logic       exp_done;
  logic [7:0] exp_byte;
  bit         ref_seen_rst;
  serial_spec_ref u_ref (.clk(clk), .reset(reset), .in(in),
                         .st(t_st), .exp_done(exp_done), .exp_byte(exp_byte), .seen_rst(ref_seen_rst));

  // A_RST_DONE
  //   Intent: synchronous reset forces done low.   Spec: MAS §10.2/§10.3, REQ-RST-01
  //   How: reset sampled at an edge |=> done low in the following cycle.
  //   Fail: done survives a reset (reset not wired to the done flop).   Cover: C_RST_SEEN
  A_RST_DONE: assert property (@(posedge clk) reset |=> !done)
    else `SER_SVA_FAIL("A_RST_DONE", $sformatf("done=%0b in the cycle after reset", $sampled(done)))

  // A_RST_NO_EARLY_DONE
  //   Intent: no done can come from a frame that reset interrupted.   Spec: MAS §10.3, REQ-RST-02
  //   How: a frame needs 11 reset-free samples (start..stop), so done |-> since_rst >= 11.
  //   Fail: a half-received frame completed across the reset.   Cover: C_DONE_SOON_AFTER_RST
  A_RST_NO_EARLY_DONE: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |-> since_rst >= 11)
    else `SER_SVA_FAIL("A_RST_NO_EARLY_DONE", $sformatf("done only %0d cycles after reset (need >= 11)", $sampled(since_rst)))

  // ---------------------------------------------------------------- antecedent coverage
  C_RST_SEEN:            cover property (@(posedge clk) reset ##1 !reset)                      `SER_SVA_HIT("C_RST_SEEN")
  C_RST_ANTE:            cover property (@(posedge clk) reset)                                 `SER_SVA_HIT("C_RST_ANTE")   // A_RST_DONE antecedent, one for one
  // C_DONE_AT_RST_EDGE: done sampled on the first edge of a reset (byte delivered the cycle the
  // reset arrives). The done-qualified rules gate on !$past(reset), not on reset itself, so this
  // done is still checked (A_DONE_START, A_VALID_FRAME_DONE, A_DONE_ONLY_VALID in serial_if_sva);
  // this cover proves that antecedent is reached (TS-07 requires it).
  C_DONE_AT_RST_EDGE:    cover property (@(posedge clk) done && reset && !$past(reset))   `SER_SVA_HIT("C_DONE_AT_RST_EDGE")
  C_DONE_SOON_AFTER_RST: cover property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) && since_rst <= 12) `SER_SVA_HIT("C_DONE_SOON_AFTER_RST")
  C_RST_MID_FRAME:       cover property (@(posedge clk) reset && (t_st == T_DATA || t_st == T_PARITY || t_st == T_STOP)) `SER_SVA_HIT("C_RST_MID_FRAME")
  C_RST_IN_WAIT:         cover property (@(posedge clk) reset && t_st == T_WAIT)               `SER_SVA_HIT("C_RST_IN_WAIT")
endmodule

// Self-bind on the DUT type: one checker per serial_dp instance, connected by port name.
bind serial_dp serial_rst_sva u_rst_sva (
  .clk      (clk),
  .reset    (reset),
  .in       (in),
  .done     (done),
  .out_byte (out_byte)
);
