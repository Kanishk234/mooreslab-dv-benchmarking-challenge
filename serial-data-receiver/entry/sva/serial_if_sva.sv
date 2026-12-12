// serial_if_sva.sv - black-box protocol assertions on the serial_dp ports
//
// Pure port-level checker: it uses only clk/reset/in/done/out_byte, so it holds for any
// implementation of MAS-SERIAL-RX-001. It binds itself to every serial_dp instance (bind
// at the end of this file), so any bench that compiles this file gets the checks.
// The forward rules use sva/serial_spec_ref.sv, the single SVA golden model of MAS §6: it is
// written from the spec only, shares no code with tb/serial_predictor.sv, and lets the
// port checker state forward rules on its own (it also works without the UVM bench).
// Every assertion is reset-aware and has a paired cover property on its antecedent
// (C_*), so a vacuous pass shows up as a zero hit count in the SVA-COVER report.
// Failures go through `SER_SVA_FAIL: they print %Error with %m and the sampled operands,
// and they are counted into the UVM test verdict (tb/serial_sva_pkg.sv).
//
// Doc template for every property:
//   Intent  what the rule guarantees      Spec  MAS section / REQ ID
//   How     how the property encodes it   Fail  what a failure means
//   Cover   the antecedent cover that proves the property was exercised
//
// Frame timing used below (MAS §5.4, §9.2, §17; AMB-01): if done is high at sample k,
// the stop bit was sampled at k-1, the parity bit at k-2, D7..D0 at k-3..k-10 and the
// start bit at k-11.
`timescale 1ns/1ps
`include "serial_sva_defs.svh"
module serial_if_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [7:0] out_byte
);
  // Reset style for the done-qualified rules (A_RST_NO_EARLY_DONE .. A_DONE_ONLY_VALID): the
  // reset is synchronous (MAS §10.2), so the done sampled at an edge where reset is high was
  // produced in the previous, reset-free cycle and is still checked. These rules are therefore
  // not disabled by the current reset; their antecedent is gated with !$past(reset) instead
  // (the cycle after a reset edge, where done must be low, is owned by A_RST_DONE), and only
  // the cycles before the first reset (!seen_rst, undefined state) are disabled.
  // Samples since the last reset edge (saturating). A done needs 11 reset-free samples.
  int unsigned since_rst = 0;
  bit          seen_rst  = 0;
  always @(posedge clk) begin
    if (reset) begin since_rst <= 0; seen_rst <= 1; end
    else if (since_rst < 1000) since_rst <= since_rst + 1;
  end

  // ---------------------------------------------------------------- spec-FSM reference
  // The forward rules below need the spec FSM's view of the line. It comes from the single
  // SVA golden model, sva/serial_spec_ref.sv (MAS §6, written from the spec only), which
  // Tier 2 also instantiates; neither tier restates the frame timing or the accept rule.
  // Ownership: Tier 1 (this file) owns the port contract, i.e. when done may and must rise and
  // what out_byte carries; Tier 2 owns which DUT state took each step (arcs, counter, parity
  // register) and does not re-check done timing or the accepted byte.
  localparam logic [2:0] T_IDLE = 3'd0, T_DATA = 3'd1, T_PARITY = 3'd2, T_STOP = 3'd3, T_WAIT = 3'd4;   // serial_spec_ref codes
  logic [2:0] t_st;
  logic       exp_done;
  logic [7:0] exp_byte;
  bit         ref_seen_rst;
  serial_spec_ref u_ref (.clk(clk), .reset(reset), .in(in),
                         .st(t_st), .exp_done(exp_done), .exp_byte(exp_byte), .seen_rst(ref_seen_rst));
  function automatic string trk_name(logic [2:0] st);   // for $sampled() in messages
    case (st)
      3'd0: return "IDLE"; 3'd1: return "DATA"; 3'd2: return "PARITY";
      3'd3: return "STOP"; 3'd4: return "WAIT_STOP"; default: return "?";
    endcase
  endfunction

  // ---------------------------------------------------------------- reset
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

  // ---------------------------------------------------------------- done pulse
  // A_DONE_PULSE
  //   Intent: done is a single-cycle pulse, at most one per frame time.   Spec: MAS §3.2, §5.4, REQ-OUT-02
  //   How: done |=> !done for the next 10 cycles (a frame is 11 bit times, AMB-02).
  //   Fail: stretched or duplicated done.   Cover: C_DONE_B2B (two dones exactly 11 apart)
  A_DONE_PULSE: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |=> !done [*10])
    else `SER_SVA_FAIL("A_DONE_PULSE", $sformatf("done re-asserted within 10 cycles (out_byte=%02h)", $sampled(out_byte)))

  // ---------------------------------------------------------------- frame validity at done
  // A_DONE_STOP
  //   Intent: done only after a stop bit of 1.   Spec: MAS §4.4, §8.3, REQ-ERR-02, REQ-FRM-04
  //   How: done |-> the line sample one cycle earlier (the stop bit) was 1.
  //   Fail: a frame with a bad stop bit was accepted.   Cover: C_DONE
  A_DONE_STOP: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |-> $past(in, 1))
    else `SER_SVA_FAIL("A_DONE_STOP", $sformatf("done after a stop bit of %0b", $past(in, 1)))

  // A_DONE_START
  //   Intent: the frame behind done began with a 0 start bit, 11 cycles earlier.
  //   Spec: MAS §2.1, §5.4, §9.2, REQ-FRM-01, REQ-TIM-01
  //   How: done |-> the line sample 11 cycles earlier was 0.
  //   Fail: wrong latency or a frame taken without a start bit (BUG-001 fires here).   Cover: C_DONE
  A_DONE_START: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |-> !$past(in, 11))
    else `SER_SVA_FAIL("A_DONE_START", $sformatf("line was %0b, not a start bit, 11 cycles before done", $past(in, 11)))

  // A_DONE_PARITY
  //   Intent: done only for odd parity over D0..D7 and P.   Spec: MAS §4.4, §6.3, REQ-PAR-01, REQ-ERR-01
  //   How: XOR of the 9 samples k-2..k-10 must be 1.
  //   Fail: even-parity frame accepted (inverted or missing parity check).   Cover: C_DONE
  A_DONE_PARITY: assert property (@(posedge clk) disable iff (!seen_rst)
                                  done && !$past(reset) |-> ^{$past(in, 2), $past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                                             $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)})
    else `SER_SVA_FAIL("A_DONE_PARITY", $sformatf("done for an even-parity frame (data+P samples=%09b)",
                         {$past(in, 2), $past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                          $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)}))

  // A_DONE_DATA
  //   Intent: out_byte is the 8 data samples, LSB first.   Spec: MAS §2.1, §3.2, REQ-FRM-02, REQ-OUT-01
  //   How: done |-> out_byte == {samples k-3 .. k-10}.
  //   Fail: bit order, dropped bit or stale byte.   Cover: C_DONE_DATA_00 / C_DONE_DATA_FF
  A_DONE_DATA: assert property (@(posedge clk) disable iff (!seen_rst)
                                done && !$past(reset) |-> out_byte == {$past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                                                      $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)})
    else `SER_SVA_FAIL("A_DONE_DATA", $sformatf("out_byte=%02h, expected %02h from the line", $sampled(out_byte),
                         {$past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                          $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)}))

  // ---------------------------------------------------------------- forward (liveness) rules
  // A_VALID_FRAME_DONE
  //   Intent: every valid frame produces done in the cycle after its stop bit, with its byte.
  //   Spec: MAS §5.4, §6 (STOP -> IDLE "Valid Byte: done asserted"), §9.2, REQ-OUT-01, REQ-TIM-01
  //   How: serial_spec_ref raises exp_done in exactly that cycle; done and out_byte must match.
  //   Fail: a valid byte lost or late (BUG-001, BUG-002 on the shipped RTL).   Cover: C_VALID_FRAME
  A_VALID_FRAME_DONE: assert property (@(posedge clk) disable iff (!seen_rst)
                                       exp_done |-> done && out_byte == exp_byte)
    else `SER_SVA_FAIL("A_VALID_FRAME_DONE", $sformatf("valid frame: expected done with %02h, got done=%0b out_byte=%02h",
                         $sampled(exp_byte), $sampled(done), $sampled(out_byte)))

  // A_DONE_ONLY_VALID
  //   Intent: done appears only where the spec FSM accepts a byte (also covers WAIT_STOP recovery).
  //   Spec: MAS §6 diagram, §8.3, REQ-ERR-01..04
  //   How: done |-> exp_done from serial_spec_ref.
  //   Fail: a corrupt frame, or a start bit taken during WAIT_STOP, was accepted.   Cover: C_DONE
  A_DONE_ONLY_VALID: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |-> exp_done)
    else `SER_SVA_FAIL("A_DONE_ONLY_VALID", $sformatf("done (out_byte=%02h) where the spec FSM accepts no byte (spec FSM state=%s)",
                         $sampled(out_byte), trk_name($sampled(t_st))))

  // A_KNOWN_DONE / A_KNOWN_DATA (and the input rules A_KNOWN_IN / A_KNOWN_RST) live in
  // sva/serial_x_sva.sv, written so that the same source runs on Verilator and on the 4-state
  // Icarus bench of TS-10.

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
  // Checker-local notice, independent of the UVM layer: a run that relaxes a check says so.
  initial if (`SER_STUDY_ARG("SB_ONLY"))
    $warning("%m: +SB_ONLY is active: SVA failures are printed as SB_ONLY-SUPPRESSED warnings and kept out of the verdict (scoreboard-alone mutation pass, NOT a sign-off run)");
  initial if (amb05_dontcare)
    $warning("%m: +AMB05_DONTCARE is active: A_OUT_STABLE and its covers are OFF (ambiguity study, NOT a sign-off run)");
  A_OUT_STABLE: assert property (@(posedge clk) disable iff (!seen_rst || amb05_dontcare)
                                 !$past(reset) && $changed(out_byte) |-> done)
    else `SER_SVA_FAIL("A_OUT_STABLE", $sformatf("out_byte changed %02h -> %02h without done (MAS §7.1: latched on a verified stop bit)",
                                                 $past(out_byte), $sampled(out_byte)))

  // ---------------------------------------------------------------- antecedent coverage
  // Each cover reports into serial_sva_pkg, so the end-of-run SVA-COVER table shows the
  // hit count of every antecedent, and directed tests can require specific covers.
  C_RST_SEEN:            cover property (@(posedge clk) reset ##1 !reset)                      `SER_SVA_HIT("C_RST_SEEN")
  C_DONE:                cover property (@(posedge clk) disable iff (reset) done)              `SER_SVA_HIT("C_DONE")
  // C_DONE_AT_RST_EDGE: done sampled on the first edge of a reset (byte delivered the cycle the
  // reset arrives). The done-qualified rules gate on !$past(reset), not on reset itself, so this
  // done is still checked (A_DONE_START, A_VALID_FRAME_DONE, A_DONE_ONLY_VALID); this cover proves
  // that antecedent is reached (TS-07 requires it).
  C_DONE_AT_RST_EDGE:    cover property (@(posedge clk) done && reset && !$past(reset))   `SER_SVA_HIT("C_DONE_AT_RST_EDGE")
  C_DONE_B2B:            cover property (@(posedge clk) disable iff (reset) done ##11 done)    `SER_SVA_HIT("C_DONE_B2B")
  // C_OUT_CHANGED: antecedent of A_OUT_STABLE under the same disable iff (out_byte loaded
  // with a new byte; on a correct receiver only on a done edge).
  C_OUT_CHANGED:         cover property (@(posedge clk) disable iff (!seen_rst || amb05_dontcare)
                                         !$past(reset) && $changed(out_byte)) `SER_SVA_HIT("C_OUT_CHANGED")
  // C_OUT_HELD_INVALID: an invalid frame ended (serial_spec_ref in WAIT_STOP) while out_byte kept the
  // last valid byte: the hold rule exercised across an error, not just between good frames.
  C_OUT_HELD_INVALID:    cover property (@(posedge clk) disable iff (reset || !seen_rst || amb05_dontcare)
                                         t_st == T_WAIT && $stable(out_byte))   `SER_SVA_HIT("C_OUT_HELD_INVALID")
  C_DONE_SOON_AFTER_RST: cover property (@(posedge clk) disable iff (reset) done && since_rst <= 12) `SER_SVA_HIT("C_DONE_SOON_AFTER_RST")
  C_RST_MID_FRAME:       cover property (@(posedge clk) reset && (t_st == T_DATA || t_st == T_PARITY || t_st == T_STOP)) `SER_SVA_HIT("C_RST_MID_FRAME")
  C_RST_IN_WAIT:         cover property (@(posedge clk) reset && t_st == T_WAIT)               `SER_SVA_HIT("C_RST_IN_WAIT")
  C_DONE_DATA_00:        cover property (@(posedge clk) disable iff (reset) done && out_byte == 8'h00) `SER_SVA_HIT("C_DONE_DATA_00")
  C_DONE_DATA_FF:        cover property (@(posedge clk) disable iff (reset) done && out_byte == 8'hFF) `SER_SVA_HIT("C_DONE_DATA_FF")
  C_VALID_FRAME:         cover property (@(posedge clk) disable iff (reset || !seen_rst) exp_done)          `SER_SVA_HIT("C_VALID_FRAME")
  C_TRK_WAIT_RECOVER:    cover property (@(posedge clk) disable iff (reset) t_st == T_WAIT ##1 t_st == T_IDLE ##1 !in)
                                                                                                `SER_SVA_HIT("C_TRK_WAIT_RECOVER")
endmodule

// Self-bind on the DUT type: one checker per serial_dp instance, connected by port name.
bind serial_dp serial_if_sva u_if_sva (
  .clk      (clk),
  .reset    (reset),
  .in       (in),
  .done     (done),
  .out_byte (out_byte)
);
