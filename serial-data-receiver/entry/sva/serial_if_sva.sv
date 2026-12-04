// serial_if_sva.sv - black-box protocol assertions on the serial_dp ports
//
// Pure port-level checker: it uses only clk/reset/in/done/out_byte, so it is valid for
// any implementation of MAS-SERIAL-RX-001. Instantiated by tb_top on the DUT ports.
// Every assertion is reset-aware; each has a cover property proving its antecedent
// is reached (no vacuous pass). IDs are referenced from testplan.md.
//
// Frame timing used below (MAS §5.4, §9.2, §17; see AMB-01): if done is high at
// sample k, then the stop bit was sampled at k-1, the parity bit at k-2,
// D7..D0 at k-3..k-10 and the start bit at k-11.
`timescale 1ns/1ps
module serial_if_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [7:0] out_byte
);
  // Samples since the last reset edge (saturating). A done needs 11 reset-free samples.
  int unsigned since_rst = 0;
  bit          seen_rst  = 0;
  always @(posedge clk) begin
    if (reset) begin since_rst <= 0; seen_rst <= 1; end
    else if (since_rst < 1000) since_rst <= since_rst + 1;
  end

  // ---------------------------------------------------------------- reset
  // A_RST_DONE (REQ-RST-01): synchronous reset forces done low in the next cycle.
  A_RST_DONE: assert property (@(posedge clk) reset |=> !done)
    else $error("A_RST_DONE: done high in the cycle after reset");

  // A_RST_NO_EARLY_DONE (REQ-RST-02): a byte needs 11 reset-free samples (start..stop)
  // before done, so no done may reflect a frame that reset interrupted.
  A_RST_NO_EARLY_DONE: assert property (@(posedge clk) disable iff (reset)
                                        done |-> since_rst >= 11)
    else $error("A_RST_NO_EARLY_DONE: done only %0d cycles after reset", since_rst);

  // ---------------------------------------------------------------- done pulse
  // A_DONE_PULSE (REQ-OUT-02): done is a single-cycle pulse, and two bytes are at
  // least one full frame (11 bit times) apart, so done stays low for 10 cycles.
  A_DONE_PULSE: assert property (@(posedge clk) disable iff (reset)
                                 done |=> !done [*10])
    else $error("A_DONE_PULSE: done re-asserted within 10 cycles");

  // ---------------------------------------------------------------- frame validity at done
  // A_DONE_STOP (REQ-ERR-02): done only after a stop bit of 1.
  A_DONE_STOP: assert property (@(posedge clk) disable iff (reset)
                                done |-> $past(in, 1))
    else $error("A_DONE_STOP: done after a stop bit of 0");

  // A_DONE_START (REQ-FRM-01): the frame that produced done began with a 0 start bit.
  A_DONE_START: assert property (@(posedge clk) disable iff (reset)
                                 done |-> !$past(in, 11))
    else $error("A_DONE_START: no start bit 11 cycles before done");

  // A_DONE_PARITY (REQ-PAR-01): D0..D7 + parity bit contain an odd number of ones.
  A_DONE_PARITY: assert property (@(posedge clk) disable iff (reset)
                                  done |-> ^{$past(in, 2), $past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                                             $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)})
    else $error("A_DONE_PARITY: done for a frame with even parity");

  // A_DONE_DATA (REQ-FRM-02, REQ-OUT-01): out_byte is the 8 data samples, LSB first.
  A_DONE_DATA: assert property (@(posedge clk) disable iff (reset)
                                done |-> out_byte == {$past(in, 3), $past(in, 4), $past(in, 5), $past(in, 6),
                                                      $past(in, 7), $past(in, 8), $past(in, 9), $past(in, 10)})
    else $error("A_DONE_DATA: out_byte=%02h does not match the serial data", out_byte);

  // A_KNOWN (REQ-OUT-03): outputs never X/Z once reset has been applied.
  // (Meaningful on 4-state simulators; Verilator is 2-state, see README.)
  A_KNOWN: assert property (@(posedge clk) seen_rst |-> !$isunknown({done, out_byte}))
    else $error("A_KNOWN: X/Z on done/out_byte");

  // ---------------------------------------------------------------- antecedent coverage
  C_RST_SEEN:       cover property (@(posedge clk) reset ##1 !reset);
  C_DONE:           cover property (@(posedge clk) disable iff (reset) done);
  C_DONE_B2B:       cover property (@(posedge clk) disable iff (reset) done ##11 done);
  C_RST_MID_FRAME:  cover property (@(posedge clk) !reset && !in ##[1:9] reset);
  C_DONE_DATA_00:   cover property (@(posedge clk) disable iff (reset) done && out_byte == 8'h00);
  C_DONE_DATA_FF:   cover property (@(posedge clk) disable iff (reset) done && out_byte == 8'hFF);
endmodule
