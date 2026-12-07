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
  // State encodings follow serial_dp.sv state_t (IDLE=0 ... WAIT_STOP=5); the contract is
  // checked every edge by WB_ENC_CONTRACT in sva/serial_dp_wb_sva.sv.
  logic [2:0] prev_state;
  logic       reset_q;
  logic [1:0] stop_dec_q;   // {in, odd_parity} sampled while the FSM was in STOP
  // Non-vacuity evidence: cg_fsm samples on every clock; n_samples counts the edges on
  // which its coverpoints were enabled (reset low), and final prints one FCOV line.
  int unsigned n_samples = 0, n_trans = 0, n_stop_dec = 0;
  always @(posedge clk) begin
    prev_state <= state;
    reset_q    <= reset;
    stop_dec_q <= {in, odd_parity};
    if (!reset)                    n_samples++;
    if (!reset && !reset_q)        n_trans++;
    if (!reset && state == 3'd4)   n_stop_dec++;
  end

  bit amb04_idle = $test$plusargs("AMB04_IDLE");
  // +SB_ONLY (scripts/mutate.sh scoreboard-only rerun): the white-box illegal bins are not
  // evaluated, so a mutant is judged by the black-box scoreboard alone.
  bit sb_only    = $test$plusargs("SB_ONLY");
  covergroup cg_fsm @(posedge clk);
    option.per_instance = 1;
    // COV-FSM-STATE: every state visited
    cp_state: coverpoint state iff (!reset && !sb_only) {
      bins idle = {0}; bins start = {1}; bins data = {2};
      bins parity = {3}; bins stop = {4}; bins wait_stop = {5};
      illegal_bins undefined = {6, 7};
    }
    // COV-FSM-TRANS: every arc of the MAS §6 diagram (plus self-loops);
    // any arc not in the diagram is illegal.
    cp_trans: coverpoint {prev_state, state} iff (!reset_q && !reset && !sb_only) {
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
    // COV-FSM-STOPARC: each STOP decision followed by the arc the FSM really took on the
    // next edge, {decision, next state}. MAS §6 (and AMB-04): only a valid byte returns to
    // IDLE; parity, stop and double errors go to WAIT_STOP. The opposite pairings are
    // illegal, so a parity error that skips WAIT_STOP (BUG-002) is a coverage error too.
    // Not sampled for a parity error with a good stop bit under +AMB04_IDLE (alternative
    // reading, scripts/amb_check.sh), where that arc legitimately returns to IDLE.
    cp_stop_arc: coverpoint {stop_dec_q, state} iff (!sb_only && !reset && !reset_q && prev_state == 3'd4 &&
                                                     !(amb04_idle && stop_dec_q == 2'b10)) {
      bins valid_to_idle      = {5'b11_000};
      bins parity_err_to_wait = {5'b10_101};
      bins stop_err_to_wait   = {5'b01_101};
      bins both_err_to_wait   = {5'b00_101};
      illegal_bins valid_to_wait  = {5'b11_101};
      illegal_bins error_to_idle  = {5'b10_000, 5'b01_000, 5'b00_000};
    }
  endgroup
  cg_fsm cg = new();

  final $display("FCOV %m.cg_fsm samples=%0d trans_samples=%0d stop_decisions=%0d pct=%0.1f",
                 n_samples, n_trans, n_stop_dec, cg.get_inst_coverage());
endmodule

bind serial_dp serial_fsm_cov u_fsm_cov (
  .clk        (clk),
  .reset      (reset),
  .in         (in),
  .state      (state),
  .odd_parity (odd_parity)
);
