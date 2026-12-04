// serial_fsm_cov.sv - white-box FSM coverage bound into serial_dp (MAS §6, §16.1
// "FSM transitions are trackable for test coverage").
//
// cp_trans uses {previous state, current state}. Both are read at the same rising
// edge before the flops update, so the pair is one real transition; reset-caused
// transitions are excluded with reset_q (reset that caused the transition).
`timescale 1ns/1ps
module serial_fsm_cov (
  input logic       clk,
  input logic       reset,
  input logic       in,
  input logic [2:0] state,
  input logic       odd_parity
);
  logic [2:0] prev_state;
  logic       reset_q;
  always @(posedge clk) begin
    prev_state <= state;
    reset_q    <= reset;
  end

  covergroup cg_fsm @(posedge clk);
    option.per_instance = 1;
    // COV-FSM-STATE: every state visited
    cp_state: coverpoint state iff (!reset) {
      bins idle = {0}; bins start = {1}; bins data = {2};
      bins parity = {3}; bins stop = {4}; bins wait_stop = {5};
      illegal_bins undefined = {6, 7};
    }
    // COV-FSM-TRANS: every arc of the MAS §6 diagram (plus self-loops);
    // any arc not in the diagram is illegal.
    cp_trans: coverpoint {prev_state, state} iff (!reset_q && !reset) {
      bins idle_idle   = {6'o00};
      bins idle_start  = {6'o01};
      bins start_data  = {6'o12};
      bins data_data   = {6'o22};
      bins data_parity = {6'o23};
      bins parity_stop = {6'o34};
      bins stop_idle   = {6'o40};
      bins stop_wait   = {6'o45};
      bins wait_wait   = {6'o55};
      bins wait_idle   = {6'o50};
      illegal_bins skip_arcs = {6'o02, 6'o03, 6'o04, 6'o05,
                                6'o10, 6'o11, 6'o13, 6'o14, 6'o15,
                                6'o20, 6'o21, 6'o24, 6'o25,
                                6'o30, 6'o31, 6'o32, 6'o33, 6'o35,
                                6'o41, 6'o42, 6'o43, 6'o44,
                                6'o51, 6'o52, 6'o53, 6'o54};
    }
    // COV-FSM-STOPDEC: the four STOP-state decisions (stop bit x parity verdict)
    cp_stop_decision: coverpoint {in, odd_parity} iff (!reset && state == 3'd4) {
      bins valid      = {2'b11};
      bins parity_err = {2'b10};
      bins stop_err   = {2'b01};
      bins both_err   = {2'b00};
    }
  endgroup
  cg_fsm cg = new();
endmodule

bind serial_dp serial_fsm_cov u_fsm_cov (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .state      (state),
  .odd_parity (odd_parity)
);
