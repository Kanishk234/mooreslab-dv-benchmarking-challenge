// serial_if_sva.sv - port assertions: frame validity at done and the forward (must-accept) rules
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
module serial_if_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [7:0] out_byte
);
  `SER_SVA_BOUND("serial_if_sva")   // CHK-SVA-BOUND: this checker really elaborated
  // seen_rst gates the undefined pre-reset cycles.
  bit seen_rst = 0;   // first reset seen (the cycle count since reset lives in serial_rst_sva)
  always @(posedge clk) if (reset) seen_rst <= 1;

  // Spec-FSM reference (sva/serial_spec_ref.sv): which cycle the spec accepts a byte, and the byte.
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
  //   Decision: the cycle it checks follows the AMB-01 timing decision (W-01); its failures
  //   are counted in VERDICT-SPLIT AMB-01.
  A_DONE_START: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |-> !$past(in, 11))
    else `SER_SVA_FAIL("A_DONE_START", $sformatf("[AMB-01 decision] line was %0b, not a start bit, 11 cycles before done", $past(in, 11)))

  // A_DONE_PARITY
  //   Intent: done only for odd parity over D0..D7 and P.   Spec: MAS §4.4, §6.3, REQ-PAR-01, REQ-ERR-01
  //   How: XOR of the 9 samples k-2..k-10 must be 1.
  //   Fail: even-parity frame accepted (inverted or missing parity check).   Cover: C_DONE
  //   Decision: the cycle it checks follows the AMB-01 timing decision (W-01); its failures
  //   are counted in VERDICT-SPLIT AMB-01.
  A_DONE_PARITY: assert property (@(posedge clk) disable iff (!seen_rst)
                                  done && !$past(reset) |-> ^{$past(in, 2), $past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                                             $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)})
    else `SER_SVA_FAIL("A_DONE_PARITY", $sformatf("[AMB-01 decision] done for an even-parity frame (data+P samples=%09b)",
                         {$past(in, 2), $past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                          $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)}))

  // A_DONE_DATA
  //   Intent: out_byte is the 8 data samples, LSB first.   Spec: MAS §2.1, §3.2, REQ-FRM-02, REQ-OUT-01
  //   How: done |-> out_byte == {samples k-3 .. k-10}.
  //   Fail: bit order, dropped bit or stale byte.   Cover: C_DONE_DATA_00 / C_DONE_DATA_FF
  //   Decision: the cycle it checks follows the AMB-01 timing decision (W-01); its failures
  //   are counted in VERDICT-SPLIT AMB-01.
  A_DONE_DATA: assert property (@(posedge clk) disable iff (!seen_rst)
                                done && !$past(reset) |-> out_byte == {$past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                                                      $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)})
    else `SER_SVA_FAIL("A_DONE_DATA", $sformatf("[AMB-01 decision] out_byte=%02h, expected %02h from the line", $sampled(out_byte),
                         {$past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                          $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)}))

  // ---------------------------------------------------------------- forward (liveness) rules
  // A_VALID_FRAME_DONE
  //   Intent: every valid frame produces done in the cycle after its stop bit, with its byte.
  //   Spec: MAS §5.4, §6 (STOP -> IDLE "Valid Byte: done asserted"), §9.2, REQ-OUT-01, REQ-TIM-01
  //   How: serial_spec_ref raises exp_done in exactly that cycle; done and out_byte must match.
  //   Fail: a valid byte lost or late (BUG-001, BUG-002 on the shipped RTL).   Cover: C_VALID_FRAME
  //   Decision: the cycle it checks follows the AMB-01 timing decision (W-01); its failures
  //   are counted in VERDICT-SPLIT AMB-01.
  A_VALID_FRAME_DONE: assert property (@(posedge clk) disable iff (!seen_rst)
                                       exp_done |-> done && out_byte == exp_byte)
    else `SER_SVA_FAIL("A_VALID_FRAME_DONE", $sformatf("[AMB-01 decision] valid frame: expected done with %02h, got done=%0b out_byte=%02h",
                         $sampled(exp_byte), $sampled(done), $sampled(out_byte)))

  // A_DONE_ONLY_VALID
  //   Intent: done appears only where the spec FSM accepts a byte (also covers WAIT_STOP recovery).
  //   Spec: MAS §6 diagram, §8.3, REQ-ERR-01..04
  //   How: done |-> exp_done from serial_spec_ref.
  //   Fail: a corrupt frame, or a start bit taken during WAIT_STOP, was accepted.   Cover: C_DONE
  //   Decision: the cycle it checks follows the AMB-01 timing decision (W-01); its failures
  //   are counted in VERDICT-SPLIT AMB-01.
  A_DONE_ONLY_VALID: assert property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) |-> exp_done)
    else `SER_SVA_FAIL("A_DONE_ONLY_VALID", $sformatf("[AMB-01 decision] done (out_byte=%02h) where the spec FSM accepts no byte (spec FSM state=%s)",
                         $sampled(out_byte), trk_name($sampled(t_st))))

  // A_KNOWN_DONE / A_KNOWN_DATA (and the input rules A_KNOWN_IN / A_KNOWN_RST) live in
  // sva/serial_x_sva.sv, written so that the same source runs on Verilator and on the 4-state
  // Icarus bench of TS-10. Reset rules: sva/serial_rst_sva.sv. done pulse shape and out_byte hold:
  // sva/serial_out_sva.sv.

  // Checker-local notice, independent of the UVM layer: a run that relaxes a check says so.
  initial if (`SER_STUDY_ARG("SB_ONLY"))
    $warning("%m: +SB_ONLY is active: SVA failures are printed as SB_ONLY-SUPPRESSED warnings and kept out of the verdict (scoreboard-alone mutation pass, NOT a sign-off run)");

  // ---------------------------------------------------------------- antecedent coverage
  // C_DONE: antecedent of the done-qualified port rules, gated exactly like them (out of the
  // pre-reset window, done not on the first cycle after a reset edge). A done on a reset edge is
  // C_DONE_AT_RST_EDGE.
  // C_DONE_DATA_00/FF: the A_DONE_DATA antecedent with the two data corners, under the same gating.
  // C_VALID_FRAME: the A_VALID_FRAME_DONE antecedent, gated exactly like it.
  C_DONE:                cover property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset)) `SER_SVA_HIT("C_DONE")
  C_DONE_DATA_00:        cover property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) && out_byte == 8'h00) `SER_SVA_HIT("C_DONE_DATA_00")
  C_DONE_DATA_FF:        cover property (@(posedge clk) disable iff (!seen_rst) done && !$past(reset) && out_byte == 8'hFF) `SER_SVA_HIT("C_DONE_DATA_FF")
  C_VALID_FRAME:         cover property (@(posedge clk) disable iff (!seen_rst) exp_done)                   `SER_SVA_HIT("C_VALID_FRAME")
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
