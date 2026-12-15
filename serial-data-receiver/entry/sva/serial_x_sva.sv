// serial_x_sva.sv - X/Z checks on every serial_dp port, run on both simulators
//
// These are the only checks whose result depends on 4-state values, so they live in their
// own module, written so that the same source runs on Verilator (2-state, UVM bench: bound
// into every serial_dp below) and on Icarus Verilog (4-state, TS-10: instantiated by
// tests/x4state/serial_x4_tb.sv, which has no bind). Each property is the boolean form of
// its implication, !a || b (the same rule for a non-temporal consequent), so one expression
// serves both the concurrent form and the clocked immediate form Icarus needs.
//
// Doc template (see sva/serial_if_sva.sv): Intent / Spec / How / Fail / Cover.
// With +define+SER_FORMAL the two input rules become assumptions (environment constraints
// for a formal tool); in simulation they are assertions on the stimulus.
`timescale 1ns/1ps
`include "serial_sva_defs.svh"
module serial_x_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [7:0] out_byte
);
  `SER_SVA_BOUND("serial_x_sva")   // CHK-SVA-BOUND: this checker really elaborated
  // A reset has been sampled: the outputs are defined from the following edge on. An unknown
  // reset line disarms the rules again (the outputs may then legitimately go X) until the next
  // real reset; TS-10 phase 2 drives exactly that.
  bit seen_rst = 1'b0;
  always @(posedge clk)
    if (reset === 1'b1)      seen_rst <= 1'b1;
    else if (reset !== 1'b0) seen_rst <= 1'b0;
  // out_byte has been loaded by a done since the last reset: from the next edge on it holds a
  // received byte (MAS §7.1, latched on a verified stop bit), so it must stay 0/1 between pulses.
  bit seen_done = 1'b0;
  always @(posedge clk)
    if (reset !== 1'b0)                   seen_done <= 1'b0;
    else if (seen_rst && done === 1'b1)   seen_done <= 1'b1;

  // Each rule's expression is written once (SER_X_*), then emitted as a concurrent assertion
  // on simulators that support SVA, and as a clocked immediate assertion with the same ID on
  // Icarus (__ICARUS__ is predefined there; Icarus 14 rejects concurrent assertions). In the
  // clocked block the operands are the values before the edge, as $sampled gives in SVA.
  // X/Z is tested with an XOR reduction (any X/Z bit makes it X), which both tools agree on.
  `define SER_X_KNOWN_DONE ((!seen_rst) || ((^done) !== 1'bx))
  `define SER_X_KNOWN_DATA ((!(seen_rst && done === 1'b1)) || ((^out_byte) !== 1'bx))
  `define SER_X_KNOWN_HOLD ((!(seen_rst && seen_done && reset === 1'b0)) || ((^out_byte) !== 1'bx))
  `define SER_X_KNOWN_PRE  ((!(seen_rst && !seen_done && reset === 1'b0)) || ((^out_byte) !== 1'bx))
  `define SER_X_KNOWN_IN   ((!seen_rst) || (reset === 1'b1) || ((^in) !== 1'bx))
  `define SER_X_KNOWN_RST  ((!seen_rst) || ((^reset) !== 1'bx))

  // A_KNOWN_DONE
  //   Intent: done is never X/Z once reset has been applied.   Spec: MAS §5.2, §10.2, REQ-OUT-03
  //   How: seen_rst -> done is 0/1, every edge.
  //   Fail: done flop not reset (e.g. mutant M9 on Icarus, run_x4.sh --negative).   Cover: C_X_ARMED
  // A_KNOWN_DATA
  //   Intent: out_byte is never X/Z in a done cycle.   Spec: MAS §5.2, §7.1, REQ-OUT-03. This
  //   rule covers the done cycles only; X on out_byte between pulses is checked by A_KNOWN_HOLD
  //   below (A_OUT_STABLE in serial_out_sva checks that the held value does not change)
  //   How: seen_rst && done === 1 -> out_byte is 0/1.
  //   Fail: X data delivered with done.   Cover: C_X_DONE
  // A_KNOWN_HOLD
  //   Intent: out_byte is 0/1 in every out-of-reset cycle after a done since the last reset:
  //   it holds the byte latched on a verified stop bit.   Spec: MAS §7.1 (out_byte latched when
  //   the stop bit is verified), §5.2, REQ-OUT-03. Unambiguous MAS text.
  //   How: seen_rst && seen_done && reset == 0 -> out_byte is 0/1, every edge.
  //   Fail: a held-byte flop goes X between pulses (corrupted hold, X leaking from the shift
  //   register into out_byte).   Cover: C_X_HOLD
  // A_KNOWN_PRE [AMB-05 decision]
  //   Intent: out_byte is 0/1 between reset and the first done.   Spec: none directly: the MAS
  //   gives no reset value (AMB-05); that an X is still not a value rests on the AMB-05 part (b)
  //   DV decision (REQ-OUT-03, §18.1), so failures are counted under VERDICT-SPLIT AMB-05, like
  //   X4_KNOWN_PRE in TS-10. Value-agnostic: any 0/1 value passes.
  //   How: seen_rst && !seen_done && reset == 0 -> out_byte is 0/1, every edge.
  //   Fail: out_byte not reset and never loaded (X until the first done).   Cover: C_X_PRE
  // A_KNOWN_IN / A_KNOWN_RST (input rules; assumptions under SER_FORMAL)
  //   Intent: the environment drives in and reset to 0/1 once reset has been applied, so an
  //   X on an output is the DUT's own fault and not propagated stimulus.
  //   Spec: MAS §5.2 (in, reset are 1-bit inputs), §10.2.
  //   How: seen_rst -> reset is 0/1 at every edge, and in is 0/1 at every edge without reset
  //   (the line is a don't-care while reset is held, MAS §10.2).
  //   Fail: the bench (or the block driving the receiver) put X/Z on an input.   Cover: C_X_ARMED
  //   TS-10 drives reset and in to X once on purpose (phase 2, SER_LATE_RST); scripts/run_x4.sh
  //   requires each input rule to fire there, so they are shown to be live on a 4-state
  //   simulator, and requires A_KNOWN_DONE / A_KNOWN_DATA never to fire.
`ifndef __ICARUS__
  A_KNOWN_DONE: assert property (@(posedge clk) `SER_X_KNOWN_DONE)
    else `SER_SVA_FAIL("A_KNOWN_DONE", $sformatf("X/Z on done after reset: done=%b", $sampled(done)))
  A_KNOWN_DATA: assert property (@(posedge clk) `SER_X_KNOWN_DATA)
    else `SER_SVA_FAIL("A_KNOWN_DATA", $sformatf("X/Z on out_byte while done=1: out_byte=%b", $sampled(out_byte)))
  A_KNOWN_HOLD: assert property (@(posedge clk) `SER_X_KNOWN_HOLD)
    else `SER_SVA_FAIL("A_KNOWN_HOLD", $sformatf("X/Z on the held out_byte between done pulses: out_byte=%b", $sampled(out_byte)))
  A_KNOWN_PRE: assert property (@(posedge clk) `SER_X_KNOWN_PRE)
    else `SER_SVA_FAIL("A_KNOWN_PRE", $sformatf("[AMB-05 decision] X/Z on out_byte between reset and the first done: out_byte=%b", $sampled(out_byte)))
 `ifdef SER_FORMAL
  A_KNOWN_IN:  assume property (@(posedge clk) `SER_X_KNOWN_IN);
  A_KNOWN_RST: assume property (@(posedge clk) `SER_X_KNOWN_RST);
 `else
  A_KNOWN_IN:  assert property (@(posedge clk) `SER_X_KNOWN_IN)
    else `SER_SVA_FAIL("A_KNOWN_IN", $sformatf("X/Z on in after reset: in=%b", $sampled(in)))
  A_KNOWN_RST: assert property (@(posedge clk) `SER_X_KNOWN_RST)
    else `SER_SVA_FAIL("A_KNOWN_RST", $sformatf("X/Z on reset after reset: reset=%b", $sampled(reset)))
 `endif
  // Antecedent covers: the X rules were armed, and checked in a done cycle.
  C_X_ARMED: cover property (@(posedge clk) seen_rst)                  `SER_SVA_HIT("C_X_ARMED")
  C_X_DONE:  cover property (@(posedge clk) seen_rst && done === 1'b1) `SER_SVA_HIT("C_X_DONE")
  C_X_HOLD:  cover property (@(posedge clk) seen_rst && seen_done && reset === 1'b0)  `SER_SVA_HIT("C_X_HOLD")
  C_X_PRE:   cover property (@(posedge clk) seen_rst && !seen_done && reset === 1'b0) `SER_SVA_HIT("C_X_PRE")
`else
  // Icarus has no concurrent assertions, so the same rules run as clocked checks. Each failure
  // prints "%Error: <time> <scope> <ID>: ...", the same "%Error" token every other checker in this
  // entry uses (Verilator $error, scripts/run.sh), so a generic log scan sees it too;
  // scripts/run_x4.sh counts the tags per rule for its verdict.
  int unsigned c_x_armed = 0, c_x_done = 0, c_x_hold = 0, c_x_pre = 0;
  always @(posedge clk) begin
    if (!(`SER_X_KNOWN_DONE)) $display("%%Error: %0t %m A_KNOWN_DONE: X/Z on done after reset: done=%b", $time, done);
    if (!(`SER_X_KNOWN_DATA)) $display("%%Error: %0t %m A_KNOWN_DATA: X/Z on out_byte while done=1: out_byte=%b", $time, out_byte);
    if (!(`SER_X_KNOWN_HOLD)) $display("%%Error: %0t %m A_KNOWN_HOLD: X/Z on the held out_byte between done pulses: out_byte=%b", $time, out_byte);
    if (!(`SER_X_KNOWN_PRE))  $display("%%Error: %0t %m A_KNOWN_PRE: [AMB-05 decision] X/Z on out_byte between reset and the first done: out_byte=%b", $time, out_byte);
    if (!(`SER_X_KNOWN_IN))   $display("%%Error: %0t %m A_KNOWN_IN: X/Z on in after reset: in=%b", $time, in);
    if (!(`SER_X_KNOWN_RST))  $display("%%Error: %0t %m A_KNOWN_RST: X/Z on reset after reset: reset=%b", $time, reset);
    if (seen_rst)                     c_x_armed++;
    if (seen_rst && done === 1'b1)    c_x_done++;
    if (seen_rst && seen_done && reset === 1'b0)  c_x_hold++;
    if (seen_rst && !seen_done && reset === 1'b0) c_x_pre++;
  end
  final $display("SVA-COVER C_X_ARMED hits=%0d", c_x_armed);
  final $display("SVA-COVER C_X_DONE hits=%0d", c_x_done);
  final $display("SVA-COVER C_X_HOLD hits=%0d", c_x_hold);
  final $display("SVA-COVER C_X_PRE hits=%0d", c_x_pre);
`endif
// The SER_X_* expressions are local to this checker: do not leak them into later compilation units.
`undef SER_X_KNOWN_DONE
`undef SER_X_KNOWN_DATA
`undef SER_X_KNOWN_HOLD
`undef SER_X_KNOWN_PRE
`undef SER_X_KNOWN_IN
`undef SER_X_KNOWN_RST
endmodule

// UVM bench (Verilator): bind into every serial_dp. Icarus has no bind; TS-10 instantiates
// serial_x_sva itself (tests/x4state/serial_x4_tb.sv), so the bind is left out there.
`ifndef SER_NO_BIND
bind serial_dp serial_x_sva u_x_sva (.clk(clk), .reset(reset), .in(in), .done(done), .out_byte(out_byte));
`endif
