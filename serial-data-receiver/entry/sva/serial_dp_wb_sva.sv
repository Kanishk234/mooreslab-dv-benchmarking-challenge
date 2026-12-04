// serial_dp_wb_sva.sv - white-box assertions bound into serial_dp
//
// Checks the control FSM against the MAS §6 state diagram and the parity checker
// against an independent XOR of the line. Bound with `bind serial_dp` at the end of
// this file, so the shipped RTL is untouched. State encodings follow the declaration
// order of state_t in serial_dp.sv (IDLE=0 ... WAIT_STOP=5).
`timescale 1ns/1ps
module serial_dp_wb_sva (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic       done,
  input logic [2:0] state,
  input logic [3:0] bit_count,
  input logic       odd_parity
);
  localparam logic [2:0] S_IDLE = 3'd0, S_START = 3'd1, S_DATA = 3'd2,
                         S_PARITY = 3'd3, S_STOP = 3'd4, S_WAIT_STOP = 3'd5;

  // WB_RST_IDLE (REQ-RST-01, MAS §10.3): reset puts the FSM in IDLE.
  WB_RST_IDLE: assert property (@(posedge clk) reset |=> state == S_IDLE)
    else $error("WB_RST_IDLE: state=%0d after reset", state);

  // WB_LEGAL_STATE: only the six encodings of MAS §6.1 are ever used.
  WB_LEGAL_STATE: assert property (@(posedge clk) disable iff (reset) state <= S_WAIT_STOP)
    else $error("WB_LEGAL_STATE: illegal state %0d", state);

  // WB_IDLE_HOLD / WB_IDLE_START (REQ-FRM-01): IDLE waits for in==0.
  WB_IDLE_HOLD:  assert property (@(posedge clk) disable iff (reset)
                                  state == S_IDLE && in |=> state == S_IDLE)
    else $error("WB_IDLE_HOLD: left IDLE with the line high");
  WB_IDLE_START: assert property (@(posedge clk) disable iff (reset)
                                  state == S_IDLE && !in |=> state == S_START)
    else $error("WB_IDLE_START: start bit not taken");

  // WB_START_DATA: START lasts exactly one clock.
  WB_START_DATA: assert property (@(posedge clk) disable iff (reset)
                                  state == S_START |=> state == S_DATA)
    else $error("WB_START_DATA");

  // WB_DATA_NEXT: DATA only continues or moves on to PARITY.
  WB_DATA_NEXT: assert property (@(posedge clk) disable iff (reset)
                                 state == S_DATA |=> (state == S_DATA || state == S_PARITY))
    else $error("WB_DATA_NEXT: DATA exited to state %0d", state);

  // WB_FRAME_TIMING (REQ-FRM-02, REQ-TIM-01; MAS §5.4/§9.2/§17): one bit per clock.
  // The start bit is sampled in IDLE; D0..D7 occupy the next 8 samples, so the FSM
  // must be in PARITY exactly 9 cycles after the start-bit sample and in STOP at 10.
  // Fails on the shipped RTL (the extra START cycle shifts everything by one): BUG-001.
  WB_FRAME_TIMING: assert property (@(posedge clk) disable iff (reset)
                                    state == S_IDLE && !in |-> ##9 state == S_PARITY ##1 state == S_STOP)
    else $error("WB_FRAME_TIMING: parity bit not sampled 9 cycles after the start bit (state=%0d)", state);
  WB_BITCNT_RANGE: assert property (@(posedge clk) disable iff (reset)
                                    state == S_DATA |-> bit_count <= 4'd7)
    else $error("WB_BITCNT_RANGE: bit_count=%0d", bit_count);

  // WB_PARITY_STOP: PARITY lasts one clock.
  WB_PARITY_STOP: assert property (@(posedge clk) disable iff (reset)
                                   state == S_PARITY |=> state == S_STOP)
    else $error("WB_PARITY_STOP");

  // WB_PARITY_MODEL (REQ-PAR-01): at STOP, odd_parity equals the XOR of the 9 bits
  // (8 data + parity) sampled in the preceding 9 cycles.
  WB_PARITY_MODEL: assert property (@(posedge clk) disable iff (reset)
                                    state == S_STOP |-> odd_parity == ^{$past(in, 1), $past(in, 2), $past(in, 3),
                                                                        $past(in, 4), $past(in, 5), $past(in, 6),
                                                                        $past(in, 7), $past(in, 8), $past(in, 9)})
    else $error("WB_PARITY_MODEL: parity checker disagrees with the line");

  // WB_STOP_GOOD (REQ-OUT-01): good stop + odd parity -> done and back to IDLE.
  WB_STOP_GOOD: assert property (@(posedge clk) disable iff (reset)
                                 state == S_STOP && in && odd_parity |=> done && state == S_IDLE)
    else $error("WB_STOP_GOOD: valid frame not accepted");

  // WB_STOP_BAD (REQ-ERR-01..03, MAS §6 diagram): stop==0 or parity bad -> WAIT_STOP, no done.
  // Fails on the shipped RTL for parity errors with a good stop bit: BUG-002.
  WB_STOP_BAD: assert property (@(posedge clk) disable iff (reset)
                                state == S_STOP && !(in && odd_parity) |=> !done && state == S_WAIT_STOP)
    else $error("WB_STOP_BAD: invalid frame did not go to WAIT_STOP (in=%0b odd=%0b -> state=%0d)",
                $past(in), $past(odd_parity), state);

  // WB_WAIT_HOLD / WB_WAIT_EXIT (REQ-ERR-04): WAIT_STOP leaves only when the line is high.
  WB_WAIT_HOLD: assert property (@(posedge clk) disable iff (reset)
                                 state == S_WAIT_STOP && !in |=> state == S_WAIT_STOP)
    else $error("WB_WAIT_HOLD: left WAIT_STOP with the line low");
  WB_WAIT_EXIT: assert property (@(posedge clk) disable iff (reset)
                                 state == S_WAIT_STOP && in |=> state == S_IDLE)
    else $error("WB_WAIT_EXIT: stuck in WAIT_STOP with the line high");

  // WB_DONE_SRC (REQ-OUT-01): done is only ever produced by the STOP state.
  WB_DONE_SRC: assert property (@(posedge clk) disable iff (reset)
                                done |-> $past(state) == S_STOP && !$past(reset))
    else $error("WB_DONE_SRC: done not preceded by STOP");

  // ---------------------------------------------------------------- antecedent coverage
  WC_IDLE_START: cover property (@(posedge clk) disable iff (reset) state == S_IDLE && !in);
  WC_STOP_GOOD:  cover property (@(posedge clk) disable iff (reset) state == S_STOP &&  in &&  odd_parity);
  WC_STOP_PERR:  cover property (@(posedge clk) disable iff (reset) state == S_STOP &&  in && !odd_parity);
  WC_STOP_SERR:  cover property (@(posedge clk) disable iff (reset) state == S_STOP && !in &&  odd_parity);
  WC_STOP_BOTH:  cover property (@(posedge clk) disable iff (reset) state == S_STOP && !in && !odd_parity);
  WC_WAIT_HOLD:  cover property (@(posedge clk) disable iff (reset) state == S_WAIT_STOP && !in [*3]);
  WC_WAIT_EXIT:  cover property (@(posedge clk) disable iff (reset) state == S_WAIT_STOP && in);
  WC_RST_DATA:   cover property (@(posedge clk) state == S_DATA && reset);
endmodule

bind serial_dp serial_dp_wb_sva u_wb_sva (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .done       (done),
  .state      (state),
  .bit_count  (bit_count),
  .odd_parity (odd_parity)
);
